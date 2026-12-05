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
  const cash=(v:number)=>money(v,invoice.currency)
  return <article><p>{invoice.issuer_snapshot?.name} · {invoice.issuer_snapshot?.branch}</p><h2>{invoice.status==='draft'?'Borrador':'Factura interna'} {invoice.invoice_number}</h2>
    <p>{invoice.customer_name_snapshot} {invoice.issued_at&&new Date(invoice.issued_at).toLocaleDateString('es-DO')}</p>
    <table><thead><tr><th>Concepto</th><th>Cantidad</th><th>Importe</th></tr></thead><tbody>{invoice.lines.map(l=><tr key={l.id}><td>{l.description_snapshot}</td><td>{l.quantity} {l.unit_snapshot}</td><td>{cash(l.total)}</td></tr>)}</tbody></table>
    <p>Subtotal {cash(invoice.subtotal)} · Descuento {cash(invoice.discount_total)} · Impuestos {cash(invoice.tax_total)}</p><strong>Total {cash(invoice.total)}</strong><p>Documento interno. No constituye comprobante fiscal.</p></article>
}
export function PaymentReceipt({receipt:r}:{receipt:Receipt}){
  return <article><p>{r.issuer} {r.branch}</p><h2>{r.source==='legacy'?'Registro histórico':r.advance?'Recibo de anticipo':'Recibo de pago'} {r.number}</h2>
    <p>{r.customer} · {new Date(r.paid_at).toLocaleString('es-DO')} · {r.invoice??r.order}</p>
    <table><thead><tr><th>Método</th><th>Importe</th></tr></thead><tbody>{r.methods.map((m,i)=><tr key={i}><td>{m.name} {m.reference_suffix&&'···'+m.reference_suffix}</td><td>{money(m.amount,r.currency)}</td></tr>)}</tbody></table>
    <p>Total recibido <strong>{money(r.amount,r.currency)}</strong></p>{r.balance_after!=null&&<p>Saldo al registrar el cobro {money(r.balance_after,r.currency)}</p>}
    {r.actor&&<p>Recibido por {r.actor}</p>}{r.status==='voided'&&<strong>Cobro anulado</strong>}</article>
}
