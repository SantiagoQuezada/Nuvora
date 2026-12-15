import {client} from '../../lib/supabase'
export type Outcome='matched'|'difference'|'historical'
export type ReconciliationFilters={branch:string;register:string;currency:string;turn_number:string;from:string;to:string;status:Outcome|'all';unassigned:boolean;offset:number}
export type Evidence={id:string;kind:string;branch_id:string;branch:string;currency:string;occurred_at:string;amount:number;document:string|null;
  shift_id:string|null;shift_number:number|null;register_name:string|null;responsible_name:string|null;actor_name:string|null;
  authorizer_name:string|null;closure_id:string|null;status:Outcome;issue:string|null;detail:Record<string,unknown>}
export type Reconciliation={administrative:boolean;from:string;to:string;observed_at:string;counts:Record<Outcome,number>;rows:Evidence[];
  scope:'branch'|'turn'|'unassigned';branch_counts:Record<Outcome,number>|null;unassigned_differences:number|null;
  registers:{id:string;name:string;currency:string;number:number}[];
  totals:{currency:string;method_code:string|null;physical_cash:boolean|null;gross:number;advances:number;refunds:number;expenses:number;
    recoveries:number;entries:number;withdrawals:number;compensations:number}[];
  adjustments:{currency:string;voids:number;expense_corrections:number}[];
  obligations:{currency:string;kind:'receivable'|'payable';balance:number;documents:number}[];
  balances:{id:string;number:number;register_name:string;branch_name:string;currency:string;expected:number;closure_number:number|null}[]}
export async function readReconciliation(shop:string,filters:ReconciliationFilters,signal:AbortSignal){
  const fields=Object.fromEntries(Object.entries(filters).filter(([,v])=>v!==''))
  const {data,error}=await client().rpc('cash_reconciliation',{shop,filters:fields}).abortSignal(signal)
  if(error)throw Error(error.code==='NV005'?error.message:error.code==='42501'?'Tu cuenta no tiene acceso a la sucursal seleccionada.':
    'No se pudo consultar Conciliación. Vuelve a intentar.')
  return data as Reconciliation
}
