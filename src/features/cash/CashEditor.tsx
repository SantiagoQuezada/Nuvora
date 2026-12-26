import {Skeleton} from '../../components/Loading'
import {useEffect,useRef,useState} from 'react'
import {Banknote,ClipboardCheck,UsersRound,X} from 'lucide-react'
import {FieldError,ManagementForm,ManagementSelect} from '../../components/ManagementForm'
import type {Role} from '../../lib/models'
import {money} from '../../lib/formatting'
import {CashRejectedError,cashAction,readCashStaff,readOpening,openingFingerprint,registerCode,shiftCode,type CashBranch,type CashStaff,type OpeningReceipt,type PendingOpening,type Register,type Shift} from './cashApi'

export type CashEdit={kind:'save';register?:Register}|{kind:'assign';register:Register}|{kind:'open';register:Register;pending?:PendingOpening}|{kind:'finish';shift:Shift}
const titles={save:'Registrar caja',assign:'Responsables autorizados',open:'Abrir turno',finish:'Finalizar turno provisionalmente'}
const read=(values:FormData,key:string)=>String(values.get(key)??'').trim()
const normalizeFund=(value:string)=>value.replace(',','.')

export function CashEditor({shop,actor,currency,role,branches,selectedBranch,edit,close,saved,onPending}:{shop:string;actor:string;currency:string;role:Role;
  branches:CashBranch[];selectedBranch?:string;edit:CashEdit;close:()=>void;saved:(receipt?:OpeningReceipt)=>void;onPending:(pending?:PendingOpening)=>void}){
  const dialog=useRef<HTMLDialogElement>(null)
  const request=useRef(edit.kind==='open'?edit.pending?.request:undefined)
  const fingerprint=useRef(edit.kind==='open'?edit.pending?.fingerprint:undefined)
  const critical=useRef(false)
  const inDoubt=useRef(edit.kind==='open'&&!!edit.pending)
  const [submitting,setSubmitting]=useState(false)
  const [staff,setStaff]=useState<CashStaff[]>()
  const [loadError,setLoadError]=useState('')
  const [attempt,setAttempt]=useState(0)
  const register='register' in edit?edit.register:undefined
  const loadPeople=edit.kind==='assign'||(edit.kind==='open'&&role==='owner')
  const title=edit.kind==='save'&&register?'Editar caja':titles[edit.kind]
  const Icon=edit.kind==='assign'?UsersRound:edit.kind==='finish'?ClipboardCheck:Banknote

  useEffect(()=>{dialog.current?.showModal()},[])
  useEffect(()=>{
    if(!loadPeople||!register)return
    let current=true
    void readCashStaff(shop,register.id).then(rows=>{if(current){setStaff(rows);setLoadError('')}})
      .catch((e:Error)=>{if(current)setLoadError(e.message)})
    return ()=>{current=false}
  },[attempt,loadPeople,register,shop])
  function dismiss(){if(!critical.current){dialog.current?.close();close()}}
  function validate(values:FormData){
    const errors:Record<string,string>={}
    if(edit.kind==='save'){
      const branch=register?.has_history?register.branch_id:read(values,'branch')
      if(!branches.some(row=>row.id===branch&&(row.active||row.id===register?.branch_id)))errors.branch='Selecciona una sucursal activa.'
      if(read(values,'name').length<2||read(values,'name').length>80)errors.name='Escribe un nombre de 2 a 80 caracteres.'
      if(read(values,'description').length>500)errors.description='Usa hasta 500 caracteres.'
    }
    if(edit.kind==='open'){
      if(!/^\d{1,12}(\.\d{1,2})?$/.test(normalizeFund(read(values,'fund'))))errors.fund='Escribe cero o un monto positivo de hasta dos decimales.'
      if(read(values,'notes').length>500)errors.notes='Usa hasta 500 caracteres.'
    }
    if(edit.kind==='finish'&&(read(values,'reason').length<3||read(values,'reason').length>300))errors.reason='Escribe un motivo de 3 a 300 caracteres.'
    return errors
  }
  async function save(values:FormData){
    if(edit.kind==='save')await cashAction(shop,'save',register?.id??null,{
      branch:register?.has_history?register.branch_id:read(values,'branch'),name:read(values,'name'),
      description:read(values,'description'),revision:register?.revision,
    })
    else if(edit.kind==='assign')await cashAction(shop,'assign',edit.register.id,{users:values.getAll('users'),revision:edit.register.revision})
    else if(edit.kind==='open'){
      request.current??=crypto.randomUUID()
      const pending={id:edit.register.id,request:request.current}
      const payload={request:pending.request,fund:normalizeFund(read(values,'fund')),notes:read(values,'notes'),responsible:read(values,'responsible')||null}
      critical.current=true
      setSubmitting(true)
      try{
        const original=await openingFingerprint(pending,actor,payload)
        if(fingerprint.current&&fingerprint.current!==original)
          throw Error('Los datos difieren de la apertura original. Revisa el responsable, el fondo y las observaciones.')
        if(edit.pending&&!fingerprint.current)throw Error('Esta apertura anterior solo se puede verificar.')
        fingerprint.current=original
        onPending({...pending,fingerprint:original})
        try{
          await cashAction(shop,'open',pending.id,payload)
        }catch(error){
          if(error instanceof CashRejectedError){
            if(inDoubt.current){
              const confirmed=await readOpening(shop,pending).catch(()=>null)
              if(confirmed&&confirmed.status!=='unknown'){onPending(undefined);saved(confirmed);return}
            }else{
              request.current=undefined
              fingerprint.current=undefined
              onPending(undefined)
            }
            throw Error((inDoubt.current?'Reintento rechazado. La operación original sigue pendiente de verificar. ':'Apertura rechazada. ')+error.message)
          }
        }
        inDoubt.current=true
        const receipt=await readOpening(shop,pending).catch(()=>null)
        if(!receipt||receipt.status==='unknown')throw Error('El resultado de la apertura sigue sin confirmar. Puedes verificarlo en Caja o reintentar con los mismos datos.')
        onPending(undefined)
        saved(receipt)
      }finally{
        critical.current=false
        setSubmitting(false)
      }
      return
    }else{
      critical.current=true
      setSubmitting(true)
      try{await cashAction(shop,'finish',edit.shift.id,{reason:read(values,'reason')})}
      finally{critical.current=false;setSubmitting(false)}
    }
    saved()
  }
  const confirm=edit.kind==='open'?{title:'Confirmar apertura',message:'Se registrará el fondo inicial y comenzará el turno de '+edit.register.name+'.',action:'Confirmar apertura',tone:'advance' as const}:
    edit.kind==='finish'?{title:'Confirmar finalización provisional',message:'El turno quedará finalizado. El registro conserva la apertura y el motivo indicado.',action:'Finalizar turno',tone:'advance' as const}:
    edit.kind==='assign'||register?{title:'Guardar cambios',message:'¿Confirmas los cambios en esta caja?',action:'Guardar cambios'}:undefined

  return <dialog className="order-editor management-dialog cash-editor" ref={dialog} aria-labelledby="cash-editor-title" onCancel={event=>{event.preventDefault();dismiss()}}>
    <header className="management-heading"><span className="management-icon"><Icon size={20}/></span>
      <div><h2 id="cash-editor-title">{title}</h2>
        {register&&<p>{registerCode(register.number)} · {register.branch_name}</p>}
        {edit.kind==='finish'&&<p>{shiftCode(edit.shift.number)} · {edit.shift.register_name}</p>}
      </div><button type="button" aria-label="Cerrar" disabled={submitting} onClick={dismiss}><X size={18}/></button>
    </header>
    {loadPeople&&!staff&&!loadError&&<Skeleton kind="form">Consultando responsables…</Skeleton>}
    {loadError&&<p className="management-alert cash-editor-status" role="alert">{loadError} <button className="secondary" onClick={()=>{setLoadError('');setAttempt(n=>n+1)}}>Reintentar</button></p>}
    {(!loadPeople||staff)&&<ManagementForm validate={validate} save={save} confirm={confirm}>{errors=>{
      const attrs=(key:string)=>({name:key,'aria-invalid':!!errors[key],'aria-describedby':errors[key]?'cash-error-'+key:undefined})
      const message=(key:string)=><FieldError id={'cash-error-'+key} message={errors[key]}/>
      return <>
        {edit.kind==='save'&&<div className="cash-form-grid">
          <label>Nombre de la caja<input {...attrs('name')} defaultValue={register?.name} maxLength={80} placeholder="Ej. Caja mostrador"/>{message('name')}</label>
          <label>Sucursal<ManagementSelect {...attrs('branch')} disabled={register?.has_history} defaultValue={register?.branch_id??selectedBranch??(branches.filter(b=>b.active).length===1?branches.find(b=>b.active)?.id:'')}>
            <option value="">Selecciona una sucursal</option>{branches.filter(row=>row.active||row.id===register?.branch_id).map(row=><option key={row.id} value={row.id}>{row.name}</option>)}
          </ManagementSelect>{message('branch')}{register?.has_history&&<small>La sucursal se conserva porque la caja tiene historial.</small>}</label>
          <label className="cash-form-wide">Descripción opcional<textarea {...attrs('description')} maxLength={500} defaultValue={register?.description??''}/>{message('description')}</label>
          <p className="muted cash-form-wide">Moneda de la caja · {register?.currency??currency}</p>
        </div>}
        {edit.kind==='assign'&&<div className="cash-checks">
          {staff?.length?staff.map(person=><label key={person.id}>
            {person.locked&&<input type="hidden" name="users" value={person.id}/>}
            <input type="checkbox" name={person.locked?undefined:'users'} value={person.id} disabled={person.locked} defaultChecked={person.assigned}/>
            <span>{person.name}{person.locked&&<small className="muted"> · Responsable de un turno abierto</small>}</span>
          </label>):
            <p className="muted">La sucursal aún no tiene cajeros activos disponibles.</p>}
        </div>}
        {edit.kind==='open'&&<div className="cash-form-grid">
          {edit.pending&&<p className="muted cash-form-wide">Vuelve a ingresar los datos de la apertura original. El reintento conserva su identificador.</p>}
          {role==='owner'&&<label>Responsable<ManagementSelect name="responsible"><option value="">Mi usuario</option>
            {staff?.filter(person=>person.assigned&&person.enabled).map(person=><option key={person.id} value={person.id}>{person.name}</option>)}
          </ManagementSelect></label>}
          <label>Fondo inicial · {edit.register.currency}<input {...attrs('fund')} defaultValue="0" inputMode="decimal" maxLength={15}/>{message('fund')}</label>
          <p className="muted cash-form-wide">El fondo inicial es efectivo para operar. No se registra como venta ni ingreso.</p>
          <label className="cash-form-wide">Observaciones opcionales<textarea {...attrs('notes')} maxLength={500}/>{message('notes')}</label>
        </div>}
        {edit.kind==='finish'&&<div className="cash-form-grid">
          <p className="muted cash-form-wide">Fondo inicial · {money(edit.shift.opening_fund,edit.shift.currency)}. Esta finalización es provisional.</p>
          <label className="cash-form-wide">Motivo de finalización<textarea {...attrs('reason')} maxLength={300} placeholder="Ej. Fin de jornada de prueba"/>{message('reason')}</label>
        </div>}
        <footer className="cash-form-footer"><button type="button" className="secondary" onClick={dismiss}>Cancelar</button>
          <button className="primary" data-action={edit.kind==='open'||edit.kind==='finish'?'advance':register?'edit':'create'}>
            {edit.kind==='open'?'Revisar apertura':edit.kind==='finish'?'Revisar finalización':'Guardar'}
          </button>
        </footer>
      </>
    }}</ManagementForm>}
  </dialog>
}
