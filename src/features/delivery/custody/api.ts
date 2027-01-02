import {reserve} from './recovery'
import {useEffect,useState} from 'react'
import {client} from '../../../lib/supabase'
import type {Scope,Mode} from '../agenda'
import type {Ticket} from '../Search'
import type {Offer} from '../commerce'

export const phases={queue:'Por recibir',planned:'Programados',review:'Incidencias',accepted:'Recibidos',convert:'Crear orden',archive:'Históricos',cancelled:'Cancelados',all:'Todos'}
export type Phase=keyof typeof phases
export type Row={
 id:string;scheduled_at:string;route_version:number;revision:number|null;status:string;person:string;tag:string|null;phase:Phase
 driver:string|null;assignee:string|null;contact:string;address:string;mode:Mode|null;requested:boolean|null;customer:string|null;ticket:string|null
 bags:number|null;counted:number|null;issue:string|null;taken:string|null;arrival:string|null;cleared:string|null;order_number:string|number|null;window:string|null
 offer:Offer|null;instructions:string|null;run:string;charged:number|null;revoked:string|null
}
export type Audit={id:number;operation:string;time:string;name:string|null;note:string|null;original:number|null;checked:number|null}
export type List={counts:Partial<Record<Phase,number>>;total:number;rows:Row[]}
export type Seat=Scope&{branch:string}
export function useCustody<T extends List|Ticket[]|Audit[]>(scope:Seat,kind:Phase|'people'|'trail',text:string,page:number,decode:(value:unknown)=>T|null){
 const {shop,branch}=scope
 const [rev,bump]=useState(0)
 const key=JSON.stringify([shop,branch,text,kind,page])
 const [reply,set]=useState<{key:string;value:T|null}>()
 useEffect(()=>{
  if(!branch)return
  const controller=new AbortController()
  const done=(value:T|null)=>{if(!controller.signal.aborted)set({key,value})}
  const timer=setTimeout(()=>{
    client().rpc('custody_read',{s:shop,b:branch,kind,pattern:text,skip_count:page*(kind==='people'||kind==='trail'?20:12)})
     .abortSignal(controller.signal).then(({data,error})=>done(error?null:decode(data)),()=>done(null))
  },text.length&&kind!=='trail'?220:0)
  return ()=>{clearTimeout(timer);controller.abort()}
 },[shop,branch,key,kind,page,text,rev,decode])
 return {result:reply?.key===key?reply.value:undefined,reload:()=>bump(n=>n+1)}
}

export function useCustodyCommand({shop,branch}:Seat,done:(id:string)=>void){
 const [busy,send]=useState(false)
 const [error,warn]=useState('')

 const execute=async(op:string,p:object)=>{
  if(busy)return
  warn('');send(true)
  try{
    const {nonce,release}=await reserve(shop,branch,op,p)
    const {data,error}=await client().rpc('custody_write',{s:shop,b:branch,nonce,op,p})
    if(error){
      if(/^(22|23|42501|P4092|P4095|P0001)/.test(error.code))release()
      if(error.code==='P4091'){release();throw Error('La solicitud original ya se registró. Consulta la lista antes de crear otra.')}
      if(error.code==='P4092'||error.code==='P4095')throw Error(error.message)
      if(error.code==='42501')throw Error('Verifica tu rol, la sucursal y la asignación del repartidor.')
      if(error.code==='P0001')throw Error(error.message)
      if(error.code==='23505')throw Error('El registro ya está vinculado. Revisa el historial.')
      if(error.code?.startsWith('22'))throw Error('Revisa cantidades, teléfono, fecha y motivo del registro.')
      throw Error('Sin confirmación. Reintenta sin cambiar los datos.')
    }
    if(!data)throw Error('Verifica la recepción antes de continuar.')
    if(typeof data!=='string')throw Error('Resultado sin verificar.')
    release()
    done(data)
  }catch(e){
    const msg=e instanceof Error?e.message:'Verifica el resultado y reintenta'
    warn(msg)
    if(op==='convert')throw Error(msg)
  }finally{send(false)}
 }
 return {execute,busy,error,warn}
}
