import {client} from '../../lib/supabase'

export type CashRequestOutcome={status:'confirmed'|'rejected'|'unknown';document?:string;branch?:string}

export async function cashRequestFingerprint(data:object){
  const digest=await crypto.subtle.digest('SHA-256',new TextEncoder().encode(JSON.stringify(data)))
  return Array.from(new Uint8Array(digest),value=>value.toString(16).padStart(2,'0')).join('')
}

export async function resolveCashRequest(shop:string,channel:'movement'|'correction'|'expense'|'closure',key:string,stopWaiting=false){
  const {data,error}=await client().rpc('resolve_cash_request',{shop,channel_key:channel,attempt:key,stop_waiting:stopWaiting})
  if(error||!data)throw Error('No se pudo comprobar el resultado. La solicitud sigue pendiente.')
  return data as CashRequestOutcome
}
