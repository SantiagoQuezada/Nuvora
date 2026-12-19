import type { Customer,Visit } from './customerTypes'

export function exampleOrders(customer:Customer):Visit[]{
 return Array.from({length:customer.totalOrders},(_,i)=>{
   const date=new Date(new Date(customer.lastOrder??'2025-02-25T14:00:00Z').getTime()-i*86400000)
   const dayAfter=new Date(date.getTime()+86400000).toISOString()
   const total=(Math.floor(customer.totalSpent*100/customer.totalOrders)+(i<Math.round(customer.totalSpent*100)%customer.totalOrders?1:0))/100
   return {
   id:customer.id+'-'+String(i+1).padStart(5,'0'),date:new Date(new Date(customer.lastOrder??'2025-02-25T14:00:00Z').getTime()-i*86400000).toISOString(),
   service:['Lavado y secado','Planchado','Lavado de edredón'][i%3],quantity:1,status:'Entregado',
   total,unitPrice:total,paidAt:dayAfter,paymentMethod:i%2?'cash':'card',dueAt:dayAfter,
   movements:i%2?[]:[
     {id:customer.id+'-pickup-'+i,direction:'pickup',status:'delivered',scheduledAt:date.toISOString(),completedAt:date.toISOString(),completedBy:'Carlos Ruiz',address:customer.address},
     {id:customer.id+'-dropoff-'+i,direction:'dropoff',status:'delivered',scheduledAt:dayAfter,completedAt:dayAfter,completedBy:'Carlos Ruiz',address:customer.address},
   ]
 }})
}
