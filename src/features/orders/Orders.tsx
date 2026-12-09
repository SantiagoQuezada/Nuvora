import {useEffect,useState} from 'react'
import {loadOrderFinance,type OrderFinance} from './orderFinance'
import {OrdersPage} from './OrdersPage'
import type {Customer,Laundry,Order,OrderQuote,Service} from '../../lib/models'
import {client,result} from '../../lib/supabase'

export function Orders({laundry,customers,services,orders,refresh,branchId,canCreate,billingRevision,openInvoice,openPayments,openCollection}:{
  openInvoice?:(order:string,invoice?:string,draft?:boolean)=>void;openPayments?:(reference:string)=>void;openCollection?:(order:string,advance:boolean)=>void;branchId?:string;canCreate?:boolean;billingRevision:number;laundry:Laundry;customers:Customer[];services:Service[];orders:Order[];refresh:()=>Promise<void>
}){
  const [reload,setReload]=useState(0)
  const [financial,setFinancial]=useState<{orders:Order[];revision:number;reload:number;value:OrderFinance}>()
  const finance=financial?.orders===orders&&financial.revision===billingRevision&&financial.reload===reload?financial.value:{kind:'pending'} as const
  useEffect(()=>{
    let current=true
    loadOrderFinance(laundry.id,branchId,orders.map(order=>order.id)).then(value=>{
      if(current)setFinancial({orders,revision:billingRevision,reload,value})
    }).catch(()=>{
      if(current)setFinancial({orders,revision:billingRevision,reload,value:{kind:'error'}})
    })
    return ()=>{current=false}
  },[laundry.id,branchId,orders,billingRevision,reload])
  return <OrdersPage openInvoice={openInvoice} openPayments={openPayments} openCollection={openCollection} finance={finance} retryFinance={()=>setReload(n=>n+1)} canCreate={canCreate} currency={laundry.currency} customers={customers} services={services} orders={orders}
    quote={async(customer,order)=>{
      const {data,error}=await client().rpc('quote_catalog_order',{shop:laundry.id,branch:(order?order.branch_id:branchId)??null,customer})
      if(error)throw Error('No se pudo consultar la disponibilidad y los precios. Vuelve a intentar.')
      return data as OrderQuote[]
    }}
    save={async(draft,order)=>{
      const {error}=await client().rpc(order?'edit_item_order':branchId?'create_branch_order':'create_item_order',{...(order?{p_order:order.id,p_revision:order.revision??0}:branchId?{p_branch:branchId}:{}),p_shop:laundry.id,p_customer:draft.customerId,p_due:draft.due,
        p_priority:draft.priority,p_notes:draft.notes,p_lines:draft.lines})
      if(error){
        if(error.code==='P4090'||error.message==='Servicio no disponible en la sucursal')throw new Error('Revisa los precios y la disponibilidad actualizados antes de guardar.',{cause:'catalog-quote'})
        if(error.message==='La orden tiene movimientos financieros')throw Error('La orden tiene una factura o un cobro. Corrige el movimiento desde Facturación o Ventas.')
        if(error.message==='La orden tiene delivery asociado')throw Error('Esta orden tiene un retiro o entrega asociado. Conserva el cliente para corregir los demás campos.')
        if(error.message==='Orden cerrada o modificada'){await refresh();throw Error('La orden cambió desde que la abriste. Cierra esta ventana y revisa su versión actual.')}
        throw Error('No se pudo guardar la orden. Comprueba los servicios, los datos y la conexión.')
      }
      await refresh()
    }}
    advance={async(order,status)=>{
      await result(client().from('orders').update({status}).eq('laundry_id',laundry.id).eq('id',order.id).eq('status',order.status).select('id').single())
      await refresh()
    }}
    />
}

