import {FileText,Printer,ReceiptText,X} from 'lucide-react'
import {useEffect,useRef,useState,type ReactNode} from 'react'
import {createPortal} from 'react-dom'
import {money} from '../../lib/supabase'
import type {Invoice,Receipt} from './billingApi'

const zone='America/Santo_Domingo'
const date=(value:string)=>new Date(value).toLocaleDateString('es-DO',{day:'numeric',month:'short',year:'numeric',timeZone:zone})
const dateTime=(value:string)=>new Date(value).toLocaleString('es-DO',{dateStyle:'medium',timeStyle:'short',timeZone:zone})
const civilDate=(value:string)=>date(value+'T12:00:00Z')

export function DocumentDialog({children,close,title,actions}:{children:ReactNode;close:()=>void;title:string;actions?:ReactNode}){
  const ref=useRef<HTMLDialogElement>(null)
  const [format,setFormat]=useState('A4')
  const thermal=format==='80 mm'
  useEffect(()=>{ref.current?.showModal()},[])
  return <>
    <dialog className="order-editor bill-dialog billing-document-dialog" ref={ref} aria-label={title} onCancel={e=>{e.preventDefault();close()}}>
      <header className="billing-dialog-title">
        <span className="billing-icon"><FileText size={20}/></span>
        <div><h2>Vista previa</h2><p>{title}</p></div>
        <button type="button" className="secondary billing-close" aria-label="Salir de la vista previa" onClick={close}><X size={18}/></button>
      </header>
      <div className="billing-paper-preview" data-thermal={thermal}>{children}</div>
      <footer className="billing-print-tools">
        <label>Formato<select value={format} onChange={e=>setFormat(e.target.value)}><option>A4</option><option>80 mm</option></select></label>
        {actions}
        <button type="button" className="secondary" onClick={close}>Cerrar</button>
        <button type="button" className="primary" onClick={()=>window.print()}><Printer size={17}/> Imprimir</button>
      </footer>
    </dialog>
    {createPortal(<div className={'billing-print '+(thermal?'thermal':'a4')}>{children}</div>,document.body)}
  </>
}

export function InvoiceDocument({invoice}:{invoice:Invoice}){
  const cash=(value:number)=>money(value,invoice.currency)
  const issuer=invoice.issuer_snapshot
  return <article className="bill-document">
    <header className="bill-doc-head">
      <div className="bill-doc-issuer">
        <span className="bill-doc-mark"><FileText size={20} aria-hidden="true"/></span>
        {issuer&&<div><strong>{issuer.name}</strong><p>{issuer.branch}</p>
          {issuer.tax_id&&<p>RNC {issuer.tax_id}</p>}
          {issuer.address&&<p>{issuer.address}</p>}
          {issuer.phone&&<p>{issuer.phone}</p>}
        </div>}
      </div>
      <div className="bill-doc-identification">
        <h2>{invoice.status==='draft'?'Borrador':'Factura interna'}{invoice.invoice_number&&' '+invoice.invoice_number}</h2>
        {invoice.issued_at&&<p>Emisión <strong>{date(invoice.issued_at)}</strong></p>}
        {invoice.payment_condition&&<p>Condición <strong>{invoice.payment_condition==='credit'?'Crédito':'Contado'}</strong></p>}
        {invoice.due_at&&<p>Vencimiento <strong>{civilDate(invoice.due_at)}</strong></p>}
        {invoice.order_id&&<p>Orden <strong>{invoice.order_number??invoice.order_id.slice(0,8)}</strong></p>}
      </div>
    </header>
    {invoice.customer_name_snapshot&&<section className="bill-doc-customer">
      <span>Cliente</span><strong>{invoice.customer_name_snapshot}</strong>
      {invoice.customer_tax_id_snapshot&&<p>Documento {invoice.customer_tax_id_snapshot}</p>}
      {invoice.customer_address_snapshot&&<p>{invoice.customer_address_snapshot}</p>}
    </section>}
    <table className="bill-doc-items">
      <thead><tr><th scope="col">Servicio</th><th scope="col"><abbr title="Cantidad">Cant.</abbr></th><th scope="col">Precio unitario</th><th scope="col">Importe</th></tr></thead>
      <tbody>{(invoice.lines??[]).map(line=><tr key={line.id}>
        <td><strong>{line.description_snapshot}</strong>
          {!!line.discount_amount&&<small>Descuento {cash(line.discount_amount)}</small>}
          {!!line.tax_amount&&<small>Impuesto {cash(line.tax_amount)}</small>}
        </td>
        <td data-label="Cantidad">{line.quantity} {line.unit_snapshot}</td><td data-label="Precio unitario">{cash(line.unit_price)}</td><td data-label="Importe"><strong>{cash(line.total)}</strong></td>
      </tr>)}</tbody>
    </table>
    <dl className="bill-document-totals">
      <div><dt>Subtotal</dt><dd>{cash(invoice.subtotal)}</dd></div>
      <div><dt>Descuentos</dt><dd>{cash(invoice.discount_total)}</dd></div>
      <div><dt>Impuestos</dt><dd>{cash(invoice.tax_total)}</dd></div>
      <div className="bill-doc-grand"><dt>Total</dt><dd>{cash(invoice.total)}</dd></div>
    </dl>
    <footer className="bill-doc-foot">Documento interno. No constituye comprobante fiscal.</footer>
  </article>
}

export function PaymentReceipt({receipt:r}:{receipt:Receipt}){
  const cash=(value:number)=>money(value,r.currency)
  return <article className="bill-document bill-receipt">
    <header className="bill-doc-head">
      <div className="bill-doc-issuer"><span className="bill-doc-mark"><ReceiptText size={20} aria-hidden="true"/></span>
        <div><strong>{r.issuer}</strong><p>{r.branch}</p></div></div>
      <div className="bill-doc-identification">
        <h2>{r.source==='legacy'?'Registro histórico':r.advance?'Recibo de anticipo':'Recibo de pago'} {r.number}</h2>
        <p>{dateTime(r.paid_at)}</p><p>{r.invoice??'Orden '+r.order.slice(0,8)}</p>
      </div>
    </header>
    {r.customer&&<section className="bill-doc-customer"><span>Cliente</span><strong>{r.customer}</strong></section>}
    {r.status==='voided'&&<section className="bill-doc-void"><strong>Cobro anulado</strong>{r.voided_at&&<p>{dateTime(r.voided_at)}</p>}{r.void_reason&&<p>{r.void_reason}</p>}</section>}
    <table><thead><tr><th scope="col">Método de pago</th><th scope="col">Importe</th></tr></thead><tbody>
      {r.methods.map((m,i)=><tr key={i}><td>{m.name} {m.reference_suffix&&'···'+m.reference_suffix}</td><td>{cash(m.amount)}</td></tr>)}
    </tbody></table>
    <dl className="bill-document-totals">
      {r.invoice&&r.applied!=null&&<div><dt>Aplicado a la factura</dt><dd>{cash(r.applied)}</dd></div>}
      {r.accumulated!=null&&<div><dt>Acumulado al cobrar</dt><dd>{cash(r.accumulated)}</dd></div>}
      {r.balance_after!=null&&<div><dt>Saldo al cobrar</dt><dd>{cash(r.balance_after)}</dd></div>}
      <div className="bill-doc-grand"><dt>Total recibido</dt><dd>{cash(r.amount)}</dd></div>
    </dl>
    {(r.actor||r.advance)&&<footer className="bill-doc-foot">
      {r.actor&&<p>Recibido por {r.actor}</p>}
      {r.advance&&r.applied===0&&<p>Anticipo pendiente de aplicación al emitirse este recibo.</p>}
    </footer>}
  </article>
}
