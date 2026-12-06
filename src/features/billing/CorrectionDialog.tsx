import {RotateCcw} from 'lucide-react'
import {useEffect,useRef,useState,type FormEvent} from 'react'
import {money} from '../../lib/supabase'
import type {BillingApi} from './billingApi'

export type CorrectionTarget =
  | {kind:'credit'; invoice:string; label:string; currency:string}
  | {kind:'payment'; payment:string; label:string; currency:string}
type Options={choices:{id:string;name:string;available:number}[];canVoid?:boolean}
type Operation='credit_line'|'refund_item'|'void_payment'

const labels:Record<Operation,string>={
  credit_line:'Emitir nota de crédito',
  refund_item:'Registrar devolución',
  void_payment:'Anular cobro',
}

export function CorrectionDialog({target,api,close,done}:{
  target:CorrectionTarget;api:BillingApi;close:()=>void;done:(message:string)=>void
}){
  const dialog=useRef<HTMLDialogElement>(null)
  const pending=useRef(false)
  const request=useRef<{command:Operation;payload:Record<string,unknown>} | undefined>(undefined)
  const [options,setOptions]=useState<Options>()
  const [operation,setOperation]=useState<Operation>(target.kind==='credit'?'credit_line':'refund_item')
  const [line,setLine]=useState('')
  const [amount,setAmount]=useState('')
  const [reason,setReason]=useState('')
  const [reference,setReference]=useState('')
  const [review,setReview]=useState(false)
  const [busy,setBusy]=useState(false)
  const [error,setError]=useState('')
  const params=target.kind==='credit'?{invoice:target.invoice}:{payment:target.payment}

  useEffect(()=>{
    dialog.current?.showModal()
    return ()=>dialog.current?.close()
  },[])
  useEffect(()=>{
    let current=true
    const credit=target.kind==='credit'
    api<Options>(credit?'credit_options':'payment_options',credit?{invoice:target.invoice}:{payment:target.payment})
      .then(data=>{
        if(!current)return
        setOptions(data)
        setLine(data.choices[0]?.id??'')
        if(!credit&&data.canVoid&&!data.choices.length)setOperation('void_payment')
      })
      .catch(e=>{if(current)setError(e.message)})
    return ()=>{current=false}
  },[api,target])

  const choice=options?.choices.find(item=>item.id===line)
  const usesAmount=operation!=='void_payment'
  const value=amount.trim().replace(',','.')
  const amountValid=/^\d{1,12}(\.\d{1,2})?$/.test(value)&&Number(value)>0&&Number(value)<=(choice?.available??0)
  const valid=!!options&&reason.trim().length>=3
    &&(usesAmount?amountValid:!!options.canVoid)&&(operation!=='refund_item'||!!reference.trim())

  async function submit(event:FormEvent){
    event.preventDefault()
    if(!valid||pending.current)return
    if(!review){setReview(true);return}
    const action=request.current??{command:operation,payload:{...params,line,amount:value,reason,reference,key:crypto.randomUUID()}}
    request.current=action
    pending.current=true
    setBusy(true)
    setError('')
    try{
      await api(action.command,action.payload)
      done(operation==='credit_line'?'Nota de crédito emitida.':operation==='refund_item'?'Devolución registrada.':'Cobro anulado.')
    }catch(e){
      setError(e instanceof Error?e.message:'No se pudo confirmar la operación.')
    }finally{
      pending.current=false
      setBusy(false)
    }
  }

  return <dialog ref={dialog} className="order-editor bill-dialog billing-workflow-dialog" aria-labelledby="correction-title"
    onCancel={e=>{e.preventDefault();if(!pending.current)close()}}>
    <header className="billing-dialog-title"><span className="billing-icon"><RotateCcw size={20}/></span><div><h2 id="correction-title">{target.kind==='credit'?'Nota de crédito':'Corregir cobro'}</h2>
    <p>{target.label}</p></div></header>
    {!options&&!error&&<p role="status">Consultando importes disponibles…</p>}
    {options&&!options.choices.length&&!options.canVoid&&<p>Este documento no tiene movimientos disponibles para corregir.</p>}
    <form onSubmit={submit}>
      {options&&(options.choices.length>0||options.canVoid)&&<fieldset className="bill-fields" disabled={review}>
        {target.kind==='payment'&&<label>Acción<select value={operation} onChange={e=>{setOperation(e.target.value as Operation);setAmount('')}}>
          {options.choices.length>0&&<option value="refund_item">Registrar devolución</option>}
          {options.canVoid&&<option value="void_payment">Anular cobro</option>}
        </select></label>}
        {usesAmount&&<>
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
      {review&&<p role="status">Confirma {labels[operation].toLowerCase()}{usesAmount&&' por '+money(Number(value),target.currency)}.</p>}
      {error&&<p className="billing-message is-error" role="alert">{error}</p>}
      <footer>
        <button type="button" disabled={busy} className="secondary" onClick={close}>{error&&review?'Cerrar y actualizar':'Cerrar'}</button>
        {review&&!request.current&&<button type="button" className="secondary" onClick={()=>setReview(false)}>Editar</button>}
        <button disabled={!valid||busy} className="primary">{busy?'Registrando…':error&&review&&operation!=='void_payment'?'Reintentar':review?'Confirmar':labels[operation]}</button>
      </footer>
    </form>
  </dialog>
}
