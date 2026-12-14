import {client} from '../../lib/supabase'
import {CashRejectedError} from './cashApi'

export type ClosureSection='counts'|'closures'
export type ClosureOperation='control'|'request'|'final'|'cancel'|'confirm'|'review'
export type ClosureFilters={from:string;to:string;register:string;responsible:string;result:string}
export type CashCount={expected:number;counted:number;difference:number;actor:string;notes:string|null;justification:string|null}
export type ClosingTurn={id:string;number:number;register:string;branch:string;currency:string;responsible:string;
  denominations:number[]|null;close:string|null;requested_at:string|null;can_cancel:boolean;count:CashCount|null}
type Adjustment={id:string;amount:number;method:string;actor:string;reason:string;date:string;payment:string|null;disbursement:string|null;origin:string}
type Breakdown={kind:string;method_code:string;method_name:string|null;direction:number;amount:number}
export type ClosureSnapshot={shift_number:number;register:string;branch:string;responsible:string;requester:string;counter:string;supervisor:string;
  opened_at:string;requested_at:string;opening_fund:number;expected:number;counted:number;difference:number;count_source?:'supervised_total';count_justification?:string;movements:Breakdown[]}
export type HistoryRow={id:string;occurred_at:string;difference:number;branch:string;register:string;responsible_name:string;shift_number:number;currency:string;
  detail:{number:number;shift_id?:string;review?:{supervisor:string;date:string;resolution:string};snapshot?:ClosureSnapshot;resolution?:string;adjustments?:Adjustment[];denominations?:Record<string,number>;
    actor_name?:string;expected?:number;counted?:number;notes?:string;justification?:string;request_id?:string;close_status?:string}}
type ClosureData={supervisor:boolean;turns:ClosingTurn[];rows:HistoryRow[]}

export const closureMoney=(value:number,currency:string)=>new Intl.NumberFormat(currency==='DOP'?'es-DO':'es',{
  style:'currency',currency,minimumFractionDigits:2,maximumFractionDigits:2,
}).format(value)

export const closurePageSize=12
export const blankClosureFilters:ClosureFilters={from:'',to:'',register:'',responsible:'',result:''}
export const closureNumber=(number:number)=>'CIE-'+String(number).padStart(5,'0')
export const countNumber=(number:number)=>'ARQ-'+String(number).padStart(5,'0')

export async function readClosures(shop:string,branch:string,section:ClosureSection,filters:ClosureFilters,page:number,id?:string){
  const {data,error}=await client().rpc('cash_closure_read',{shop,branch_key:branch||null,section,filters:{
    ...filters,from:filters.from||null,to:filters.to||null,offset:page*closurePageSize,id:id??null,
  }})
  if(error)throw Error('No se pudo consultar el historial de Caja. Vuelve a intentar.')
  return data as ClosureData
}

export async function sendClosure(shop:string,turn:string,op:ClosureOperation,payload:object){
  const {error}=await client().rpc('cash_closure_command',{shop,turn,op,payload})
  if(!error)return
  if(error.code==='42501')throw new CashRejectedError('Tu cuenta ya no tiene permiso para realizar esta operación.')
  if(['NV003','NV005','23505','P0001'].includes(error.code)){
    throw new CashRejectedError(error.code==='23505'?'El cierre ya tiene un conteo final confirmado. Actualiza Caja.':error.message)
  }
  throw Error('No se pudo confirmar la respuesta. Verifica la solicitud antes de volver a enviarla.')
}

type JournalEntry={key:string;fingerprint:string}
const uuid=/^[a-f0-9]{8}(?:-[a-f0-9]{4}){3}-[a-f0-9]{12}$/i
export const closingJournalKey=(shop:string,actor:string)=>'nuvora.cash.closure:'+shop+':'+actor

export function readClosingJournal(storage:string):JournalEntry|undefined{
  try{
    const value=JSON.parse(localStorage.getItem(storage)??'null')
    if(uuid.test(value?.key)&&/^[0-9a-f]{64}$/.test(value?.fingerprint))return value
  }catch{/* Read retries remain available when browser storage is restored. */}
}

export function storeClosingJournal(storage:string,entry:JournalEntry){
  try{localStorage.setItem(storage,JSON.stringify(entry))}
  catch{throw Error('El navegador no pudo guardar la solicitud para recuperarla.')}
}

export function clearClosingJournal(storage:string,key:string){
  try{if(readClosingJournal(storage)?.key===key)localStorage.removeItem(storage)}
  catch{/* Keep the server receipt available if the local entry cannot be removed. */}
}

export function pendingFinancialOperations(shop:string,actor:string,branch:string){
  const operations:string[]=[]
  try{
    const pending=(store:Storage,key:string)=>JSON.parse(store.getItem(key)??'null')
    const movement=pending(sessionStorage,'nuvora.cash.movement:'+shop+':'+actor)
    const correction=pending(localStorage,'nuvora:cash-correction:'+actor+':'+shop)
    const expense=pending(localStorage,'nuvora.expense.request:'+shop+':'+actor)
    if(uuid.test(movement?.key))operations.push('Movimiento de Caja')
    if(uuid.test(correction?.key)&&(!branch||correction.branch===branch))operations.push('Devolución o anulación de cobro')
    if(uuid.test(expense?.key)&&expense.operation!=='create'&&(!branch||expense.branch===branch))operations.push('Operación de Gastos')
    const prefix='nuvora:attempt:'+actor+':'+shop+':'
    if(branch?uuid.test(localStorage.getItem(prefix+branch)??''):
      Object.keys(localStorage).some(key=>key.startsWith(prefix)&&uuid.test(localStorage.getItem(key)??'')))operations.push('Cobro o anticipo')
  }catch{/* Browser storage only identifies operations known to this device. */}
  return operations
}
