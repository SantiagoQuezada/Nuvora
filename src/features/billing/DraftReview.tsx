import {ClipboardCheck,Ticket} from 'lucide-react'
import {useEffect,useRef,useState} from 'react'
import {money} from '../../lib/formatting'
import type {BillingApi,BillingOrder,CatalogDiscountOption,ConfiguredDiscount,Invoice} from './billingApi'
import {InvoiceTermsFields,invoiceBusinessDay,type InvoiceTerms} from './InvoiceTerms'
import {useActionSuccess} from '../../components/ActionFeedback'
import {useConfirmation} from '../../components/useConfirmation'

type Quote=InvoiceTerms&{
  advances:number
  subtotal:number;discount:number;tax:number;total:number;review:string
  lines:{id:string;name:string;discount:number;tax:number;total:number;included?:boolean;taxCode?:string}[]
  discounts:{line:string|null;kind:'fixed'|'percent';value:number}[]
  configured?:ConfiguredDiscount[]
  available_discounts?:CatalogDiscountOption[]
  excluded_promotions?:{id:string;name:string}[]
}
const catalogStatus={applied:'Aplicado',pending:'Pendiente de autorización',ineligible:'Ya no es elegible',incompatible:'Combinación no permitida',no_balance:'Sin saldo elegible'}

export function DraftReview({order,currency,api,canDiscount,canCharge,close,issued,discarded}:{
  order:BillingOrder;currency:string;api:BillingApi;canDiscount:boolean;canCharge:boolean;close:(saved?:boolean)=>void;issued:(id:string,charge:boolean)=>void;discarded:()=>void
}){
  const dialog=useRef<HTMLDialogElement>(null)
  const success=useActionSuccess()
  const {ask,confirmation}=useConfirmation()
  const sending=useRef(false)
  const [invoice,setInvoice]=useState(order.invoice)
  const [initialTerms,setInitialTerms]=useState<InvoiceTerms>({condition:'cash',due:null})
  const [quote,setQuote]=useState<Quote>()
  const [details,setDetails]=useState<Invoice>()
  const [terms,setTerms]=useState<InvoiceTerms>()
  const [confirmDiscard,setConfirmDiscard]=useState(false)
  const [line,setLine]=useState('')
  const [kind,setKind]=useState('fixed')
  const [value,setValue]=useState('')
  const [reason,setReason]=useState('')
  const [catalogChoice,setCatalogChoice]=useState('')
  const [couponCode,setCouponCode]=useState('')
  const [busy,setBusy]=useState(false)
  const [error,setError]=useState('')
  const amount=value.trim().replace(',','.')
  const valid=/^\d{1,12}(\.\d{1,2})?$/.test(amount)&&Number(amount)>0&&(kind!=='percent'||Number(amount)<=100)&&reason.trim().length>=3
  const cash=(value:number)=>money(value,currency)

  useEffect(()=>{dialog.current?.showModal()},[])
  useEffect(()=>{
    if(!invoice)return
    let current=true
    api<Quote>('draft_review',{order:order.id,invoice})
      .then(async data=>{
        if(current)setQuote(data)
        const document=await api<Invoice>('invoice',{order:order.id,invoice})
        if(current)setDetails(document)
      })
      .catch(e=>{if(current)setError(e.message)})
    return ()=>{current=false}
  },[api,order.id,invoice])

  async function run(command:string,params:Record<string,unknown>={},charge=false){
    if(sending.current)return
    sending.current=true
    setBusy(true)
    setError('')
    try{
      if(command==='draft'){
        if(initialTerms.condition==='credit'&&(!initialTerms.due||initialTerms.due<invoiceBusinessDay())){
          setError('Selecciona una fecha de vencimiento válida.')
          return
        }
        setInvoice(await api<string>('draft',{order:order.id,revision:order.revision,...initialTerms}))
        return
      }
      if(!invoice)return
      const commercial=command.startsWith('draft_catalog_')
      const campaign=command.startsWith('draft_promotion_')||command.startsWith('draft_coupon_')
      const edit=command==='draft_update_terms'||command==='draft_discount'||commercial||campaign
      const removing=params.kind==='remove'||command==='draft_catalog_remove'||command==='draft_coupon_remove'||command==='draft_promotion_exclude'
      const authorizing=command==='draft_catalog_authorize'
      if(edit&&!await ask({
        title:removing?'Quitar descuento':authorizing?'Autorizar descuento':'Actualizar borrador',
        message:removing?'¿Quitar el descuento seleccionado?':authorizing?'¿Autorizar este descuento para la revisión actual?':'¿Guardar estos cambios en el borrador?',
        action:removing?'Quitar descuento':authorizing?'Autorizar descuento':'Guardar cambios',danger:removing
      }))return
      const result=await api<Quote>(command,{order:order.id,invoice,...params})
      if(command==='issue')issued(invoice,charge)
      else if(command==='draft_discard')discarded()
      else {setQuote(result);setTerms(undefined);if(commercial)setCatalogChoice('');if(command==='draft_coupon_apply')setCouponCode('');if(edit)success(removing?'Descuento eliminado correctamente.':'Borrador actualizado correctamente.')}
    }catch(e){
      const message=e instanceof Error?e.message:'No se pudo actualizar el borrador.'
      if(message.includes('Los importes cambiaron')){
        setQuote(undefined)
        try{setQuote(await api<Quote>('draft_review',{order:order.id,invoice}))}catch{ /* A new review is required. */ }
      }
      setError(message)
    }finally{
      sending.current=false
      setBusy(false)
    }
  }

  const blocked=!!quote?.configured?.some(discount=>discount.state!=='applied'&&discount.state!=='no_balance')
  const cannotIssue=busy||!quote||!!terms||confirmDiscard||blocked||quote.total<quote.advances||(!canDiscount&&quote.condition==='credit')
  return <dialog ref={dialog} className="order-editor bill-dialog billing-workflow-dialog" aria-labelledby="review-title"
    onCancel={e=>{e.preventDefault();if(!sending.current)close()}}>
    <header className="billing-dialog-title"><span className="billing-icon"><ClipboardCheck size={20}/></span><div><h2 id="review-title">{invoice?'Revisar factura interna':'Preparar factura interna'}</h2>
    <p>{order.customer} · Orden {order.order_number??order.financial?.order_number??'sin folio'}{details?.issuer_snapshot?.branch?' · '+details.issuer_snapshot.branch:''}</p></div></header>
    {!invoice&&<>
      {order.services&&<p className="billing-hint">{order.services}</p>}
      <dl className="billing-quote-totals">
        <div><dt>Total provisional</dt><dd>{cash(order.provisional)}</dd></div>
        <div><dt>Anticipos recibidos</dt><dd>{cash(order.received)}</dd></div>
      </dl>
      <fieldset className="bill-fields" disabled={busy}><legend>Condiciones comerciales</legend>
        <InvoiceTermsFields terms={initialTerms} change={setInitialTerms} canOfferCredit={canDiscount}/>
      </fieldset>
    </>}
    {invoice&&!quote&&!error&&<p role="status">Calculando importes…</p>}
    {quote&&<>
      <ul className="billing-quote-lines">{quote.lines.map(line=>{const item=details?.lines.find(row=>row.id===line.id);return <li key={line.id}>
        <div><strong>{line.name}</strong>
          {item&&<span>{item.quantity} {item.unit_snapshot} × {cash(item.unit_price)}</span>}
          <span>Descuento {cash(line.discount)} · Impuesto {cash(line.tax)}{line.taxCode?' '+line.taxCode+(line.included?' incluido':' adicional'):''}</span></div>
        <b>{cash(line.total)}</b>
      </li>})}</ul>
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
      {canDiscount&&quote.excluded_promotions&&<fieldset className="bill-fields bill-campaign-controls" disabled={busy||confirmDiscard}>
        <legend>Código promocional</legend>
        <label>Cupón<input value={couponCode} maxLength={32} autoComplete="off" placeholder="Código del cupón" onChange={event=>setCouponCode(event.target.value)}/></label>
        <div className="bill-actions"><button type="button" className="secondary" data-action="edit"
          disabled={!/^[A-Z0-9][A-Z0-9_-]{2,31}$/.test(couponCode.trim().toUpperCase())}
          onClick={()=>void run('draft_coupon_apply',{code:couponCode.trim().toUpperCase(),review:quote.review})}><Ticket size={15}/> Aplicar cupón</button></div>
        {quote.excluded_promotions.map(item=><div key={item.id} className="bill-actions">
          <span>{item.name} excluida</span><button type="button" className="secondary"
            onClick={()=>void run('draft_promotion_restore',{promotion:item.id,review:quote.review})}>Restaurar</button></div>)}
      </fieldset>}
      {(canDiscount&&quote.available_discounts!==undefined||!!quote.configured?.length)&&<fieldset className="bill-fields" disabled={busy||confirmDiscard}>
        <legend>Descuentos del Catálogo</legend>
        {canDiscount&&!!quote.available_discounts?.length&&<>
          <label>Descuento elegible<select value={catalogChoice} onChange={event=>setCatalogChoice(event.target.value)}>
            <option value="">Seleccionar descuento</option>
            {quote.available_discounts.map(discount=><option key={discount.id} value={discount.id}>
              {discount.code} · {discount.name} · {discount.kind==='percent'?discount.value+' %':cash(discount.value)}
            </option>)}
          </select></label>
          <div className="bill-actions"><button type="button" className="secondary" data-action="edit"
            disabled={!quote.available_discounts.some(option=>option.id===catalogChoice)}
            onClick={()=>void run('draft_catalog_apply',{discount:catalogChoice,review:quote.review})}>Agregar descuento</button></div>
        </>}
        {canDiscount&&!quote.available_discounts?.length&&!quote.configured?.length&&<p className="billing-hint">No hay descuentos configurados elegibles para esta factura.</p>}
        {!!quote.configured?.length&&<ul className="billing-quote-lines bill-campaign-lines">{quote.configured.map(discount=><li key={discount.id}>
          <div><strong>{discount.promotion?.name??discount.name}</strong>
            <span>{discount.promotion?discount.promotion.coupon_code?'Cupón '+discount.promotion.coupon_code:discount.promotion.coupon_id?'Cupón':'Promoción automática':discount.code} · {catalogStatus[discount.state]}</span>
            {discount.promotion?.error&&<span>{discount.promotion.error}</span>}
            {discount.promotion?.conditions&&<span>Hasta {discount.promotion.conditions.ends_on}
              {discount.promotion.conditions.first_purchase?' · Primera compra':''}
              {discount.promotion.conditions.minimum_amount>0?' · Mínimo '+cash(discount.promotion.conditions.minimum_amount):''}
              {discount.promotion.conditions.minimum_quantity>0?' · Cantidad mínima '+discount.promotion.conditions.minimum_quantity+' '+
                (discount.promotion.conditions.target_unit_label??'por unidad compatible'):''}</span>}
            {(discount.revision!==undefined||discount.authorized_at||discount.lines?.some(line=>line.amount>0))&&<details>
              <summary>Trazabilidad del beneficio</summary>
              {discount.revision!==undefined&&<span>Versión del descuento {discount.revision}</span>}
              {discount.promotion?.revision!==undefined&&<span>Versión de la promoción {discount.promotion.revision}</span>}
              {discount.promotion?.coupon_revision&&<span>Versión del cupón {discount.promotion.coupon_revision}</span>}
              {discount.authorized_at&&<span>Autorizado para este borrador</span>}
              {discount.lines?.filter(line=>line.amount>0).map(line=><span key={line.position}>Línea {line.position} · {cash(line.amount)}</span>)}
            </details>}
          </div>
          {discount.state==='applied'&&<b>{cash(discount.amount)}</b>}
          {canDiscount&&<div className="bill-actions">
            {discount.state==='pending'&&<button type="button" className="secondary" data-action="advance"
              onClick={()=>void run('draft_catalog_authorize',{discount:discount.id,review:quote.review})}>Autorizar</button>}
            <button type="button" className="secondary" data-action="delete" aria-label={'Quitar '+(discount.promotion?.name??discount.name)}
              onClick={()=>void (discount.promotion?run(discount.promotion.coupon_id?'draft_coupon_remove':'draft_promotion_exclude',{promotion:discount.promotion.id,review:quote.review})
                :run('draft_catalog_remove',{discount:discount.id,review:quote.review}))}>{discount.promotion&&!discount.promotion.coupon_id?'Excluir':'Quitar'}</button>
          </div>}
        </li>)}</ul>}
      </fieldset>}
      {blocked&&<p className="billing-message is-error" role="status">Resuelve los descuentos pendientes antes de emitir la factura.</p>}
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
      <button className="secondary" disabled={busy} onClick={()=>close()}>{invoice?'Cerrar':'Cancelar'}</button>
      {!invoice&&<button className="primary" disabled={busy} onClick={()=>void run('draft')}>{busy?'Preparando…':'Preparar borrador'}</button>}
      {invoice&&error&&!quote&&<button className="secondary" disabled={busy} onClick={()=>void run('draft_review')}>Actualizar importes</button>}
      {invoice&&quote&&!confirmDiscard&&<button className="secondary" disabled={busy||!!terms} onClick={()=>close(true)}>Guardar borrador y salir</button>}
      {invoice&&(quote?.advances??order.received)===0&&<button data-action="delete" className="secondary" disabled={busy} onClick={()=>{
        if(confirmDiscard)void run('draft_discard')
        else setConfirmDiscard(true)
      }}>{confirmDiscard?'Confirmar descarte':'Descartar borrador'}</button>}
      {confirmDiscard&&<button className="secondary" disabled={busy} onClick={()=>setConfirmDiscard(false)}>Volver a revisión</button>}
      {invoice&&<button className="primary" disabled={cannotIssue} onClick={()=>void run('issue',{review:quote?.review})}>{busy?'Procesando…':'Emitir factura'}</button>}
      {canCharge&&quote&&quote.total>quote.advances&&<button className="secondary" disabled={cannotIssue} onClick={()=>void run('issue',{review:quote.review},true)}>Emitir y cobrar</button>}
    </footer>
    {confirmation}
  </dialog>
}
