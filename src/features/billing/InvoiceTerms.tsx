import {useEffect,useRef,useState,type FormEvent} from 'react'
import {FilePlus2} from 'lucide-react'
import {money} from '../../lib/supabase'
import type {BillingApi,BillingOrder} from './billingApi'

export type InvoiceTerms={condition:'cash'|'credit';due:string|null}

export function invoiceBusinessDay(offset=0){
  const parts=new Intl.DateTimeFormat('en-CA',{timeZone:'America/Santo_Domingo',year:'numeric',month:'2-digit',day:'2-digit'}).formatToParts()
  const part=(type:string)=>Number(parts.find(item=>item.type===type)?.value)
  return new Date(Date.UTC(part('year'),part('month')-1,part('day')+offset)).toISOString().slice(0,10)
}

export function InvoiceTermsFields({terms,change,canOfferCredit}:{terms:InvoiceTerms;change:(terms:InvoiceTerms)=>void;canOfferCredit:boolean}){
  const today=invoiceBusinessDay()
  return <>
    <label>Condición de pago<select value={terms.condition} onChange={e=>change(e.target.value==='credit'
      ?{condition:'credit',due:invoiceBusinessDay(30)}:{condition:'cash',due:null})}>
      <option value="cash">Contado</option>
      {(canOfferCredit||terms.condition==='credit')&&<option value="credit">Crédito</option>}
    </select></label>
    {terms.condition==='credit'&&<>
      <label>Fecha de vencimiento<input type="date" required min={today} value={terms.due??''} onChange={e=>change({...terms,due:e.target.value})}/></label>
      <div className="bill-actions" aria-label="Elegir plazo">{[7,15,30,60].map(days=>
        <button type="button" key={days} className="secondary" aria-pressed={terms.due===invoiceBusinessDay(days)}
          onClick={()=>change({...terms,due:invoiceBusinessDay(days)})}>{days} días</button>
      )}</div>
    </>}
  </>
}

export function CreateDraftDialog({api,order,currency,canOfferCredit,close,created}:{
  api:BillingApi;order:BillingOrder;currency:string;canOfferCredit:boolean;close:()=>void;created:(invoice:string)=>void
}){
  const dialog=useRef<HTMLDialogElement>(null)
  const sending=useRef(false)
  const [terms,setTerms]=useState<InvoiceTerms>({condition:'cash',due:null})
  const [busy,setBusy]=useState(false)
  const [error,setError]=useState('')
  useEffect(()=>{dialog.current?.showModal()},[])

  async function submit(event:FormEvent){
    event.preventDefault()
    if(sending.current)return
    if(terms.condition==='credit'&&(!terms.due||terms.due<invoiceBusinessDay())){
      setError('Selecciona una fecha de vencimiento válida.')
      return
    }
    sending.current=true
    setBusy(true)
    setError('')
    try{
      created(await api<string>('draft',{order:order.id,revision:order.revision,...terms}))
    }catch(e){
      setError(e instanceof Error?e.message:'No se pudo crear el borrador.')
    }finally{
      sending.current=false
      setBusy(false)
    }
  }
  return <dialog ref={dialog} className="order-editor bill-dialog billing-workflow-dialog" aria-labelledby="new-draft-title"
    onCancel={e=>{e.preventDefault();if(!sending.current)close()}}>
    <header className="billing-dialog-title"><span className="billing-icon"><FilePlus2 size={20}/></span>
      <div><h2 id="new-draft-title">Preparar factura interna</h2><p>{order.customer} · Orden {order.financial?.order_number??order.id.slice(0,8)}</p></div>
    </header>
    <form onSubmit={submit}>
      <dl className="billing-quote-totals">
        <div><dt>Total provisional</dt><dd>{money(order.provisional,currency)}</dd></div>
        <div><dt>Anticipos recibidos</dt><dd>{money(order.received,currency)}</dd></div>
      </dl>
      <fieldset disabled={busy} className="bill-fields"><InvoiceTermsFields terms={terms} change={setTerms} canOfferCredit={canOfferCredit}/></fieldset>
      {error&&<p className="billing-message is-error" role="alert">{error}</p>}
      <footer><button type="button" className="secondary" disabled={busy} onClick={close}>Cancelar</button>
        <button className="primary" data-action="create" disabled={busy}>{busy?'Preparando…':'Crear y revisar borrador'}</button></footer>
    </form>
  </dialog>
}
