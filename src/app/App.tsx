import {Launch} from '../components/Loading'
import { lazy, useEffect, useState } from 'react'
import type { Session } from '@supabase/supabase-js'
import { Auth } from '../features/auth/Auth'
import { InitialPassword } from '../features/auth/InitialPassword'
import { MfaSession } from '../features/auth/MfaSession'
import { db, result } from '../lib/supabase'
const Account=lazy(()=>import('./Account').then(module=>({default:module.Account})))

export function App() {
  const [session, setSession] = useState<Session | null>()
  const [recovery,setRecovery]=useState(location.pathname==='/recuperar')
  const [authError, setAuthError] = useState('')
  useEffect(() => {
    if (!db) return
    const { data } = db.auth.onAuthStateChange((event, value) => {
      if(event==='PASSWORD_RECOVERY'){setRecovery(true);setSession(value)}
      if((event==='INITIAL_SESSION'||event==='SIGNED_OUT')&&!value){
        setRecovery(false)
        if(location.pathname==='/recuperar')window.history.replaceState(null,'','/')
      }
      if (event === 'INITIAL_SESSION' || event === 'SIGNED_IN' || event === 'SIGNED_OUT' || event === 'TOKEN_REFRESHED' || event === 'USER_UPDATED' || event === 'MFA_CHALLENGE_VERIFIED') setSession(value)
    })
    result(db.auth.getSession()).catch(() => setAuthError('No se pudo restaurar la sesión.'))
    return () => data.subscription.unsubscribe()
  }, [])
  if (!db) return <main className="gate"><section className="panel"><h1>Nuvora</h1><p>No se pudo conectar a Nuvora. Contacta con tu administrador.</p></section></main>
  if (authError) return <main className="gate"><p role="alert">{authError} <button className="secondary" onClick={()=>location.reload()}>Reintentar</button></p></main>
  if (session === undefined) return <Launch message="Restaurando tu sesión…"/>
  if (!session) return <Auth />
  return <MfaSession key={session.user.id} session={session}>
    {session.user.app_metadata.nuvora_password_change===true?<InitialPassword/>:
      recovery?<Auth recovery onRecovered={()=>{window.history.replaceState(null,'','/');setRecovery(false)}}/>:
      <Account key={session.user.id} session={session} />}
  </MfaSession>
}
