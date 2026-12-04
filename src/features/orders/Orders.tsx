import {OrdersPage} from './OrdersPage'
import type {Customer,Laundry,Order,Service} from '../../lib/models'
import {client,result} from '../../lib/supabase'

export function Orders({laundry,customers,services,orders,refresh,branchId,canCreate}:{
  branchId?:string;canCreate?:boolean;laundry:Laundry;customers:Customer[];services:Service[];orders:Order[];refresh:()=>Promise<void>
}){
  return <OrdersPage canCreate={canCreate} currency={laundry.currency} customers={customers} services={services} orders={orders}
    save={async(draft,order)=>{
      const {error}=await client().rpc(order?'edit_item_order':branchId?'create_branch_order':'create_item_order',{...(order?{p_order:order.id,p_revision:order.revision??0}:branchId?{p_branch:branchId}:{}),p_shop:laundry.id,p_customer:draft.customerId,p_due:draft.due,
        p_priority:draft.priority,p_notes:draft.notes,p_lines:draft.lines})
      if(error){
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

