import {money} from '../../lib/formatting'
import {CalendarDays,ClipboardList,MapPin,Phone,UserRound} from 'lucide-react'
import type {CustomerProfile as Profile} from './customerTypes'

export function orderDate(date:string|null){
  return date?new Intl.DateTimeFormat('es-DO',{dateStyle:'medium',timeZone:'America/Santo_Domingo'}).format(new Date(date)):'Sin órdenes'
}

export function CustomerProfile({customer,history}:{customer:Profile;history?:()=>void}){
  return <section className="client-summary">
    <header><UserRound aria-hidden="true" size={24}/><div><h3>{customer.name}</h3>
      <span>{customer.archived?'Archivado':'Activo'} · Registro {customer.createdAt}</span></div></header>
    <dl>
      <div><dt><Phone size={14}/> Contacto</dt><dd>{[customer.phone,customer.contact_phone,customer.email].filter(Boolean).join(' · ')||'Sin contacto registrado'}</dd></div>
      <div><dt><MapPin size={14}/> Ubicación</dt><dd>{[customer.address,customer.district,customer.location_hint].filter(Boolean).join(' · ')||'Sin dirección registrada'}</dd></div>
      {customer.document_no&&<div><dt>{customer.document_type==='passport'?'Pasaporte':'Cédula'}</dt><dd>Finaliza en {customer.document_no.slice(-4)}</dd></div>}
      <div><dt>Instrucciones habituales</dt><dd>{customer.service_notes||'Sin instrucciones'}</dd></div>
      <div><dt><CalendarDays size={14}/> Última orden</dt><dd>{orderDate(customer.lastOrder)} · {customer.totalOrders} órdenes</dd></div>
    </dl>
    {customer.finance&&<section><h3>Resumen comercial</h3>
      {!customer.finance.length&&<p>Sin movimientos financieros registrados.</p>}
      {customer.finance.map(row=><dl className="client-ledger" key={row.currency}>
        {Object.entries({'Facturado neto':row.billed,'Cobrado neto':row.collected,'Por cobrar':row.pending,'Saldo a favor libre':row.free,'Anticipo reservado':row.reserved}).map(([label,value])=>
          <div key={label}><dt>{label}</dt><dd>{money(value,row.currency)}</dd></div>)}
      </dl>)}
    </section>}
    {history&&<button type="button" className="primary" onClick={history}><ClipboardList size={16}/> Ver historial</button>}
  </section>
}
