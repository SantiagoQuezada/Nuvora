import {client} from '../../lib/supabase'

export type BillingOrder={id:string;customer:string;revision:number;balance:number;received:number;provisional:number;invoice_total:number|null;invoice:string|null;invoice_number:string|null;status:string|null}
export type CollectionMethod={method:'cash'|'debit'|'credit'|'transfer';amount:string;reference:string}
export type Receipt={id:string;number:string;order:string;invoice?:string;advance?:boolean;customer?:string;issuer?:string;branch?:string;paid_at:string;actor?:string;currency:string;amount:number;balance_after?:number;methods:{name:string;amount:number;reference_suffix?:string}[];status?:string;source?:string}
export type Invoice={id:string;invoice_number:string|null;status:string;customer_name_snapshot:string|null;issuer_snapshot:{name:string;branch:string}|null;currency:string;subtotal:number;discount_total:number;tax_total:number;total:number;issued_at:string|null;lines:{id:string;description_snapshot:string;quantity:number;unit_snapshot:string;unit_price:number;total:number}[]}
export type BillingApi=<T>(command:string,payload:Record<string,unknown>)=>Promise<T>
export function billingApi(shop:string,branch:string):BillingApi{
  return async <T,>(command:string,payload:Record<string,unknown>)=>{
    const {data,error}=await client().rpc('internal_billing',{shop,branch,command,payload})
    if(error)throw Error(error.code==='P0001'?error.message:'No se pudo consultar facturación. Verifica la conexión y los permisos.')
    return data as T
  }
}
