import {useEffect,useState} from 'react'
import {client} from '../../lib/supabase'
import type {Scope,Mode} from './agenda'

export type ZoneRef={id:string;code:string;name:string;sectors:string;km_from?:number;km_to?:number}
export type Price={id:string;zone_id:string;mode:Mode;amount:number;start_day:string;end_day:string|null;active:boolean;concept:string;service_id:string;revision:number;state:'current'|'expired'|'future'|'inactive';free_reason:string|null}
export type Zone=ZoneRef&{description:string;priority:number;revision:number;active:boolean;created_at:string;rates:Price[]}
export type Settings={manage:boolean;items:Zone[];active:number;day:string}
export type Concept={id:string;name:string;unit:string}
export type Offer={configured:boolean;confirmation:string;zone:string;mode:Mode;code:string;name:string;amount:number;day:string;concept:string;final:number;reason:string|null;tax_amount:number;tax:{classification:string;rate:number;included:boolean;name:string}|null}
export type Charge=Omit<Offer,'tax'>&{programmed:number;gross:number;tax:number|null;state:string;invoice?:string;invoiced:number|null;settled:number|null;credit:number|null;bill_paid:number|null;bill_remaining:number|null;discount:number|null;void:number;label:string;zone:string}
const formatter=new Intl.NumberFormat('es-DO',{currency:'DOP',style:'currency',minimumFractionDigits:2})
export const money=(value:number|null|undefined)=>value==null?'—':formatter.format(value)
export const dateLabel=(d:string)=>new Intl.DateTimeFormat('es-DO',{timeZone:'America/Santo_Domingo',dateStyle:'medium'}).format(new Date(d.length===10?d+'T12:00:00-04:00':d))

export async function commerce<T>({shop,branch}:Scope,purpose:string,filters:object={},page=0,signal?:AbortSignal){
 if(!branch)throw Error('Elige una sucursal.')
 const query=client().rpc('delivery_commerce',{shop,branch,purpose,filters,page_start:page*20})
 const {error,data}=await (signal?query.abortSignal(signal):query)
 if(error){
   if(error.code==='42501')throw Error('Verifica la sucursal, el rol y la sesión con autenticador.')
   if(error.code==='23505')throw Error('Ya existe una zona con este código.')
   if(error.code==='P4092')throw Error('La configuración cambió. Actualiza antes de editar.')
   if(error.code==='P0001')throw Error(error.message)
   if(error.code?.startsWith('23')||error.code?.startsWith('22'))throw Error('Revisa los importes, la vigencia y los campos requeridos.')
   throw Error('Sin confirmación. Actualiza la consulta antes de reenviar.')
 }
 return data as T
}

export function useCommerce<T>({shop,branch}:Scope,purpose:string,filters:object,page=0,enabled=true){
 const [version,bump]=useState(0)
 const key=JSON.stringify([shop,branch,purpose,filters,page,version])
 const [last,set]=useState<{key:string;data?:T;error?:string}>()
 useEffect(()=>{
  if(!enabled||!branch)return
  const abort=new AbortController()
  const timer=setTimeout(()=>{
   const current=JSON.parse(key)[3]
   commerce<T>({shop,branch},purpose,current,page,abort.signal).then(data=>{
    if(!abort.signal.aborted)set({key,data})
   },e=>{if(!abort.signal.aborted)set({key,error:e instanceof Error?e.message:'No disponible'})})
  },JSON.parse(key)[3].q?230:0)
  return ()=>{clearTimeout(timer);abort.abort()}
 },[shop,branch,purpose,page,key,enabled])
 const value=last?.key===key&&enabled?last:undefined
 return {data:value?.data,error:value?.error,refresh:()=>bump(n=>n+1)}
}
