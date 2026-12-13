import {client} from '../../lib/supabase'

export type CashSection='summary'|'registers'|'shifts'|'history'
export type CashBranch={id:string;name:string;active:boolean}
export type CashStaff={id:string;name:string;assigned:boolean}
export type Register={id:string;number:number;name:string;description:string|null;branch_id:string;branch_name:string;
  branch_active:boolean;currency:string;active:boolean;revision:number;state:'available'|'open'|'inactive';has_history:boolean;
  created_at:string;updated_at:string;open_shift:string|null}
export type Shift={id:string;number:number;status:'open'|'finished';opened_at:string;register_name:string;register_number:number;
  branch_name:string;opening_fund:number;currency:string;notes:string|null;responsible_name:string;opened_by_name:string;
  finished_by_name:string|null;finished_at:string|null;finish_reason:string|null;can_finish:boolean}
export type CashData={total:number;registers:Register[];shifts:Shift[];metrics:{registered:number;active:number;available:number;opened:number;
  funds:{amount:number;currency:string}[]}|null}
export const pageSize=12
export const blankCashFilters={search:'',state:'',register:'',responsible:'',from:'',to:''}
export type CashFilters=typeof blankCashFilters
export const dateTime=new Intl.DateTimeFormat('es-DO',{timeZone:'America/Santo_Domingo',dateStyle:'medium',timeStyle:'short'})
export const registerCode=(number:number)=>'CAJ-'+String(number).padStart(4,'0')
export const shiftCode=(number:number)=>'TUR-'+String(number).padStart(5,'0')

function cashError(error:{code:string;message:string},fallback:string){
  if(error.code==='42501')return Error('No tienes permiso para consultar o realizar esta operación de caja.')
  if(error.code==='P0001')return Error(error.message)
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
