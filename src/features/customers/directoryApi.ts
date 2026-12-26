import {client,result} from '../../lib/supabase'
import type {Contact,Customer,CustomerProfile,DirectoryStats} from './customerTypes'

type CustomerRow=Partial<Contact> & {id:string;name:string;created_at:string|null;orders_count:number;last_order:string|null;archived:boolean;record_revision:number}
export function mapContact(row:CustomerRow):Customer {
  const day=row.created_at?new Intl.DateTimeFormat('sv-SE',{timeZone:'America/Santo_Domingo'}).format(new Date(row.created_at)):'Sin registro'
  return {...row,phone:row.phone??'',email:row.email??'',address:row.address??'',district:row.district??'',
    document_no:row.document_no??'',createdAt:day,totalOrders:row.orders_count,lastOrder:row.last_order,totalSpent:0}
}

export async function readDirectory(shop:string,branch:string|undefined,search:string,page:number,state:string,sort:string,stats:boolean,signal:AbortSignal){
  const data=await result(client().rpc('customer_page',{shop,branch:branch??null,search:search.trim(),page_start:page*25,
    state_filter:state,sort_by:sort,with_stats:stats}).abortSignal(signal)) as {rows:CustomerRow[];total:number;stats?:DirectoryStats}
  return {...data,rows:data.rows.map(mapContact)}
}

export async function readCustomer(shop:string,branch:string|undefined,person:string,signal:AbortSignal):Promise<CustomerProfile>{
  const row=await result(client().rpc('customer_profile',{shop,branch:branch??null,person}).abortSignal(signal)) as CustomerRow & Pick<CustomerProfile,'finance'>
  return {...mapContact(row),finance:row.finance}
}

export async function changeCustomer(shop:string,branch:string|undefined,customer:Customer|null,form:Contact|null,confirmed=false){
  const operation=form?(customer?'edit':'create'):(customer?.archived?'restore':'archive')
  const {error}=await client().rpc('customer_change',{shop,branch:branch??null,person:customer?.id??null,
    expected:customer?.record_revision??null,operation,fields:form??{},confirmed})
  if(!error)return
  if(error.code==='P4091')throw new Error('Hay otra ficha con el mismo nombre, teléfono o correo.',{cause:'match'})
  if(error.code==='P4090')throw new Error('Otra persona modificó esta ficha. Actualiza el directorio y ábrela de nuevo.')
  if(error.code==='23505')throw new Error('Ya existe una ficha activa con ese documento. Busca al cliente antes de continuar.')
  if(error.code==='42501')throw new Error('Tu cuenta no tiene permiso para esta acción.')
  if(error.code==='22023')throw new Error('Revisa los campos de contacto y el documento.')
  throw new Error('No recibimos confirmación. Actualiza el directorio antes de volver a guardar.')
}
