import { useEffect, useState } from 'react'
import type { Session } from '@supabase/supabase-js'
import { Auth } from '../features/auth/Auth'
import { InitialPassword } from '../features/auth/InitialPassword'
import { db, result } from '../lib/supabase'
import { Account } from './Account'

export function App() {
  const [session, setSession] = useState<Session | null>()
  const [recovery,setRecovery]=useState(location.pathname==='/recuperar')
  const [authError, setAuthError] = useState('')
  useEffect(() => {
    if (!db) return
    const { data } = db.auth.onAuthStateChange((event, value) => {
      if(event==='PASSWORD_RECOVERY'){setRecovery(true);setSession(value)}
      if (event === 'INITIAL_SESSION' || event === 'SIGNED_IN' || event === 'SIGNED_OUT' || event === 'TOKEN_REFRESHED' || event === 'USER_UPDATED') setSession(value)
    })
    result(db.auth.getSession()).catch(failure => setAuthError(failure.message))
    return () => data.subscription.unsubscribe()
  }, [])
  if (!db) return <main className="gate"><section className="panel"><h1>Nuvora</h1><p>Configura la URL y la clave publicable de Supabase en el archivo .env.local.</p></section></main>
  if (authError) return <main className="gate"><p role="alert">{authError}</p></main>
  if (session === undefined) return <main className="gate">Abriendo Nuvora…</main>
  if (!session) return <Auth />
  if(session.user.app_metadata.nuvora_password_change===true)return <InitialPassword/>
  if(recovery) return <Auth recovery onRecovered={()=>{window.history.replaceState(null,'','/');setRecovery(false)}}/>
  return <Account key={session.user.id} session={session} />
}
