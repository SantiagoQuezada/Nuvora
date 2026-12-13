import {client} from '../../lib/supabase'
import type {PriceSource} from '../../lib/models'
import {loadCatalogServices} from './catalogApi'
import {all,loadCommercialCustomers,type CommercialBranch} from './commercialApi'

export const priceSourceLabels:Record<PriceSource,string>={
  base:'Precio base',branch:'Tarifa de sucursal',customer_list:'Lista del cliente',customer_branch:'Lista del cliente por sucursal',
}

type CommercialNotice={name:string;reason:string;selection_excluded?:boolean}
type Totals={subtotal:number;discount:number;tax:number;total:number}
type SimulatedLine={position:number;name:string;unit:string;quantity:number;base_price:number;unit_price:number;source:PriceSource;
  list_code:string|null;gross:number;discount:number;tax:number;tax_name:string|null;tax_rate:number|null;included:boolean;total:number}
type Benefit={code:string;name:string;state:'applied'|'pending'|'ineligible'|'incompatible'|'no_balance';amount:number;
  revision:number;promotion:string|null;coupon:string|null;reason:string|null;allocations:{position:number;amount:number}[]}
export type Simulation={unavailable:CommercialNotice[]}|{
  branch:string;customer:string;currency:string;lines:SimulatedLine[];totals:Totals;notices:CommercialNotice[];
  eligible:{id:string;name:string;code:string;needs_approval:boolean}[];benefits:Benefit[];
}
export type SimulatedInput={service_id:string;quantity:number}

export async function loadSimulationOptions(shop:string){
  const [branches,customers]=await Promise.all([
    all<CommercialBranch>(shop,'branches','id,name,active','name',true,'id'),
    loadCommercialCustomers(shop),
  ])
  return {branches:branches.filter(row=>row.active),customers}
}

export function findSimulationServices(shop:string,search:string){
  return loadCatalogServices(shop,{search,category:'',unit:'',sort:'name',state:'active',page:0})
}

export async function simulate(shop:string,branch:string,customer:string,lines:SimulatedInput[],discounts:string[],coupons:string[]){
  const {data,error}=await client().rpc('simulate_catalog',{shop,branch,customer,lines,discounts,coupons})
  if(error)throw Error(['P0001','42501'].includes(error.code)&&!error.message.startsWith('permission denied')
    ?error.message:'No se pudo calcular la estimación. Revisa los campos y vuelve a intentar.')
  return data as Simulation
}

export type ServiceDetail={
  branches:string[];lists:string[];
  rates:{price:number;valid_from:string;valid_until:string|null;branch:string;list:string|null;status:string}[];
  discounts:{code:string;name:string;mode:'manual'|'campaign'|'both';status:string;restrictions:string[]}[];
  campaigns:{code:string;name:string;mode:'automatic'|'coupon';starts_on:string;ends_on:string;status:string;conditions:string[]}[];
  history:{previous_price:number|null;new_price:number|null;reason:string;occurred_at:string}[];
}
export async function loadServiceDetail(shop:string,service:string,history_offset=0){
  const {data,error}=await client().rpc('catalog_service_detail',{shop,service,history_offset})
  if(error)throw Error('No se pudo consultar el detalle comercial.')
  return data as ServiceDetail
}
