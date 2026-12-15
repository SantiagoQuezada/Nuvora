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

export async function verifiedTotp(){
  const {data,error}=await client().auth.mfa.listFactors()
  if(error)throw Error('No se pudieron consultar tus métodos de autenticación.')
  return data.totp.filter(factor=>factor.status==='verified')
}
export async function enrollTotp(){
  const {data,error}=await client().auth.mfa.enroll({factorType:'totp'})
  if(error)throw Error('No se pudo configurar el autenticador.')
  return {id:data.id,image:data.totp.qr_code,secret:data.totp.secret}
}
export async function verifyTotp(factorId:string,code:string){
  const {error}=await client().auth.mfa.challengeAndVerify({factorId,code})
  if(error)throw Error('No se pudo verificar el código. Revisa el autenticador e inténtalo con un código vigente.')
}