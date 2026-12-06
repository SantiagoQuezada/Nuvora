import {ReceiptText,Truck} from 'lucide-react'
import { money } from '../../lib/supabase'
import type { Visit } from './Directory'

const paymentNames: Record<string, string> = { wallet:'Yape / Plin',debit:'Tarjeta de débito',credit:'Tarjeta de crédito',cash: 'Efectivo', card: 'Tarjeta', transfer: 'Transferencia' }
const movementStates: Record<string, string> = { scheduled: 'Programado', in_transit: 'En ruta', delivered: 'Completado', failed: 'Intento fallido' }

function dateTime(value: string | null) {
  return value ? new Date(value).toLocaleString('es', { dateStyle: 'medium', timeStyle: 'short' }) : 'Sin registro'
}

export function OrderHistoryCard({ visit, currency }: { visit: Visit; currency: string }) {
  return <article className="panel history-order text-sm">
    <div className="receipt-heading"><div><ReceiptText size={21}/><div><small>Comprobante de servicio{visit.branchName&&' · '+visit.branchName}</small><h3>Orden #{visit.id.slice(0, 8)}</h3></div></div>
      <span>{visit.status}</span></div>
    <dl className="mt-2 grid gap-2 sm:grid-cols-2">
      <div><dt>Pedido registrado</dt><dd>{dateTime(visit.date)}</dd></div>
      <div><dt>Fecha prevista</dt><dd>{dateTime(visit.dueAt)}</dd></div>
      {visit.billing?<><div><dt>Cobros netos</dt><dd>{money(visit.billing.received,currency)}</dd></div>
      <div><dt>{visit.billing.issued?'Saldo de la factura':'Saldo de la orden'}</dt><dd>{visit.billing.balance==null?'—':money(visit.billing.balance,currency)}</dd></div>
      {visit.billing.invoice_number&&<div><dt>Factura interna</dt><dd>{visit.billing.invoice_number}</dd></div>}</>:<>
      <div><dt>Medio de pago</dt><dd>{visit.paidAt ? paymentNames[visit.paymentMethod ?? ''] ?? 'Sin registro' : 'Pendiente de pago'}</dd></div>
      <div><dt>Fecha de pago</dt><dd>{dateTime(visit.paidAt)}</dd></div></>}
    </dl>
    <h4 className="mt-3 font-semibold">Artículos y servicios</h4>
    <ul className="receipt-lines">
      {(visit.items?.length?visit.items:[{name:visit.service,article:null,quantity:visit.quantity,unit:'',unitPrice:visit.unitPrice}]).map((item,index)=>
        <li className="flex flex-wrap justify-between gap-2 py-2" key={index}><span><strong>{item.article||item.name}</strong>{item.article&&' · '+item.name}</span>
          <span>{item.quantity} {item.unit} × {money(item.unitPrice,currency)} <b>{money(Math.round(item.quantity*Math.round(item.unitPrice*100))/100,currency)}</b></span></li>)}
    </ul>
    <div className="receipt-total"><span>Total de la orden</span><strong>{money(visit.total,currency)}</strong></div>
    {visit.priority==='urgent'&&<p className="font-semibold text-amber-700">Prioridad urgente</p>}
    {visit.notes&&<p className="mt-2">{visit.notes}</p>}
    <h4 className="receipt-delivery"><Truck size={16}/> Retiros y entregas por delivery</h4>
    {visit.movements.length === 0 && <p>Sin movimientos de delivery registrados.</p>}
    <div className="receipt-movements">{visit.movements.map(movement => <div key={movement.id} className="mt-2 rounded-lg border border-slate-200 p-2">
      <strong>{movement.direction === 'pickup' ? 'Retiro' : 'Entrega'} · {movementStates[movement.status] ?? movement.status}</strong>
      <p>Programación · {dateTime(movement.scheduledAt)}</p>
      <p>{movement.direction === 'pickup' ? 'Fecha real de retiro' : 'Fecha real de entrega'} · {dateTime(movement.completedAt)}</p>
      <p>{movement.direction === 'pickup' ? 'Quién retiró' : 'Quién entregó'} · {movement.completedBy ?? 'Sin registro'}</p>
      <p>{movement.address}</p>
    </div>)}</div>
  </article>
}
