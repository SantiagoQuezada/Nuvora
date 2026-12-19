import './staff-editor.css'
import {documentInput} from '../../lib/documentInput'
import {useEffect,useRef,useState,type FormEvent} from 'react'
import {UserRound,Check,Copy,KeyRound,X} from 'lucide-react'
import {useConfirmation} from '../../components/useConfirmation'
import {useActionSuccess} from '../../components/ActionFeedback'
import {localDay} from '../../lib/formatting'
import type {AppUser,UserInput,UserRole} from './Users'
import {StaffWorkFields} from './StaffWorkFields'
import {cropStaffPhoto,StaffPhotoEditor,type PhotoDraft} from './StaffPhotoEditor'
import {useStaffPhoto} from './staffPhotos'
import {StaffPayFields,type PayTerms} from './StaffPayFields'

export function StaffEditor({editing,close,save,shop,payCurrency,manager=false}:{manager?:boolean;shop?:string;payCurrency?:string;editing:AppUser|null;close:()=>void;save:(form:UserInput)=>Promise<string|void>}){
  const today=localDay(new Date())
  const adultCutoff=String(Number(today.slice(0,4))-18)+today.slice(4)
  const dialog=useRef<HTMLDialogElement>(null)
  const [busy,setBusy]=useState(false),[error,setError]=useState(''),[password,setPassword]=useState(''),[email,setEmail]=useState(editing?.email??''),[copied,setCopied]=useState(false)
  const [role,setRole]=useState<UserRole>(editing?.role??'Empleado'),[status,setStatus]=useState<AppUser['status']>(editing?.status??'Activo')
  const [kind,setKind]=useState(editing?.kind??'cedula')
  const [documentNumber,setDocumentNumber]=useState(()=>documentInput(editing?.document??'',editing?.kind))
  const [photoDraft,setPhotoDraft]=useState<PhotoDraft>()
  const [removePhoto,setRemovePhoto]=useState(false)
  const [pay,setPay]=useState<PayTerms|null>()
  const [payLoading,setPayLoading]=useState(false)
  const existingPhoto=useStaffPhoto(shop,editing?.id)
  const {ask,confirmation}=useConfirmation()
  const success=useActionSuccess()
  useEffect(()=>{dialog.current?.showModal()},[])
  async function submit(event:FormEvent<HTMLFormElement>){
    event.preventDefault();if(busy||payLoading)return
    const data=new FormData(event.currentTarget),get=(key:string)=>String(data.get(key)??'').trim()
    const first=get('first'),last=get('last'),name=first+' '+last,document=get('document').replace(/[ -]/g,'').toUpperCase(),birth=get('birth')
    if(!first||!last||name.length>80||!birth||birth<'1900-01-01'||birth>today){setError('Comprueba el nombre, el apellido y la fecha de nacimiento.');return}
    if(birth>adultCutoff){setError('El usuario debe haber cumplido 18 años.');return}
    if(kind==='cedula'?!/^\d{11}$/.test(document):!/^[A-Z0-9]{5,24}$/.test(document)){
      setError(kind==='cedula'?'Escribe los 11 dígitos de la cédula dominicana.':'Escribe un pasaporte de 5 a 24 letras o números.')
      return
    }
    const normalizePhone=(key:string)=>get(key).replace(/[ ()-]/g,'').replace(/^\+1/,'')
    const work={nationality:get('nationality'),phone:normalizePhone('phone'),started_on:get('started_on'),address:get('address'),
      emergency_name:get('emergency_name'),emergency_phone:normalizePhone('emergency_phone'),shift:get('shift'),notes:get('notes')}
    if(![work.phone,work.emergency_phone].every(phone=>!phone||/^(809|829|849)\d{7}$/.test(phone))){
      setError('Los teléfonos deben tener 10 dígitos y empezar con 809, 829 o 849.')
      return
    }
    if(editing&&!await ask({title:'Editar usuario',message:'¿Guardar los cambios de '+name+'?',action:'Guardar cambios'}))return
    setBusy(true);setError('')
    try{
      const photo=photoDraft?await cropStaffPhoto(photoDraft):removePhoto?null:undefined
      const credential=await save({first,last,name,email:email.trim(),kind,document,birth,role,status,work,photo,pay})
      if(credential)setPassword(credential)
      else{close();success(editing?'Usuario actualizado correctamente.':'Usuario creado correctamente.')}
    }catch(e){setError(e instanceof Error?e.message:'No se pudo guardar el usuario.')}
    finally{setBusy(false)}
  }
  return <dialog ref={dialog} className="order-editor staff-editor" aria-labelledby="staff-heading" onCancel={e=>{e.preventDefault();if(!busy)close()}}>
    <header className="flex items-center justify-between"><h2 id="staff-heading"><UserRound size={20}/>{password?'Usuario creado':editing?'Editar usuario':'Nuevo usuario'}</h2><button type="button" aria-label="Cerrar" onClick={close} disabled={busy}><X size={17}/></button></header>
    {password?<section className="staff-form"><div className="staff-key"><KeyRound size={20}/><strong>Contraseña inicial</strong></div><p>Entrega esta contraseña a <strong>{email}</strong>. Podrás copiarla hasta que cierres esta ventana.</p>
      <input aria-label="Contraseña inicial generada" value={password} readOnly autoComplete="off" onFocus={e=>e.target.select()}/>
      <button className="secondary" onClick={async()=>{try{await navigator.clipboard.writeText(password);setCopied(true)}catch{setError('Selecciona la contraseña y cópiala manualmente.')}}}>{copied?<Check size={15}/>:<Copy size={15}/>} {copied?'Copiada':'Copiar contraseña'}</button>
      {error&&<p role="status">{error}</p>}<button className="primary" onClick={close}>Listo</button></section>
    :<form className="staff-form" onSubmit={submit}><fieldset disabled={busy} className="staff-grid">
      <h3 className="font-semibold sm:col-span-2">Datos personales y documento</h3>
      <label>Nombre<input required name="first" autoComplete="given-name" maxLength={60} defaultValue={editing?.first??editing?.name.split(' ')[0]}/></label>
      <label>Apellido<input required name="last" autoComplete="family-name" maxLength={60} defaultValue={editing?.last??editing?.name.split(' ').slice(1).join(' ')}/></label>
      <label>Tipo de documento<select value={kind} onChange={e=>{setKind(e.target.value as UserInput['kind']);setDocumentNumber('')}}><option value="cedula">Cédula</option><option value="passport">Pasaporte</option></select></label>
      <label>{kind==='cedula'?'Número de cédula':'Número de pasaporte'}<input required name="document" inputMode={kind==='cedula'?'numeric':'text'} maxLength={kind==='cedula'?13:24} value={documentNumber} onChange={e=>setDocumentNumber(documentInput(e.target.value,kind))}/></label>
      <label>Fecha de nacimiento (18 años o más)<input required type="date" name="birth" min="1900-01-01" max={adultCutoff} defaultValue={editing?.birth}/></label>
      <label>Correo electrónico<input required type="email" autoComplete="off" maxLength={254} readOnly={!!editing} value={email} onChange={e=>setEmail(e.target.value)}/></label>
      {shop&&<StaffPhotoEditor draft={photoDraft} change={setPhotoDraft} existing={existingPhoto} removed={removePhoto}
        remove={()=>{setPhotoDraft(undefined);setRemovePhoto(!!existingPhoto)}}/>}
      <StaffWorkFields work={editing?.work} nationality={kind==='passport'}/>
      {shop&&payCurrency&&<StaffPayFields shop={shop} member={editing?.id} currency={payCurrency} change={setPay} pending={setPayLoading}/>}
      <h3 className="font-semibold sm:col-span-2">Acceso al sistema</h3>
      <label>Rol<select disabled={editing?.owner} value={role} onChange={e=>setRole(e.target.value as UserRole)}>{(['Administrador','Cajero / Recepción','Empleado','Repartidor'] as const).filter(r=>!manager||r!=='Administrador').map(r=><option key={r}>{r}</option>)}</select></label>
      <label>Estado<select disabled={editing?.owner} value={status} onChange={e=>setStatus(e.target.value as AppUser['status'])}><option>Activo</option><option>Inactivo</option></select></label>
    </fieldset>
    {!editing&&<p className="staff-key"><KeyRound size={16}/> Al crear la cuenta recibirás su contraseña inicial.</p>}
    {error&&<p role="alert" className="error">{error}</p>}
    <div className="staff-footer grid grid-cols-2 gap-2"><button className="secondary" type="button" onClick={close} disabled={busy}>Cancelar</button><button data-action={editing?'edit':'create'} className="primary" disabled={busy||payLoading}>{busy?'Guardando…':editing?'Guardar cambios':'Crear usuario'}</button></div></form>}
    {confirmation}
  </dialog>
}

