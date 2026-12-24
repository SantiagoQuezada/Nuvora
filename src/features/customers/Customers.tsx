import {useCallback,useEffect,useRef,useState} from 'react'
import {changeCustomer,readCustomer,readDirectory} from './directoryApi'
import { CustomerHistory } from './CustomerHistory'
import { Directory } from './Directory'
import {directoryPageKey,type Customer,type Contact,type Visit,type DirectoryStats,type HistoryFilters} from './customerTypes'
import {client,result} from '../../lib/supabase'
import type {Laundry} from '../../lib/models'
import {loadOrderFinance} from '../orders/orderFinance'

type RecordRow=Contact & {id:string;created_at:string|null;orders_count:number;spent:number;archived:boolean;amounts:{currency:string;net:number}[]|null;last_order:string|null}
type HistoryRow = {
  branch_id?:string
  id:string; order_number?:string;created_at:string; quantity:number; total:number; status:string; unit_price:number
  paid_at:string|null; payment_method:string|null; due_at:string|null; service_name:string|null
  services:{name:string}|null
  notes:string|null; priority:string; order_items:import("../../lib/models").OrderItem[]
  deliveries:{id:string;direction:'pickup'|'dropoff';status:string;scheduled_at:string;completed_at:string|null;completed_by_name:string|null;address:string}[]
}
const statuses:Record<string,string>={received:'Recibido',washing:'En proceso',ready:'Listo',completed:'Entregado',cancelled:'Cancelado'}

export function Customers({laundry,darkMode,canArchive,canWrite=true,refresh,showHistory=false,customerId,openHistory,openReceivable,branchId,branches}:{branchId?:string;branches?:{id:string;name:string}[];laundry:Laundry;darkMode:boolean;canArchive:boolean;canWrite?:boolean;refresh:()=>Promise<void>;showHistory?:boolean;customerId?:string;openHistory?:(id:string)=>void;openReceivable?:(id:string)=>void}){
 const [rows,setRows]=useState<Customer[]>([])
 const [total,setTotal]=useState(0)
 const [stats,setStats]=useState<DirectoryStats>()
 const [completedKey,setCompletedKey]=useState('')
 const [error,setError]=useState('')
 const [revision,setRevision]=useState(0)
 const statsCache=useRef<{key:string;value:DirectoryStats}>(null)
 const [criteria,setCriteria]=useState({search:'',page:0,selected:customerId??'',state:'active',sort:'name'})
 const pageKey=directoryPageKey(criteria.search,criteria.page,criteria.selected,criteria.state,criteria.sort)
 const requestKey=JSON.stringify([laundry.id,branchId,showHistory,revision,pageKey])
 const loading=completedKey!==requestKey
 const request=useCallback((search:string,page:number,state='active',sort='name')=>setCriteria(current=>current.search===search&&current.page===page&&!current.selected&&current.state===state&&current.sort===sort?current:{search,page,selected:'',state,sort}),[])
 useEffect(()=>{
   const controller=new AbortController()
   const statsKey=laundry.id+':'+(branchId??'all')+':'+revision
   setError('')
   const timer=window.setTimeout(()=>{
     const query=showHistory?result(client().rpc('workspace_customer_directory',{shop:laundry.id,branch:branchId??null,include_archived:showHistory,search:criteria.search.slice(0,120),page_start:criteria.page*25,selected:criteria.selected||null,include_stats:!showHistory&&statsCache.current?.key!==statsKey}).abortSignal(controller.signal)):readDirectory(laundry.id,branchId,criteria.search,criteria.page,criteria.state,criteria.sort,statsCache.current?.key!==statsKey,controller.signal)
     query.then(value=>{
         if(controller.signal.aborted)return
         const data=value as {rows:RecordRow[];total:number;stats?:DirectoryStats}
         setRows(showHistory?data.rows.map(r=>({...r,phone:r.phone??'',email:r.email??'',address:r.address??'',district:r.district??'',document_no:r.document_no??'',createdAt:r.created_at?.slice(0,10)??'Sin registro',totalOrders:Number(r.orders_count),totalSpent:Number(r.spent),totalSpentByCurrency:r.amounts??undefined,lastOrder:r.last_order})):(value as Awaited<ReturnType<typeof readDirectory>>).rows)
         setTotal(data.total)
         if(data.stats){statsCache.current={key:statsKey,value:data.stats};setStats(data.stats)}
       }).catch(()=>{if(!controller.signal.aborted)setError('No se pudo cargar el directorio. Comprueba la conexión.')})
       .finally(()=>{if(!controller.signal.aborted)setCompletedKey(requestKey)})
   },200)
   return ()=>{window.clearTimeout(timer);controller.abort()}
 },[laundry.id,branchId,showHistory,criteria,revision,requestKey])
 const reload=()=>setRevision(n=>n+1)
 const profile=useCallback((id:string,signal:AbortSignal)=>readCustomer(laundry.id,branchId,id,signal),[laundry.id,branchId])
 const remote={profile,key:loading?'':pageKey,total,stats,loading,error,request,retry:reload}
 const history=useCallback(async(c:Customer,page:number,filters?:HistoryFilters,signal?:AbortSignal):Promise<Visit[]>=>{
   const query=client().from('orders').select((branches?.length?'branch_id,':'')+'id,order_number,created_at,quantity,total,status,unit_price,paid_at,payment_method,due_at,service_name,notes,priority,services(name),order_items(position,service_name,article,unit,quantity,unit_price),deliveries(id,direction,status,scheduled_at,completed_at,completed_by_name,address)')
     .eq('laundry_id',laundry.id).eq('customer_id',c.id)
   if(branchId)query.eq('branch_id',branchId)
   if(filters&&(filters.from||filters.to||filters.order)){
     const lookup=client().rpc('workspace_history_ids',{shop:laundry.id,branch:branchId??null,customer:c.id,search:filters.order.trim().replace(/^#/,''),first_day:filters.from||null,last_day:filters.to||null,page_start:page*20})
     if(signal)lookup.abortSignal(signal)
     const ids=await result(lookup) as {id:string}[]
     if(!ids.length)return []
     query.in('id',ids.map(row=>row.id))
   }else query.range(page*20,page*20+20)
   if(signal)query.abortSignal(signal)
   const rows=await result(query.order('created_at',{ascending:false}).order('id').order('scheduled_at',{referencedTable:'deliveries'}).returns<HistoryRow[]>())
   const finance=await loadOrderFinance(laundry.id,branchId,(rows??[]).map(row=>row.id),signal)
   return (rows??[]).map(r=>({
     id:r.id,orderNumber:r.order_number,financial:finance.kind==='ledger'?finance.rows[r.id]:undefined,ledgerRequired:finance.kind==='ledger',branchName:branches?.find(b=>b.id===r.branch_id)?.name,date:r.created_at,quantity:r.quantity,total:r.total,status:statuses[r.status]??r.status,
     service:r.service_name??r.services?.name??'Servicio',unitPrice:r.unit_price,paidAt:r.paid_at,paymentMethod:r.payment_method,dueAt:r.due_at,
     notes:r.notes,priority:r.priority,items:r.order_items.sort((a,b)=>a.position-b.position).map(item=>({name:item.service_name,article:item.article,unit:item.unit,quantity:item.quantity,unitPrice:item.unit_price})),
     movements:r.deliveries.map(d=>({id:d.id,direction:d.direction,status:d.status,scheduledAt:d.scheduled_at,
       completedAt:d.completed_at,completedBy:d.completed_by_name,address:d.address})),
   }))
 },[laundry.id,branchId,branches])
 const loadFunds=useCallback(async(customer:Customer)=>{
   const {data,error}=await client().rpc('customer_available_balances',{shop:laundry.id,branch:branchId??null,customer:customer.id})
   if(error)throw Error('No se pudieron consultar los saldos a favor.')
   return data as {currency:string;free:number;reserved:number}[]
 },[laundry.id,branchId])
 async function change(c:Customer|null,fields:Contact|null,confirmed=false){
   await changeCustomer(laundry.id,branchId,c,fields,confirmed)
   reload()
   void refresh().catch(()=>setError('Se guardó la ficha. Reintenta actualizar los indicadores.'))
 }
 if(showHistory)return <CustomerHistory remote={remote} customers={rows} initialId={customerId} currency={laundry.currency} loadOrders={history} loadFunds={loadFunds} openReceivable={openReceivable}/>
 return <Directory remote={remote} openHistory={openHistory} customers={rows} currency={laundry.currency} darkMode={darkMode} canArchive={canArchive} canWrite={canWrite} save={(form,c,confirmed)=>change(c,form,confirmed)} archive={c=>change(c,null)} history={history}/>
}
