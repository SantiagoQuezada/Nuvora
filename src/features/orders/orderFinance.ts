import type {FinancialStatus,FinancialSummary,Order} from '../../lib/models'
import {client} from '../../lib/supabase'

export type OrderFinance=
  | {kind:'pending'|'error'|'legacy'}
  | {kind:'ledger';rows:Record<string,FinancialSummary>}

export const financialLabels:Record<FinancialStatus,string>={
  cancelled:'Cancelada',historical:'Cobro histórico',inconsistent:'Requiere revisión',
  compensated:'Compensada por crédito',settled:'Saldada',no_charge:'Sin importe a cobrar',
  partial:'Pago parcial',unpaid:'Sin pago',advance_covered:'Cubierta con anticipos',
  advance_partial:'Anticipo parcial',no_advance:'Sin anticipo',
}

export function orderLabel(order:Order){
  return order.order_number??(order.id.startsWith('ORD-')?order.id:'#'+order.id.slice(0,8))
}

export async function loadOrderFinance(shop:string,branch:string|undefined,ids:string[],signal?:AbortSignal):Promise<OrderFinance>{
  const rows:Record<string,FinancialSummary>={}
  for(let start=0;start<Math.max(ids.length,1);start+=250){
    const request=client().rpc('order_financial_statuses',{shop,branch:branch??null,ids:ids.slice(start,start+250)})
    if(signal)request.abortSignal(signal)
    const response=await request
    if(response.error)throw Error('No se pudo verificar el estado financiero.')
    const data=response.data as {enabled:boolean;rows:FinancialSummary[]}
    if(!data.enabled)return {kind:'legacy'}
    for(const row of data.rows)rows[row.id]=row
  }
  return {kind:'ledger',rows}
}
