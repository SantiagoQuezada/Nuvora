import {StaffEditor} from './StaffEditor'
import {StaffAvatar} from './StaffAvatar'
import type {StaffWorkProfile} from './StaffWorkFields'
import type {PayTerms} from './StaffPayFields'
import {useConfirmation} from '../../components/useConfirmation'
import {useActionSuccess} from '../../components/ActionFeedback'
import { useState } from 'react';
import { motion,useReducedMotion } from 'motion/react';
import { Activity, Plus, Building2, Edit2, KeyRound, Power, Shield, UserCog, UserCheck, UserX } from 'lucide-react';

export type UserRole = 'Administrador' | 'Cajero / Recepción' | 'Empleado' | 'Repartidor'
export type AppUser = {id:string;name:string;email:string;role:UserRole;status:'Activo'|'Inactivo';lastLogin:string;lastLoginAt?:string|null;initials:string;branches?:string[];branchIds?:string[];owner?:boolean;first?:string;last?:string;kind?:'cedula'|'passport';document?:string;birth?:string;work?:StaffWorkProfile}
export type UserInput = Pick<AppUser,'name'|'email'|'role'|'status'> & {first:string;last:string;kind:'cedula'|'passport';document:string;birth:string;work:StaffWorkProfile;photo?:Blob|null;pay?:PayTerms|null}

function relativeLogin(timestamp:string){
  const minutes=Math.max(0,Math.floor((Date.now()-new Date(timestamp).getTime())/60000))
  const format=new Intl.RelativeTimeFormat('es',{numeric:'auto'})
  if(minutes>=1440)return format.format(-Math.floor(minutes/1440),'day')
  if(minutes>=60)return format.format(-Math.floor(minutes/60),'hour')
  return format.format(-minutes,'minute')
}

export function Users({users,save,darkMode,recover,assign,activity,toggleActive,shop,photoVersion,payCurrency,manager=false,canCreate=true}:{users:AppUser[];save:(form:UserInput,editing:AppUser|null)=>Promise<void|string>;darkMode:boolean;manager?:boolean;canCreate?:boolean;demo?:boolean;shop?:string;photoVersion?:number;payCurrency?:string;recover?:(user:AppUser)=>Promise<void>;assign?:(user:AppUser)=>void;activity?:(user:AppUser)=>void;toggleActive?:(user:AppUser,enabled:boolean)=>Promise<void>}) {
  const {ask,confirmation}=useConfirmation()
  const reducedMotion=useReducedMotion()
  const success=useActionSuccess()
  const [sending,setSending]=useState(false)
  const [recoveryStatus,setRecoveryStatus]=useState('')
  async function sendRecovery(user:AppUser){
    if(sending||!recover||!await ask({title:'Recuperar acceso',message:'¿Enviar el enlace de recuperación a '+user.name+'?',action:'Enviar enlace'}))return
    setSending(true);setRecoveryStatus('')
    try{await recover(user);success('Se solicitó el envío del enlace de recuperación.')}
    catch(error){setRecoveryStatus(error instanceof Error?error.message:'No se pudo enviar el enlace.')}
    finally{setSending(false)}
  }
  async function changeActive(user:AppUser){
    if(sending||!toggleActive)return
    const enabled=user.status!=='Activo',action=enabled?'Activar usuario':'Desactivar usuario'
    if(!await ask({title:action,message:enabled?'¿Activar a '+user.name+'?':'¿Desactivar a '+user.name+'? Se conservará su historial.',action,danger:!enabled}))return
    setSending(true);setRecoveryStatus('')
    try{await toggleActive(user,enabled);success(enabled?'Usuario activado correctamente.':'Usuario desactivado correctamente.')}
    catch{setRecoveryStatus('No se pudo cambiar el estado. Comprueba el alcance de la cuenta.')}
    finally{setSending(false)}
  }

  const [showModal, setShowModal] = useState(false);
  const [editing, setEditing] = useState<AppUser | null>(null);

  const openEdit = (u: AppUser) => { setEditing(u); setShowModal(true); };
  const openAdd = () => { setEditing(null); setShowModal(true); };

  const handleSave = (form:UserInput) => save(form,editing);

  const card = darkMode ? '#1E293B' : 'white';
  const border = darkMode ? 'rgba(255,255,255,0.06)' : '#E2E8F0';
  const textPrimary = darkMode ? '#F1F5F9' : '#1E293B';
  const textMuted = darkMode ? '#B6C6DB' : '#526682';

  const active = users.filter(u => u.status === 'Activo').length;
  const [query,setQuery]=useState('');
  const [roleFilter,setRoleFilter]=useState('');
  const [statusFilter,setStatusFilter]=useState('');
  const [page,setPage]=useState(0);
  const fold=(v:string)=>v.toLocaleLowerCase('es').normalize('NFD').replace(/\p{M}/gu,'');
  const filtered=users.filter(u=>(!roleFilter||u.role===roleFilter)&&(!statusFilter||u.status===statusFilter)&&fold(u.name+' '+u.email).includes(fold(query.trim())));
  const lastPage=Math.max(0,Math.ceil(filtered.length/12)-1),current=Math.min(page,lastPage);
  const admins = users.filter(u => u.role === 'Administrador').length;

  return (
    <div className="space-y-5">
      {/* Stats */}
      <div className="grid grid-cols-2 lg:grid-cols-4 gap-3">
        {[
          { label: 'Total usuarios', value: users.length, color: darkMode?'#a8c6ff':'#1d4ed8', icon: UserCog },
          { label: 'Usuarios activos', value: active, color: darkMode?'#6ee7b7':'#047857', icon: UserCheck },
          { label: 'Administradores', value: admins, color: darkMode?'#c4b5fd':'#6d28d9', icon: Shield },
          { label: 'Inactivos', value: users.length - active, color: darkMode?'#fca5a5':'#b91c1c', icon: UserX },
        ].map((s, i) => {
          const Icon = s.icon;
          return (
            <motion.div key={s.label} initial={reducedMotion?false:{opacity:0,y:12}} animate={{ opacity: 1, y: 0 }} transition={{ delay: i * 0.06 }}
              className="rounded-xl p-4 flex items-center gap-3"
              style={{ background: card, border: `1px solid ${border}`, boxShadow: darkMode ? '0 4px 16px rgba(0,0,0,0.2)' : '0 1px 4px rgba(0,0,0,0.06)' }}>
              <div className="w-9 h-9 rounded-xl flex items-center justify-center flex-shrink-0" style={{ background: `${s.color}15` }}>
                <Icon size={16} style={{ color: s.color }} />
              </div>
              <div>
                <div className="text-xl font-bold" style={{ color: s.color }}>{s.value}</div>
                <div className="text-xs" style={{ color: textMuted }}>{s.label}</div>
              </div>
            </motion.div>
          );
        })}
      </div>

      {/* Toolbar */}
      <div className="flex justify-end">
        <motion.button data-action="create" whileHover={{ scale: 1.02 }} whileTap={{ scale: 0.97 }}
          disabled={!canCreate} onClick={openAdd}
          className="flex items-center gap-2 px-4 py-2.5 rounded-xl text-sm font-medium text-white">
          <Plus size={16} /> Nuevo usuario
        </motion.button>
      </div>

      {/* Users table */}
      <motion.div initial={reducedMotion?false:{opacity:0,y:16}} animate={{ opacity: 1, y: 0 }} transition={{ delay: 0.15 }}
        className="rounded-2xl overflow-hidden"
        style={{ background: card, border: `1px solid ${border}`, boxShadow: darkMode ? '0 4px 16px rgba(0,0,0,0.2)' : '0 1px 4px rgba(0,0,0,0.06)' }}>
        <div className="px-6 py-4" style={{ borderBottom: `1px solid ${border}` }}>
          <h3 className="text-sm font-semibold" style={{ color: textPrimary }}>Usuarios del sistema</h3>
        </div>

        {/* User cards */}
        <div className="flex flex-wrap gap-2 px-4 pt-4"><input type="search" aria-label="Buscar usuarios" placeholder="Buscar nombre o correo…" value={query} onChange={e=>{setQuery(e.target.value);setPage(0)}}/>
          <select aria-label="Filtrar por rol" value={roleFilter} onChange={e=>{setRoleFilter(e.target.value);setPage(0)}}><option value="">Todos los roles</option>{Array.from(new Set(users.map(u=>u.role))).map(r=><option key={r}>{r}</option>)}</select>
          <select aria-label="Filtrar por estado" value={statusFilter} onChange={e=>{setStatusFilter(e.target.value);setPage(0)}}><option value="">Todos los estados</option><option>Activo</option><option>Inactivo</option></select></div>
        {!filtered.length&&<p className="p-4 muted">No hay usuarios que coincidan.</p>}
        {lastPage>0&&<div className="flex items-center gap-3 px-4 pt-3"><button disabled={!current} onClick={()=>setPage(current-1)}>Anterior</button><span>{current+1} / {lastPage+1}</span><button disabled={current===lastPage} onClick={()=>setPage(current+1)}>Siguiente</button></div>}
        <div className="p-4 grid grid-cols-1 sm:grid-cols-2 gap-3">
          {filtered.slice(current*12,current*12+12).map((user, i) => (
            <motion.div key={user.id}
              initial={reducedMotion?false:{opacity:0,y:12}} animate={{ opacity: 1, y: 0 }} transition={{ delay: i * 0.07 }}
              whileHover={{ y: -1 }}
              className="rounded-xl p-4 transition-all duration-200"
              style={{
                background: darkMode ? 'rgba(255,255,255,0.04)' : '#F8FAFC',
                border: `1px solid ${border}`,
              }}>
              <div className="flex items-start gap-3">
                <div className="w-10 h-10 rounded-xl flex items-center justify-center text-sm font-bold text-white flex-shrink-0"
                  style={{ background: user.role === 'Administrador' ? 'linear-gradient(135deg, #7C3AED, #2563EB)' : 'linear-gradient(135deg, #2563EB, #0EA5E9)' }}>
                  <StaffAvatar shop={shop} member={user.id} version={photoVersion} fallback={user.initials}/>
                </div>
                <div className="flex-1 min-w-0">
                  <div className="flex items-center gap-2 mb-0.5">
                    <span className="text-sm font-semibold truncate" style={{ color: textPrimary }}>{user.name}</span>
                    <span className={`w-2 h-2 rounded-full flex-shrink-0`} style={{ background: user.status === 'Activo' ? (darkMode?'#6ee7b7':'#047857') : (darkMode?'#fca5a5':'#b91c1c') }} />
                  </div>
                  {!!user.branches?.length&&<div className="text-xs mb-1" style={{color:'var(--nuvora-blue)'}}>{user.branches.join(' · ')}</div>}
                  <div className="text-xs truncate mb-2" style={{ color: textMuted }}>{user.email}</div>
                  {user.work?.phone&&<div className="text-xs mb-2" style={{color:textMuted}}>{user.work.phone}</div>}
                  <div className="flex items-center gap-2 flex-wrap">
                    <span className="px-2 py-0.5 rounded-md text-xs font-medium flex items-center gap-1"
                      style={{
                        background: user.role === 'Administrador' ? (darkMode ? 'rgba(124,58,237,0.2)' : '#F3E8FF') : (darkMode ? 'rgba(37,99,235,0.15)' : '#EFF6FF'),
                        color: user.role === 'Administrador' ? (darkMode?'#c4b5fd':'#6d28d9') : (darkMode?'#a8c6ff':'#1d4ed8'),
                      }}>
                      {user.role === 'Administrador' ? <Shield size={10} /> : <UserCog size={10} />}
                      {user.role}
                    </span>
                    <span className="px-2 py-0.5 rounded-md text-xs font-medium"
                      style={{
                        background: user.status === 'Activo' ? (darkMode ? 'rgba(16,185,129,0.15)' : '#DCFCE7') : (darkMode ? 'rgba(239,68,68,0.15)' : '#FEE2E2'),
                        color: user.status === 'Activo' ? (darkMode?'#6ee7b7':'#047857') : (darkMode?'#fca5a5':'#b91c1c'),
                      }}>
                      {user.status}
                    </span>
                  </div>
                  <div className="text-xs mt-2" style={{ color: textMuted }}>Último acceso: {user.lastLoginAt?relativeLogin(user.lastLoginAt)+' · ':''}{user.lastLogin}</div>
                </div>
                {activity&&<button type="button" data-action="view" className="row-action" aria-label={'Ver actividad de '+user.name} onClick={()=>activity(user)}><Activity size={14}/></button>}
                {toggleActive&&!user.owner&&<button type="button" data-action={user.status==='Activo'?'delete':'advance'} className="row-action" disabled={sending}
                  aria-label={(user.status==='Activo'?'Desactivar a ':'Activar a ')+user.name} onClick={()=>void changeActive(user)}><Power size={14}/></button>}
                {assign&&!user.owner&&<button type="button" data-action="edit" className="row-action" aria-label={'Asignar sucursales a '+user.name} onClick={()=>assign(user)}><Building2 size={14}/></button>}
                {recover&&!user.owner&&user.status==='Activo'&&<button type="button" className="row-action" disabled={sending}
                  aria-label={'Recuperar acceso de '+user.name} title="Enviar enlace de recuperación" onClick={()=>void sendRecovery(user)}><KeyRound size={14}/></button>}
                <motion.button whileHover={{ scale: 1.1 }} whileTap={{ scale: 0.9 }}
                  data-action="edit" aria-label={"Editar a "+user.name} onClick={() => openEdit(user)}
                  className="w-7 h-7 rounded-lg flex items-center justify-center transition-colors duration-150 flex-shrink-0">
                  <Edit2 size={13} />
                </motion.button>
              </div>
            </motion.div>
          ))}
        </div>
      </motion.div>

      {showModal&&<StaffEditor editing={editing} shop={shop} payCurrency={payCurrency} manager={manager} close={()=>setShowModal(false)} save={handleSave}/>}
      {recoveryStatus&&<p className="panel" role="status">{recoveryStatus}</p>}
      {confirmation}
    </div>
  );
}
