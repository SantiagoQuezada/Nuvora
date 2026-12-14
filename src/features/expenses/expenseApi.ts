import {client} from '../../lib/supabase'

export const expenseStates={
  historical:'Histórico sin verificar',draft:'Borrador',pending:'Pendiente de aprobación',approved:'Aprobado',
  rejected:'Rechazado',paid:'Pagado',voided:'Anulado',
} as const
export type ExpenseState=keyof typeof expenseStates
export type Category={id:string;number:number;name:string;description:string|null;active:boolean;revision:number}
export type ExpenseRow={id:string;number:number;branch:string;branch_id:string;category:string;category_id:string;concept:string;
  amount:number;currency:string;spent_on:string;due_on:string|null;state:ExpenseState;revision:number;historical:boolean}
export type Disbursement={id:string;kind:'payment'|'recovery'|'correction';amount:number;currency:string;method_name:string;
  occurred_at:string;actor_name:string;register:string;turn:number;reference:string|null;reason:string}
export type ExpenseDetail=ExpenseRow&{description:string;notes:string|null;provider:string|null;reference:string|null;
  creator:string;approver:string|null;payer:string|null;reason:string|null;created_at:string;paid_at:string|null;approved_at:string|null;
  files:{id:string;name:string;path:string;mime:string;created_at:string}[];disbursements:Disbursement[];
  events:{id:number;actor:string;occurred_at:string;details:{operation:string;state?:ExpenseState;reason?:string;
    before?:Record<string,string|number|null>;after?:Record<string,string|number|null>}}[]}
export type ExpensesPage={rows:ExpenseRow[];total:number}
export type ExpenseTotals={currency:string;registered:number;pending:number;approved:number;overdue:number;historical_count:number;
  historical:number;unpaid:number;paid:number;recovered:number}
export type Series={currency:string;label:string;amount:number}
export type ExpenseSummary={totals:ExpenseTotals[];categories:Series[];trend:Series[]}
export type Recurrence={id:string;branch_id:string;branch:string;concept:string;category:string;category_id:string;amount:number;currency:string;
  next_on:string;business_day:string;frequency:'weekly'|'monthly'|'quarterly'|'yearly';state:'active'|'paused'|'ended';revision:number}
export type MoneyOperation='pay'|'void'|'correct'|'recover'

export class ExpenseError extends Error {
  constructor(message:string,readonly unknown=false){super(message)}
}
async function request<T>(name:string,params:Record<string,unknown>){
  const {data,error,status}=await client().rpc(name,params)
  if(error){
    if(error.code==='42501')throw new ExpenseError('Tu cuenta no tiene acceso a este gasto o sucursal.')
    if(['P0001','NV001','NV003','NV005','23514','22007','22008','22P02'].includes(error.code)){
      throw new ExpenseError(error.code.startsWith('22')||error.code==='23514'?'Revisa el formato y los límites de los campos.':error.message)
    }
    throw new ExpenseError('La operación sigue sin confirmar. Verifica la solicitud antes de registrarla otra vez.',status===0||status>=500)
  }
  return data as T
}
export const expenseRead=<T,>(shop:string,branch:string|undefined,section:string,filters:Record<string,unknown>={})=>
  request<T>('expense_read',{shop,branch_key:branch??null,section,filters})
export const expenseCommand=<T=string,>(shop:string,branch:string|undefined,op:string,payload:Record<string,unknown>)=>
  request<T>('expense_command',{shop,branch_key:branch??null,op,payload})
export const expenseNumber=(id:number)=>'GAS-'+String(id).padStart(5,'0')
export const categoryNumber=(id:number)=>'CGE-'+String(id).padStart(4,'0')
export const expenseDay=()=>new Intl.DateTimeFormat('en-CA',{timeZone:'America/Santo_Domingo'}).format(new Date())
export const expenseTime=new Intl.DateTimeFormat('es-DO',{dateStyle:'medium',timeStyle:'short',timeZone:'America/Santo_Domingo'})
