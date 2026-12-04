import {useStaffPhoto} from '../features/team/staffPhotos'
import {StaffActivity} from '../features/team/StaffActivity'
import {UserRound} from 'lucide-react'
import { useEffect, useState } from 'react'
import type { Session } from '@supabase/supabase-js'
import { ActionForm, field } from '../components/Actions'
import { Auth } from '../features/auth/Auth'
import {InitialPassword} from '../features/auth/InitialPassword'
import {signOut} from '../features/auth/signOut'
import { db, client, result } from '../lib/supabase'
import { roles, type Membership } from '../lib/models'
import { Workspace } from './Workspace'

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

function Account({ session }: { session: Session }) {
  const [memberships, setMemberships] = useState<Membership[]>([])
  const [selected, setSelected] = useState('')
  const [loading, setLoading] = useState(true)
  const [error, setError] = useState('')
  const [adding, setAdding] = useState(false)
  const [attempt, setAttempt] = useState(0)

  useEffect(() => {
    let active = true
    result(client().from('memberships').select('role,staff_name, laundries(id,name,currency)').eq('user_id', session.user.id).returns<Membership[]>())
      .then(data => { if (active) setMemberships(data ?? []) })
      .catch(failure => { if (active) setError(failure.message) })
      .finally(() => { if (active) setLoading(false) })
    return () => { active = false }
  }, [session.user.id,attempt])
  const current = memberships.find(item => item.laundries?.id === selected) ?? memberships[0]
  function reload() { setLoading(true); setError(''); setAttempt(value => value + 1) }
  const metadata=session.user.user_metadata
  const previousName=typeof metadata.display_name==='string'?metadata.display_name.trim():''
  const displayName=current?.staff_name||[metadata.first_name,metadata.last_name].filter(v=>typeof v==='string'&&v.trim()).join(' ')||previousName||'Mi cuenta'
  const photo=useStaffPhoto(current?.laundries?.id,session.user.id,attempt)
  const profile = <section className="account-card"><div className="account-identity"><span>{photo?<img src={photo} alt="" referrerPolicy="no-referrer" className="size-full rounded-[inherit] object-cover"/>:displayName.trim().split(/\s+/).slice(0,2).map((v:string)=>v[0]).join('').toUpperCase()}</span><div><strong>{displayName}</strong><small>{current?roles[current.role]:'Mi perfil'}</small></div></div>
          <p className="account-email">{session.user.email}</p>
          {current?.laundries&&<><p>{current.laundries.name}</p><StaffActivity shop={current.laundries.id} member={session.user.id} compact/></>}
        </section>
  const laundryControls=<>
        {memberships.length > 0 && <label>Lavandería<select value={current?.laundries?.id ?? ''} onChange={event => setSelected(event.target.value)}>
          {memberships.map(item => item.laundries && <option key={item.laundries.id} value={item.laundries.id}>{item.laundries.name}</option>)}
        </select></label>}
        {current?.role !== 'courier' && <button className="secondary" onClick={() => setAdding(!adding)}>{adding ? 'Ocultar formulario' : 'Crear lavandería'}</button>}
    </>
  return <div className="shell">
    <header className="topbar">
      <div className="brand"><span className="mark">N</span> Nuvora</div>
      <div className="account-tools">{(!current?.laundries || current.role === 'courier') && <details><summary aria-label="Mi perfil">{photo?<img src={photo} alt="" referrerPolicy="no-referrer" className="size-8 rounded-xl object-cover"/>:<UserRound size={18}/>}</summary>{profile}</details>}
        {(!current?.laundries||current.role==='courier')&&<button className="secondary" onClick={()=>{void signOut().catch(()=>setError('No se pudo cerrar la sesión.'))}}>Cerrar sesión</button>}
        {laundryControls}

      </div>
    </header>
    {loading ? <main className="gate">Cargando lavanderías…</main> : error ? <main className="gate"><p role="alert">{error}</p><button className="secondary" onClick={reload}>Reintentar</button></main> : <>
      {((adding && current?.role !== 'courier') || !current?.laundries) && <section className="panel onboarding">
        <h1>{adding ? 'Nueva lavandería' : 'Configura tu lavandería'}</h1>
        <p className="muted">Si perteneces a un equipo, comparte tu ID de usuario con el propietario de la lavandería.</p>
        <ActionForm label="Crear lavandería" onSubmit={async data => {
          const id = await result(client().rpc('create_laundry',{ p_name: field(data,'name'), p_currency: field(data,'currency') }))
          setSelected(id); setAdding(false); reload()
        }}>
          <label>Nombre<input name="name" minLength={2} maxLength={100} required /></label>
          <label>Moneda ISO 4217<input name="currency" placeholder="BOB" pattern="[A-Za-z]{3}" maxLength={3} required /></label>
        </ActionForm>
      </section>}
      {current?.laundries && <Workspace displayName={displayName} key={current.laundries.id + current.role} laundry={current.laundries} role={current.role} profile={profile} photo={photo} laundryControls={laundryControls} refreshProfile={()=>setAttempt(value=>value+1)} />}
    </>}
  </div>
}
