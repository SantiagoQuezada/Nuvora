import {Skeleton} from '../../components/Loading'
import {RotateCcw} from 'lucide-react'
import {useEffect,useRef,useState,type FormEvent} from 'react'
import {money} from '../../lib/formatting'
import {BillingError,type BillingApi} from './billingApi'
import {PaymentTurn,usePaymentTurn} from './PaymentTurn'
import {billingCents} from './billingAmounts'
import {cashRequestFingerprint} from '../cash/cashRequest'
import type {PendingCorrection} from './useCorrectionRecovery'
import {shiftCode} from '../cash/cashApi'

export type CorrectionTarget =
  | {kind:'credit'; invoice:string; label:string; currency:string}
  | {kind:'payment'; payment:string; label:string; currency:string}
type Options={choices:{id:string;name:string;available:number}[];canVoid?:boolean}
type Operation='credit_batch'|'refund_item'|'void_payment'
type Action={command:Operation;payload:Record<string,unknown>;method?:string;turn?:string}

const labels:Record<Operation,string>={
  credit_batch:'Emitir nota de crédito',
  refund_item:'Registrar devolución',
  void_payment:'Anular cobro',
}

export function CorrectionDialog({target,api,branch,recovery,record,resolved,close,done}:{
  target:CorrectionTarget;api:BillingApi;branch:string;recovery?:PendingCorrection;
  record:(attempt:PendingCorrection)=>void;resolved:(key:string)=>void;
  close:(refresh:boolean)=>void;done:(message:string,doc?:{kind:'credit'|'refund';id:string})=>void
}){
  const dialog=useRef<HTMLDialogElement>(null)
  const pending=useRef(false)
  const unknown=useRef(!!recovery)
  const [options,setOptions]=useState<Options>()
  const [operation,setOperation]=useState<Operation>(recovery?.command??(target.kind==='credit'?'credit_batch':'refund_item'))
  const [line,setLine]=useState('')
  const [refundMethod,setRefundMethod]=useState('')
  const turn=usePaymentTurn(api,target.currency,operation==='refund_item')
  const [amount,setAmount]=useState('')
  const [creditLines,setCreditLines]=useState<Record<string,string>>({})
  const [reason,setReason]=useState('')
  const [reference,setReference]=useState('')
  const [review,setReview]=useState<Action>()
  const [busy,setBusy]=useState(false)
  const [error,setError]=useState('')
  const params=target.kind==='credit'?{invoice:target.invoice}:{payment:target.payment}

  useEffect(()=>{
    const node=dialog.current
    node?.showModal()
    return ()=>node?.close()
  },[])
  useEffect(()=>{
    let current=true
    const credit=target.kind==='credit'
    api<Options>(credit?'credit_options':'payment_options',credit?{invoice:target.invoice}:{payment:target.payment})
      .then(data=>{
        if(!current)return
        setOptions(data)
        setLine(data.choices[0]?.id??'')
        if(!recovery&&!credit&&data.canVoid&&!data.choices.length)setOperation('void_payment')
      })
      .catch(e=>{if(current)setError(e.message)})
    return ()=>{current=false}
  },[api,target,recovery])

  const choice=options?.choices.find(item=>item.id===line)
  const usesAmount=operation!=='void_payment'
  const value=amount.trim().replace(',','.')
  const amountValid=/^\d{1,12}(\.\d{1,2})?$/.test(value)&&Number(value)>0&&Number(value)<=(choice?.available??0)
  const selected=Object.entries(creditLines)
  const creditTotal=selected.reduce((total,[,entry])=>total+billingCents(entry),0)
  const creditValid=selected.length>0&&selected.every(([id,entry])=>{
    const max=options?.choices.find(item=>item.id===id)?.available??0
    const cents=billingCents(entry)
    return cents>0&&cents<=Math.round(max*100)
  })
  const valid=!!options&&reason.trim().length>=3
    &&(usesAmount?(operation==='credit_batch'?creditValid:amountValid):!!options.canVoid)&&(operation!=='refund_item'||!!reference.trim()&&turn.ready)

  function dismiss(){
    if(pending.current)return
    dialog.current?.close()
    close(unknown.current)
  }

  async function submit(event:FormEvent){
    event.preventDefault()
    if(pending.current)return
    if(!review){
      if(!valid)return
      const payload={...params,reason:reason.trim(),key:recovery?.key??crypto.randomUUID(),
        ...(operation==='refund_item'?{line,amount:(billingCents(value)/100).toFixed(2),reference:reference.trim(),
          refund_method:refundMethod||null,cash_shift:turn.turn?.id??null}:{}),
        ...(operation==='credit_batch'?{lines:selected.map(([id,entry])=>({line:id,amount:(billingCents(entry)/100).toFixed(2)}))}:{})}
      setReview({command:operation,payload,method:turn.options?.methods?.find(method=>method.code===refundMethod)?.name??choice?.name,
        turn:turn.turn&&[turn.turn.register,shiftCode(turn.turn.number),turn.turn.branch,turn.turn.currency].join(' · ')})
      setError('')
      return
    }
    pending.current=true
    setBusy(true)
    setError('')
    const action=review
    const key=String(action.payload.key)
    const wasUnknown=unknown.current
    let sent=false
    try{
      if(target.kind==='payment'&&action.command!=='credit_batch'){
        const fingerprint=await cashRequestFingerprint({branch,command:action.command,payload:action.payload})
        if(recovery&&recovery.fingerprint!==fingerprint)throw Error('Reingresa el mismo medio, importe, turno y motivo de la solicitud original.')
        record({key,fingerprint,branch,payment:target.payment,currency:target.currency,command:action.command})
      }
      sent=true
      unknown.current=true
      const id=await api<string|boolean>(action.command,action.payload)
      if(target.kind==='payment')resolved(key)
      done(action.command==='credit_batch'?'Nota de crédito emitida.':action.command==='refund_item'?'Devolución registrada.':'Cobro anulado.',
        typeof id==='string'?{kind:action.command==='credit_batch'?'credit':'refund',id}:undefined)
    }catch(e){
      if(sent&&!wasUnknown&&e instanceof BillingError&&e.kind!=='unknown'){
        unknown.current=false
        if(target.kind==='payment')resolved(key)
        setReview(undefined)
      }else if(!sent)setReview(undefined)
      setError(e instanceof Error?e.message:'No se pudo confirmar la operación.')
    }finally{
      pending.current=false
      setBusy(false)
    }
  }

  return <dialog ref={dialog} className="order-editor bill-dialog billing-workflow-dialog billing-correction-dialog" aria-labelledby="correction-title"
    onCancel={e=>{e.preventDefault();dismiss()}}>
    <header className="billing-dialog-title"><span className="billing-icon"><RotateCcw size={20}/></span><div><h2 id="correction-title">{target.kind==='credit'?'Nota de crédito':'Corregir cobro'}</h2>
    <p>{target.label}</p></div></header>
    {!options&&!error&&<Skeleton kind="form">Consultando importes disponibles…</Skeleton>}
    {options&&!options.choices.length&&!options.canVoid&&<p>Este documento no tiene movimientos disponibles para corregir.</p>}
    <form onSubmit={submit}>
      {recovery&&!review&&<p role="status">Reingresa los datos originales para reintentar esta solicitud.</p>}
      {options&&(options.choices.length>0||options.canVoid)&&<fieldset className="bill-fields" disabled={!!review} hidden={!!review}>
        {target.kind==='payment'&&<label>Acción<select value={operation} disabled={!!recovery} onChange={e=>{setOperation(e.target.value as Operation);setAmount('')}}>
          {options.choices.length>0&&<option value="refund_item">Registrar devolución</option>}
          {options.canVoid&&<option value="void_payment">Anular cobro</option>}
        </select></label>}
        {operation==='credit_batch'&&options.choices.map(item=>{
          const chosen=Object.hasOwn(creditLines,item.id)
          const change=(entry:string)=>setCreditLines(previous=>({...previous,[item.id]:entry}))
          return <div key={item.id} className="billing-allocation-row">
            <label className="billing-allocation-choice"><input type="checkbox" checked={chosen} onChange={event=>{
              if(event.target.checked)change(item.available.toFixed(2))
              else setCreditLines(previous=>Object.fromEntries(Object.entries(previous).filter(([id])=>id!==item.id)))
            }}/>{item.name}</label><span>Disponible {money(item.available,target.currency)}</span>
            {chosen&&<label>Importe para {item.name}<input inputMode="decimal" maxLength={15} value={creditLines[item.id]} onChange={e=>change(e.target.value)}
              aria-invalid={!(billingCents(creditLines[item.id])>0&&billingCents(creditLines[item.id])<=Math.round(item.available*100))}/></label>}
          </div>
        })}
        {operation==='void_payment'&&<p className="billing-hint">Usa la anulación para corregir un cobro que no ocurrió. Para dinero que ya devolviste, registra una devolución.</p>}
        {operation==='refund_item'&&<>
          <PaymentTurn state={turn} disabled={busy||!!review}/>
          {turn.options?.enabled&&<label>Medio de devolución<select value={refundMethod} onChange={e=>setRefundMethod(e.target.value)}>
            <option value="">Mismo medio del cobro</option>
            {turn.options.methods?.map(method=><option key={method.code} value={method.code}>{method.name}</option>)}
          </select></label>}
          <label>{target.kind==='credit'?'Concepto de la factura':'Método original'}<select value={line} onChange={e=>{setLine(e.target.value);setAmount('')}}>
            {options.choices.map(item=><option key={item.id} value={item.id}>{item.name} · {money(item.available,target.currency)}</option>)}
          </select></label>
          {choice&&<p className="bill-total">Importe disponible <strong>{money(choice.available,target.currency)}</strong></p>}
          <label>Importe<input required inputMode="decimal" maxLength={15} value={amount} onChange={e=>setAmount(e.target.value)}/></label>
          {amount&&Number(value)>(choice?.available??0)&&<p className="billing-field-error" role="alert">El importe supera el saldo disponible.</p>}
        </>}
        <label>Motivo<textarea required minLength={3} maxLength={500} value={reason} onChange={e=>setReason(e.target.value)}/></label>
        {operation==='refund_item'&&<label>Referencia de la devolución<input required maxLength={60} value={reference} onChange={e=>setReference(e.target.value)}/></label>}
      </fieldset>}
      {review&&<section className="billing-correction-review billing-cash-turn" aria-label="Revisión de la corrección">
        <h3>{labels[review.command]}</h3>
        <dl>
          {usesAmount&&<div><dt>Importe</dt><dd>{money(review.command==='credit_batch'?creditTotal/100:Number(review.payload.amount),target.currency)}</dd></div>}
          {review.command==='refund_item'&&<>
            <div><dt>Medio de devolución</dt><dd>{review.method}</dd></div>
            <div><dt>Caja del movimiento</dt><dd>{review.turn}</dd></div>
            <div><dt>Referencia</dt><dd>{String(review.payload.reference)}</dd></div>
          </>}
          <div><dt>Motivo</dt><dd>{String(review.payload.reason)}</dd></div>
        </dl>
      </section>}
      {error&&<p className="billing-message is-error" role="alert">{error}</p>}
      <footer>
        <button type="button" disabled={busy} className="secondary" onClick={dismiss}>{error&&review?'Cerrar y actualizar':'Cerrar'}</button>
        {review&&(!unknown.current||!!recovery)&&<button type="button" disabled={busy} data-action="edit" className="secondary" onClick={()=>setReview(undefined)}>Editar</button>}
        <button data-action={operation==='void_payment'?'delete':operation==='refund_item'?'payment':'edit'} disabled={(!review&&!valid)||busy} className="primary">{busy?'Registrando…':error&&review?'Reintentar':review?'Confirmar':labels[operation]}</button>
      </footer>
    </form>
  </dialog>
}
