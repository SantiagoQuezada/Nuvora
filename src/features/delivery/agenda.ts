import {useEffect,useRef,useState} from 'react'
import {client} from '../../lib/supabase'
import type {DeliveryStatus} from '../../lib/models'

export const modes={both:'Retiro y entrega',pickup:'Solo retiro',dropoff:'Solo entrega'}
export const stages={pending:'Pendiente',collecting:'En retiro',processing:'En lavandería',ready:'Listo para entrega',distributing:'En entrega',done:'Completado',failed:'Fallido',cancelled:'Cancelado',blocked:'Orden cerrada'}
export type Mode=keyof typeof modes
export type Leg={id:string;direction:'pickup'|'dropoff';contact:string;phone:string|null;address:string;landmark:string|null;instructions:string|null;scheduled_at:string;window_end:string|null;status:DeliveryStatus;revision:number;cancelled:boolean;completed_at:string|null;completed_by_name:string|null;courier:string|null;driver:string|null;enabled:boolean}
export type Card={id:string;branch:string;branch_id:string;main:string;stage:keyof typeof stages;late:boolean;mode:Mode;person:string;order_number:string;order_id:string;workflow:string;legs:Leg[]}
export type Board={metrics:Record<string,number>;counts:Record<string,number>|null;count:number;rows:Card[]}
export type Scope={shop:string;branch?:string}
export type Driver={id:string;name:string;load:number}
export const zone='America/Santo_Domingo'
export const day=(at=Date.now())=>new Date(at-14400000).toISOString().slice(0,10)
export const moment=(value:string)=>new Date(value).toLocaleString('es-DO',{timeZone:zone,dateStyle:'medium',timeStyle:'short'})
export function slot(item:Leg){
 return moment(item.scheduled_at)+(item.window_end?' – '+new Date(item.window_end).toLocaleTimeString('es-DO',{timeZone:zone,timeStyle:'short'}):'')
}
export function useView<T>({shop,branch}:Scope,purpose:string,filters:object,start=0){
 const json=JSON.stringify(filters)
 const [version,retry]=useState(0)
 const key=JSON.stringify([shop,branch,purpose,json,start,version])
 const [state,set]=useState<{key:string;value:T|null}>()
 useEffect(()=>{
  const control=new AbortController()
  const save=(value:T|null)=>{if(!control.signal.aborted)set({key,value})}
  const timer=setTimeout(()=>{
   client().rpc('delivery_view',{shop,branch:branch??null,purpose,filters:JSON.parse(json),page_start:start})
    .abortSignal(control.signal).then(r=>save(r.error?null:r.data as T),()=>save(null))
  },JSON.parse(json).q?240:0)
  return ()=>{clearTimeout(timer);control.abort()}
 },[shop,branch,key,purpose,json,start])
 return {data:state?.key===key?state.value:undefined,reload:()=>retry(n=>n+1)}
}

export function useCommand(){
 const last=useRef<{key:string;token:string}|null>(null)
 return async({shop,branch}:Scope,command:string,params:object)=>{
  const key=JSON.stringify([shop,branch,command,params])
  if(last.current?.key!==key)last.current={key,token:crypto.randomUUID()}
  const {error}=await client().rpc('delivery_action',{shop,branch,request_id:last.current.token,command,params})
  if(error){
   if(error.code==='P4092'||error.code==='23505')throw Error('El servicio cambió o ya existe. Cierra y actualiza la agenda.')
   if(error.code==='42501')throw Error('Revisa los permisos de sucursal y la disponibilidad del repartidor.')
   if(error.code==='22007'||error.code==='22008')throw Error('Revisa las fechas, la secuencia y los horarios futuros.')
   throw Error('No se confirmó la acción. Verifica la orden y vuelve a intentarlo con los mismos datos.')
  }
  last.current=null
 }
}
