import {Launch} from '../../components/Loading'
import {useEffect,useState,type ReactNode} from 'react'
import type {Session} from '@supabase/supabase-js'
import {ActionForm,field} from '../../components/Actions'
import {client} from '../../lib/supabase'
import {verifiedTotp,verifyTotp} from './mfaApi'
import {signOut} from './signOut'

type Factor=Awaited<ReturnType<typeof verifiedTotp>>[number]

export function MfaSession({session,children}:{session:Session;children:ReactNode}){
  const [factors,setFactors]=useState<Factor[]>()
  const [error,setError]=useState('')
  const [attempt,setAttempt]=useState(0)
  useEffect(()=>{
    let active=true
    async function check(){
      const {data,error}=await client().auth.mfa.getAuthenticatorAssuranceLevel(session.access_token)
      if(error)throw Error('No se pudo comprobar la seguridad de la sesión.')
      const required=data.nextLevel==='aal2'&&data.currentLevel!=='aal2'
      const items=required?await verifiedTotp():[]
      if(required&&!items.length)throw Error('No se encontró el autenticador. Reintenta o contacta con soporte.')
      if(active){setFactors(items);setError('')}
    }
    void check().catch((failure:Error)=>{if(active)setError(failure.message)})
    return ()=>{active=false}
  },[session.access_token,attempt])

  if(factors?.length===0&&!error)return children
  if(!factors&&!error)return <Launch message="Comprobando la seguridad de tu cuenta…"/>
  return <main className="gate"><section className="panel">
    <h1>Verifica tu identidad</h1>
    {error?<p role="alert">{error} <button className="secondary" onClick={()=>setAttempt(n=>n+1)}>Reintentar</button></p>:
      !factors?null:
      <ActionForm label="Verificar autenticador" onSubmit={async data=>{
        const code=field(data,'code')
        if(!/^\d{6}$/.test(code))throw Error('Introduce el código de seis dígitos.')
        await verifyTotp(field(data,'factor'),code)
        setAttempt(n=>n+1)
      }}>
        <p className="muted">Introduce un código vigente de tu aplicación de autenticación.</p>
        <label>Autenticador<select name="factor" required>{factors.map((factor,index)=><option key={factor.id} value={factor.id}>{factor.friendly_name||'Autenticador '+(index+1)}</option>)}</select></label>
        <label>Código de autenticación<input name="code" inputMode="numeric" autoComplete="one-time-code" minLength={6} maxLength={6} pattern="[0-9]{6}" required/></label>
      </ActionForm>}
    <ActionForm label="Cerrar sesión" onSubmit={()=>signOut()}>{null}</ActionForm>
  </section></main>
}
