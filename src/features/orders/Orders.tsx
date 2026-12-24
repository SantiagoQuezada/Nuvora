import {useCallback,useEffect,useRef,useState} from 'react'
import type {OrderFinance} from './orderFinance'
import {OrdersPage,orderPageKey,type OrderPageQuery} from './OrdersPage'
import type {Customer,FinancialSummary,Laundry,Order,OrderQuote,OrderStatus,Service} from '../../lib/models'
import {client,result} from '../../lib/supabase'
import {searchWorkspaceCustomers} from '../customers/customerSearchApi'

type OrderPageResponse={orders:Order[];customers:Customer[];services:Service[];total:number;counts:Partial<Record<OrderStatus,number>>;finance:{enabled:boolean;rows:FinancialSummary[]}}
const empty:OrderPageResponse={orders:[],customers:[],services:[],total:0,counts:{},finance:{enabled:false,rows:[]}}
const initialQuery:OrderPageQuery={search:'',status:'all',financial:'',document:'',from:'',to:'',page:0}

export function Orders({laundry,branches,refresh,branchId,canCreate,billingRevision,openInvoice,openPayments,openCollection}:{
  openInvoice?:(order:string,invoice?:string,draft?:boolean)=>void;openPayments?:(reference:string)=>void;openCollection?:(order:string,advance:boolean)=>void;branchId?:string;canCreate?:boolean;billingRevision:number;laundry:Laundry;branches?:{id:string;name:string}[];refresh:()=>Promise<void>
}){
  const [reload,setReload]=useState(0)
  const [query,setQuery]=useState(initialQuery)
  const [page,setPage]=useState<OrderPageResponse>(empty)
  const [completedKey,setCompletedKey]=useState('')
  const [error,setError]=useState('')
  const request=useCallback((next:OrderPageQuery)=>{
    setQuery(current=>orderPageKey(current)===orderPageKey(next)?current:next)
  },[])
  const requestKey=JSON.stringify([laundry.id,branchId,billingRevision,reload,orderPageKey(query)])
  const loading=completedKey!==requestKey
  const currentRequest=useRef<AbortController>(null)
  useEffect(()=>{
    currentRequest.current?.abort()
    const controller=new AbortController();currentRequest.current=controller
    setError('')
    const timer=window.setTimeout(()=>{
      result(client().rpc('workspace_order_page',{shop:laundry.id,branch:branchId??null,search:query.search.slice(0,120),order_state:query.status==='all'?'':query.status,first_day:query.from||null,last_day:query.to||null,financial_state:query.financial,document_state:query.document,page_start:query.page*25}).abortSignal(controller.signal))
        .then(value=>{if(!controller.signal.aborted)setPage(value as OrderPageResponse)})
        .catch(()=>{if(!controller.signal.aborted)setError('No se pudieron consultar las órdenes.')})
        .finally(()=>{if(!controller.signal.aborted)setCompletedKey(requestKey)})
    },200)
    return ()=>{window.clearTimeout(timer);controller.abort()}
  },[laundry.id,branchId,query,billingRevision,reload,requestKey])
  const searchCustomers=useCallback((search:string,signal:AbortSignal)=>searchWorkspaceCustomers(laundry.id,search,signal),[laundry.id])
  const finance:OrderFinance=page===empty?(error?{kind:'error'}:{kind:'pending'}):page.finance.enabled?{kind:'ledger',rows:Object.fromEntries(page.finance.rows.map(row=>[row.id,row]))}:{kind:'legacy'}
  const orders=page.orders.map(order=>({...order,branchName:branches?.find(branch=>branch.id===order.branch_id)?.name}))
  const refreshOrders=async()=>{setReload(n=>n+1);await refresh()}
  return <OrdersPage openInvoice={openInvoice} openPayments={openPayments} openCollection={openCollection} finance={finance} retryFinance={()=>setReload(n=>n+1)} canCreate={canCreate} currency={laundry.currency} customers={page.customers} services={page.services} orders={error?[]:orders} searchCustomers={searchCustomers}
    remote={{key:loading?'':orderPageKey(query),total:page.total,counts:page.counts,loading,error,request}}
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
        if(error.message==='Orden cerrada o modificada'){await refreshOrders();throw Error('La orden cambió desde que la abriste. Cierra esta ventana y revisa su versión actual.')}
        throw Error('No se pudo guardar la orden. Comprueba los servicios, los datos y la conexión.')
      }
      await refreshOrders()
    }}
    advance={async(order,status)=>{
      await result(client().from('orders').update({status}).eq('laundry_id',laundry.id).eq('id',order.id).eq('status',order.status).select('id').single())
      await refreshOrders()
    }}
    />
}

