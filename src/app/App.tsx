import {useStaffPhoto} from '../features/team/staffPhotos'
import {StaffActivity} from '../features/team/StaffActivity'
import {UserRound} from 'lucide-react'
import { useEffect, useState } from 'react'
import type { Session } from '@supabase/supabase-js'
import {ManagementSelect} from '../components/ManagementForm'
import { Auth } from '../features/auth/Auth'
import {InitialPassword} from '../features/auth/InitialPassword'
import {signOut} from '../features/auth/signOut'
import { db, client, result } from '../lib/supabase'
import { roles, type Membership } from '../lib/models'
import { Workspace } from './Workspace'
import {LaundryManagement} from '../features/settings/LaundryManagement'
import {AccountName} from '../features/settings/AccountName'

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
  const [attempt, setAttempt] = useState(0)

  useEffect(() => {
    let active = true
    result(client().from('memberships').select('role,staff_name, laundries(id,name,currency)').eq('user_id', session.user.id).returns<Membership[]>())
      .then(data => { if (active) {setMemberships(data ?? []);setError('')} })
      .catch(() => { if (active) setError('No se pudieron actualizar tus lavanderías.') })
      .finally(() => { if (active) setLoading(false) })
    return () => { active = false }
  }, [session.user.id,attempt])
  const current = memberships.find(item => item.laundries?.id === selected && item.laundries) ?? memberships.find(item=>item.laundries)
  function reload() { setLoading(true); setError(''); setAttempt(value => value + 1) }
  const metadata=session.user.user_metadata
  const nameText=(value:unknown)=>typeof value==='string'?value.trim():''
  const parts=[nameText(metadata.first_name),nameText(metadata.last_name)]
  const emailAlias=session.user.email?.split('@')[0]??''
  const staffName=nameText(current?.staff_name)
  const previousName=nameText(metadata.display_name)
  const accountName=nameText(metadata.personal_display_name)||
    [staffName,parts.filter(Boolean).join(' '),nameText(metadata.full_name),previousName].find(name=>name&&name.toLowerCase()!==emailAlias.toLowerCase())||''
  const displayName=accountName||emailAlias.split(/[._-]+/).filter(Boolean).map(word=>word[0].toLocaleUpperCase('es')+word.slice(1)).join(' ')||'Usuario'
  const [legacyFirst='',...legacyLast]=accountName.split(/\s+/)
  const photo=useStaffPhoto(current?.laundries?.id,session.user.id,attempt)
  const profile = <section className="account-card"><div className="account-identity"><span>{photo?<img src={photo} alt="" referrerPolicy="no-referrer" className="size-full rounded-[inherit] object-cover"/>:displayName.trim().split(/\s+/).slice(0,2).map((v:string)=>v[0]).join('').toUpperCase()}</span><div><strong>{displayName}</strong><small>{current?roles[current.role]:'Mi perfil'}</small></div></div>
          <p className="account-email">{session.user.email}</p>
          {current?.laundries&&<><p>{current.laundries.name}</p><StaffActivity shop={current.laundries.id} member={session.user.id} compact/></>}
        </section>
  const laundryControls=memberships.filter(item=>item.laundries).length>1?<ManagementSelect aria-label="Cambiar lavandería" value={current?.laundries?.id??''} onChange={event=>setSelected(event.target.value)}>
    {memberships.map(item=>item.laundries&&<option key={item.laundries.id} value={item.laundries.id}>{item.laundries.name}</option>)}
  </ManagementSelect>:null
  const laundriesPage=<LaundryManagement memberships={memberships} activeId={current?.laundries?.id} select={setSelected} create={async(name,currency)=>{
    const {data,error}=await client().rpc('create_laundry',{p_name:name,p_currency:currency})
    if(error?.code==='23505')throw Error('Ya hay una lavandería con ese nombre.')
    if(error?.code==='42501')throw Error('Tu cuenta no tiene permiso para crear una lavandería.')
    if(error||typeof data!=='string')throw Error('No se pudo registrar la lavandería. Vuelve a intentarlo.')
    if(!current)setSelected(data)
    setAttempt(value=>value+1)
  }}/>
  const accountPage=<AccountName firstName={parts[0]||legacyFirst} lastName={parts[1]||legacyLast.join(' ')}/>
  if(loading||(!current&&error))return <main className="gate">{loading?<p role="status">Cargando lavanderías…</p>:<section className="panel"><p role="alert">{error}</p><button className="secondary" onClick={reload}>Reintentar</button></section>}</main>
  if(current?.laundries&&current.role!=='courier')return <Workspace displayName={displayName} key={current.laundries.id+current.role} laundry={current.laundries} role={current.role}
    profile={profile} photo={photo} laundryControls={laundryControls} refreshProfile={()=>setAttempt(value=>value+1)}
    laundriesPage={<>{error&&<p role="alert" className="management-alert">{error} <button className="secondary" onClick={()=>setAttempt(value=>value+1)}>Reintentar</button></p>}{laundriesPage}</>} accountPage={accountPage}/>
  return <div className="shell">
    <header className="topbar">
      <div className="brand"><span className="mark">N</span> Nuvora</div>
      <div className="account-tools"><details><summary aria-label="Mi perfil">{photo?<img src={photo} alt="" referrerPolicy="no-referrer" className="size-8 rounded-xl object-cover"/>:<UserRound size={18}/>} <span>{displayName}</span></summary>{profile}</details>
        <button className="secondary" onClick={()=>{void signOut().catch(()=>setError('No se pudo cerrar la sesión.'))}}>Cerrar sesión</button>
        {laundryControls}

      </div>
    </header>
    {current?.laundries?<>
      {error&&<p role="alert" className="management-alert">{error}</p>}
      <Workspace displayName={displayName} key={current.laundries.id+current.role} laundry={current.laundries} role={current.role} profile={profile}
        photo={photo} laundryControls={laundryControls} refreshProfile={()=>setAttempt(value=>value+1)}/>
    </>:<main className="management-onboarding">{laundriesPage}</main>}
  </div>
}
