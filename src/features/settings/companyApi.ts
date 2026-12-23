import {client} from '../../lib/supabase'

export type CompanyAdministration={
  candidates:{id:string;name:string}[]
  pending:{id:string;incoming:string;outgoing:string;reason:string;expires_at:string}|null
}

async function command<T>(shop:string,action:string,target?:string,value?:string){
  const {data,error}=await client().rpc('company_admin',{shop,action,target:target??null,value:value??null})
  if(error)throw Error(['42501','23505','23514','23502'].includes(error.code)&&error.message!=='insufficient_privilege'
    ?error.message:'No se pudo completar la operación. Revisa los permisos y vuelve a intentar.')
  return data as T
}

export const readAdministration=(shop:string)=>command<CompanyAdministration>(shop,'read')
export const renameCompany=(shop:string,name:string)=>command<{name:string}>(shop,'rename',undefined,name)
export const updateHandoff=(shop:string,action:'offer'|'accept'|'cancel',target:string,reason?:string)=>
  command<Record<string,unknown>>(shop,action,target,reason)
