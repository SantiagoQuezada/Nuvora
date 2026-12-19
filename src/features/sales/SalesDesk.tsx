import {saleMatch} from './search'
import {useEffect,useRef,useState} from 'react'
import {createPortal} from 'react-dom'
import {Banknote,CreditCard,ArrowRight,CheckCircle,Search,Receipt,Printer} from 'lucide-react'
import type {Customer,Order,Service} from '../../lib/models'
import {localDay, money} from '../../lib/formatting'
import './sales.css'
import {useActionSuccess} from '../../components/ActionFeedback'

const methods=[{id:'cash',label:'Efectivo',hint:'Pago en físico',Icon:Banknote},{id:'debit',label:'Tarjeta de débito',hint:'Débito bancario',Icon:CreditCard},{id:'credit',label:'Tarjeta de crédito',hint:'Crédito bancario',Icon:CreditCard},{id:'transfer',label:'Transferencia',hint:'Transferencia bancaria',Icon:ArrowRight}]
const statuses={ready:'Listo',received:'Recibido',completed:'Entregado',washing:'En proceso',cancelled:'Cancelado'}
const number=(o:Order)=>o.id.startsWith('ORD-')?o.id:'#'+o.id.slice(0,8)
function lines(o:Order,services:Service[]){
  if(o.order_items?.length)return [...o.order_items].sort((a,b)=>a.position-b.position)
  const service=services.find(s=>s.id===o.service_id)
  return [{article:null,service_name:o.service_name??service?.name??'Servicio',quantity:o.quantity,unit:service?.unit??'',unit_price:o.unit_price??o.total/o.quantity}]
}
type Data={orders:Order[];customers:Customer[];services:Service[];currency:string;brand:string;pay:(o:Order,m:string)=>Promise<Order>}
export function SalesDesk({orders,customers,services,currency,brand,pay}:Data){
  const success=useActionSuccess()
  const [filter,setFilter]=useState('current')
  const [page,setPage]=useState(0)
  const [search,setSearch]=useState('')
  const [active,setActive]=useState<Order|null>(null)
  const [method,setMethod]=useState('')
  const [busy,setBusy]=useState(false)
  const [error,setError]=useState('')
  const dialog=useRef<HTMLDialogElement>(null)
  useEffect(()=>{if(active&&!dialog.current?.open)dialog.current?.showModal()},[active])
  const customer=(o:Order)=>customers.find(c=>c.id===o.customer_id)?.name??'Cliente'
  const pending=orders.filter(o=>!o.paid_at&&o.status!=='cancelled')
  const paid=orders.filter(o=>o.paid_at).sort((a,b)=>b.paid_at!.localeCompare(a.paid_at!))
  const today=paid.filter(o=>localDay(new Date(o.paid_at!))===localDay(new Date()))
  function findRows(history:boolean){
    const source=history?(filter==='paid'?paid:today):pending
    return source.filter(o=>['current','paid','pending'].includes(filter)||o.status===filter)
      .map(o=>({o,score:saleMatch(customer(o),o.id,search)})).filter(m=>m.score>0)
      .sort((a,b)=>b.score-a.score).map(m=>m.o)
  }
  const sum=(rows:Order[])=>money(rows.reduce((n,o)=>n+Math.round(o.total*100),0)/100,currency)
  function open(o:Order){setMethod('');setError('');setActive(o)}
  async function collect(){
    if(!active||active.paid_at||!method||busy)return
    setBusy(true);setError('')
    try{setActive(await pay(active,method));success('Cobro registrado correctamente.')}
    catch{setError('No se pudo confirmar el pago. Revisa los cobros registrados antes de volver a intentarlo.')}
    finally{setBusy(false)}
  }
  function detail(o:Order){return <section className="sale-detail"><small>Detalle de la orden</small>{lines(o,services).map((line,i)=><div key={i}>
    <span>{line.article&&line.article+' · '}{line.service_name} × {line.quantity} {line.unit}</span><span>{money(Math.round(line.quantity*Math.round(line.unit_price*100))/100,currency)}</span></div>)}
    <div className="sale-total"><b>Total</b><b>{money(o.total,currency)}</b></div></section>}
  function invoice(o:Order){return <article className="sale-invoice"><b>{brand}</b><h2>Factura de la orden {number(o)}</h2><p>{customer(o)}</p>{o.branchName&&<p>{o.branchName}</p>}<p>{new Date(o.paid_at!).toLocaleString('es')} · {methods.find(m=>m.id===o.payment_method)?.label??(o.payment_method==='card'?'Tarjeta':o.payment_method==='wallet'?'Yape / Plin':'Método sin registrar')}</p>{detail(o)}</article>}
  return <div className="sales-desk stack"><div className="sale-stats">{[[sum(today),'Ingresos del día',today.length+' pagos registrados'],[pending.length,'Pendientes de cobro','Órdenes por cobrar'],[sum(pending),'Total pendiente','Monto por cobrar']].map(([value,label,sub])=><div key={label} className="panel"><strong>{value}</strong><p>{label}</p><small>{sub}</small></div>)}</div>
    <div className="flex flex-wrap items-center gap-3"><label className="directory-search"><Search size={16}/><input type="search" aria-label="Buscar orden o cliente" placeholder="Buscar orden o cliente…" value={search} onChange={e=>{setSearch(e.target.value);setPage(0)}}/></label>
      <select aria-label="Filtrar ventas" value={filter} onChange={e=>{setFilter(e.target.value);setPage(0)}}>
        <option value="current">Pendientes y cobros de hoy</option><option value="pending">Todos los pendientes</option>
        {Object.entries(statuses).filter(([k])=>k!=='cancelled').map(([k,v])=><option value={k} key={k}>{v} · pendiente</option>)}
        <option value="paid">Cobros registrados · todas las fechas</option></select></div>
    {(filter==='paid'?[true]:filter==='current'?[false,true]:[false]).map(history=>{const rows=findRows(history);const paged=history&&filter==='paid';const currentPage=Math.min(page,Math.max(0,Math.ceil(rows.length/25)-1));return <section className="sale-list panel" key={String(history)}><header><h2>{history?(filter==='paid'?'Cobros registrados':'Cobros registrados hoy'):'Órdenes pendientes de pago'}</h2><small>{rows.length} {history?'pagos registrados':'órdenes por cobrar'}</small></header>
      {(paged?rows.slice(currentPage*25,currentPage*25+25):rows).map(o=><div className="sale-row" key={o.id}><span className={'sale-icon '+o.status}><Receipt size={17}/></span><div className="sale-person"><b>{number(o)}</b> <span className={'order-status '+o.status}>{statuses[o.status]}</span><p>{customer(o)}</p>{o.branchName&&<small>{o.branchName}</small>}<small>{lines(o,services).map(l=>(l.article||l.service_name)+' ×'+l.quantity).join(' · ')}</small></div>
      <div className="sale-price"><strong>{money(o.total,currency)}</strong><small>{(history?o.paid_at:o.due_at)?.slice(0,10)}</small></div><button data-action={history?'view':'payment'} className="primary" onClick={()=>open(o)}>{history?<Receipt size={15}/>:<CreditCard size={15}/>} {history?'Ver factura':'Cobrar'}</button></div>)}
      {paged&&rows.length>25&&<footer className="flex justify-between items-center gap-3 p-4"><button className="secondary" disabled={!currentPage} onClick={()=>setPage(currentPage-1)}>Anterior</button><small>Página {currentPage+1} de {Math.ceil(rows.length/25)}</small><button className="secondary" disabled={(currentPage+1)*25>=rows.length} onClick={()=>setPage(currentPage+1)}>Siguiente</button></footer>}
      {!rows.length&&<p className="p-5 muted">Sin resultados.</p>}</section>})}
    {active&&<dialog className="sale-modal" ref={dialog} aria-label={active.paid_at?'Factura':'Registrar pago'} onCancel={e=>{e.preventDefault();if(!busy)setActive(null)}}>
      {active.paid_at?<>{invoice(active)}<footer><button className="secondary" onClick={()=>setActive(null)}>Cerrar</button><button className="primary" onClick={()=>window.print()}><Printer size={16}/> Imprimir factura</button></footer>
        {createPortal(<div className="sale-print">{invoice(active)}</div>,document.body)}</>:<>
        <header><h2><Receipt size={16}/> Registrar Pago</h2><small>{number(active)} · {customer(active)}</small></header><main>{detail(active)}
        <fieldset disabled={busy}><legend>Método de pago</legend>{methods.map(({id,label,hint,Icon})=><label key={id}><Icon size={17}/><span>{label}<small>{hint}</small></span><input type="radio" name="pay-method" value={id} checked={method===id} onChange={()=>setMethod(id)}/></label>)}</fieldset>
        {error&&<p className="error" role="alert">{error}</p>}</main><footer><button className="secondary" disabled={busy} onClick={()=>setActive(null)}>Cancelar</button><button className="primary" disabled={!method||busy} onClick={collect}><CheckCircle size={16}/>{busy?'Registrando…':'Confirmar pago'}</button></footer></>}
    </dialog>}
  </div>
}

