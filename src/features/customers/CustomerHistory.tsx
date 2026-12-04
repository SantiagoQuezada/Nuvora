import {createPortal} from 'react-dom'
import './receipts.css'
import { useEffect,useState } from 'react'
import { Printer, ArrowLeft, ChevronRight, Search, Users, CalendarDays, ClipboardList, CreditCard, MapPin, UserRound } from 'lucide-react'
import { money } from '../../lib/supabase'
import { matchesCustomer } from './CustomerPicker'
import { OrderHistoryCard } from './OrderHistoryCard'
import type { Customer,Visit } from './Directory'

export function CustomerHistory({customers,initialId,currency,loadOrders}:{
  customers:Customer[];initialId?:string;currency:string;loadOrders:(customer:Customer,page:number)=>Promise<Visit[]>
}){
  const [selected,setSelected]=useState(initialId??'')
  const [receipts,setReceipts]=useState<Visit[]>([])
  function toggleReceipt(visit:Visit){
    setReceipts(current=>current.some(item=>item.id===visit.id)?current.filter(item=>item.id!==visit.id):[...current,visit])
  }
  const [query,setQuery]=useState('')
  const filtered=customers.filter(item=>matchesCustomer(item,query))
  const [page,setPage]=useState(0)
  const [rows,setRows]=useState<Visit[]>([])
  const [message,setMessage]=useState('')
  const customer=customers.find(item=>item.id===selected)
  useEffect(()=>{
    if(!customer)return
    let active=true
    setMessage('Cargando órdenes…')
    setRows([])
    loadOrders(customer,page).then(data=>{if(active){setRows(data);setMessage('')}})
      .catch(()=>{if(active)setMessage('No se pudo cargar el historial.')})
    return ()=>{active=false}
  },[customer,page,loadOrders])
  return <div className="stack" aria-label="Historial de clientes">
    {!customer ? <>
      <label className="directory-search"><Search size={17}/><input type="search" aria-label="Buscar cliente" placeholder="Buscar por nombre, documento o teléfono…" value={query} onChange={e=>setQuery(e.target.value)}/></label>
      <section className="panel orders-panel history-directory">
        <h2><Users size={18}/> Historial por cliente <small>{filtered.length} registros</small></h2>
        <div className="overflow-x-auto"><table><thead><tr>{['Cliente','Documento','Teléfono','Órdenes','Total cobrado','Historial'].map(label=><th key={label}>{label}</th>)}</tr></thead>
          <tbody>{filtered.map(item=><tr key={item.id}>
            <td><div className="history-contact"><span aria-hidden="true">{item.name.charAt(0)}</span><div><strong>{item.name}</strong><small>{item.email}</small></div></div></td>
            <td>{item.document_no||'—'}</td><td>{item.phone||'—'}</td><td><span className="order-counter">{item.totalOrders}</span></td>
            <td>{money(item.totalSpent,currency)}</td><td><button className="row-action" aria-label={item.name} onClick={()=>{setPage(0);setSelected(item.id)}}>Ver historial <ChevronRight size={14}/></button></td>
          </tr>)}</tbody></table></div>
        {!filtered.length && <p className="p-5 muted">No se encontraron clientes.</p>}
      </section></> : <button className="row-action justify-self-start" onClick={()=>{setReceipts([]);setSelected('')}}><ArrowLeft size={15}/> Volver al directorio</button>}
    {customer && <>
      <section className="panel history-hero">
        <UserRound size={26}/><div><h2>{customer.name}</h2><p>{customer.phone||'Sin teléfono'} · {customer.email||'Sin correo'}</p>
          <p className="mt-2 flex items-center gap-2"><MapPin size={15}/>{[customer.address,customer.district].filter(Boolean).join(' · ')||'Sin dirección'}</p>
          <p>{customer.document_type==='passport'?'Pasaporte':'Cédula'} · {customer.document_no||'Sin registrar'}</p></div>
      </section>
      <div className="history-metrics">
        <div className="panel"><ClipboardList size={18}/><strong>{customer.totalOrders}</strong><span>Órdenes</span></div>
        <div className="panel"><CreditCard size={18}/><strong>{money(customer.totalSpent,currency)}</strong><span>Total cobrado</span></div>
        <div className="panel"><CalendarDays size={18}/><strong>{customer.createdAt}</strong><span>Cliente desde</span></div>
      </div>
      <section aria-label="Órdenes del cliente" className="stack">
        {message && <p role="status">{message}</p>}
        {!message && !rows.length && <p className="panel">Este cliente aún no tiene órdenes registradas.</p>}
        {!!(rows.length||receipts.length)&&<div className="receipt-toolbar"><h3>Comprobantes de servicio</h3><button className="primary" disabled={!receipts.length} onClick={()=>window.print()}><Printer size={16}/> Imprimir seleccionados ({receipts.length})</button></div>}
        {rows.slice(0,20).map(visit=><div className="select-receipt" key={visit.id}><label><input type="checkbox" checked={receipts.some(item=>item.id===visit.id)} onChange={()=>toggleReceipt(visit)}/> Seleccionar comprobante #{visit.id.slice(0,8)}</label>
          <OrderHistoryCard visit={visit} currency={currency}/></div>)}
        {!!receipts.length&&createPortal(<div className="print-receipts">{receipts.map(visit=><section key={visit.id}><h2>{customer.name}</h2><OrderHistoryCard visit={visit} currency={currency}/></section>)}</div>,document.body)}
        {(page>0||rows.length>20) && <div className="flex justify-between gap-2">
          <button className="secondary" disabled={!page} onClick={()=>setPage(page-1)}>Anterior</button>
          <button className="secondary" disabled={rows.length<21 || !!message} onClick={()=>setPage(page+1)}>Siguiente</button>
        </div>}
      </section>
    </>}
  </div>
}
