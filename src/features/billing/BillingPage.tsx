import {useEffect,useMemo,useState} from 'react'
import type {Laundry} from '../../lib/models'
import {money} from '../../lib/supabase'
import {billingApi,type BillingApi,type BillingOrder,type Receipt,type Invoice} from './billingApi'
import {DocumentDialog,InvoiceDocument,PaymentReceipt} from './BillingDocuments'
import {CorrectionDialog,type CorrectionTarget} from './CorrectionDialog'
import {PaymentModal} from './PaymentModal'
import {DraftReview} from './DraftReview'
import {CreateDraftDialog} from './InvoiceTerms'
import {ServiceTaxSettings} from './ServiceTaxSettings'
import {BillingPager,BillingSearch,BillingToolbar,OrderBalance,billingTabs} from './BillingList'
import './billing.css'

type History={id:string;payment_number:string;customer:string;amount:number;currency:string;status:string;paid_at:string;methods:number}
type Debt={id:string;order_id:string;invoice_number:string;customer_name_snapshot:string;balance:number;currency:string;due_at:string|null;overdue_days:number}
type List={orders:BillingOrder[];history:History[];receivables:Debt[]}
const empty:List={orders:[],history:[],receivables:[]}
export function BillingPage({laundry,branch,sales=false,onMovement,apiOverride}:{laundry:Laundry;branch:string;sales?:boolean;onMovement?:()=>void;apiOverride?:BillingApi}){
  const api=useMemo(()=>apiOverride??billingApi(laundry.id,branch),[apiOverride,laundry.id,branch])
  const [tab,setTab]=useState<keyof List>('orders'),[search,setSearch]=useState(''),[page,setPage]=useState(0),[version,setVersion]=useState(0)
  const [list,setList]=useState<List>(empty),[loading,setLoading]=useState(true),[error,setError]=useState(''),[busy,setBusy]=useState(false)
  const [order,setOrder]=useState<BillingOrder>(),[receipt,setReceipt]=useState<Receipt>(),[invoice,setInvoice]=useState<Invoice>()
  const [canCorrect,setCanCorrect]=useState(false),[correction,setCorrection]=useState<CorrectionTarget>(),[notice,setNotice]=useState('')
  useEffect(()=>{
    let current=true
    api<boolean>('correction_access',{}).then(allowed=>{if(current)setCanCorrect(allowed===true)}).catch(()=>{if(current)setCanCorrect(false)})
    return ()=>{current=false}
  },[api])
  const [taxSettings,setTaxSettings]=useState(false),[canSetTax,setCanSetTax]=useState(false)
  useEffect(()=>{
    if(sales)return
    let current=true
    api<boolean>('tax_access',{}).then(allowed=>{if(current)setCanSetTax(allowed===true)}).catch(()=>{if(current)setCanSetTax(false)})
    return ()=>{current=false}
  },[api,sales])
  const [draft,setDraft]=useState<BillingOrder>(),[newDraft,setNewDraft]=useState<BillingOrder>()
  useEffect(()=>{
    let current=true;setLoading(true);setError('');setList(empty)
    const timer=setTimeout(()=>{api<List[keyof List]>(tab,{search,page}).then(rows=>{if(current)setList({...empty,[tab]:rows})})
      .catch(e=>{if(current)setError(e.message)}).finally(()=>{if(current)setLoading(false)})},180)
    return ()=>{current=false;clearTimeout(timer)}
  },[api,tab,search,page,version])
  async function act(task:()=>Promise<void>){if(busy)return;setBusy(true);setError('');try{await task()}catch(e){setError(e instanceof Error?e.message:'No se pudo completar la operación.')}finally{setBusy(false)}}
  function viewInvoice(id:string,order:string){void act(async()=>setInvoice(await api<Invoice>('invoice',{invoice:id,order})))}
  const activeTab=billingTabs.find(item=>item.key===tab)!
  const count=list[tab].length
  return <section className="bill-page">
    <BillingToolbar sales={sales} canSetTax={canSetTax} onTax={()=>setTaxSettings(true)}/>
    <nav className="billing-tabs" aria-label="Consultas de facturación">{billingTabs.map(({key,label,icon:Icon})=>
      <button type="button" aria-current={tab===key?'page':undefined} key={key} onClick={()=>{setTab(key);setSearch('');setPage(0)}}>
        <Icon size={17} aria-hidden="true"/>{label}
      </button>)}</nav>
    <div className="billing-results panel">
      <header className="billing-results-header">
        <div><h3>{activeTab.label}</h3><p>{loading?'Consultando…':count===25?'25 en esta página':count===1?'1 resultado':count+' resultados'}</p></div>
        <BillingSearch label={activeTab.search} value={search} onChange={value=>{setSearch(value);setPage(0)}}/>
      </header>
      {error&&<div role="alert" className="billing-message is-error"><span>{error}</span><button className="secondary" onClick={()=>setVersion(v=>v+1)}>Actualizar</button></div>}
      {notice&&<p className="billing-message is-success" role="status">{notice}</p>}
      {loading&&<p className="billing-empty" role="status">Cargando {activeTab.label.toLowerCase()}…</p>}
      {!loading&&!error&&!count&&<div className="billing-empty">
        <activeTab.icon size={24} aria-hidden="true"/>
        <strong>{search.trim()?'La búsqueda no encontró coincidencias.':activeTab.empty}</strong>
        {search.trim()&&<button className="secondary" onClick={()=>{setSearch('');setPage(0)}}>Ver todos</button>}
      </div>}
      {!!count&&<ul className="billing-list" aria-label={activeTab.label}>
        {list.orders.map(o=><li key={o.id}>
          <div className="billing-cell"><strong>{o.customer}</strong><span>{o.invoice_number?o.invoice_number+' · ':''}Orden {o.financial?.order_number??o.id.slice(0,8)}</span></div>
          <OrderBalance order={o} currency={laundry.currency}/>
          <div className="bill-actions">
            {o.status==='draft'&&<button className="primary" disabled={busy} onClick={()=>setDraft(o)}>Revisar y emitir</button>}
            {o.balance>0&&<button className={o.status==='issued'?'primary':'secondary'} disabled={busy} onClick={()=>setOrder(o)}>{o.status==='issued'?'Cobrar':'Anticipo'}</button>}
            {o.invoice?<button className="secondary" disabled={busy} onClick={()=>viewInvoice(o.invoice!,o.id)}>Ver documento</button>
              :<button disabled={busy} className="primary" onClick={()=>setNewDraft(o)}>Crear borrador</button>}
            {canCorrect&&o.status==='issued'&&o.invoice&&<button className="secondary" disabled={busy} onClick={()=>{setNotice('');setCorrection({kind:'credit',invoice:o.invoice!,label:o.invoice_number??o.customer,currency:laundry.currency})}}>Nota de crédito</button>}
          </div>
        </li>)}
        {list.history.map(r=><li key={r.id}>
          <div className="billing-cell"><strong>{r.payment_number} · {r.customer}</strong><span>{new Date(r.paid_at).toLocaleString('es-DO')} · {r.methods} {r.methods===1?'método':'métodos'}</span></div>
          <div className="billing-cell billing-amount"><strong>{money(r.amount,r.currency)}</strong><span className="billing-badge" data-tone={r.status==='voided'?'neutral':'green'}>{r.status==='voided'?'Anulado':'Confirmado'}</span></div>
          <div className="bill-actions">
            <button className="secondary" disabled={busy} onClick={()=>void act(async()=>setReceipt(await api<Receipt>('receipt',{payment:r.id})))}>Ver recibo</button>
          </div>
        </li>)}
        {list.receivables.map(d=><li key={d.id}>
          <div className="billing-cell"><strong>{d.customer_name_snapshot}</strong><span>{d.invoice_number} · {d.due_at?'Vence '+d.due_at:'Sin vencimiento'}</span></div>
          <div className="billing-cell billing-amount"><strong>{money(d.balance,d.currency)}</strong>
            <span className="billing-badge" data-tone={d.overdue_days>0?'red':'amber'}>{d.overdue_days>0?d.overdue_days+' días de atraso':'Por cobrar'}</span>
          </div>
          <div className="bill-actions"><button className="secondary" disabled={busy} onClick={()=>viewInvoice(d.id,d.order_id)}>Ver factura</button></div>
        </li>)}
      </ul>}
      <BillingPager count={count} loading={loading} page={page} change={setPage}/>
    </div>
    {order&&<PaymentModal order={order} currency={laundry.currency} api={api} close={()=>{setOrder(undefined);setVersion(v=>v+1)}} done={r=>{setOrder(undefined);setReceipt(r);setVersion(v=>v+1);onMovement?.()}}/>}
    {receipt&&<DocumentDialog title="Recibo" close={()=>setReceipt(undefined)}
      actions={canCorrect&&receipt.status==='confirmed'&&receipt.source!=='legacy'&&
        <button className="secondary" onClick={()=>{
          setCorrection({kind:'payment',payment:receipt.id,label:receipt.number,currency:receipt.currency})
          setReceipt(undefined)
          setNotice('')
        }}>Corregir cobro</button>}>
      <PaymentReceipt receipt={receipt}/>
    </DocumentDialog>}
    {invoice&&<DocumentDialog title="Factura" close={()=>setInvoice(undefined)}><InvoiceDocument invoice={invoice}/></DocumentDialog>}
    {taxSettings&&<ServiceTaxSettings api={api} close={()=>{setTaxSettings(false);setVersion(v=>v+1)}}/>}
    {correction&&<CorrectionDialog target={correction} api={api} close={()=>{setCorrection(undefined);setVersion(v=>v+1)}} done={message=>{setCorrection(undefined);setNotice(message);setVersion(v=>v+1);onMovement?.()}}/>}
    {newDraft&&<CreateDraftDialog api={api} order={newDraft} currency={laundry.currency} canOfferCredit={canCorrect}
      close={()=>setNewDraft(undefined)} created={invoiceId=>{
        setDraft({...newDraft,invoice:invoiceId,status:'draft'})
        setNewDraft(undefined)
        setVersion(v=>v+1)
      }}/>}
    {draft&&<DraftReview order={draft} currency={laundry.currency} api={api} canDiscount={canCorrect} close={()=>{setDraft(undefined);setVersion(v=>v+1)}} discarded={()=>{setDraft(undefined);setNotice('Borrador descartado.');setVersion(v=>v+1)}} issued={()=>{setDraft(undefined);setNotice('Factura interna emitida.');setVersion(v=>v+1);onMovement?.()}}/>}
  </section>
}
