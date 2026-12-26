import {operationalTitles,Deadline,operationalState} from './OrderTracking'
import {dominicanDay} from './ReceiptFields'
import './order-list.css'
import {Skeleton} from '../../components/Loading'
import {priceSourceLabels} from '../catalog/catalogIntegrationApi'
import {useConfirmation} from '../../components/useConfirmation'
import {useActionSuccess} from '../../components/ActionFeedback'
import {financialLabels,orderLabel,type OrderFinance} from './orderFinance'
import {OrderActions} from './OrderActions'
import {useEffect,useMemo,useState} from 'react'
import {Check, ChevronRight, Ellipsis, ClipboardList, Package, Plus, Search} from 'lucide-react'

import {money} from '../../lib/formatting'
import type {Customer,FinancialStatus,Order,OrderStatus,Service} from '../../lib/models'
import {OrderEditor,type LoadOrderQuote,type OrderDraft} from './OrderEditor'
import type {SearchCustomers} from '../customers/CustomerPicker'

const titles:Record<OrderStatus,string> = {received:'Recibido',washing:'En proceso',ready:'Listo',completed:'Entregado',cancelled:'Cancelado'}
const next:Partial<Record<OrderStatus,OrderStatus>> = {received:'washing',washing:'ready',ready:'completed'}
const orderDate=new Intl.DateTimeFormat('es-DO',{day:'2-digit',month:'short',year:'numeric',timeZone:'America/Santo_Domingo'})
const date=(value:string|null)=>value?orderDate.format(new Date(value)):'—'
export type OrderPageQuery={operational?:string;search:string;status:OrderStatus|'all';financial:FinancialStatus|'';document:string;from:string;to:string;page:number}
export const orderPageKey=(query:OrderPageQuery)=>JSON.stringify([query.operational??"",query.search,query.status,query.financial,query.document,query.from,query.to,query.page])
type RemoteOrderPage={operations?:Record<string,number>;key:string;total:number;counts:Partial<Record<OrderStatus,number>>;loading:boolean;error?:string;request:(query:OrderPageQuery)=>void}

export function OrdersPage({currency,customers,services,orders,save,advance,quote,searchCustomers,readPreference,remote,canCreate=true,finance={kind:'legacy'},retryFinance,openInvoice,openPayments,openCollection}:{
  readPreference?:(id:string,signal:AbortSignal)=>Promise<string>;openInvoice?:(order:string,invoice?:string,draft?:boolean)=>void;openPayments?:(reference:string)=>void;openCollection?:(order:string,advance:boolean)=>void;finance?:OrderFinance;retryFinance?:()=>void;canCreate?:boolean;currency:string;customers:Customer[];services:Service[];orders:Order[]
  save:(draft:OrderDraft,order?:Order)=>Promise<void>;advance:(order:Order,status:OrderStatus)=>Promise<void>;quote?:LoadOrderQuote;searchCustomers?:SearchCustomers;remote?:RemoteOrderPage
}){
  const {ask,confirmation}=useConfirmation()
  const success=useActionSuccess()
  const [detail,setDetail]=useState<Order|null>(null)
  const [editing,setEditing]=useState<Order>()
  const [modal,setModal]=useState(false)
  const [query,setQuery]=useState('')
  const [operational,setOperational]=useState('')
  const [filter,setFilter]=useState<OrderStatus|'all'>('all')
  const [financialFilter,setFinancialFilter]=useState<FinancialStatus|''>('')
  const [documentFilter,setDocumentFilter]=useState('')
  const [orderDates,setOrderDates]=useState({from:'',to:''})
  const [page,setPage]=useState(0)
  const invalidDates=!!orderDates.from&&!!orderDates.to&&orderDates.to<orderDates.from
  const request=remote?.request
  const requested={operational,search:query,status:filter,financial:financialFilter,document:documentFilter,...orderDates,page}
  const pending=!!remote&&(remote.loading||remote.key!==orderPageKey(requested))
  useEffect(()=>{if(request&&!invalidDates)request({operational,search:query,status:filter,financial:financialFilter,document:documentFilter,...orderDates,page})},[request,invalidDates,operational,query,filter,financialFilter,documentFilter,orderDates,page])
  const [status,setStatus]=useState('')
  const [busy,setBusy]=useState(false)
  const count=(value:OrderStatus)=>remote?remote.counts[value]??0:orders.filter(order=>order.status===value).length
  const totalOrders=remote?Object.values(remote.counts).reduce((sum,value)=>sum+(value??0),0):orders.length
  const customerById=useMemo(()=>new Map(customers.map(customer=>[customer.id,customer])),[customers])
  const serviceById=useMemo(()=>new Map(services.map(service=>[service.id,service])),[services])
  const filtered=remote?orders:orders.filter(order=>{
    const customer=customerById.get(order.customer_id)
    const financeRow=finance.kind==='ledger'?finance.rows[order.id]:undefined
    const day=dominicanDay(new Date(order.created_at))
    return (!operational||operationalState(order,operational))&&!invalidDates&&(!orderDates.from||day>=orderDates.from)&&(!orderDates.to||day<=orderDates.to)
      &&(!financialFilter||financeRow?.financial_status===financialFilter)
      &&(!documentFilter||(financeRow?.document_status??'none')===documentFilter)
      &&(filter==='all'||filter===order.status) && [order.order_number,order.id,customer?.name,customer?.phone,customer?.document_no]
      .some(value=>value?.toLocaleLowerCase('es').includes(query.trim().toLocaleLowerCase('es')))
  })
  const pageSize=25
  const matchingCount=remote?remote.total:filtered.length
  const lastPage=Math.max(0,Math.ceil(matchingCount/pageSize)-1)
  const currentPage=remote?page:Math.min(page,lastPage)
  const pageOrders=remote?(pending||invalidDates||remote.error?[]:orders):filtered.slice(currentPage*pageSize,(currentPage+1)*pageSize)
  useEffect(()=>{if(remote&&!pending&&!remote.error&&page>lastPage)setPage(lastPage)},[pending,remote?.error,page,lastPage])
  const detailFinance=detail&&finance.kind==='ledger'?finance.rows[detail.id]:undefined
  const legacyEdit=detail&&finance.kind==='legacy'&&!detail.paid_at
  async function change(order:Order,state:OrderStatus){
    const cancelling=state==='cancelled'
    if(!await ask({title:cancelling?'Cancelar orden':'Cambiar estado',message:orderLabel(order)+' — '+(customerById.get(order.customer_id)?.name??'Cliente'),stateLabel:titles[state],action:cancelling?'Sí, cancelar orden':'Confirmar',danger:cancelling}))return
    setBusy(true);setStatus('')
    try{await advance(order,state);success(cancelling?'Orden cancelada correctamente.':'Estado de la orden actualizado correctamente.')}
    catch{setStatus('No se pudo actualizar la orden. Actualiza la lista y vuelve a intentarlo.')}
    finally{setBusy(false)}
  }
  return <div className="stack nv-orders" lang="es-DO">
    <div className="nv-operational" aria-label="Seguimiento en esta sucursal">
      {Object.entries(operationalTitles).map(([value,name])=><button key={value} type="button" aria-pressed={operational===value} onClick={()=>{setOperational(value===operational?'':value);setFilter('all');setPage(0)}}>
        <span>{name}</span><strong>{remote?(pending?'—':remote.operations?.[value]??0):orders.filter(o=>operationalState(o,value)).length}</strong>
      </button>)}
    </div>
    <div className="order-banner"><Package size={22}/><div><strong>{count('received')+count('washing')} en preparación</strong>
      <p>{count('received')} recibidas · {count('washing')} en proceso</p></div>
      <div><strong>{count('ready')} listas para entrega</strong><p>Pendientes de retiro o envío</p></div></div>
    <div className="flex flex-wrap gap-2" aria-label="Filtrar órdenes">
      <button className="order-pill" aria-pressed={filter==='all'} onClick={()=>{setFilter('all');setPage(0)}}>Todos ({totalOrders})</button>
      {(Object.keys(titles) as OrderStatus[]).map(state=><button className="order-pill" aria-pressed={filter===state} key={state} onClick={()=>{setFilter(state);setPage(0)}}>{titles[state]} ({count(state)})</button>)}
    </div>
    <div className="flex flex-wrap justify-between gap-3">
      <label className="directory-search"><Search size={17}/>
        <input type="search" className="pl-9" aria-label="Buscar órdenes" placeholder="Número, etiqueta, cliente o teléfono…" value={query} maxLength={120} onChange={e=>{setQuery(e.target.value);setPage(0)}}/>
      </label>
      {canCreate&&<button data-action="create" className="primary flex items-center gap-2" onClick={()=>{setEditing(undefined);setModal(true)}}><Plus size={16}/> Nueva Orden</button>}
    </div>
    <fieldset lang="es-DO" className="panel order-list-filters">
      <legend>Filtros de recepción y pago</legend>
      <label>Recepción desde<input type="date" value={orderDates.from} max={orderDates.to||undefined} onChange={e=>{setOrderDates({...orderDates,from:e.target.value});setPage(0)}}/></label>
      <label>Recepción hasta<input type="date" value={orderDates.to} min={orderDates.from||undefined} aria-invalid={invalidDates} onChange={e=>{setOrderDates({...orderDates,to:e.target.value});setPage(0)}}/></label>
      {finance.kind==='ledger'&&<>
        <label>Estado financiero<select value={financialFilter} onChange={e=>{setFinancialFilter(e.target.value as FinancialStatus|'');setPage(0)}}>
          <option value="">Todos</option>
          {Object.entries(financialLabels).map(([value,label])=><option key={value} value={value}>{label}</option>)}
        </select></label>
        <label>Documento<select value={documentFilter} onChange={e=>{setDocumentFilter(e.target.value);setPage(0)}}>
          <option value="">Todos</option><option value="none">Sin factura</option><option value="draft">Borrador</option><option value="issued">Emitida</option>
        </select></label>
      </>}
      {(query||operational||filter!=='all'||financialFilter||documentFilter||orderDates.from||orderDates.to)&&<button className="secondary" onClick={()=>{
        setOperational('');setQuery('');setFilter('all');setOrderDates({from:'',to:''});setFinancialFilter('');setDocumentFilter('');setPage(0)
      }}>Limpiar filtros</button>}
      <small className="nv-date-hint">Fechas de recepción · Hora dominicana (UTC−4). El formato de entrada depende del navegador.</small>
      {invalidDates&&<p role="alert" className="error">La fecha final debe ser igual o posterior a la inicial.</p>}
    </fieldset>
    {status && <p role="status">{status}</p>}
    {finance.kind==='error'&&<p className="error" role="alert">No se pudo verificar el estado financiero. <button className="secondary" onClick={retryFinance}>Reintentar</button></p>}
    <section className="panel orders-panel">
      <h2 className="flex items-center gap-2"><ClipboardList size={17}/> Órdenes <small className="muted">{pending||invalidDates||remote?.error?'—':`(${matchingCount} resultados)`}</small></h2>
      {pending&&!invalidDates&&<Skeleton kind="table">Consultando órdenes…</Skeleton>}
      {!pending&&remote?.error&&<p role="alert" className="error p-4">{remote.error} <button className="secondary" onClick={retryFinance}>Reintentar</button></p>}
      <div className="overflow-x-auto" role="region" aria-label="Listado de órdenes" tabIndex={0}><table className="orders-data-table"><thead><tr>{['Orden','Cliente','Servicios','Estado','Entrega est.','Total','Pago','Acción'].map(label=><th scope="col" key={label}>{label}</th>)}</tr></thead>
        <tbody>{pageOrders.map(order=>{
          const customer=customerById.get(order.customer_id),following=next[order.status]
          const payment=finance.kind==='ledger'?finance.rows[order.id]:undefined
          const items=order.order_items?.length?order.order_items:[{service_name:serviceById.get(order.service_id)?.name??'Servicio',quantity:order.quantity,unit:serviceById.get(order.service_id)?.unit??'',article:null,position:1,commercial_price:null,unit_price:order.unit_price??null}]
          return <tr key={order.id}>
            <td data-label="Orden"><strong className="text-blue-600">{orderLabel(order)}</strong>{order.reference&&<small className="nv-reference">{order.reference}</small>}<small>{date(order.created_at)}</small>{order.branchName&&<small>{order.branchName}</small>}</td>
            <td data-label="Cliente"><strong>{customer?.name??'Cliente'}</strong><small>{customer?.phone}</small></td>
            <td data-label="Servicios">{[...items].sort((a,b)=>a.position-b.position).map(item=><div key={item.position}>{item.article?item.article+' · ':''}{item.service_name} × {item.quantity} {item.unit}</div>)}
              {items.some(item=>item.commercial_price?.source)&&<details className="muted"><summary>Tarifas registradas</summary>
                {items.filter(item=>item.commercial_price?.source).map(item=><small className="block" key={item.position}>{item.service_name} · {item.unit_price===null?'':money(item.unit_price,currency)+' · '}{priceSourceLabels[item.commercial_price!.source]}</small>)}
              </details>}</td>
            <td data-label="Estado de la orden"><span className={'order-status '+order.status}>{titles[order.status]}</span>{order.priority==='urgent'&&<small>Urgente</small>}</td>
            <td data-label="Fecha estimada"><Deadline order={order}/></td><td data-label="Importe"><strong>{money(payment?.document_status==='issued'?payment.invoice_total??order.total:order.total,payment?.currency??currency)}</strong></td>
            <td data-label="Pago">{payment?<><span className={'order-status '+(payment.balance===0?'ready':'washing')}>{financialLabels[payment.financial_status]}</span>
              {payment.balance!=null&&<small className="nv-order-due"><span>Saldo</span> <strong>{money(payment.balance,payment.currency)}</strong></small>}
              {payment.invoice_number&&<small>{payment.invoice_number}</small>}
            </>:finance.kind==='legacy'?<span className={'order-status '+(order.paid_at?'ready':'washing')}>{order.paid_at?'Pagado':'Pendiente'}</span>
              :<small>{finance.kind==='pending'?'Consultando…':'Saldo sin verificar'}</small>}</td>
            <td className="orders-card-actions" data-label="Acciones"><div className="row-actions">{following?<button data-action="advance" className="row-action advance" disabled={busy} onClick={()=>change(order,following)}>Avanzar <ChevronRight size={14}/></button>
              :<span className="row-end"><Check size={14}/>{titles[order.status]}</span>}
              <button className="row-action" onClick={()=>setDetail(order)}><Ellipsis size={14}/> Más acciones</button>
            </div></td>
          </tr>
        })}</tbody>
      </table></div>
      {lastPage>0&&<footer className="order-list-pages">
        <button className="secondary" disabled={!currentPage||pending||invalidDates} onClick={()=>setPage(currentPage-1)}>Anterior</button>
        <span>Página {currentPage+1} de {lastPage+1}</span>
        <button className="secondary" disabled={currentPage>=lastPage||pending||invalidDates} onClick={()=>setPage(currentPage+1)}>Siguiente</button>
      </footer>}
      {!matchingCount&&!pending&&!remote?.error&&!invalidDates && <p className="p-5">No hay órdenes para mostrar.</p>}
    </section>
    {detail&&<OrderActions order={detail} payment={detailFinance} openInvoice={openInvoice&&detailFinance&&detail.status!=='cancelled'&&detailFinance.financial_status!=='historical'
      ?()=>openInvoice(detail.id,detailFinance.invoice_id??undefined,detailFinance.document_status==='draft'):undefined}
      openCollection={openCollection&&detailFinance&&(detailFinance.balance??0)>0
        ?()=>openCollection(detail.id,detailFinance.document_status!=='issued'):undefined}
      openPayments={openPayments&&detailFinance&&(detailFinance.applied>0||detailFinance.received>0)
        ?()=>openPayments(detailFinance.invoice_number??detailFinance.order_number):undefined} financeMode={finance.kind} currency={currency} onClose={()=>setDetail(null)} edit={(detailFinance?.can_edit||legacyEdit)&&next[detail.status]?()=>{setEditing(detail);setDetail(null);setModal(true)}:undefined} cancel={(detailFinance?.can_cancel||legacyEdit)&&next[detail.status]?()=>{setDetail(null);void change(detail,'cancelled')}:undefined}/>}
    {confirmation}
    {modal&&<OrderEditor readPreference={readPreference} discardDraftOnSave={!!editing&&finance.kind==='ledger'&&finance.rows[editing.id]?.document_status==='draft'} order={editing} customers={customers} services={services} quote={quote} searchCustomers={searchCustomers} currency={currency} close={()=>setModal(false)} save={async draft=>{await save(draft,editing);setOperational('');setFilter('all');setQuery('');setFinancialFilter('');setDocumentFilter('');setOrderDates({from:'',to:''});setPage(0);setStatus('');success(editing?'Orden actualizada correctamente.':'Orden creada correctamente.')}}/>}
  </div>
}
