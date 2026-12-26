import {Launch} from '../components/Loading'
import {useStaffPhoto} from '../features/team/staffPhotos'
import {StaffActivity} from '../features/team/StaffActivity'
import {UserRound} from 'lucide-react'
import { lazy, useEffect, useState } from 'react'
import type { Session } from '@supabase/supabase-js'
import {signOut} from '../features/auth/signOut'
import { client, result } from '../lib/supabase'
import { roles, type Membership } from '../lib/models'
const Workspace=lazy(()=>import('./Workspace').then(module=>({default:module.Workspace})))
const CompanySettings=lazy(()=>import('../features/settings/CompanySettings').then(module=>({default:module.CompanySettings})))

export function Account({ session }: { session: Session }) {
  const [memberships, setMemberships] = useState<Membership[]>([])
  const [loading, setLoading] = useState(true)
  const [error, setError] = useState('')
  const [attempt, setAttempt] = useState(0)

  useEffect(() => {
    let active = true
    result(client().from('memberships').select('role,staff_name, laundries(id,name,currency)').eq('user_id', session.user.id).returns<Membership[]>())
      .then(data => { if (active) {setMemberships(data ?? []);setError('')} })
      .catch(() => { if (active) setError('No se pudo actualizar el acceso a la empresa.') })
      .finally(() => { if (active) setLoading(false) })
    return () => { active = false }
  }, [session.user.id,attempt])
  useEffect(()=>{
    const refresh=()=>{if(document.visibilityState==='visible')setAttempt(n=>n+1)}
    window.addEventListener('focus',refresh)
    return ()=>window.removeEventListener('focus',refresh)
  },[])
  const available=memberships.filter(item=>item.laundries)
  const current=available.length===1?available[0]:undefined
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
  const photo=useStaffPhoto(current?.laundries?.id,session.user.id,attempt)
  const profile = <section className="account-card"><div className="account-identity"><span>{photo?<img src={photo} alt="" referrerPolicy="no-referrer" className="size-full rounded-[inherit] object-cover"/>:displayName.trim().split(/\s+/).slice(0,2).map((v:string)=>v[0]).join('').toUpperCase()}</span><div><strong>{displayName}</strong><small>{current?roles[current.role]:'Mi perfil'}</small></div></div>
          <p className="account-email">{session.user.email}</p>
          {current?.laundries&&<><p>{current.laundries.name}</p><StaffActivity shop={current.laundries.id} member={session.user.id} compact/></>}
        </section>
  if(loading)return <Launch message="Cargando empresa…"/>
  if(!current&&error)return <main className="gate"><section className="panel"><p role="alert">{error}</p><button className="secondary" onClick={reload}>Reintentar</button></section></main>
  if(current?.laundries&&current.role!=='courier')return <Workspace actor={session.user.id} displayName={displayName} key={current.laundries.id+current.role} laundry={current.laundries} role={current.role}
    profile={profile} photo={photo} refreshProfile={()=>setAttempt(value=>value+1)}
    companyPage={<CompanySettings company={current.laundries} role={current.role} refresh={()=>setAttempt(n=>n+1)}/>}/>
  return <div className="shell">
    <header className="topbar">
      <div className="brand"><span className="mark">N</span> Nuvora</div>
      <div className="account-tools"><details><summary aria-label={'Mi perfil · '+displayName}>{photo?<img src={photo} alt="" referrerPolicy="no-referrer" className="size-8 rounded-xl object-cover"/>:<UserRound size={18}/>} <span>{displayName}</span></summary>{profile}</details>
        <button className="secondary" onClick={()=>{void signOut().catch(()=>setError('No se pudo cerrar la sesión.'))}}>Cerrar sesión</button>
      </div>
    </header>
    {current?.laundries?<>
      {error&&<p role="alert" className="management-alert">{error}</p>}
      <Workspace actor={session.user.id} displayName={displayName} key={current.laundries.id+current.role} laundry={current.laundries} role={current.role} profile={profile}
        photo={photo} refreshProfile={()=>setAttempt(value=>value+1)}/>
    </>:<main className="management-onboarding"><section className="panel management-page">
      <h1>Acceso a la empresa</h1><p>{available.length>1?'La instalación tiene cuentas de varias empresas. Contacta con soporte.':
        'Pide al administrador general que habilite tu cuenta o confirme tu asignación.'}</p>
      <button className="secondary" onClick={reload}>Actualizar acceso</button>
    </section></main>}
  </div>
}
