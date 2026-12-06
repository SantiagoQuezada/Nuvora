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
  const valid=/^\d{1,12}(\.\d{1,2})?$/.test(amount)&&Number(amount)>0&&reason.trim().length>=3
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

  return <dialog ref={dialog} className="order-editor bill-dialog" aria-labelledby="review-title"
    onCancel={e=>{e.preventDefault();if(!sending.current)close()}}>
    <h2 id="review-title">Revisar factura interna</h2>
    <p>{order.customer}</p>
    {!quote&&!error&&<p role="status">Calculando importes…</p>}
    {quote&&<>
      <ul>{quote.lines.map(l=><li key={l.id}><strong>{l.name} · {cash(l.total)}</strong>
        <p>Descuento {cash(l.discount)} · Impuesto {cash(l.tax)}</p>
      </li>)}</ul>
      <p>Subtotal {cash(quote.subtotal)} · Descuentos {cash(quote.discount)} · Impuestos {cash(quote.tax)}</p>
      <p>Al confirmar, se asignará un número y quedarán fijos los importes de la factura.</p><p className="bill-total">Total <strong>{cash(quote.total)}</strong></p>
      {canDiscount&&<fieldset className="bill-fields" disabled={busy}>
        <legend>Descuento</legend>
        <label>Aplicar a<select value={line} onChange={e=>{setLine(e.target.value);setValue('');setReason('')}}>
          <option value="">Factura completa</option>
          {quote.lines.map(l=><option key={l.id} value={l.id}>{l.name}</option>)}
        </select></label>
        <label>Tipo<select value={kind} onChange={e=>setKind(e.target.value)}><option value="fixed">Monto fijo</option><option value="percent">Porcentaje</option></select></label>
        <label>Valor<input inputMode="decimal" maxLength={15} value={value} onChange={e=>setValue(e.target.value)}/></label>
        <label>Motivo<input maxLength={500} value={reason} onChange={e=>setReason(e.target.value)}/></label>
        <div className="bill-actions">
          <button className="secondary" disabled={!valid} onClick={()=>void run('draft_discount',{line:line||null,kind,value:amount,reason})}>Guardar descuento</button>
          {quote.discounts.some(d=>d.line===(line||null))&&<button className="secondary" onClick={()=>void run('draft_discount',{line:line||null,kind:'remove'})}>Quitar descuento</button>}
        </div>
      </fieldset>}
    </>}
    {error&&<p role="alert" className="error">{error}</p>}
    <footer>
      <button className="secondary" disabled={busy} onClick={close}>Cerrar</button>
      {error&&!quote&&<button className="secondary" disabled={busy} onClick={()=>void run('draft_review')}>Actualizar importes</button>}
      <button className="primary" disabled={busy||!quote} onClick={()=>void run('issue',{review:quote?.review})}>{busy?'Procesando…':'Confirmar y emitir'}</button>
    </footer>
  </dialog>
}
