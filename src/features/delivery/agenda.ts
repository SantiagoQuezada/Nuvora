import {useEffect,useState} from 'react'
import {client} from '../../lib/supabase'
import type {DeliveryStatus} from '../../lib/models'

export const modes={both:'Retiro y entrega',pickup:'Solo retiro',dropoff:'Solo entrega'}
export const stages={pending:'Pendiente',collecting:'En retiro',processing:'En lavandería',ready:'Listo para entrega',distributing:'En entrega',done:'Completado',failed:'Fallido',cancelled:'Cancelado',blocked:'Orden cerrada'}
export type Mode=keyof typeof modes
export type Leg={id:string;direction:'pickup'|'dropoff';contact:string;phone:string|null;address:string;landmark:string|null;instructions:string|null;scheduled_at:string;window_end:string|null;status:DeliveryStatus;revision:number;cancelled:boolean;completed_at:string|null;completed_by_name:string|null;courier:string|null;driver:string|null;enabled:boolean}
export type Card={id:string;branch:string;branch_id:string;main:string;stage:keyof typeof stages;late:boolean;mode:Mode;person:string;order_number:string;order_id:string;workflow:string;amount?:number|null;zone?:string|null;legs:Leg[]}
export type Board={metrics:Record<string,number>;counts:Record<string,number>|null;count:number;rows:Card[]}
export type Scope={shop:string;branch?:string}
export type Driver={id:string;name:string;load:number}
export const zone='America/Santo_Domingo'
const calendar=new Intl.DateTimeFormat('es-DO',{timeZone:zone,year:'numeric',month:'2-digit',day:'2-digit'})
export function day(at=Date.now()){
 const parts=calendar.formatToParts(at)
 const part=(name:string)=>parts.find(p=>p.type===name)!.value
 return [part('year'),part('month'),part('day')].join('-')
}
export const moment=(value:string)=>new Date(value).toLocaleString('es-DO',{timeZone:zone,dateStyle:'medium',timeStyle:'short'})
export function slot(item:{scheduled_at:string;window_end?:string|null}){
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

// Probe on mount: a successful creation removes its order from the eligible list.
export function useReceipts({shop,branch}:Scope){
 const [notice,report]=useState('')
 useEffect(()=>{
  const abort=new AbortController()
  async function check(){
   const api=client()
   const actor=(await api.auth.getSession()).data.session?.user.id
   if(!actor||abort.signal.aborted)return
   const prefix=['delivery',actor,shop,branch??''].join(':')+(branch?':':'')
   const keys=Object.keys(sessionStorage).filter(k=>k.startsWith(prefix))
   for(const key of keys){
    const seat=key.split(':')[3]
    const token=sessionStorage.getItem(key)
    if(!token||!seat||abort.signal.aborted)continue
    const {data,error}=await api.rpc('delivery_action',{shop,branch:seat,request_id:token,command:'lookup',params:{}}).abortSignal(abort.signal)
    if(abort.signal.aborted||sessionStorage.getItem(key)!==token)continue
    if(data&&!error){
     sessionStorage.removeItem(key)
     report('Operación anterior confirmada. Revisa la agenda antes de repetirla.')
    }else if(error?.code==='P4093'){
     report('Solicitud sin confirmar. Puedes reintentarla con los mismos datos.')
    }else{
     report('No se pudo verificar la solicitud anterior. Comprueba tu acceso antes de repetirla.')
    }
   }
  }
  void check().catch(()=>{if(!abort.signal.aborted)report('No se pudo consultar la solicitud pendiente.')})
  return ()=>abort.abort()
 },[shop,branch])
 return notice
}

export function useCommand(){
 return async({shop,branch}:Scope,command:string,params:{id?:string;order?:string}&Record<string,unknown>)=>{
  const api=client()
  const actor=(await api.auth.getSession()).data.session?.user.id
  if(!actor||!branch)throw Error('Inicia sesión y selecciona una sucursal.')
  // Store only opaque IDs. The server owns the payload signature and verifies access on replay.
  const key=['delivery',actor,shop,branch,command,params.id??params.order].join(':')
  const pending=sessionStorage.getItem(key)
  const token=pending??crypto.randomUUID()
  async function send(op:string,body:object){
   try{return await api.rpc('delivery_action',{shop,branch,request_id:token,command:op,params:body})}
   catch{throw Error('Respuesta pendiente. Vuelve a intentarlo con los mismos datos.')}
  }
  if(pending){
   const probe=await send('lookup',{})
   if(!probe.error&&probe.data){
    sessionStorage.removeItem(key)
    return 'recovered'
   }
   if(probe.error?.code!=='P4093')throw Error('No se pudo verificar la solicitud anterior. Revisa el acceso y vuelve a intentar.')
  }
  sessionStorage.setItem(key,token)
  const {error,data}=await send(command,params)
  if(error){
   if(error.code==='P4091')throw Error('La solicitud anterior cambió. Vuelve a consultar antes de continuar.')
   if(/^(22|23|42|P40|P00)/.test(error.code))sessionStorage.removeItem(key)
   if(error.code==='P4094')throw Error('Revisa la factura y el saldo. Si existe un retiro o documento, administración debe confirmar el tratamiento del cargo con MFA.')
   if(error.code==='P4095')throw Error('Cambió la cotización o la fecha está fuera del contrato. Revisa la vigencia antes de confirmar.',{cause:'requote'})
   if(error.code==='P4096')throw Error('Ya se completó el retiro. Contacta con administración para revisar el cargo.')
   if(error.code==='P0001')throw Error(error.message)
   if(error.code==='P4092'||error.code==='23505')throw Error('El servicio cambió o ya existe. Cierra y actualiza la agenda.')
   if(error.code==='42501')throw Error('Revisa los permisos de sucursal y la disponibilidad del repartidor.')
   if(error.code==='22007'||error.code==='22008')throw Error('Revisa las fechas, la secuencia y los horarios futuros.')
   throw Error('No se confirmó la acción. Verifica la orden y vuelve a intentarlo con los mismos datos.')
  }
  if(!data)throw Error('Sin respuesta. Reintenta con los mismos datos.')
  sessionStorage.removeItem(key)
  return 'confirmed'
 }
}
