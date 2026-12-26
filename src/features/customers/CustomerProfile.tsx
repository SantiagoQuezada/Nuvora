import './profile.css'
import {money} from '../../lib/formatting'
import {ArrowDownLeft,Banknote,Coins,ReceiptText,Wallet,CalendarDays,ClipboardList,MapPin,Phone,UserRound} from 'lucide-react'
import type {CustomerProfile as Profile} from './customerTypes'

export function orderDate(date:string|null){
  return date?new Intl.DateTimeFormat('es-DO',{dateStyle:'medium',timeZone:'America/Santo_Domingo'}).format(new Date(date)):'Sin órdenes'
}

export function CustomerProfile({customer,history}:{customer:Profile;history?:()=>void}){
  return <section className="client-summary" aria-label="Perfil del cliente">
    <header><span className="nv-avatar"><UserRound aria-hidden="true" size={22}/></span><div><h3>{customer.name}</h3>
      <span>{customer.archived?'Archivado':'Activo'} · Cliente desde {customer.createdAt}</span></div></header>
    <dl className="nv-contact">
      <div><dt><Phone size={14}/> Teléfono</dt><dd>{[customer.phone,customer.contact_phone].filter(Boolean).join(' · ')||'Sin registrar'}</dd></div>
      <div><dt>Correo electrónico</dt><dd>{customer.email||'Sin registrar'}</dd></div>
      <div><dt><MapPin size={14}/> Ubicación</dt><dd>{[customer.address,customer.district,customer.location_hint].filter(Boolean).join(' · ')||'Sin dirección registrada'}</dd></div>
      {customer.document_no&&<div><dt>{customer.document_type==='passport'?'Pasaporte':'Cédula'}</dt><dd>Finaliza en {customer.document_no.slice(-4)}</dd></div>}
      <div><dt>Instrucciones habituales</dt><dd>{customer.service_notes||'Sin instrucciones'}</dd></div>
      <div><dt><CalendarDays size={14}/> Última orden</dt><dd>{orderDate(customer.lastOrder)} · {customer.totalOrders} órdenes</dd></div>
    </dl>
    {customer.finance&&<section><h3>Resumen comercial</h3>
      {!customer.finance.length&&<p>Sin movimientos financieros registrados.</p>}
      {customer.finance.map(row=><dl className="client-ledger" key={row.currency}>
        {([
          ['Facturado neto',row.billed,ReceiptText,'blue'],['Cobrado neto',row.collected,Banknote,'teal'],
          ['Por cobrar',row.pending,Coins,'amber'],['Saldo a favor libre',row.free,Wallet,'violet'],
          ['Anticipo reservado',row.reserved,ArrowDownLeft,'cyan'],
        ] as const).map(([label,value,Icon,tone])=>
          <div key={label} data-tone={tone}><dt><Icon size={16} aria-hidden="true"/>{label}</dt><dd>{money(value,row.currency)}</dd></div>)}
      </dl>)}
    </section>}
    {history&&<button type="button" className="primary" onClick={history}><ClipboardList size={16}/> Ver historial</button>}
  </section>
}
