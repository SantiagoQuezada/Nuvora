import {client} from '../../lib/supabase'
import type {FinancialSummary} from '../../lib/models'

export type BillingOrder={id:string;customer_id?:string;currency?:string;financial?:FinancialSummary;customer:string;revision:number;balance:number;received:number;provisional:number;invoice_total:number|null;invoice:string|null;invoice_number:string|null;status:string|null}
export type CollectionMethod={method:'cash'|'debit'|'credit'|'transfer';amount:string;reference:string}
export type Receipt={id:string;number:string;order:string|null;allocations?:{invoice:string;number:string;order:string;amount:number;balance_after:number}[];invoice?:string;advance?:boolean;customer?:string;issuer?:string;issuer_legal_name?:string;issuer_logo?:string;issuer_tax_id?:string;branch?:string;paid_at:string;actor?:string;currency:string;amount:number;applied?:number;accumulated?:number;balance_after?:number;methods:{name:string;amount:number;reference_suffix?:string}[];status?:string;source?:string;voided_at?:string;void_reason?:string}
export type Invoice={id:string;invoice_number:string|null;status:string;customer_name_snapshot:string|null;customer_tax_id_snapshot?:string;customer_address_snapshot?:string;due_at?:string;payment_condition?:'cash'|'credit';order_id?:string;order_number?:string;issuer_snapshot:{name:string;legal_name?:string;logo?:string;branch:string;tax_id?:string;address?:string;phone?:string;email?:string}|null;currency:string;subtotal:number;discount_total:number;tax_total:number;total:number;issued_at:string|null;lines:{id:string;description_snapshot:string;quantity:number;unit_snapshot:string;unit_price:number;discount_amount?:number;tax_amount?:number;embedded_tax?:number;total:number}[]}
export type BillingApi=<T>(command:string,payload:Record<string,unknown>)=>Promise<T>
export type BillingErrorKind='stale_order'|'stale_balance'|'conflict'|'forbidden'|'validation'|'unknown'

export class BillingError extends Error {
  constructor(message:string,readonly kind:BillingErrorKind){
    super(message)
  }
}

function requestError(code:string,message:string,status:number){
  switch(code){
    case 'NV001': return new BillingError(message,'stale_order')
    case 'NV002': return new BillingError(message,'stale_balance')
    case 'NV003': return new BillingError('La clave corresponde a otro cobro. Actualiza la lista.','conflict')
    case '42501': return new BillingError('Tu cuenta no tiene permiso para esta operación.','forbidden')
    case 'P0001': return new BillingError(message,'validation')
  }
  if((status>=400&&status<500&&status!==408&&status!==429)||code.startsWith('22')){
    return new BillingError('Revisa los datos del formulario y vuelve a intentarlo.','validation')
  }
  return new BillingError('No se pudo confirmar el resultado de la operación.','unknown')
}
export function billingApi(shop:string,branch:string):BillingApi{
  return async <T,>(command:string,payload:Record<string,unknown>)=>{
    const {data,error,status}=await client().rpc('internal_billing',{shop,branch,command,payload})
    if(error)throw requestError(error.code,error.message,status)
    return data as T
  }
}

export type BillingTotals={day:string|null;currency:string;billed:number;credited:number;received:number;voided:number;refunded:number;payments:number}
export type BillingOverview={enabled:boolean;rows?:BillingTotals[]}

export async function billingOverview(shop:string,branch?:string,period?:{from:string;to:string}):Promise<BillingOverview>{
  const {data,error}=await client().rpc('billing_overview',{
    shop,branch:branch??null,first_day:period?.from??null,last_day:period?.to??null,
  })
  if(error?.code==='PGRST202')return {enabled:false}
  if(error)throw Error('No se pudo consultar el registro de facturación.')
  return data as BillingOverview
}
