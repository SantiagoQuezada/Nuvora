import {client} from '../../lib/supabase'

export type CashSection='summary'|'registers'|'shifts'|'history'
export type CashBranch={id:string;name:string;active:boolean}
export type CashStaff={id:string;name:string;assigned:boolean;locked:boolean;enabled:boolean}
export type Register={id:string;number:number;name:string;description:string|null;branch_id:string;branch_name:string;
  branch_active:boolean;currency:string;active:boolean;revision:number;state:'available'|'open'|'inactive';has_history:boolean;
  created_at:string;updated_at:string;open_shift:string|null;closing?:boolean;currency_supported?:boolean}
export type Shift={id:string;number:number;status:'open'|'finished';opened_at:string;register_name:string;register_number:number;
  branch_name:string;opening_fund:number;currency:string;notes:string|null;responsible_name:string;opened_by_name:string;
  finished_by_name:string|null;finished_at:string|null;finish_reason:string|null;can_finish:boolean;needs_supervision:boolean;legacy_names:boolean;closing?:boolean;definitive?:boolean}
export type CashData={total:number;currency_supported?:boolean;registers:Register[];shifts:Shift[];metrics:{registered:number;active:number;available:number;opened:number;
  funds:{amount:number;currency:string}[]}|null}
export const pageSize=12
export const blankCashFilters={search:'',state:'',register:'',responsible:'',from:'',to:''}
export type CashFilters=typeof blankCashFilters
export const dateTime=new Intl.DateTimeFormat('es-DO',{timeZone:'America/Santo_Domingo',dateStyle:'medium',timeStyle:'short'})
export const registerCode=(number:number)=>'CAJ-'+String(number).padStart(4,'0')
export const shiftCode=(number:number)=>'TUR-'+String(number).padStart(5,'0')

export class CashRejectedError extends Error {}

function cashError(error:{code:string;message:string},fallback:string){
  if(error.code==='42501')return new CashRejectedError('No tienes permiso para consultar o realizar esta operación de caja.')
  if(error.code==='P0001'||error.code==='NV005')return new CashRejectedError(error.message)
  if(/^22/.test(error.code))return new CashRejectedError('Revisa los datos de la operación de caja.')
  return Error(fallback)
}
export async function readCash(shop:string,branch:string|undefined,section:CashSection,filters:CashFilters,page:number){
  const {data,error}=await client().rpc('cash_read',{shop,branch:branch??null,section,filters:{
    ...filters,from:filters.from||null,to:filters.to||null,offset:page*pageSize,
  }})
  if(error)throw cashError(error,'No se pudo consultar Caja. Vuelve a intentar.')
  return data as CashData
}
export async function readCashStaff(shop:string,id:string){
  const {data,error}=await client().rpc('cash_read',{shop,branch:null,section:'staff',filters:{id}})
  if(error)throw cashError(error,'No se pudieron consultar los cajeros autorizados.')
  return data as CashStaff[]
}
export async function cashAction(shop:string,command:'save'|'toggle'|'assign'|'open'|'finish',target:string|null,payload:object){
  const {data,error}=await client().rpc('cash_command',{shop,command,target,payload})
  if(error)throw cashError(error,'No se pudo completar la operación. Vuelve a intentar.')
  return data as string
}

export type PendingOpening={id:string;request:string;fingerprint?:string}
export type OpeningReceipt={status:'open'|'finished';number?:number}
export type OpeningResult=OpeningReceipt|{status:'unknown';retryable:boolean}
const pendingKey=(shop:string,actor:string)=>'nuvora.cash.opening.1:'+shop+':'+actor
const isId=(value:unknown):value is string=>typeof value==='string'&&/^[a-f0-9]{8}(?:-[a-f0-9]{4}){3}-[a-f0-9]{12}$/i.test(value)

export function readPendingOpening(shop:string,actor:string):PendingOpening|undefined{
  try{
    const value=JSON.parse(sessionStorage.getItem(pendingKey(shop,actor))??'null')
    if(isId(value?.id)&&isId(value?.request))return {id:value.id,request:value.request,
      fingerprint:typeof value.fingerprint==='string'&&/^[0-9a-f]{64}$/.test(value.fingerprint)?value.fingerprint:undefined}
  }catch{/* A browser can disable session storage. The open form still retains its request in memory. */}
}
export function storePendingOpening(shop:string,actor:string,pending?:PendingOpening){
  try{
    if(pending)sessionStorage.setItem(pendingKey(shop,actor),JSON.stringify(pending))
    else sessionStorage.removeItem(pendingKey(shop,actor))
  }catch{/* Keep the pending request available in memory. */}
}

export async function readOpening(shop:string,pending:PendingOpening){
  const {data,error}=await client().rpc('cash_read',{shop,branch:null,section:'opening',filters:{id:pending.id,request:pending.request,version:2}})
  if(error)throw cashError(error,'No se pudo verificar la apertura. Revisa la conexión y vuelve a consultar.')
  return (data??{status:'unknown',retryable:false}) as OpeningResult
}
export async function readOpeningRegister(shop:string,id:string){
  const {data,error}=await client().rpc('cash_read',{shop,branch:null,section:'registers',filters:{id}})
  if(error)throw cashError(error,'No se pudo consultar la caja de la apertura.')
  return (data as CashData).registers[0]
}

export async function openingFingerprint(
  pending:Pick<PendingOpening,'id'|'request'>,actor:string,payload:{fund:string;notes:string;responsible:string|null},
){
  const [whole,fraction='']=payload.fund.split('.')
  const fund=String(BigInt(whole))+'.'+fraction.padEnd(2,'0')
  const normalized=[pending.request.toLowerCase(),pending.id.toLowerCase(),(payload.responsible||actor).toLowerCase(),fund,payload.notes.trim()]
  const hash=await crypto.subtle.digest('SHA-256',new TextEncoder().encode(JSON.stringify(normalized)))
  return Array.from(new Uint8Array(hash),byte=>byte.toString(16).padStart(2,'0')).join('')
}
