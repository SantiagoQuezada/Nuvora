import {useState,type FormEvent} from 'react'
import {motion,MotionConfig} from 'motion/react'
import {WashingMachine,Mail,Lock,Eye,EyeOff,ArrowRight,Loader2} from 'lucide-react'
import {client} from '../../lib/supabase'
import {useActionSuccess} from '../../components/ActionFeedback'
import {useConfirmation} from '../../components/useConfirmation'
import {minimumPasswordLength,maximumPasswordBytes,passwordError} from '../../../supabase/functions/_shared/passwordPolicy'
import {signOut} from './signOut'
import './login.css'

type Mode='login'|'forgot'|'reset'
const actions={login:'Iniciar sesión',forgot:'Enviar enlace',reset:'Guardar contraseña'}
export function Auth({recovery=false,onRecovered}:{recovery?:boolean;onRecovered?:()=>void}={}){
  const success=useActionSuccess()
  const {ask,confirmation}=useConfirmation()
  const [mode,setMode]=useState<Mode>(recovery?'reset':'login')
  const [email,setEmail]=useState(()=>localStorage.getItem('nuvora.rememberedEmail')??'')
  const [remember,setRemember]=useState(Boolean(email))
  const [visible,setVisible]=useState(false)
  const [pending,setPending]=useState(false)
  const [notice,setNotice]=useState('')
  function switchMode(next:Mode){setMode(next);setNotice('');setVisible(false)}
  async function submit(e:FormEvent<HTMLFormElement>){
    e.preventDefault()
    if(pending)return
    const form=new FormData(e.currentTarget)
    const password=String(form.get('password')??'')
    if(mode==='reset'){
      const validation=passwordError(password)
      if(validation){setNotice(validation);return}
      if(password!==form.get('confirmation')){setNotice('Las contraseñas no coinciden.');return}
    }
    setPending(true);setNotice('')
    try{
      const auth=client().auth,address=email.trim()
      if(mode==='login'){
        if(remember)localStorage.setItem('nuvora.rememberedEmail',address)
        else localStorage.removeItem('nuvora.rememberedEmail')
        const {error}=await auth.signInWithPassword({email:address,password})
        if(error?.code==='email_not_confirmed'){setNotice('Pide al administrador general que revise el acceso de tu cuenta.');return}
        if(error?.status===429){setNotice('Demasiados intentos. Espera unos minutos antes de volver a iniciar sesión.');return}
        if(error)throw error
      }else if(mode==='reset'){
        if(!await ask({title:'Actualizar contraseña',message:'¿Guardar la nueva contraseña de tu cuenta?',action:'Guardar contraseña'}))return
        const {error}=await auth.updateUser({password})
        if(error?.code==='reauthentication_needed'){setNotice('Solicita un nuevo enlace de recuperación para confirmar tu identidad.');return}
        if(error)throw error
        onRecovered?.()
        success('Contraseña actualizada correctamente.')
      }else{
        const {error}=await auth.resetPasswordForEmail(address,{redirectTo:location.origin+'/recuperar'})
        if(error)throw error
        success('Solicitud enviada. Revisa tu bandeja de entrada y el correo no deseado.')
      }
    }catch{setNotice(mode==='login'?'No se pudo iniciar sesión. Comprueba el correo y la contraseña.':'No se pudo completar la solicitud. Revisa los datos y vuelve a intentarlo.')}
    finally{setPending(false)}
  }

  return (<MotionConfig reducedMotion="user">
    <div className="min-h-screen flex items-center justify-center relative overflow-hidden" style={{
      background: 'linear-gradient(135deg, #0F172A 0%, #1E293B 40%, #0F172A 100%)',
    }}>
      {/* Animated background elements */}
      <div className="absolute inset-0 overflow-hidden pointer-events-none">
        <motion.div
          animate={{ x: [0, 30, 0], y: [0, -20, 0], rotate: [0, 5, 0] }}
          transition={{ duration: 12, repeat: Infinity, ease: 'easeInOut' }}
          className="absolute top-1/4 -left-20 w-80 h-80 rounded-full opacity-10"
          style={{ background: 'radial-gradient(circle, #2563EB, transparent)' }}
        />
        <motion.div
          animate={{ x: [0, -20, 0], y: [0, 30, 0], rotate: [0, -5, 0] }}
          transition={{ duration: 15, repeat: Infinity, ease: 'easeInOut' }}
          className="absolute bottom-1/4 -right-20 w-96 h-96 rounded-full opacity-10"
          style={{ background: 'radial-gradient(circle, #7C3AED, transparent)' }}
        />
        <motion.div
          animate={{ scale: [1, 1.1, 1], opacity: [0.05, 0.1, 0.05] }}
          transition={{ duration: 8, repeat: Infinity, ease: 'easeInOut' }}
          className="absolute top-1/2 left-1/2 -translate-x-1/2 -translate-y-1/2 w-[600px] h-[600px] rounded-full"
          style={{ background: 'radial-gradient(circle, #2563EB, transparent)' }}
        />
        {/* Grid pattern */}
        <div className="absolute inset-0" style={{
          backgroundImage: `radial-gradient(rgba(255,255,255,0.03) 1px, transparent 1px)`,
          backgroundSize: '40px 40px',
        }} />
      </div>

      {/* Card */}
      <motion.div
        initial={{ opacity: 0, y: 24, scale: 0.97 }}
        animate={{ opacity: 1, y: 0, scale: 1 }}
        transition={{ duration: 0.5, ease: [0.16, 1, 0.3, 1] }}
        className="relative z-10 w-full mx-4"
        style={{ maxWidth: '420px' }}
      >
        <div className="rounded-2xl overflow-hidden" style={{
          background: 'rgba(30, 41, 59, 0.8)',
          backdropFilter: 'blur(24px)',
          border: '1px solid rgba(255,255,255,0.08)',
          boxShadow: '0 32px 64px rgba(0,0,0,0.4), 0 0 0 1px rgba(255,255,255,0.04)',
        }}>
          {/* Header */}
          <div className="px-8 pt-8 pb-6 text-center" style={{ borderBottom: '1px solid rgba(255,255,255,0.06)' }}>
            <motion.div
              initial={{ scale: 0.5, opacity: 0 }}
              animate={{ scale: 1, opacity: 1 }}
              transition={{ delay: 0.15, duration: 0.4, type: 'spring', stiffness: 200 }}
              className="w-16 h-16 rounded-2xl flex items-center justify-center mx-auto mb-4"
              style={{ background: 'linear-gradient(135deg, #2563EB, #1D4ED8)', boxShadow: '0 8px 24px rgba(37,99,235,0.4)' }}
            >
              <WashingMachine size={28} color="white" />
            </motion.div>
            <motion.div initial={{ opacity: 0, y: 8 }} animate={{ opacity: 1, y: 0 }} transition={{ delay: 0.2 }}>
              <h1 className="text-xl font-semibold text-white mb-1">Nuvora</h1>
              <p className="text-sm" style={{ color: '#64748B' }}>Sistema de Gestión de Lavandería</p>
            </motion.div>
          </div>

          <form key={mode} onSubmit={submit} className="login-form">
            {mode!=='login'&&<h2>{actions[mode]}</h2>}
            {mode!=='reset'&&<label>Correo electrónico<span><Mail size={16}/><input type="email" autoComplete="email" placeholder="correo@empresa.com" required value={email} onChange={e=>setEmail(e.target.value)}/></span></label>}
            {mode!=='forgot'&&<label>{mode==='reset'?'Nueva contraseña':'Contraseña'}<span><Lock size={16}/><input name="password" required type={visible?'text':'password'} minLength={mode==='reset'?minimumPasswordLength:undefined} maxLength={mode==='reset'?maximumPasswordBytes:128} autoComplete={mode==='login'?'current-password':'new-password'} placeholder="••••••••"/>
              <button type="button" aria-label={visible?'Ocultar contraseña':'Mostrar contraseña'} onClick={()=>setVisible(!visible)}>{visible?<EyeOff size={16}/>:<Eye size={16}/>}</button></span></label>}
            {mode==='reset'&&<label>Repetir contraseña<span><Lock size={16}/><input name="confirmation" required type={visible?'text':'password'} minLength={minimumPasswordLength} maxLength={maximumPasswordBytes} autoComplete="new-password"/></span></label>}
            {mode==='login'&&<div className="login-options"><label><input type="checkbox" checked={remember} onChange={e=>{setRemember(e.target.checked);if(!e.target.checked)localStorage.removeItem('nuvora.rememberedEmail')}}/> Recordar correo</label>
              <button type="button" onClick={()=>switchMode('forgot')}>¿Olvidé mi contraseña?</button></div>}
            {notice&&<p role="status">{notice}</p>}
            <button data-action={mode==='reset'?'edit':undefined} disabled={pending} className="login-submit">{actions[mode]} {pending?<Loader2 size={16} className="animate-spin"/>:<ArrowRight size={16}/>}</button>
          </form>
          {confirmation}
          {mode==='login'&&new URLSearchParams(location.search).get('desde')==='demo'&&<div className="px-8 pb-4 text-xs text-slate-300"><p>Estás en el acceso a tu lavandería.</p><a className="text-blue-300 underline" href="/vista-ventas">Volver a la demostración con datos de prueba</a></div>}
          {mode==='forgot'&&<div className="login-links"><button onClick={()=>switchMode('login')}>Volver al inicio de sesión</button></div>}
          {mode==='reset'&&<div className="login-links"><button disabled={pending} onClick={()=>void signOut().catch(()=>setNotice('No se pudo cerrar la sesión. Vuelve a intentarlo.'))}>Volver al inicio de sesión</button></div>}
        </div>
      </motion.div>
    </div></MotionConfig>
  )
}

