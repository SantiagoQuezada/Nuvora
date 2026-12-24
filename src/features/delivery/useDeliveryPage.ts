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
    client().rpc('workspace_delivery_page',{shop,branch:branch??null,states:statusKey?statusKey.split(','):[],page_start:page*20}).abortSignal(controller.signal).then(response=>{
      if(controller.signal.aborted)return
      const labels=new Map(branches?.map(item=>[item.id,item.name]))
      const data=response.data as {total:number;rows:Delivery[]}|null
      setState({key,rows:(data?.rows??[]).map(item=>({...item,branchName:labels.get(item.branch_id??'')})),total:data?.total??0,error:response.error?'No se pudo consultar la agenda.':''})
    },()=>{if(!controller.signal.aborted)setState({key,rows:[],total:0,error:'No se pudo consultar la agenda.'})})
    return ()=>controller.abort()
  },[key,shop,branch,statusKey,page,branches])
  const ready=state?.key===key
  const total=ready?state.total:0
  useEffect(()=>{if(ready&&!state.error&&page>Math.max(0,Math.ceil(total/20)-1))setPage(Math.max(0,Math.ceil(total/20)-1))},[ready,state?.error,page,total])
  return {rows:ready?state.rows:[],total,page,setPage,loading:!ready,error:ready?state.error:'',reload:()=>setRevision(n=>n+1)}
}
