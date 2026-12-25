import type {Customer} from '../../lib/models'
import {client} from '../../lib/supabase'

export type CommercialService={id:string;name:string;code:string;category:string;unit:string;price:number;active:boolean;available_everywhere:boolean;updated_at:string}
export type CommercialBranch={id:string;name:string;active:boolean}
export type PriceList={id:string;code:string;name:string;description:string|null;active:boolean;updated_at:string}
export type Rate={id:string;list_id:string|null;branch_id:string|null;service_id:string;price:number;valid_from:string;valid_until:string|null;active:boolean;updated_at:string}
export type Assignment={list_id:string;customer_id:string}
type PriceContext={list_code?:string;branch_id?:string;valid_from?:string;valid_until?:string;active?:boolean}
export type PriceChange={audit_id:number;service_id:string;previous_price:number|null;new_price:number|null;currency:string;reason:string;before_context:PriceContext|null;after_context:PriceContext|null;audit_log:{actor_id:string;occurred_at:string}}
export type Availability={service_id:string;branch_id:string}
export const commercialDate=new Intl.DateTimeFormat('en-CA',{timeZone:'America/Santo_Domingo',year:'numeric',month:'2-digit',day:'2-digit'})
export const timestamp=new Intl.DateTimeFormat('es-DO',{timeZone:'America/Santo_Domingo',dateStyle:'medium',timeStyle:'short'})
export function validity(rate:Rate,today:string){
  if(!rate.active)return 'disabled'
  if(rate.valid_from>today)return 'future'
  if(rate.valid_until&&rate.valid_until<today)return 'expired'
  return 'current'
}

export async function all<T>(shop:string,table:string,columns:string,order:string,ascending=true,secondary?:string){
  const rows:T[]=[]
  const limit=250
  for(let start=0;;start+=limit){
    let query=client().from(table).select(columns).eq('laundry_id',shop).order(order,{ascending})
    if(secondary)query=query.order(secondary)
    const {data,error}=await query.range(start,start+limit-1).returns<T[]>()
    if(error)throw Error('No se pudieron cargar los datos comerciales.')
    rows.push(...data)
    if(data.length<limit)return rows
  }
}
export async function loadReferencedCustomers(shop:string,ids:string[]){
  const unique=[...new Set(ids)]
  const rows:Customer[]=[]
  for(let start=0;start<unique.length;start+=100){
    const {data,error}=await client().from('customer_contacts').select('id,name,phone,document_no,archived').eq('laundry_id',shop).in('id',unique.slice(start,start+100)).returns<Customer[]>()
    if(error)throw Error('No se pudieron consultar los clientes asignados.')
    rows.push(...data)
  }
  return rows
}

export async function loadCommercial(shop:string){
  return Promise.all([
    all<CommercialService>(shop,'services','id,name,code,category,unit,price,active,available_everywhere,updated_at','name',true,'id'),
    all<CommercialBranch>(shop,'branches','id,name,active','name',true,'id'),
    all<Availability>(shop,'catalog_service_branches','service_id,branch_id','service_id',true,'branch_id'),
    all<PriceList>(shop,'catalog_price_lists','id,code,name,description,active,updated_at','name',true,'id'),
    all<Rate>(shop,'catalog_price_rates','*','valid_from',false,'id'),
    all<Assignment>(shop,'catalog_customer_lists','list_id,customer_id','customer_id'),
  ]).then(async([services,branches,availability,lists,rates,assignments])=>({services,branches,availability,lists,rates,assignments,customers:await loadReferencedCustomers(shop,assignments.map(row=>row.customer_id))}))
}
export type CommercialData=Awaited<ReturnType<typeof loadCommercial>>

export async function loadPriceHistory(shop:string,page:number){
  const {data,error,count}=await client().from('catalog_price_history')
    .select('*,audit_log!inner(actor_id,occurred_at)',{count:'exact'}).eq('laundry_id',shop)
    .order('audit_id',{ascending:false}).range(page*20,page*20+19).returns<PriceChange[]>()
  if(error)throw Error('No se pudo consultar el historial de precios.')
  return {rows:data,total:count??0}
}
export async function changeCommercial(shop:string,kind:'availability'|'list'|'assignment'|'rate',target:string|null,fields:Record<string,unknown>){
  const {data,error}=await client().rpc('change_catalog_commercial',{shop,kind,target,fields})
  if(error){
    if(error.code==='23505')throw Error('Ya existe un registro con ese código.')
    if(['42501','P0001'].includes(error.code)&&error.message!=='permission denied')throw Error(error.message)
    throw Error('No se pudo guardar el cambio. Revisa los campos y vuelve a intentar.')
  }
  return data as string
}
