import {client} from '../../lib/supabase'
import {matchesCustomer} from '../customers/CustomerPicker'
import {loadCatalogOptions} from './catalogApi'
import {loadCommercial} from './commercialApi'

export const scopeLabels={services:'Servicios',categories:'Categorías',branches:'Sucursales',customers:'Clientes',lists:'Listas de precios'} as const
export type ScopeKey=keyof typeof scopeLabels
export type DiscountScope=Record<ScopeKey,string[]>
export const scopeKeys=Object.keys(scopeLabels) as ScopeKey[]
export const emptyScope:DiscountScope={services:[],categories:[],branches:[],customers:[],lists:[]}
export const discountUsageLabels={manual:'Uso manual',campaign:'Solo promociones y cupones',both:'Manual y promociones'} as const
export type DiscountUsage=keyof typeof discountUsageLabels
export type Discount={id:string;code:string;name:string;description:string|null;kind:'percent'|'fixed';value:number;maximum_amount:number|null;minimum_amount:number;
  starts_on:string|null;ends_on:string|null;active:boolean;stackable:boolean;needs_approval:boolean;usage_mode:DiscountUsage;scope:DiscountScope;revision:number;created_at:string;updated_at:string}
type ScopeOption={id:string;name:string;phone?:string|null;document_no?:string|null;active?:boolean;archived?:boolean}
export type DiscountOptions=Record<ScopeKey,ScopeOption[]>
export const normalizeDiscount=(value:string)=>value.normalize('NFD').replace(/\p{M}/gu,'').trim().toLocaleLowerCase('es')
export const matchesScope=(key:ScopeKey,row:ScopeOption,term:string)=>key==='customers'
  ?matchesCustomer({...row,phone:row.phone??null},term):normalizeDiscount(row.name).includes(normalizeDiscount(term))

export async function loadDiscountOptions(shop:string){
  const [{services,branches,customers,lists},{categories}]=await Promise.all([loadCommercial(shop),loadCatalogOptions(shop)])
  return {services,categories,branches,customers,lists}
}
export async function discountCommand(shop:string,operation:'list'|'save'|'toggle'|'duplicate',selected:string|null=null,fields:Record<string,unknown>={}){
  const {data,error}=await client().rpc('manage_catalog_discount',{shop,operation,selected,fields})
  if(error){
    if(['P0001','42501'].includes(error.code)&&!error.message.startsWith('permission denied'))throw Error(error.message)
    if(error.code==='23514'||error.code==='22007')throw Error('Revisa el valor, los límites y las fechas del descuento.')
    throw Error('No se pudo completar la operación. Vuelve a intentar.')
  }
  return data
}
