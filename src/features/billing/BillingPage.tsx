import {useEffect,useMemo,useState} from 'react'
import type {Laundry} from '../../lib/models'
import {money} from '../../lib/supabase'
import {billingApi,type BillingOrder,type Receipt,type Invoice} from './billingApi'
import {DocumentDialog,InvoiceDocument,PaymentReceipt} from './BillingDocuments'
import {PaymentModal} from './PaymentModal'
import {useConfirmation} from '../../components/useConfirmation'
import './billing.css'

type History={id:string;payment_number:string;customer:string;amount:number;currency:string;status:string;paid_at:string;methods:number}
type Debt={id:string;order_id:string;invoice_number:string;customer_name_snapshot:string;balance:number;currency:string;due_at:string|null;overdue_days:number}
type List={orders:BillingOrder[];history:History[];receivables:Debt[]}
const empty:List={orders:[],history:[],receivables:[]}
export function BillingPage({laundry,branch,sales=false,onMovement}:{laundry:Laundry;branch:string;sales?:boolean;onMovement?:()=>void}){
  const api=useMemo(()=>billingApi(laundry.id,branch),[laundry.id,branch])
  const [tab,setTab]=useState<keyof List>('orders'),[search,setSearch]=useState(''),[page,setPage]=useState(0),[version,setVersion]=useState(0)
  const [list,setList]=useState<List>(empty),[loading,setLoading]=useState(true),[error,setError]=useState(''),[busy,setBusy]=useState(false)
  const [order,setOrder]=useState<BillingOrder>(),[receipt,setReceipt]=useState<Receipt>(),[invoice,setInvoice]=useState<Invoice>()
  const {ask,confirmation}=useConfirmation()
  useEffect(()=>{
    let current=true;setLoading(true);setError('');setList(empty)
    const timer=setTimeout(()=>{api<List[keyof List]>(tab,{search,page}).then(rows=>{if(current)setList({...empty,[tab]:rows})})
      .catch(e=>{if(current)setError(e.message)}).finally(()=>{if(current)setLoading(false)})},180)
    return ()=>{current=false;clearTimeout(timer)}
  },[api,tab,search,page,version])
  async function act(task:()=>Promise<void>){if(busy)return;setBusy(true);setError('');try{await task()}catch(e){setError(e instanceof Error?e.message:'No se pudo completar la operación.')}finally{setBusy(false)}}
  function viewInvoice(id:string,order:string){void act(async()=>setInvoice(await api<Invoice>('invoice',{invoice:id,order})))}
  return <section className="panel bill-page"><h2>{sales?'Ventas y cobros':'Facturación interna'}</h2>
    <nav aria-label="Consultas de facturación">{(['orders','history','receivables'] as const).map((key,i)=><button className={tab===key?'primary':'secondary'} key={key} onClick={()=>{setTab(key);setSearch('');setPage(0)}}>{['Órdenes y facturas','Historial de cobros','Cuentas por cobrar'][i]}</button>)}</nav>
    <label>Buscar<input type="search" value={search} placeholder="Cliente o número de documento" onChange={e=>{setSearch(e.target.value);setPage(0)}}/></label>
    {error&&<p role="alert" className="error">{error} <button onClick={()=>setVersion(v=>v+1)}>Actualizar</button></p>}
    {loading?<p role="status">Cargando…</p>:!error&&!list[tab].length?<p>Sin resultados.</p>:null}
    <ul>{list.orders.map(o=><li key={o.id}><div><strong>{o.customer}</strong><p>{o.invoice_number??(o.invoice?'Borrador':'Sin factura')} · Orden {o.id.slice(0,8)}</p></div>
      <div><b>{money(o.invoice_total??o.provisional,laundry.currency)}</b><p>Saldo {money(o.balance,laundry.currency)}</p></div><div className="bill-actions">
      {o.invoice?<button className="secondary" onClick={()=>viewInvoice(o.invoice!,o.id)}>Ver documento</button>:<button disabled={busy} className="secondary" onClick={()=>void act(async()=>{await api('draft',{order:o.id,revision:o.revision,condition:'cash'});setVersion(v=>v+1)})}>Crear borrador</button>}
      {o.status==='draft'&&<button disabled={busy} className="primary" onClick={()=>void act(async()=>{if(await ask({title:'Emitir factura interna',message:o.customer+' · '+money(o.invoice_total!,laundry.currency),action:'Emitir'})){await api('issue',{order:o.id,invoice:o.invoice});setVersion(v=>v+1)}})}>Emitir</button>}
      {o.balance>0&&<button className="primary" onClick={()=>setOrder(o)}>{o.status==='issued'?'Cobrar':'Anticipo'}</button>}</div></li>)}
    {list.history.map(r=><li key={r.id}><div><strong>{r.payment_number} · {r.customer}</strong><p>{new Date(r.paid_at).toLocaleString('es-DO')} · {r.methods} método(s) · {r.status==='voided'?'Anulado':'Confirmado'}</p></div><b>{money(r.amount,r.currency)}</b><button className="secondary" onClick={()=>void act(async()=>setReceipt(await api<Receipt>('receipt',{payment:r.id})))}>Ver recibo</button></li>)}
    {list.receivables.map(d=><li key={d.id}><div><strong>{d.customer_name_snapshot}</strong><p>{d.invoice_number} · {d.due_at??'Sin vencimiento'} · {d.overdue_days} días vencidos</p></div><b>{money(d.balance,d.currency)}</b><button className="secondary" onClick={()=>viewInvoice(d.id,d.order_id)}>Ver factura</button></li>)}</ul>
    <footer><button className="secondary" disabled={!page||loading} onClick={()=>setPage(p=>p-1)}>Anterior</button><span>Página {page+1}</span><button className="secondary" disabled={list[tab].length<25||loading} onClick={()=>setPage(p=>p+1)}>Siguiente</button></footer>
    {order&&<PaymentModal order={order} currency={laundry.currency} api={api} close={()=>{setOrder(undefined);setVersion(v=>v+1)}} done={r=>{setOrder(undefined);setReceipt(r);setVersion(v=>v+1);onMovement?.()}}/>}
    {receipt&&<DocumentDialog title="Recibo" close={()=>setReceipt(undefined)}><PaymentReceipt receipt={receipt}/></DocumentDialog>}
    {invoice&&<DocumentDialog title="Factura" close={()=>setInvoice(undefined)}><InvoiceDocument invoice={invoice}/></DocumentDialog>}
    {confirmation}
  </section>
}
