import {useEffect,useMemo,useRef,useState,type FormEvent,type ReactNode} from 'react'
import {FileText,ReceiptText,X} from 'lucide-react'
import {ManagementSelect} from '../../components/ManagementForm'
import {money} from '../../lib/formatting'
import {client} from '../../lib/supabase'
import {PaymentTurn,usePaymentTurn} from '../billing/PaymentTurn'
import {billingCents} from '../billing/billingAmounts'
import {expenseCommand,expenseDay,expenseNumber,expenseRead,expenseTime,expenseStates,type Category,type ExpenseDetail,type ExpenseRow,type MoneyOperation} from './expenseApi'

export function ExpenseDialog({title,subtitle,children,close,busy=false}:{title:string;subtitle?:string;children:ReactNode;close:()=>void;busy?:boolean}){
  const dialog=useRef<HTMLDialogElement>(null)
  useEffect(()=>{const node=dialog.current;node?.showModal();return ()=>node?.close()},[])
  return <dialog className="management-dialog order-editor expense-dialog" ref={dialog} aria-label={title}
    onCancel={event=>{event.preventDefault();if(!busy)close()}}>
    <header className="management-heading">
      <span className="management-icon"><ReceiptText size={20}/></span>
      <div><h2>{title}</h2>{subtitle&&<p>{subtitle}</p>}</div>
      <button type="button" disabled={busy} aria-label="Cerrar" onClick={close}><X size={18}/></button>
    </header>
    {children}
  </dialog>
}

const formText=(f:FormData,name:string)=>String(f.get(name)??'').trim()
const fiscalAmount=(f:FormData)=>formText(f,'amount').replace(',','.')
export function ExpenseEditor({expense,categories,currency,write,save,close}:{expense?:ExpenseDetail;
  categories:Category[];currency:string;write:(payload:Record<string,unknown>)=>Promise<string>;save:(id:string)=>void;close:()=>void}){
  const [busy,setBusy]=useState(false),[error,setError]=useState('')
  async function submit(event:FormEvent<HTMLFormElement>){
    event.preventDefault()
    const f=new FormData(event.currentTarget),amount=fiscalAmount(f)
    setError('')
    if(!/^\d{1,10}(\.\d{1,2})?$/.test(amount)||billingCents(amount)<=0){setError('Indica un importe positivo de hasta dos decimales.');return}
    if(formText(f,'due_on')&&formText(f,'due_on')<formText(f,'spent_on')){setError('El vencimiento debe ser igual o posterior a la fecha del gasto.');return}
    setBusy(true)
    try{
      const id=await write({
        id:expense?.id,revision:expense?.revision,category_id:formText(f,'category'),concept:formText(f,'concept'),
        description:formText(f,'description'),provider:formText(f,'provider'),amount:(billingCents(amount)/100).toFixed(2),spent_on:formText(f,'spent_on'),
        due_on:formText(f,'due_on')||null,reference:formText(f,'reference'),notes:formText(f,'notes'),
      })
      save(id)
    }catch(e){setError((e as Error).message)}finally{setBusy(false)}
  }
  return <ExpenseDialog title={expense?'Editar gasto':'Nuevo gasto'} subtitle={expense?expenseNumber(expense.number):currency} busy={busy} close={close}>
    <form onSubmit={submit} className="expense-form">
      {expense?.state==='approved'&&<p className="expense-note">Cambiar el importe, los datos del comprobante o la clasificación devolverá este gasto a aprobación.</p>}
      <fieldset className="expense-fields" disabled={busy}>
        <label>Concepto<input name="concept" required minLength={3} maxLength={180} defaultValue={expense?.concept} autoFocus/></label>
        <label>Categoría<ManagementSelect name="category" required defaultValue={expense?.category_id??''}>
          <option value="">Selecciona una categoría</option>{categories.filter(c=>c.active).map(c=><option key={c.id} value={c.id}>{c.name}</option>)}
        </ManagementSelect></label>
        <label className="expense-wide">Descripción<textarea name="description" maxLength={180} defaultValue={expense?.description}/></label>
        <label>Proveedor o beneficiario<input name="provider" maxLength={160} defaultValue={expense?.provider??''}/></label>
        <label>Importe · {currency}<input name="amount" required inputMode="decimal" maxLength={13} defaultValue={expense?.amount.toFixed(2)}/></label>
        <label>Fecha del gasto<input name="spent_on" type="date" max={expenseDay()} required defaultValue={expense?.spent_on??expenseDay()}/></label>
        <label>Vencimiento<input name="due_on" type="date" defaultValue={expense?.due_on??''}/></label>
        <label className="expense-wide">Referencia documental<input name="reference" maxLength={120} defaultValue={expense?.reference??''}/></label>
        <label className="expense-wide">Observaciones<textarea name="notes" maxLength={600} defaultValue={expense?.notes??''}/></label>
      </fieldset>
      {error&&<p className="management-alert" role="alert">{error}</p>}
      <footer><button className="secondary" type="button" disabled={busy} onClick={close}>Cancelar</button>
        <button className="primary" data-action={expense?'edit':'create'} disabled={busy}>{expense?'Guardar cambios':'Guardar borrador'}</button></footer>
    </form>
  </ExpenseDialog>
}

export const moneyLabels:Record<MoneyOperation,string>={pay:'Registrar pago',void:'Anular gasto',correct:'Corregir desembolso',recover:'Registrar recuperación'}
const prompts:Record<MoneyOperation,string>={
  pay:'Registra el desembolso completo en el turno seleccionado.',
  void:'La anulación administrativa quedará en el historial.',
  correct:'Usa esta opción únicamente cuando el desembolso registrado nunca ocurrió. La corrección se vinculará al movimiento original.',
  recover:'Usa esta opción para dinero efectivamente recuperado. Registra el medio y el turno que lo recibió.',
}
export function ExpenseMoneyDialog({shop,expense,operation,save,close}:{shop:string;expense:ExpenseDetail;operation:MoneyOperation;
  save:(payload:Record<string,unknown>)=>Promise<void>;close:()=>void}){
  const [busy,setBusy]=useState(false),[error,setError]=useState(''),[review,setReview]=useState<Record<string,unknown>>()
  const [method,setMethod]=useState('')
  const api=useMemo(()=> <T,>(_command:string,payload:Record<string,unknown>)=>expenseRead<T>(shop,expense.branch_id,'turns',payload),[shop,expense.branch_id])
  const needsTurn=operation==='pay'||operation==='recover'
  const turn=usePaymentTurn(api,expense.currency,needsTurn)
  const original=expense.disbursements.find(d=>d.kind==='payment')
  const remaining=expense.amount-expense.disbursements.filter(d=>d.kind==='recovery').reduce((total,d)=>total+d.amount,0)
  const selectedMethod=turn.options?.methods?.find(row=>row.code===method)
  async function submit(event:FormEvent<HTMLFormElement>){
    event.preventDefault()
    if(busy)return
    setError('')
    if(!review){
      const f=new FormData(event.currentTarget), amount=fiscalAmount(f),reason=formText(f,'reason')
      if(operation==='recover'&&(!/^\d{1,10}(\.\d{1,2})?$/.test(amount)||billingCents(amount)<=0||billingCents(amount)>Math.round(remaining*100))){
        setError('Indica un importe positivo que no supere el saldo por recuperar.');return
      }
      if(needsTurn&&(!method||!turn.turn)){setError('Selecciona un método y un turno autorizado.');return}
      if(operation!=='pay'&&reason.length<3){setError('Indica un motivo de al menos tres caracteres.');return}
      setReview({id:expense.id,revision:expense.revision,reason,method,reference:formText(f,'reference'),
        amount:operation==='recover'?(billingCents(amount)/100).toFixed(2):expense.amount.toFixed(2),shift:turn.turn?.id??null,
        never_disbursed:f.get('never_disbursed')==='on'})
      return
    }
    setBusy(true)
    try{await save(review)}catch(e){setError((e as Error).message)}finally{setBusy(false)}
  }
  return <ExpenseDialog title={moneyLabels[operation]} subtitle={expenseNumber(expense.number)+' · '+expense.branch} busy={busy} close={close}>
    <form className="expense-form" onSubmit={submit}>
      <p className="expense-note">{prompts[operation]}</p>
      <fieldset className="expense-fields" disabled={!!review||busy} hidden={!!review}>
        {needsTurn&&<><div className="expense-wide"><PaymentTurn state={turn}/></div>
          <label>Medio de pago<ManagementSelect required value={method} onChange={event=>setMethod(event.target.value)}>
            <option value="">Selecciona un método</option>{turn.options?.methods?.map(item=><option value={item.code} key={item.code}>{item.name}</option>)}
          </ManagementSelect></label>
          <label>Referencia del {operation==='pay'?'pago':'reintegro'}<input name="reference" maxLength={120} required={selectedMethod?.requires_reference}/></label></>}
        {operation==='recover'&&<label>Importe · Máximo {money(remaining,expense.currency)}<input name="amount" required inputMode="decimal" maxLength={13}/></label>}
        {operation==='correct'&&<label className="expense-wide expense-check"><input name="never_disbursed" required type="checkbox"/> Confirmo que el desembolso nunca ocurrió</label>}
        {operation!=='pay'&&<label className="expense-wide">Motivo<textarea name="reason" required minLength={3} maxLength={500}/></label>}
      </fieldset>
      {review&&<dl className="expense-review">
        <div><dt>Importe</dt><dd>{money(Number(review.amount),expense.currency)}</dd></div>
        {(turn.turn||operation==='correct')&&<div><dt>Caja y turno</dt><dd>{turn.turn?turn.turn.register+' · TUR-'+String(turn.turn.number).padStart(5,'0'):
          original?.register+' · TUR-'+String(original?.turn??0).padStart(5,'0')}</dd></div>}
        {selectedMethod&&<div><dt>Método</dt><dd>{selectedMethod.name}</dd></div>}
        {!!review.reason&&<div><dt>Motivo</dt><dd>{String(review.reason)}</dd></div>}
      </dl>}
      {error&&<p className="management-alert" role="alert">{error}</p>}
      <footer><button type="button" className="secondary" onClick={close} disabled={busy}>Cerrar</button>
        {review&&!error&&<button type="button" className="secondary" disabled={busy} onClick={()=>setReview(undefined)}>Editar</button>}
        {review&&error&&<button type="button" className="secondary" disabled={busy} onClick={()=>setReview(undefined)}>Volver a editar</button>}
        <button className="primary" disabled={busy||(!review&&needsTurn&&(!turn.ready||!turn.turn))} data-action={operation==='pay'?'payment':'delete'}>
          {busy?'Procesando…':review?'Confirmar operación':'Revisar operación'}</button>
      </footer>
    </form>
  </ExpenseDialog>
}

export function ExpenseDecision({row,operation,save,close}:{row:ExpenseRow;operation:'reject'|'review_historical';
  save:(payload:Record<string,unknown>)=>Promise<void>;close:()=>void}){
  const [busy,setBusy]=useState(false),[error,setError]=useState('')
  const isReview=operation==='review_historical'
  async function submit(event:FormEvent<HTMLFormElement>){
    event.preventDefault()
    const f=new FormData(event.currentTarget)
    setBusy(true);setError('')
    try{await save({reason:formText(f,'reason'),confirmed_unpaid:f.get('confirmed_unpaid')==='on'})}
    catch(e){setError((e as Error).message)}finally{setBusy(false)}
  }
  return <ExpenseDialog title={isReview?'Revisar gasto histórico':'Rechazar solicitud'} subtitle={expenseNumber(row.number)} close={close} busy={busy}>
    <form className="expense-form" onSubmit={submit}>
      {isReview&&<p className="expense-note">Verifica el comprobante original antes de volver a solicitar la aprobación de este gasto.</p>}
      <label>Motivo<textarea name="reason" minLength={3} maxLength={500} required/></label>
      {isReview&&<label className="expense-check"><input type="checkbox" name="confirmed_unpaid" required/> Confirmo que el gasto nunca se pagó</label>}
      {error&&<p className="management-alert" role="alert">{error}</p>}
      <footer><button type="button" className="secondary" disabled={busy} onClick={close}>Cancelar</button>
        <button className="primary" disabled={busy} data-action={isReview?'edit':'delete'}>{isReview?'Enviar a aprobación':'Confirmar rechazo'}</button></footer>
    </form>
  </ExpenseDialog>
}

// Give immediate feedback before reserving the upload.
const fileSignatures:Record<string,number[]>={'application/pdf':[37,80,68,70,45],'image/jpeg':[255,216,255],'image/png':[137,80,78,71,13,10,26,10]}
const verbs:Record<string,string>={create:'Creado',edit:'Editado',submit:'Enviado a aprobación',revise:'Devuelto a borrador',approve:'Aprobado',reject:'Rechazado',
  pay:'Pagado',void:'Anulado',correct:'Desembolso corregido',recover:'Dinero recuperado',review_historical:'Histórico revisado',
  recurrence_generate:'Generado por recurrencia',attachment_reserved:'Comprobante reservado',attachment_uploaded:'Comprobante adjuntado'}
const auditFields={concept:'Concepto',description:'Descripción',amount:'Importe',category:'Categoría',provider:'Beneficiario',
  spent_on:'Fecha del gasto',due_on:'Vencimiento',reference:'Referencia documental'}

export function ExpenseDetails({shop,expense,close,changed,readOnly=false}:{shop:string;expense:ExpenseDetail;close:()=>void;changed:()=>void;readOnly?:boolean}){
  const [busy,setBusy]=useState(false),[error,setError]=useState('')
  async function upload(file:File){
    setBusy(true);setError('')
    try{
      const signature=fileSignatures[file.type],begin=new Uint8Array(await file.slice(0,8).arrayBuffer())
      if(!signature||file.size>10485760||!signature.every((value,i)=>begin[i]===value))throw Error('Selecciona un PDF, JPG o PNG válido de hasta 10 MB.')
      const digest=await crypto.subtle.digest('SHA-256',await file.arrayBuffer())
      const fingerprint=Array.from(new Uint8Array(digest),byte=>byte.toString(16).padStart(2,'0')).join('')
      const path=await expenseCommand(shop,expense.branch_id,'attachment',{id:expense.id,name:file.name,mime:file.type,size:file.size,fingerprint})
      const {error}=await client().functions.invoke('expense-evidence',{
        body:file,headers:{'Content-Type':file.type,'x-evidence-path':path,'x-evidence-size':String(file.size),'x-evidence-sha256':fingerprint},
      })
      if(error)throw Error('No se pudo adjuntar el comprobante. Comprueba sus datos y permisos.')
      changed()
    }catch(e){setError((e as Error).message)}finally{setBusy(false)}
  }
  async function download(path:string,name:string){
    setError('')
    const {data,error}=await client().storage.from('expense-evidence').createSignedUrl(path,60,{download:name})
    if(error||!data?.signedUrl){setError('No se pudo obtener el comprobante.');return}
    const link=document.createElement('a')
    link.href=data.signedUrl
    link.rel='noopener'
    link.click()
  }
  const fields=[['Concepto',expense.concept],['Descripción',expense.description],['Categoría',expense.category],['Sucursal',expense.branch],
    ['Beneficiario',expense.provider],['Referencia',expense.reference],['Fecha del gasto',expense.spent_on],['Vencimiento',expense.due_on],
    ['Registró',expense.creator],['Aprobó',expense.approver],['Pagó',expense.payer],['Observaciones',expense.notes]]
  return <ExpenseDialog title={expenseNumber(expense.number)} subtitle={expenseStates[expense.state]+' · '+money(expense.amount,expense.currency)} close={close} busy={busy}>
    <div className="expense-form">
      {expense.state==='historical'&&<p className="expense-note">Registro anterior a la integración. Su pago no está verificado.</p>}
      <dl className="expense-review">{fields.filter(([,value])=>value).map(([label,value])=><div key={label}><dt>{label}</dt><dd>{value}</dd></div>)}</dl>
      <section className="expense-detail-section"><h3>Comprobantes</h3>
        {expense.files.length?expense.files.map(file=><button type="button" className="secondary expense-file" key={file.id}
          onClick={()=>void download(file.path,file.name)}><FileText size={16}/>{file.name}</button>):<p className="muted">Sin comprobantes adjuntos.</p>}
        {!readOnly&&['draft','pending'].includes(expense.state)&&<label>Adjuntar PDF, JPG o PNG<input disabled={busy} type="file" accept=".pdf,.jpeg,.jpg,.png" onChange={event=>{
          const file=event.currentTarget.files?.[0]
          if(file)void upload(file)
          event.currentTarget.value=''
        }}/></label>}
      </section>
      {!!expense.disbursements.length&&<section className="expense-detail-section"><h3>Desembolsos y correcciones</h3>
        {expense.disbursements.map(d=><article key={d.id}><strong>{d.kind==='payment'?'Pago':d.kind==='recovery'?'Recuperación real':'Corrección administrativa'} · {money(d.amount,d.currency)}</strong>
          <p>{d.method_name} · {d.register} · TUR-{String(d.turn).padStart(5,'0')}</p><small>{d.actor_name} · {expenseTime.format(new Date(d.occurred_at))}</small>
          {d.reference&&<p>Referencia {d.reference}</p>}<p>{d.reason}</p></article>)}</section>}
      {!!expense.events.length&&<section className="expense-detail-section"><h3>Actividad</h3>
        {expense.events.map(e=><article key={e.id}><strong>{verbs[e.details.operation]??'Actualizado'}</strong>
          <small>{e.actor} · {expenseTime.format(new Date(e.occurred_at))}</small>{e.details.reason&&<p>{e.details.reason}</p>}
          {e.details.before&&e.details.after&&<details><summary>Ver valores modificados</summary>
            {Object.entries(auditFields).filter(([field])=>Object.hasOwn(e.details.after??{},field)).map(([field,label])=>
              <p key={field}><strong>{label}</strong> {e.details.before?.[field]??'Sin dato'} → {e.details.after?.[field]??'Sin dato'}</p>)}
          </details>}</article>)}</section>}
      {error&&<p className="management-alert" role="alert">{error}</p>}
      <footer><button type="button" className="secondary" disabled={busy} onClick={close}>Cerrar</button></footer>
    </div>
  </ExpenseDialog>
}
