import {useEffect,useRef,useState,type ReactNode} from 'react'
import {createPortal} from 'react-dom'
import {money} from '../../lib/supabase'
import type {Invoice,Receipt} from './billingApi'

export function DocumentDialog({children,close,title}:{children:ReactNode;close:()=>void;title:string}){
  const ref=useRef<HTMLDialogElement>(null)
  const [format,setFormat]=useState('A4')
  useEffect(()=>{ref.current?.showModal()},[])
  return <><dialog className="order-editor bill-dialog" ref={ref} aria-label={title} onCancel={e=>{e.preventDefault();close()}}>
    {children}<footer><label>Formato<select value={format} onChange={e=>setFormat(e.target.value)}><option>A4</option><option>80 mm</option></select></label>
    <button className="secondary" onClick={close}>Cerrar</button><button className="primary" onClick={()=>window.print()}>Imprimir</button></footer></dialog>
    {createPortal(<article className={'billing-print '+(format==='A4'?'a4':'thermal')}>{children}</article>,document.body)}</>
}
export function InvoiceDocument({invoice}:{invoice:Invoice}){
  const cash=(value:number)=>money(value,invoice.currency)
  const issuer=invoice.issuer_snapshot
  return <article className="bill-document">
    <header>
      {issuer&&<><strong>{issuer.name} · {issuer.branch}</strong>
        {issuer.tax_id&&<p>RNC {issuer.tax_id}</p>}
        <p>{[issuer.address,issuer.phone].filter(Boolean).join(' · ')}</p>
      </>}
      <h2>{invoice.status==='draft'?'Borrador':'Factura interna'} {invoice.invoice_number}</h2>
      {invoice.issued_at&&<p>Emitida el {new Date(invoice.issued_at).toLocaleDateString('es-DO',{timeZone:'America/Santo_Domingo'})}</p>}
      {invoice.due_at&&<p>Vencimiento {invoice.due_at}</p>}
    </header>
    <p><strong>{invoice.customer_name_snapshot}</strong> {invoice.customer_tax_id_snapshot}</p>
    {invoice.customer_address_snapshot&&<p>{invoice.customer_address_snapshot}</p>}
    {invoice.order_id&&<p>Orden {invoice.order_id.slice(0,8)}</p>}
    <table>
      <thead><tr><th scope="col">Concepto</th><th scope="col">Cantidad</th><th scope="col">Precio unitario</th><th scope="col">Importe</th></tr></thead>
      <tbody>{invoice.lines.map(line=><tr key={line.id}>
        <td>{line.description_snapshot}
          {!!line.discount_amount&&<small>Descuento {cash(line.discount_amount)}</small>}
          {!!line.tax_amount&&<small>Impuesto {cash(line.tax_amount)}</small>}
        </td>
        <td>{line.quantity} {line.unit_snapshot}</td><td>{cash(line.unit_price)}</td><td>{cash(line.total)}</td>
      </tr>)}</tbody>
    </table>
    <dl className="bill-document-totals">
      <div><dt>Subtotal</dt><dd>{cash(invoice.subtotal)}</dd></div>
      <div><dt>Descuentos</dt><dd>{cash(invoice.discount_total)}</dd></div>
      <div><dt>Impuestos</dt><dd>{cash(invoice.tax_total)}</dd></div>
      <div><dt>Total</dt><dd><strong>{cash(invoice.total)}</strong></dd></div>
    </dl>
    <p>Documento interno. No constituye comprobante fiscal.</p>
  </article>
}
export function PaymentReceipt({receipt:r}:{receipt:Receipt}){
  return <article><p>{r.issuer} {r.branch}</p><h2>{r.source==='legacy'?'Registro histórico':r.advance?'Recibo de anticipo':'Recibo de pago'} {r.number}</h2>
    <p>{r.customer} · {new Date(r.paid_at).toLocaleString('es-DO')} · {r.invoice??r.order}</p>
    <table><thead><tr><th>Método</th><th>Importe</th></tr></thead><tbody>{r.methods.map((m,i)=><tr key={i}><td>{m.name} {m.reference_suffix&&'···'+m.reference_suffix}</td><td>{money(m.amount,r.currency)}</td></tr>)}</tbody></table>
    <p>Total recibido <strong>{money(r.amount,r.currency)}</strong></p>{r.invoice&&r.applied!=null&&<p>Aplicado a {r.invoice} <strong>{money(r.applied,r.currency)}</strong></p>}{r.accumulated!=null&&<p>Acumulado al registrar el cobro {money(r.accumulated,r.currency)}</p>}{r.advance&&r.applied===0&&<p>Anticipo pendiente de aplicación al emitirse este recibo.</p>}{r.balance_after!=null&&<p>Saldo al registrar el cobro {money(r.balance_after,r.currency)}</p>}
    {r.actor&&<p>Recibido por {r.actor}</p>}{r.status==='voided'&&<section><strong>Cobro anulado</strong>{r.voided_at&&<p>{new Date(r.voided_at).toLocaleString('es-DO')}</p>}{r.void_reason&&<p>{r.void_reason}</p>}</section>}</article>
}
