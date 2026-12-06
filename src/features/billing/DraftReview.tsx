import {ClipboardCheck} from 'lucide-react'
import {useEffect,useRef,useState} from 'react'
import {money} from '../../lib/supabase'
import type {BillingApi,BillingOrder} from './billingApi'

type Quote={
  subtotal:number;discount:number;tax:number;total:number;review:string
  lines:{id:string;name:string;discount:number;tax:number;total:number}[]
  discounts:{line:string|null;kind:'fixed'|'percent';value:number}[]
}

export function DraftReview({order,currency,api,canDiscount,close,issued}:{
  order:BillingOrder;currency:string;api:BillingApi;canDiscount:boolean;close:()=>void;issued:()=>void
}){
  const dialog=useRef<HTMLDialogElement>(null)
  const sending=useRef(false)
  const [quote,setQuote]=useState<Quote>()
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
      const result=await api<Quote>(command,{order:order.id,invoice:order.invoice,...params})
      if(command==='issue')issued()
      else setQuote(result)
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
    <p>{order.customer} · Orden {order.id.slice(0,8)}</p></div></header>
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
      <p className="billing-hint">Al confirmar, se asignará un número y quedarán fijos los importes de la factura.</p>
      {canDiscount&&<fieldset className="bill-fields" disabled={busy}>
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
          <button className="secondary" disabled={!valid} onClick={()=>void run('draft_discount',{line:line||null,kind,value:amount,reason})}>Guardar descuento</button>
          {quote.discounts.some(d=>d.line===(line||null))&&<button className="secondary" onClick={()=>void run('draft_discount',{line:line||null,kind:'remove'})}>Quitar descuento</button>}
        </div>
      </fieldset>}
    </>}
    {error&&<p role="alert" className="billing-message is-error">{error}</p>}
    <footer>
      <button className="secondary" disabled={busy} onClick={close}>Cerrar</button>
      {error&&!quote&&<button className="secondary" disabled={busy} onClick={()=>void run('draft_review')}>Actualizar importes</button>}
      <button className="primary" disabled={busy||!quote} onClick={()=>void run('issue',{review:quote?.review})}>{busy?'Procesando…':'Confirmar y emitir'}</button>
    </footer>
  </dialog>
}
