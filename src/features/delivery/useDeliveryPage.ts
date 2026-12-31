import {useCallback,useEffect,useRef,useState} from 'react'
import {client} from '../../lib/supabase'
import type {Delivery} from '../../lib/models'
import type {Scope} from './agenda'

export const tabs={active:'Activos',today:'Hoy',next:'Próximos',history:'Historial',issues:'Incidencias',holding:'En custodia'}
export type Filters={tab:keyof typeof tabs;direction:string;day:string;status:string}
export const initial:Filters={tab:'active',direction:'',day:'',status:''}
export type Stop=Pick<Delivery,'id'|'status'|'revision'|'direction'|'scheduled_at'|'window_end'|'can_start'|'landmark'|'instructions'> &
 Partial<Pick<Delivery,'contact_name'|'phone'|'address'>> & {number:number;branch_id:string;branchName:string;late:boolean;transport?:string;bags?:number;arrival?:string;review?:boolean}
type Shift={name:string;counts:Record<string,number>;total:number;rows:Stop[]}

export function useDeliveryPage({shop,branch}:Scope){
 const [filters,setFilters]=useState(initial)
 const [page,setPage]=useState(0)
 const query=JSON.stringify([shop,branch,filters,page])
 const [state,set]=useState<{key:string;data:Shift|null}>()
 const [online,onlineNow]=useState(navigator.onLine)
 const [revision,review]=useState(0)
 const reload=useCallback(()=>review(n=>n+1),[])
 const current=useRef<AbortController|null>(null)
 const change=(patch:Partial<Filters>)=>{setPage(0);setFilters(old=>({...old,...patch}))}
 useEffect(()=>{
   const update=()=>{onlineNow(navigator.onLine);reload()}
   const hidden=()=>{if(document.hidden)current.current?.abort();else update()}
   window.addEventListener('offline',update)
   window.addEventListener('online',update)
   document.addEventListener('visibilitychange',hidden)
   const timer=window.setInterval(()=>{if(!document.hidden&&navigator.onLine)reload()},45000)
   return ()=>{
     clearInterval(timer)
     window.removeEventListener('offline',update)
     window.removeEventListener('online',update)
     document.removeEventListener('visibilitychange',hidden)
   }
 },[reload])
 useEffect(()=>{
  if(!online){set(undefined);return}
  const controller=new AbortController()
  current.current=controller
  const finish=(data:Shift|null)=>{
   if(controller.signal.aborted)return
   if(data&&!data.rows.length&&page>0){setPage(Math.max(0,Math.ceil(data.total/12)-1));return}
   set({key:query,data})
  }
  client().rpc('courier_agenda',{shop,branch:branch??null,filters,page_start:12*page})
    .abortSignal(controller.signal).then(r=>finish(r.error?null:r.data as Shift),()=>finish(null))
  return ()=>controller.abort()
 },[branch,shop,filters,query,revision,page,online])
 return {filters,change,page,setPage,online,reload,data:online&&state?.key===query?state.data:undefined}
}
