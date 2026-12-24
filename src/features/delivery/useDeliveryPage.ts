import {useEffect,useState} from 'react'
import {client} from '../../lib/supabase'
import type {Delivery,DeliveryStatus} from '../../lib/models'

export function useDeliveryPage(shop:string,branch:string|undefined,statuses:DeliveryStatus[],branches?:{id:string;name:string}[]){
  const statusKey=statuses.join(',')
  const [page,setPage]=useState(0)
  const [revision,setRevision]=useState(0)
  const [state,setState]=useState<{key:string;rows:Delivery[];total:number;error:string}>()
  const key=shop+':'+(branch??'all')+':'+statusKey+':'+page+':'+revision
  useEffect(()=>{setPage(0)},[shop,branch,statusKey])
  useEffect(()=>{
    const controller=new AbortController()
    const query=client().from('deliveries').select('id,branch_id,order_id,courier_id,direction,contact_name,phone,address,scheduled_at,status',{count:'exact'}).eq('laundry_id',shop)
    if(branch)query.eq('branch_id',branch)
    if(statusKey)query.in('status',statusKey.split(','))
    query.order('scheduled_at',{ascending:false}).order('id').range(page*20,page*20+19).abortSignal(controller.signal).returns<Delivery[]>().then(response=>{
      if(controller.signal.aborted)return
      const labels=new Map(branches?.map(item=>[item.id,item.name]))
      setState({key,rows:(response.data??[]).map(item=>({...item,branchName:labels.get(item.branch_id??'')})),total:response.count??0,error:response.error?'No se pudo consultar la agenda.':''})
    },()=>{if(!controller.signal.aborted)setState({key,rows:[],total:0,error:'No se pudo consultar la agenda.'})})
    return ()=>controller.abort()
  },[key,shop,branch,statusKey,page,branches])
  const ready=state?.key===key
  const total=ready?state.total:0
  useEffect(()=>{if(ready&&!state.error&&page>Math.max(0,Math.ceil(total/20)-1))setPage(Math.max(0,Math.ceil(total/20)-1))},[ready,state?.error,page,total])
  return {rows:ready?state.rows:[],total,page,setPage,loading:!ready,error:ready?state.error:'',reload:()=>setRevision(n=>n+1)}
}
