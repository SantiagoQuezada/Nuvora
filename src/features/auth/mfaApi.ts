import {client} from '../../lib/supabase'

export async function totpFactors(){
  const {data,error}=await client().auth.mfa.listFactors()
  if(error)throw Error('No se pudieron consultar tus métodos de autenticación.')
  return data.all.filter(factor=>factor.factor_type==='totp')
}

export async function verifiedTotp(){
  return (await totpFactors()).filter(factor=>factor.status==='verified')
}

export async function enrollTotp(){
  const {data,error}=await client().auth.mfa.enroll({factorType:'totp'})
  if(error)throw Error('No se pudo configurar el autenticador.')
  return {id:data.id,image:data.totp.qr_code,secret:data.totp.secret}
}

export async function discardPendingTotp(factorId:string){
  const pending=(await totpFactors()).find(factor=>factor.id===factorId&&factor.status==='unverified')
  if(!pending)throw Error('La configuración ya cambió. Actualiza los métodos de autenticación.')
  const {error}=await client().auth.mfa.unenroll({factorId:pending.id})
  if(error)throw Error('No se pudo cancelar la configuración pendiente.')
}

export async function verifyTotp(factorId:string,code:string){
  const {error}=await client().auth.mfa.challengeAndVerify({factorId,code})
  if(error)throw Error('No se pudo verificar el código. Revisa el autenticador e inténtalo con un código vigente.')
}

export async function assuranceLevel(){
  const {data,error}=await client().auth.mfa.getAuthenticatorAssuranceLevel()
  if(error)throw Error('No se pudo comprobar el nivel de autenticación.')
  return data
}
