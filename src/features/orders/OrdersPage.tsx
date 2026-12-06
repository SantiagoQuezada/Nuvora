import {useConfirmation} from '../../components/useConfirmation'
import {financialLabels,orderLabel,type OrderFinance} from './orderFinance'
import {OrderActions} from './OrderActions'
import {useState} from 'react'
import {Check, ChevronRight, Ellipsis, ClipboardList, Package, Plus, Search} from 'lucide-react'

import {money} from '../../lib/supabase'
import type {Customer,Order,OrderStatus,Service} from '../../lib/models'
import {OrderEditor,type OrderDraft} from './OrderEditor'

const titles:Record<OrderStatus,string> = {received:'Recibido',washing:'En proceso',ready:'Listo',completed:'Entregado',cancelled:'Cancelado'}
const next:Partial<Record<OrderStatus,OrderStatus>> = {received:'washing',washing:'ready',ready:'completed'}
const date=(value:string|null)=>value?new Date(value).toLocaleDateString('es'):'—'

export function OrdersPage({currency,customers,services,orders,save,advance,canCreate=true,finance={kind:'legacy'},retryFinance}:{
  finance?:OrderFinance;retryFinance?:()=>void;canCreate?:boolean;currency:string;customers:Customer[];services:Service[];orders:Order[]
  save:(draft:OrderDraft,order?:Order)=>Promise<void>;advance:(order:Order,status:OrderStatus)=>Promise<void>
}){
  const {ask,confirmation}=useConfirmation()
  const [detail,setDetail]=useState<Order|null>(null)
  const [editing,setEditing]=useState<Order>()
  const [modal,setModal]=useState(false)
  const [query,setQuery]=useState('')
  const [filter,setFilter]=useState<OrderStatus|'all'>('all')
  const [status,setStatus]=useState('')
  const [busy,setBusy]=useState(false)
  const count=(value:OrderStatus)=>orders.filter(order=>order.status===value).length
  const customerById=new Map(customers.map(customer=>[customer.id,customer]))
  const serviceById=new Map(services.map(service=>[service.id,service]))
  const filtered=orders.filter(order=>{
    const customer=customerById.get(order.customer_id)
    return (filter==='all'||filter===order.status) && [order.order_number,order.id,customer?.name,customer?.phone,customer?.document_no]
      .some(value=>value?.toLocaleLowerCase('es').includes(query.trim().toLocaleLowerCase('es')))
  })
  const detailFinance=detail&&finance.kind==='ledger'?finance.rows[detail.id]:undefined
  const legacyEdit=detail&&finance.kind==='legacy'&&!detail.paid_at
  async function change(order:Order,state:OrderStatus){
    const cancelling=state==='cancelled'
    if(!await ask({title:cancelling?'Cancelar orden':'Cambiar estado',message:orderLabel(order)+' — '+(customerById.get(order.customer_id)?.name??'Cliente'),stateLabel:titles[state],action:cancelling?'Sí, cancelar orden':'Confirmar',danger:cancelling}))return
    setBusy(true);setStatus('')
    try{await advance(order,state);setStatus('Estado actualizado.')}
    catch{setStatus('No se pudo actualizar la orden. Actualiza la lista y vuelve a intentarlo.')}
    finally{setBusy(false)}
  }
  return <div className="stack">
    <div className="order-banner"><Package size={22}/><div><strong>{count('received')+count('washing')} órdenes activas en proceso</strong>
      <p>{count('washing')} en lavado · {count('received')} recibidas · {count('ready')} listas para entrega</p></div></div>
    <div className="flex flex-wrap gap-2" aria-label="Filtrar órdenes">
      <button className="order-pill" aria-pressed={filter==='all'} onClick={()=>setFilter('all')}>Todos ({orders.length})</button>
      {(Object.keys(titles) as OrderStatus[]).map(state=><button className="order-pill" aria-pressed={filter===state} key={state} onClick={()=>setFilter(state)}>{titles[state]} ({count(state)})</button>)}
    </div>
    <div className="flex flex-wrap justify-between gap-3">
      <label className="directory-search"><Search size={17}/>
        <input type="search" className="pl-9" aria-label="Buscar órdenes" placeholder="Buscar por número de orden, cliente, documento o teléfono…" value={query} onChange={e=>setQuery(e.target.value)}/>
      </label>
      {canCreate&&<button className="primary flex items-center gap-2" onClick={()=>{setEditing(undefined);setModal(true)}}><Plus size={16}/> Nueva Orden</button>}
    </div>
    {status && <p role="status">{status}</p>}
    {finance.kind==='error'&&<p className="error" role="alert">No se pudo verificar el estado financiero. <button className="secondary" onClick={retryFinance}>Reintentar</button></p>}
    <section className="panel orders-panel">
      <h2 className="flex items-center gap-2"><ClipboardList size={17}/> Órdenes <small className="muted">({filtered.length} resultados)</small></h2>
      <div className="overflow-x-auto"><table><thead><tr>{['Orden','Cliente','Servicios','Estado','Fecha est.','Total','Pago','Acción'].map(label=><th key={label}>{label}</th>)}</tr></thead>
        <tbody>{filtered.map(order=>{
          const customer=customerById.get(order.customer_id),following=next[order.status]
          const payment=finance.kind==='ledger'?finance.rows[order.id]:undefined
          const items=order.order_items?.length?order.order_items:[{service_name:serviceById.get(order.service_id)?.name??'Servicio',quantity:order.quantity,unit:serviceById.get(order.service_id)?.unit??'',article:null,position:1}]
          return <tr key={order.id}>
            <td><strong className="text-blue-600">{orderLabel(order)}</strong><small>{date(order.created_at)}</small>{order.branchName&&<small>{order.branchName}</small>}</td>
            <td><strong>{customer?.name??'Cliente'}</strong><small>{customer?.phone}</small></td>
            <td>{[...items].sort((a,b)=>a.position-b.position).map(item=><div key={item.position}>{item.article?item.article+' · ':''}{item.service_name} × {item.quantity} {item.unit}</div>)}</td>
            <td><span className={'order-status '+order.status}>{titles[order.status]}</span>{order.priority==='urgent'&&<small>Urgente</small>}</td>
            <td>{date(order.due_at)}</td><td><strong>{money(payment?.document_status==='issued'?payment.invoice_total??order.total:order.total,payment?.currency??currency)}</strong></td>
            <td>{payment?<><span className={'order-status '+(payment.balance===0?'ready':'washing')}>{financialLabels[payment.financial_status]}</span>
              {payment.balance!=null&&<small>Saldo {money(payment.balance,payment.currency)}</small>}
              {payment.invoice_number&&<small>{payment.invoice_number}</small>}
            </>:finance.kind==='legacy'?<span className={'order-status '+(order.paid_at?'ready':'washing')}>{order.paid_at?'Pagado':'Pendiente'}</span>
              :<small>{finance.kind==='pending'?'Consultando…':'Saldo sin verificar'}</small>}</td>
            <td><div className="row-actions">{following?<button className="row-action advance" disabled={busy} onClick={()=>change(order,following)}>Avanzar <ChevronRight size={14}/></button>
              :<span className="row-end"><Check size={14}/>{titles[order.status]}</span>}
              <button className="row-action" onClick={()=>setDetail(order)}><Ellipsis size={14}/> Más acciones</button>
            </div></td>
          </tr>
        })}</tbody>
      </table></div>
      {filtered.length===0 && <p className="p-5">No hay órdenes para mostrar.</p>}
    </section>
    {detail&&<OrderActions order={detail} payment={detailFinance} financeMode={finance.kind} currency={currency} onClose={()=>setDetail(null)} edit={(detailFinance?.can_edit||legacyEdit)&&next[detail.status]?()=>{setEditing(detail);setDetail(null);setModal(true)}:undefined} cancel={(detailFinance?.can_cancel||legacyEdit)&&next[detail.status]?()=>{setDetail(null);void change(detail,'cancelled')}:undefined}/>}
    {confirmation}
    {modal&&<OrderEditor discardDraftOnSave={!!editing&&finance.kind==='ledger'&&finance.rows[editing.id]?.document_status==='draft'} order={editing} customers={customers} services={services} currency={currency} close={()=>setModal(false)} save={async draft=>{await save(draft,editing);setFilter('all');setQuery('');setStatus(editing?'Orden actualizada.':'Orden creada.')}}/>}
  </div>
}
