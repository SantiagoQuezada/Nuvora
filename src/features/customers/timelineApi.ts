import {client,result} from '../../lib/supabase'
import type {CustomerProfile, Visit} from './customerTypes'
import {mapContact} from './directoryApi'

export const orderStates:Record<string,string>={received:'Recibido',washing:'En proceso',ready:'Listo',completed:'Entregado',cancelled:'Cancelado'}
export const initialCriteria={from:'',to:'',order:'',state:'',service:'',financial:'',document:'',sort:'newest'}
export type Criteria=typeof initialCriteria
export type Activity={kind:'invoice'|'credit_note'|'payment'|'payment_void'|'refund';id:string;label:string|null;at_time:string;actor:string|null;amount:number;currency:string}
export type TimelineVisit=Visit & {branch:string;events:Activity[]|null}
type Entry={
  id:string;branch_id:string;branch_name:string;order_number:string;created_at:string;status:string;service_name:string
  due_at:string|null;quantity:number;total:number|null;unit_price:number|null;notes:string|null;priority:string
  financial:Visit['financial']|null;events:Activity[]|null
  order_items:{service_name:string;article:string|null;quantity:number;unit:string;unit_price:number|null}[]
  deliveries:{id:string;direction:'pickup'|'dropoff';status:string;scheduled_at:string;completed_at:string|null;completed_by_name:string|null;address:string}[]
}
type Response={profile:Parameters<typeof mapContact>[0]&Pick<CustomerProfile,'finance'>;count:number;rows:Entry[];totals:{currency:string;billed:number;collected:number;pending:number}[]|null}
export async function fetchTimeline(shop:string,branch:string|undefined,person:string,filters:Criteria,page:number,signal:AbortSignal){
  const criteria={...filters,from:filters.from||null,to:filters.to||null}
  const data=await result(client().rpc('customer_timeline',{shop,branch:branch??null,person,criteria,page_start:page*20}).abortSignal(signal)) as Response
  const visits:TimelineVisit[]=data.rows.map(r=>({
    id:r.id,branch:r.branch_id,branchName:r.branch_name,orderNumber:r.order_number,date:r.created_at,status:orderStates[r.status]??r.status,
    dueAt:r.due_at,service:r.service_name,quantity:r.quantity,total:r.total??0,unitPrice:r.unit_price??0,notes:r.notes,priority:r.priority,
    paidAt:null,paymentMethod:null,financial:r.financial??undefined,ledgerRequired:true,events:r.events,
    items:r.order_items.map(i=>({name:i.service_name,article:i.article,unit:i.unit,quantity:i.quantity,unitPrice:i.unit_price??0})),
    movements:r.deliveries.map(d=>({id:d.id,direction:d.direction,status:d.status,scheduledAt:d.scheduled_at,
      completedAt:d.completed_at,completedBy:d.completed_by_name,address:d.address})),
  }))
  return {customer:{...mapContact(data.profile),finance:data.profile.finance},visits,count:data.count,totals:data.totals}
}
