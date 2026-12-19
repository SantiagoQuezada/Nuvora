import {CreditCard,Plus,X} from 'lucide-react'
import {useEffect,useRef,useState,type FormEvent} from 'react'
import {money} from '../../lib/formatting'
import {BillingError,type BillingApi,type BillingOrder,type CollectionContext,type CollectionMethod,type Receipt} from './billingApi'
import {PaymentTurn,usePaymentTurn} from './PaymentTurn'
import type {BatchSelection} from './AllocationDialog'
import {billingCents as cents} from './billingAmounts'
import type {CollectionTracker} from './useCollectionRecovery'
const cashLine=(amount=''):CollectionMethod=>({method:'cash',amount,reference:''})

type PaymentContext={order:BillingOrder;batch?:never}|{order?:never;batch:BatchSelection}
type PaymentModalProps=PaymentContext&{currency:string;api:BillingApi;close:()=>void;done:(receipt:Receipt)=>void;tracker?:CollectionTracker}
export function PaymentModal({order,batch,currency,api,close,done,tracker}:PaymentModalProps){
  const amount=batch?.total??order!.balance
  const dialog=useRef<HTMLDialogElement>(null)
  const [full,setFull]=useState(true)
  const [lines,setLines]=useState<CollectionMethod[]>([cashLine(amount.toFixed(2))])
  const [busy,setBusy]=useState(false)
  const [retry,setRetry]=useState(false)
  const [stale,setStale]=useState(false)
  const [blocking,setBlocking]=useState(false)
  const [context,setContext]=useState<CollectionContext>()
  const [historyPage,setHistoryPage]=useState(0)
  const [error,setError]=useState('')
  const [touched,setTouched]=useState<Record<string,boolean>>({})
  const key=useRef(crypto.randomUUID())
  const sending=useRef(false)
  const held=useRef<{command:string;payload:Record<string,unknown>}|null>(null)
  const revisionValid=!!batch||!!order?.id&&Number.isSafeInteger(order.revision)&&order.revision>=0&&
    (order.status!=='issued'||!!order.invoice)
  const turn=usePaymentTurn(api,currency)
  const methods=turn.options?.methods??[
    {code:'cash',name:'Efectivo',requires_reference:false},{code:'debit',name:'Tarjeta de débito',requires_reference:false},
    {code:'credit',name:'Tarjeta de crédito',requires_reference:false},{code:'transfer',name:'Transferencia',requires_reference:true},
  ]
  const requiresReference=(code:string)=>methods.some(method=>method.code===code&&method.requires_reference)
  const balance=Math.round(amount*100)
  const total=lines.reduce((sum,line)=>sum+cents(line.amount),0)
  const over=total>balance
  const valid=!stale&&!blocking&&(turn.ready||retry&&!!held.current)&&revisionValid&&Number.isSafeInteger(balance)&&balance>0&&
    lines.every(line=>cents(line.amount)>0&&methods.some(method=>method.code===line.method)&&(!requiresReference(line.method)||line.reference.trim()))
    &&!over&&(!full||total===balance)
  const cash=(value:number)=>money(value/100,currency)
  const fmtBatch=(value:string)=>cash(cents(value))
  const document=order?.invoice_number??(order?'Orden '+(context?.order_number??order.financial?.order_number??order.order_number??'sin folio'):batch!.targets.length+' facturas seleccionadas')
  useEffect(()=>{dialog.current?.showModal()},[])
  useEffect(()=>{
    if(!order)return
    let current=true
    api<CollectionContext>('collection_context',{order:order.id,page:historyPage}).then(value=>{if(current&&Array.isArray(value?.history))setContext(value)}).catch(()=>{})
    return ()=>{current=false}
  },[api,order,historyPage])

  function update(index:number,patch:Partial<CollectionMethod>){
    setLines(rows=>rows.map((row,i)=>i===index?{...row,...patch}:row))
  }
  async function submit(event:FormEvent){
    event.preventDefault()
    if(!valid||sending.current)return
    sending.current=true
    setBusy(true)
    setError('')
    try{
      tracker?.record(key.current)
      const methods=lines.map(line=>({...line,amount:(cents(line.amount)/100).toFixed(2),reference:line.reference.trim()}))
      held.current??=batch
        ?{command:'collect_batch',payload:{customer:batch.customerId,currency,targets:batch.targets,key:key.current,methods,cash_shift:turn.turn?.id}}
        :{command:'collect',payload:{order:order!.id,invoice:order!.status==='issued'?order!.invoice:null,
          balance:amount,expected_revision:order!.revision,mode:full?'full':'partial',key:key.current,methods,cash_shift:turn.turn?.id}}
      const receipt=await api<Receipt>(held.current.command,held.current.payload)
      tracker?.resolved(key.current)
      done(receipt)
    }catch(e){
      const message=e instanceof Error?e.message:'No se pudo confirmar el pago.'
      const kind=e instanceof BillingError?e.kind:'unknown'
      const changed=kind==='stale_order'||kind==='stale_balance'
      const conflicted=kind==='conflict'
      const forbidden=kind==='forbidden'
      const uncertain=kind==='unknown'||conflicted||Boolean(retry&&forbidden)
      if(!uncertain)tracker?.resolved(key.current)
      if(!uncertain){held.current=null;key.current=crypto.randomUUID()}
      setStale(changed)
      setBlocking(conflicted||forbidden)
      setRetry(uncertain)
      setError(changed?'El saldo o la orden cambió. Actualiza la lista antes de intentar cobrar nuevamente.':
        conflicted?'Ya existe un intento con esta clave. Sal y verifica su resultado antes de cobrar otra vez.':message)
    }finally{
      sending.current=false
      setBusy(false)
    }
  }
  return <dialog ref={dialog} className="order-editor bill-dialog billing-payment" aria-labelledby="payment-heading"
    onCancel={e=>{e.preventDefault();if(!busy&&(!retry||tracker))close()}}>
    <header className="billing-dialog-title">
      <span className="billing-icon"><CreditCard size={21}/></span>
      <div><h2 id="payment-heading">{batch?'Cobrar varias facturas':order?.status==='issued'?'Registrar cobro':'Registrar anticipo'}</h2><p>{document} · {batch?.customer??order?.customer}{context?.branch?' · '+context.branch:''}</p></div>
      <button type="button" className="secondary billing-close" aria-label="Cerrar" disabled={busy||(retry&&!tracker)} onClick={close}><X size={18}/></button>
    </header>
    <form className="billing-payment-form" onSubmit={submit}>
      <div className="billing-balance"><span>{batch?'Total seleccionado':'Saldo pendiente'}</span><strong>{cash(balance)}</strong></div>
      {!revisionValid&&<p role="alert" className="billing-message is-error">Falta validar la revisión de la orden. Vuelve a la lista y actualízala.</p>}
      {order&&<>
        {order.status!=='issued'&&<p className="billing-hint">El anticipo se aplica al emitir la factura.</p>}
        <p className="billing-hint">Total {money(order.invoice_total??order.provisional,currency)} · Aplicado o recibido {money(order.financial?.applied??order.received,currency)}
        {!!order.financial?.credits&&' · Crédito '+money(order.financial.credits,currency)}</p>
      </>}
      {!!context?.lines.length&&<details><summary>Servicios de la orden</summary><ul className="billing-quote-lines">
        {context.lines.map((line,i)=><li key={i}>{line.name}{line.article?' · '+line.article:''} · {line.quantity} {line.unit}<b>{money(line.price,currency)} / {line.unit}</b></li>)}
      </ul></details>}
      {context&&(context.history.length>0||historyPage>0)&&<details open={historyPage>0||undefined}><summary>Cobros anteriores</summary><ul className="billing-quote-lines">
        {context.history.slice(0,5).map(item=><li key={item.number}><span>{item.number} · {new Date(item.paid_at).toLocaleDateString('es-DO',{timeZone:'America/Santo_Domingo'})} {item.methods&&' · '+item.methods}{item.status==='voided'?' · Anulado':''}</span><b>{money(item.amount,item.currency)}</b></li>)}
      </ul><div className="bill-actions">{historyPage>0&&<button type="button" className="secondary" onClick={()=>setHistoryPage(p=>p-1)}>Anteriores</button>}
        {context.history.length>5&&<button type="button" className="secondary" onClick={()=>setHistoryPage(p=>p+1)}>Más cobros</button>}</div></details>}
      {batch&&<ul className="billing-quote-lines">{batch.targets.map(t=><li key={t.invoice}>{t.number}<b>{fmtBatch(t.amount)}</b></li>)}</ul>}
      <fieldset disabled={busy||retry||stale||blocking} className="bill-fields">
        {!batch&&<label>Tipo de cobro<select value={full?'full':'partial'} onChange={e=>{
          const complete=e.target.value==='full'
          setFull(complete);setTouched({});setLines([cashLine(complete?amount.toFixed(2):'')])
        }}><option value="full">Liquidar saldo completo</option><option value="partial">Registrar abono</option></select></label>}
        <h3>Métodos de pago</h3>
        {!batch&&<p className="billing-hint">Cambiar el tipo restablece el desglose. Un abono puede cubrir el saldo completo.</p>}
        {lines.map((line,i)=>{
          const amountError=touched['amount'+i]&&!(cents(line.amount)>0)
          const referenceError=touched['ref'+i]&&!line.reference.trim()
          return <div className="bill-method" key={i}>
            <label>Método {i+1}<select value={line.method} onChange={e=>update(i,{method:e.target.value as CollectionMethod['method'],reference:''})}>
              {methods.map(method=><option key={method.code} value={method.code}>{method.name}</option>)}
            </select></label>
            <label>Monto<input inputMode="decimal" maxLength={15} placeholder="0.00" value={line.amount}
              aria-invalid={amountError||undefined} aria-describedby={amountError?'amount-error-'+i:undefined}
              onBlur={()=>setTouched(state=>({...state,['amount'+i]:true}))} onChange={e=>update(i,{amount:e.target.value})}/>
              {amountError&&<small className="billing-field-error" id={'amount-error-'+i}>Ingresa un monto mayor que cero, con hasta dos decimales.</small>}
            </label>
            {requiresReference(line.method)&&<label className="billing-transfer-reference">Referencia<input maxLength={60} value={line.reference} aria-required="true" placeholder="Referencia de la operación"
              aria-invalid={referenceError||undefined} aria-describedby={referenceError?'ref-error-'+i:undefined}
              onBlur={()=>setTouched(state=>({...state,['ref'+i]:true}))} onChange={e=>update(i,{reference:e.target.value})}/>
              <small>Evita incluir números completos de tarjetas o cuentas.</small>
              {referenceError&&<small className="billing-field-error" id={'ref-error-'+i}>Escribe la referencia del pago.</small>}
            </label>}
            {lines.length>1&&<button type="button" data-action="delete" className="secondary" onClick={()=>{setTouched({});setLines(rows=>rows.filter((_,j)=>i!==j))}}>Quitar método {i+1}</button>}
          </div>
        })}
        <button type="button" className="secondary billing-add" disabled={lines.length>=12} onClick={()=>setLines([...lines,cashLine()])}><Plus size={16}/> Agregar otro método</button>
      </fieldset>
      <PaymentTurn state={turn} disabled={busy||retry}/>
      <div className="billing-payment-summary" aria-live="polite">
        <span>Total del cobro <strong>{cash(Number.isFinite(total)?total:0)}</strong></span>
        <span>Saldo restante <strong>{Number.isFinite(total)&&!over?cash(balance-total):'—'}</strong></span>
      </div>
      {over&&<p className="billing-message is-error" role="alert">El importe supera el saldo pendiente.</p>}
      {full&&!over&&Number.isFinite(total)&&total<balance&&<p className="billing-hint">Faltan {cash(balance-total)} para liquidar el saldo completo.</p>}
      {error&&<div className="billing-message is-error" role="alert">{error}{retry&&!blocking&&<p>Reintenta para verificar el mismo cobro sin duplicarlo.</p>}</div>}
      <footer>
        <button type="button" disabled={busy||(retry&&!tracker)} className="secondary" onClick={close}>{stale?'Volver y actualizar':retry?'Salir y conservar recuperación':'Cancelar'}</button>
        {!stale&&!blocking&&<button data-action="payment" disabled={!valid||busy} className="primary">{busy?'Registrando…':retry?'Verificar y reintentar':'Confirmar cobro'}</button>}
      </footer>
    </form>
  </dialog>
}
