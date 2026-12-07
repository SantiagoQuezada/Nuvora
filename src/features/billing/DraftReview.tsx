import {ClipboardCheck} from 'lucide-react'
import {useEffect,useRef,useState} from 'react'
import {money} from '../../lib/supabase'
import type {BillingApi,BillingOrder} from './billingApi'
import {InvoiceTermsFields,invoiceBusinessDay,type InvoiceTerms} from './InvoiceTerms'
import {useActionSuccess} from '../../components/ActionFeedback'
import {useConfirmation} from '../../components/useConfirmation'

type Quote=InvoiceTerms&{
  advances:number
  subtotal:number;discount:number;tax:number;total:number;review:string
  lines:{id:string;name:string;discount:number;tax:number;total:number}[]
  discounts:{line:string|null;kind:'fixed'|'percent';value:number}[]
}

export function DraftReview({order,currency,api,canDiscount,close,issued,discarded}:{
  order:BillingOrder;currency:string;api:BillingApi;canDiscount:boolean;close:()=>void;issued:()=>void;discarded:()=>void
}){
  const dialog=useRef<HTMLDialogElement>(null)
  const success=useActionSuccess()
  const {ask,confirmation}=useConfirmation()
  const sending=useRef(false)
  const [quote,setQuote]=useState<Quote>()
  const [terms,setTerms]=useState<InvoiceTerms>()
  const [confirmDiscard,setConfirmDiscard]=useState(false)
  const [line,setLine]=useState('')
  const [kind,setKind]=useState('fixed')
  const [value,setValue]=useState('')
  const [reason,setReason]=useState('')
  const [busy,setBusy]=useState(false)
  const [error,setError]=useState('')
  const amount=value.trim().replace(',','.')
  const valid=/^\d{1,12}(\.\d{1,2})?$/.test(amount)&&Number(amount)>0&&(kind!=='percent'||Number(amount)<=100)&&reason.trim().length>=3
  const cash=(value:number)=>money(value,currency)

  useEffect(()=>{dialog.current?.showModal()},[])
  useEffect(()=>{
    let current=true
    api<Quote>('draft_review',{order:order.id,invoice:order.invoice})
      .then(data=>{if(current)setQuote(data)})
      .catch(e=>{if(current)setError(e.message)})
    return ()=>{current=false}
  },[api,order])

  async function run(command:string,params:Record<string,unknown>={}){
    if(sending.current)return
    sending.current=true
    setBusy(true)
    setError('')
    try{
      const edit=command==='draft_update_terms'||command==='draft_discount'
      const removing=params.kind==='remove'
      if(edit&&!await ask({title:removing?'Quitar descuento':'Actualizar borrador',message:removing?'¿Quitar el descuento seleccionado?':'¿Guardar estos cambios en el borrador?',action:removing?'Quitar descuento':'Guardar cambios',danger:removing}))return
      const result=await api<Quote>(command,{order:order.id,invoice:order.invoice,...params})
      if(command==='issue')issued()
      else if(command==='draft_discard')discarded()
      else {setQuote(result);setTerms(undefined);if(edit)success(removing?'Descuento eliminado correctamente.':'Borrador actualizado correctamente.')}
    }catch(e){
      const message=e instanceof Error?e.message:'No se pudo actualizar el borrador.'
      if(command==='issue'&&message.includes('Los importes cambiaron')){
        setQuote(undefined)
        try{setQuote(await api<Quote>('draft_review',{order:order.id,invoice:order.invoice}))}catch{ /* A new review is required. */ }
      }
      setError(message)
    }finally{
      sending.current=false
      setBusy(false)
    }
  }

  return <dialog ref={dialog} className="order-editor bill-dialog billing-workflow-dialog" aria-labelledby="review-title"
    onCancel={e=>{e.preventDefault();if(!sending.current)close()}}>
    <header className="billing-dialog-title"><span className="billing-icon"><ClipboardCheck size={20}/></span><div><h2 id="review-title">Revisar factura interna</h2>
    <p>{order.customer} · Orden {order.financial?.order_number??order.id.slice(0,8)}</p></div></header>
    {!quote&&!error&&<p role="status">Calculando importes…</p>}
    {quote&&<>
      <ul className="billing-quote-lines">{quote.lines.map(line=><li key={line.id}>
        <div><strong>{line.name}</strong><span>Descuento {cash(line.discount)} · Impuesto {cash(line.tax)}</span></div>
        <b>{cash(line.total)}</b>
      </li>)}</ul>
      <dl className="billing-quote-totals">
        <div><dt>Subtotal</dt><dd>{cash(quote.subtotal)}</dd></div>
        <div><dt>Descuentos</dt><dd>{cash(quote.discount)}</dd></div>
        <div><dt>Impuestos</dt><dd>{cash(quote.tax)}</dd></div>
        <div className="bill-total"><dt>Total</dt><dd>{cash(quote.total)}</dd></div>
      </dl>
      <dl className="billing-quote-totals">
        <div><dt>Condición</dt><dd>{quote.condition==='credit'?'Crédito':'Contado'}</dd></div>
        {quote.due&&<div><dt>Vencimiento</dt><dd>{quote.due}</dd></div>}
        <div><dt>Anticipos</dt><dd>{cash(quote.advances)}</dd></div>
        {quote.total>=quote.advances&&<div><dt>Saldo previsto</dt><dd>{cash(quote.total-quote.advances)}</dd></div>}
      </dl>
      {quote.total<quote.advances&&<p className="billing-message is-error" role="alert">El anticipo supera el total. Registra la devolución del excedente antes de emitir.</p>}
      {canDiscount&&<fieldset className="bill-fields" disabled={busy||confirmDiscard}>
        <legend>Condiciones comerciales</legend>
        <InvoiceTermsFields terms={terms??{condition:quote.condition,due:quote.due}} change={setTerms} canOfferCredit/>
        {terms&&<button type="button" data-action="edit" className="secondary" disabled={terms.condition==='credit'&&(!terms.due||terms.due<invoiceBusinessDay())}
          onClick={()=>void run('draft_update_terms',terms)}>Guardar condiciones</button>}
      </fieldset>}
      <p className="billing-hint">Al confirmar, se asignará un número y quedarán fijos los importes de la factura.</p>
      {canDiscount&&<fieldset className="bill-fields" disabled={busy||confirmDiscard}>
        <legend>Descuento autorizado</legend>
        <label>Aplicar a<select value={line} onChange={e=>{setLine(e.target.value);setValue('');setReason('')}}>
          <option value="">Factura completa</option>
          {quote.lines.map(l=><option key={l.id} value={l.id}>{l.name}</option>)}
        </select></label>
        <label>Tipo<select value={kind} onChange={e=>setKind(e.target.value)}><option value="fixed">Monto fijo</option><option value="percent">Porcentaje</option></select></label>
        <label>Valor<input inputMode="decimal" maxLength={15} value={value} onChange={e=>setValue(e.target.value)}/></label>
        <label>Motivo<input maxLength={500} value={reason} onChange={e=>setReason(e.target.value)}/></label>
        {kind==='percent'&&Number(amount)>100&&<p className="billing-field-error" role="alert">El porcentaje máximo es 100 %.</p>}
        <div className="bill-actions">
          <button data-action="edit" className="secondary" disabled={!valid} onClick={()=>void run('draft_discount',{line:line||null,kind,value:amount,reason})}>Guardar descuento</button>
          {quote.discounts.some(d=>d.line===(line||null))&&<button data-action="delete" className="secondary" onClick={()=>void run('draft_discount',{line:line||null,kind:'remove'})}>Quitar descuento</button>}
        </div>
      </fieldset>}
    </>}
    {error&&<p role="alert" className="billing-message is-error">{error}</p>}
    {confirmDiscard&&<p role="status" className="billing-message is-error">Se eliminarán los conceptos y descuentos de este borrador. Podrás preparar uno nuevo desde la orden.</p>}
    <footer>
      <button className="secondary" disabled={busy} onClick={close}>Cerrar</button>
      {error&&!quote&&<button className="secondary" disabled={busy} onClick={()=>void run('draft_review')}>Actualizar importes</button>}
      {(quote?.advances??order.received)===0&&<button data-action="delete" className="secondary" disabled={busy} onClick={()=>{
        if(confirmDiscard)void run('draft_discard')
        else setConfirmDiscard(true)
      }}>{confirmDiscard?'Confirmar descarte':'Descartar borrador'}</button>}
      {confirmDiscard&&<button className="secondary" disabled={busy} onClick={()=>setConfirmDiscard(false)}>Volver a revisión</button>}
      <button data-action="create" className="primary" disabled={busy||!quote||!!terms||confirmDiscard||quote.total<quote.advances||(!canDiscount&&quote.condition==='credit')}
        onClick={()=>void run('issue',{review:quote?.review})}>{busy?'Procesando…':'Confirmar y emitir'}</button>
    </footer>
    {confirmation}
  </dialog>
}
