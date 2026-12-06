import {useCallback,useEffect,useState} from 'react'
import { CustomerHistory } from './CustomerHistory'
import {Directory,type Customer,type Contact,type Visit} from './Directory'
import {client,result} from '../../lib/supabase'
import type {Laundry} from '../../lib/models'

type RecordRow=Contact & {id:string;created_at:string|null;orders_count:number;spent:number;last_order:string|null}
type HistoryRow = {
  branch_id?:string
  id:string; created_at:string; quantity:number; total:number; status:string; unit_price:number
  paid_at:string|null; payment_method:string|null; due_at:string|null; service_name:string|null
  services:{name:string}|null
  notes:string|null; priority:string; order_items:import("../../lib/models").OrderItem[]
  deliveries:{id:string;direction:'pickup'|'dropoff';status:string;scheduled_at:string;completed_at:string|null;completed_by_name:string|null;address:string}[]
}
const statuses:Record<string,string>={received:'Recibido',washing:'En proceso',ready:'Listo',completed:'Entregado',cancelled:'Cancelado'}

export function Customers({laundry,darkMode,canArchive,refresh,showHistory=false,customerId,openHistory,branchId,branches}:{branchId?:string;branches?:{id:string;name:string}[];laundry:Laundry;darkMode:boolean;canArchive:boolean;refresh:()=>Promise<void>;showHistory?:boolean;customerId?:string;openHistory?:(id:string)=>void}){
 const [rows,setRows]=useState<Customer[]>([])
 const [status,setStatus]=useState('Cargando clientes…')
 const load=useCallback(async()=>{
   const all:Customer[]=[]
   for(let start=0;;start+=250){
     const batch:RecordRow[]=await result(client().rpc(branchId?'branch_client_directory':'client_directory',{p_shop:laundry.id,...(branchId?{p_branch:branchId}:{})}).order('id').range(start,start+249))
     const totals=new Map<string,number>()
     if(batch.length){
       const {data,error}=await client().rpc('customer_billing_totals',{shop:laundry.id,branch:branchId??null,customers:batch.map(row=>row.id)})
       if(error&&error.code!=='PGRST202')throw Error('No se pudieron consultar los cobros de los clientes.')
       for(const row of (data??[]) as {customer_id:string;spent:number}[])totals.set(row.customer_id,Number(row.spent))
     }
     all.push(...batch.map(r=>({...r,phone:r.phone??'',email:r.email??'',address:r.address??'',district:r.district??'',document_no:r.document_no??'',createdAt:r.created_at?.slice(0,10)??'Sin registro',totalOrders:Number(r.orders_count),totalSpent:totals.get(r.id)??Number(r.spent),lastOrder:r.last_order})))
     if(batch.length<250)break
   }
   setRows(all.sort((a,b)=>a.name.localeCompare(b.name,'es')));setStatus('')
 },[laundry.id,branchId])
 useEffect(()=>{load().catch(()=>setStatus('No se pudo cargar el directorio. Comprueba la conexión y la migración de Clientes.'))},[load])
 const history=useCallback(async(c:Customer,page:number):Promise<Visit[]>=>{
   const query=client().from('orders').select((branches?.length?'branch_id,':'')+'id,created_at,quantity,total,status,unit_price,paid_at,payment_method,due_at,service_name,notes,priority,services(name),order_items(position,service_name,article,unit,quantity,unit_price),deliveries(id,direction,status,scheduled_at,completed_at,completed_by_name,address)')
     .eq('laundry_id',laundry.id).eq('customer_id',c.id)
   const rows=await result((branchId?query.eq('branch_id',branchId):query).order('created_at',{ascending:false}).order('id')
     .order('scheduled_at',{referencedTable:'deliveries'}).range(page*20,page*20+20).returns<HistoryRow[]>())
   const amounts=new Map<string,NonNullable<Visit['billing']>>()
   if(rows?.length){
     const {data,error}=await client().rpc('order_billing_summaries',{shop:laundry.id,customer:c.id,orders:rows.map(row=>row.id)})
     if(error&&error.code!=='PGRST202')throw Error('No se pudo cargar el estado de cobro.')
     for(const row of (data??[]) as (NonNullable<Visit['billing']>&{order_id:string})[])amounts.set(row.order_id,row)
   }
   return (rows??[]).map(r=>({
     id:r.id,billing:amounts.get(r.id),branchName:branches?.find(b=>b.id===r.branch_id)?.name,date:r.created_at,quantity:r.quantity,total:r.total,status:statuses[r.status]??r.status,
     service:r.service_name??r.services?.name??'Servicio',unitPrice:r.unit_price,paidAt:r.paid_at,paymentMethod:r.payment_method,dueAt:r.due_at,
     notes:r.notes,priority:r.priority,items:r.order_items.sort((a,b)=>a.position-b.position).map(item=>({name:item.service_name,article:item.article,unit:item.unit,quantity:item.quantity,unitPrice:item.unit_price})),
     movements:r.deliveries.map(d=>({id:d.id,direction:d.direction,status:d.status,scheduledAt:d.scheduled_at,
       completedAt:d.completed_at,completedBy:d.completed_by_name,address:d.address})),
   }))
 },[laundry.id,branchId,branches])
 async function save(form:Contact,editing:Customer|null){
   const values={...form,phone:form.phone||null,email:form.email||null,address:form.address||null,district:form.district||null,document_no:form.document_no||null}
   if(editing)await result(client().from('customers').update(values).eq('laundry_id',laundry.id).eq('id',editing.id).eq('archived',false).select('id').single())
   else await result(client().from('customers').insert({...values,laundry_id:laundry.id}))
   await Promise.all([load(),refresh()])
 }
 async function archive(c:Customer){
   await result(client().from('customers').update({archived:true}).eq('laundry_id',laundry.id).eq('id',c.id).eq('archived',false).select('id').single())
   await Promise.all([load(),refresh()])
 }
 if(status)return <p role="status">{status} <button onClick={()=>load().catch(()=>setStatus('No se pudo cargar el directorio.'))}>Actualizar</button></p>
 if(showHistory)return <CustomerHistory customers={rows} initialId={customerId} currency={laundry.currency} loadOrders={history}/>
 return <Directory openHistory={openHistory} customers={rows} currency={laundry.currency} darkMode={darkMode} canArchive={canArchive} save={save} archive={archive} history={history}/>
}
