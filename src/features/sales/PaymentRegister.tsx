import type {Customer,Laundry,Order,Service} from '../../lib/models'
import {client,result} from '../../lib/supabase'
import {SalesDesk} from './SalesDesk'

export function PaymentRegister({laundry,orders,customers,services,refresh}:{laundry:Laundry;orders:Order[];customers:Customer[];services:Service[];refresh:()=>Promise<void>}){
  return <SalesDesk brand={laundry.name} currency={laundry.currency} orders={orders} customers={customers} services={services} pay={async(order,method)=>{
    await result(client().rpc('record_reviewed_payment',{p_revision:order.revision??0,p_laundry:laundry.id,p_order:order.id,p_method:method}))
    await refresh()
    const receipt=await result(client().from('orders').select('paid_at,payment_method').eq('laundry_id',laundry.id).eq('id',order.id).single())
    if(!receipt?.paid_at)throw Error('No se pudo consultar el recibo.')
    return {...order,...receipt}
  }}/>
}
