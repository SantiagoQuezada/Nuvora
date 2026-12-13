import type {Service} from '../../lib/models'
import {client} from '../../lib/supabase'

type Entry={id:string;name:string;active:boolean;description?:string|null}
export type Category=Entry&{code:string;sort_order:number;services?:{count:number}[]}
export type Unit=Entry&{abbreviation:string;decimal_places:number;services?:{count:number}[]}
export type CatalogService=Service&Entry&{
  code:string;category_id:string;unit_id:string;available_everywhere:boolean;duration_minutes:number|null;instructions:string|null;created_at:string;updated_at:string
}
export type CatalogSection='services'|'categories'|'units'
export type CatalogEntry=CatalogService|Category|Unit
export type ServiceFilters={search:string;category:string;unit:string;state:string;sort:string;page:number}
export const pageSize=15

export async function loadCatalogOptions(shop:string){
  const db=client()
  const [categories,units]=await Promise.all([
    db.from('catalog_categories').select('*,services(count)').eq('laundry_id',shop).order('sort_order').order('name').returns<Category[]>(),
    db.from('catalog_units').select('*,services(count)').eq('laundry_id',shop).order('name').returns<Unit[]>(),
  ])
  if(categories.error||units.error)throw Error('No se pudieron cargar las categorías y unidades.')
  return {categories:categories.data,units:units.data}
}

export async function loadCatalogServices(shop:string,filters:ServiceFilters){
  let query=client().from('services').select('*',{count:'exact'}).eq('laundry_id',shop)
  const search=filters.search.trim().slice(0,100).replace(/[\\%_*]/g,'\\$&')
  if(search)query=query.ilike('catalog_search','%'+search+'%')
  if(filters.category)query=query.eq('category_id',filters.category)
  if(filters.unit)query=query.eq('unit_id',filters.unit)
  if(filters.state)query=query.eq('active',filters.state==='active')
  const sort=filters.sort==='price'?'price':filters.sort==='recent'?'created_at':'name'
  const start=filters.page*pageSize
  const {data,error,count}=await query.order(sort,{ascending:sort!=='created_at'}).order('id').range(start,start+pageSize-1).returns<CatalogService[]>()
  if(error)throw Error('No se pudieron consultar los servicios.')
  return {data,count:count??0}
}

export async function loadCatalogCounts(shop:string){
  const db=client()
  const [total,active]=await Promise.all([
    db.from('services').select('id',{count:'exact',head:true}).eq('laundry_id',shop),
    db.from('services').select('id',{count:'exact',head:true}).eq('laundry_id',shop).eq('active',true),
  ])
  if(total.error||active.error)throw Error('No se pudieron consultar los totales.')
  return {total:total.count??0,active:active.count??0}
}

export async function changeCatalog(shop:string,kind:CatalogSection,target:string|null,operation:'save'|'duplicate'|'toggle',fields:Record<string,unknown>){
  const {error}=await client().rpc('save_commercial_catalog',{shop,kind,target,operation,fields})
  if(error)throw Error(['P0001','42501','23505'].includes(error.code)?error.message:'No se pudo guardar el cambio. Revisa los campos e inténtalo de nuevo.')
}
