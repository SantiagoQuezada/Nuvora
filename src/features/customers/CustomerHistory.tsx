import {createPortal} from 'react-dom'
import './receipts.css'
import { useEffect,useState } from 'react'
import { Printer, ArrowLeft, ChevronRight, Search, Users, CalendarDays, ClipboardList, CreditCard, MapPin, UserRound } from 'lucide-react'
import {money} from '../../lib/formatting'
import { matchesCustomer } from './CustomerPicker'
import { OrderHistoryCard } from './OrderHistoryCard'
import {directoryPageKey} from './customerTypes'
import type { Customer,Visit,RemoteDirectory,HistoryFilters } from './customerTypes'

function customerTotals(customer:Customer,currency:string){
  return customer.totalSpentByCurrency?.length
    ?customer.totalSpentByCurrency.map(total=>money(total.net,total.currency)).join(' · ')
    :money(customer.totalSpent,currency)
}

export function CustomerHistory({customers,initialId,currency,loadOrders,loadFunds,openReceivable,remote}:{
  loadFunds?:(customer:Customer)=>Promise<{currency:string;free:number;reserved:number}[]>;customers:Customer[];initialId?:string;currency:string;loadOrders:(customer:Customer,page:number,filters?:HistoryFilters,signal?:AbortSignal)=>Promise<Visit[]>;openReceivable?:(id:string)=>void;remote?:RemoteDirectory
}){
  const [selected,setSelected]=useState(initialId??'')
  const [receipts,setReceipts]=useState<Visit[]>([])
  function toggleReceipt(visit:Visit){
    setReceipts(current=>current.some(item=>item.id===visit.id)?current.filter(item=>item.id!==visit.id):[...current,visit])
  }
  const [query,setQuery]=useState('')
  const [directoryPage,setDirectoryPage]=useState(0)
  const request=remote?.request
  useEffect(()=>{if(!selected)request?.(query,directoryPage)},[request,query,directoryPage,selected])
  const directoryPending=!!remote&&(remote.loading||remote.key!==directoryPageKey(query,directoryPage,selected))
  const filtered=remote?(directoryPending||remote.error?[]:customers):customers.filter(item=>matchesCustomer(item,query))
  const [page,setPage]=useState(0)
  const [orders,setOrders]=useState<Visit[]>([])
  const [filters,setFilters]=useState<HistoryFilters>({from:'',to:'',order:''})
  function filter(next:typeof filters){
    setFilters(next)
    setPage(0)
    setReceipts([])
  }
  const invalid=!!filters.from&&!!filters.to&&filters.from>filters.to
  const number=filters.order.trim().replace(/^#/,'').toLowerCase()
  const matches=orders.filter(visit=>{
    const date=new Date(visit.date)
    const day=[date.getFullYear(),String(date.getMonth()+1).padStart(2,'0'),String(date.getDate()).padStart(2,'0')].join('-')
    return !invalid&&(!filters.from||day>=filters.from)&&(!filters.to||day<=filters.to)&&[visit.id,visit.orderNumber].some(value=>value?.toLowerCase().includes(number))
  })
  const [loadedHistoryKey,setLoadedHistoryKey]=useState('')
  const historyKey=JSON.stringify([selected,page,filters.from,filters.to,filters.order])
  const historyPending=!!remote&&!!selected&&!invalid&&loadedHistoryKey!==historyKey
  const rows=remote?(invalid||historyPending?[]:orders):matches.slice(page*20,page*20+21)
  const [message,setMessage]=useState('')
  const customer=customers.find(item=>item.id===selected)
  const [funds,setFunds]=useState<{customerId:string;rows:{currency:string;free:number;reserved:number}[];error?:boolean}>()
  useEffect(()=>{
    if(!customer||!loadFunds)return
    let active=true
    loadFunds(customer).then(rows=>{if(active)setFunds({customerId:customer.id,rows})}).catch(()=>{if(active)setFunds({customerId:customer.id,rows:[],error:true})})
    return ()=>{active=false}
  },[customer,loadFunds])
  useEffect(()=>{
    if(!customer||invalid)return
    let active=true
    const controller=new AbortController()
    setMessage('Cargando órdenes…')
    setOrders([])
    async function collect(target:Customer){
      if(remote){const data=await loadOrders(target,page,filters,controller.signal);if(active){setOrders(data);setMessage('');setLoadedHistoryKey(historyKey)}return}
      const all:Visit[]=[]
      for(let batch=0;active;batch++){
        const data=await loadOrders(target,batch)
        all.push(...data.slice(0,20))
        if(data.length<=20)break
      }
      if(active){setOrders(all);setMessage('')}
    }
    const timer=window.setTimeout(()=>{collect(customer).catch(()=>{if(active){setMessage('No se pudo cargar el historial.');setLoadedHistoryKey(historyKey)}})},remote?200:0)
    return ()=>{active=false;window.clearTimeout(timer);controller.abort()}
  },[customer,loadOrders,!!remote,remote?page:0,remote?filters:undefined,invalid])
  return <div className="stack" aria-label="Historial de clientes">
    {!customer ? <>
      <label className="directory-search"><Search size={17}/><input type="search" aria-label="Buscar cliente" placeholder="Buscar por nombre, documento o teléfono…" value={query} onChange={e=>{setQuery(e.target.value);setDirectoryPage(0);setSelected('')}}/></label>
      <section className="panel orders-panel history-directory">
        <h2><Users size={18}/> Historial por cliente <small>{directoryPending?'—':remote?.total??filtered.length} registros</small></h2>
        {directoryPending&&<p role="status" className="module-loading">Consultando clientes…</p>}
        {!directoryPending&&remote?.error&&<p role="alert" className="error p-4">{remote.error} <button className="secondary" onClick={remote.retry}>Reintentar</button></p>}
        <div className="overflow-x-auto" role="region" aria-label="Historial por cliente" tabIndex={0}><table><thead><tr>{['Cliente','Documento','Teléfono','Órdenes','Total cobrado','Historial'].map(label=><th scope="col" key={label}>{label}</th>)}</tr></thead>
          <tbody>{filtered.map(item=><tr key={item.id}>
            <td><div className="history-contact"><span aria-hidden="true">{item.name.charAt(0)}</span><div><strong>{item.name}</strong><small>{item.email}{item.archived&&' · Archivado'}</small></div></div></td>
            <td>{item.document_no||'—'}</td><td>{item.phone||'—'}</td><td><span className="order-counter">{item.totalOrders}</span></td>
            <td>{customerTotals(item,currency)}</td><td><button className="row-action" aria-label={'Ver historial de '+item.name} onClick={()=>{setPage(0);setReceipts([]);setLoadedHistoryKey('');setSelected(item.id)}}>Ver historial <ChevronRight size={14}/></button></td>
          </tr>)}</tbody></table></div>
        {remote&&remote.total>25&&<footer className="order-list-pages"><button className="secondary" disabled={!directoryPage||directoryPending} onClick={()=>setDirectoryPage(n=>n-1)}>Anterior</button><span>Página {directoryPage+1} de {Math.ceil(remote.total/25)}</span><button className="secondary" disabled={(directoryPage+1)*25>=remote.total||directoryPending} onClick={()=>setDirectoryPage(n=>n+1)}>Siguiente</button></footer>}
        {!filtered.length&&!directoryPending&&!remote?.error && <p className="p-5 muted">No se encontraron clientes.</p>}
        {selected&&remote&&!remote.loading&&!customer&&<button className="secondary" onClick={()=>setSelected('')}>Volver al directorio</button>}
      </section></> : <button className="row-action justify-self-start" onClick={()=>{setReceipts([]);setSelected('')}}><ArrowLeft size={15}/> Volver al directorio</button>}
    {customer && <>
      <section className="panel history-hero">
        <UserRound size={26}/><div><h2>{customer.name}</h2>{customer.archived&&<p>Cliente archivado</p>}<p>{customer.phone||'Sin teléfono'} · {customer.email||'Sin correo'}</p>
          <p className="mt-2 flex items-center gap-2"><MapPin size={15}/>{[customer.address,customer.district].filter(Boolean).join(' · ')||'Sin dirección'}</p>
          <p>{customer.document_type==='passport'?'Pasaporte':'Cédula'} · {customer.document_no||'Sin registrar'}</p></div>
      </section>
      <div className="history-metrics">
        <div className="panel"><ClipboardList size={18}/><strong>{customer.totalOrders}</strong><span>Órdenes</span></div>
        <div className="panel"><CreditCard size={18}/><strong>{customerTotals(customer,currency)}</strong><span>Total cobrado</span></div>
        <div className="panel"><CalendarDays size={18}/><strong>{customer.createdAt}</strong><span>Cliente desde</span></div>
      </div>
      {funds?.customerId===customer.id&&funds.error&&<p className="muted" role="status">Saldo a favor temporalmente no disponible.</p>}
      {funds?.customerId===customer.id&&funds.rows.length>0&&<section className="panel" aria-label="Fondos del cliente">
        <h3>Fondos del cliente</h3>
        {funds.rows.map(row=><p key={row.currency}>{row.currency} · Disponible <strong>{money(row.free,row.currency)}</strong> · Anticipos reservados {money(row.reserved,row.currency)}</p>)}
      </section>}
      <section aria-label="Órdenes del cliente" className="stack">
        <div className="panel history-filter-grid">
          <label>Pedido desde<input type="date" value={filters.from} onChange={e=>filter({...filters,from:e.target.value})}/></label>
          <label>Pedido hasta<input type="date" value={filters.to} onChange={e=>filter({...filters,to:e.target.value})}/></label>
          <label>Número de orden<input type="search" placeholder="Número completo o parcial" value={filters.order} onChange={e=>filter({...filters,order:e.target.value})}/></label>
          <button className="secondary" onClick={()=>filter({from:'',to:'',order:''})}>Limpiar filtros</button>
          {invalid&&<p className="management-alert w-full" role="alert">La fecha final debe ser igual o posterior a la inicial.</p>}
        </div>
        {(historyPending||message) && !invalid && <p role="status">{historyPending?'Cargando órdenes…':message}</p>}
        {!historyPending && !message && !invalid && !rows.length && <p className="panel">{orders.length?'No hay comprobantes que coincidan con los filtros.':'Este cliente aún no tiene órdenes registradas.'}</p>}
        {!!(rows.length||receipts.length)&&<div className="receipt-toolbar"><h3>Comprobantes de servicio</h3><button className="primary" disabled={!receipts.length} onClick={()=>window.print()}><Printer size={16}/> Imprimir seleccionados ({receipts.length})</button></div>}
        {rows.slice(0,20).map(visit=><div className="select-receipt" key={visit.id}><label><input type="checkbox" checked={receipts.some(item=>item.id===visit.id)} onChange={()=>toggleReceipt(visit)}/> Seleccionar comprobante {visit.orderNumber??'#'+visit.id.slice(0,8)}</label>
          <OrderHistoryCard visit={visit} currency={currency}/>
          {openReceivable&&visit.financial?.document_status==='issued'&&(visit.financial.balance??0)>0&&
            <button className="secondary" onClick={()=>openReceivable(visit.id)}>Ver cuenta por cobrar en Ventas</button>}</div>)}
        {!!receipts.length&&createPortal(<div className="print-receipts">{receipts.map(visit=><section key={visit.id}><h2>{customer.name}</h2><OrderHistoryCard visit={visit} currency={currency}/></section>)}</div>,document.body)}
        {(page>0||rows.length>20) && <div className="flex justify-between gap-2">
          <button className="secondary" disabled={!page||historyPending} onClick={()=>setPage(page-1)}>Anterior</button>
          <button className="secondary" disabled={rows.length<21 || !!message || historyPending} onClick={()=>setPage(page+1)}>Siguiente</button>
        </div>}
      </section>
    </>}
  </div>
}
