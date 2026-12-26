import {Skeleton} from '../../components/Loading'
import {useEffect,useMemo,useRef,useState} from 'react'
import type {Laundry} from '../../lib/models'
import {money} from '../../lib/formatting'
import {billingApi,type BillingApi,type BillingOrder,type Receipt,type Invoice} from './billingApi'
import {DocumentDialog,InvoiceDocument,PaymentReceipt,CorrectionPaper,type CorrectionDocument} from './BillingDocuments'
import {CorrectionDialog,type CorrectionTarget} from './CorrectionDialog'
import {PaymentModal} from './PaymentModal'
import {DraftReview} from './DraftReview'
import {AllocationDialog,type AllocationContext,type AvailableFund,type BatchSelection} from './AllocationDialog'
import {useCollectionRecovery} from './useCollectionRecovery'
import {useCorrectionRecovery,type PendingCorrection} from './useCorrectionRecovery'
import {resolveCashRequest} from '../cash/cashRequest'
import {InvoiceFilters,InvoiceMetrics,SalesFilters,SalesMetrics,emptySalesFilter,salesHistoryToday,type SalesFilter} from './SalesCollections'
import {useConfirmation} from '../../components/useConfirmation'
import {useActionSuccess} from '../../components/ActionFeedback'
import {BillingPager,BillingSearch,BillingToolbar,OrderBalance,billingTabs} from './BillingList'
import './billing.css'

type History={net?:number;refunded?:number;method_names?:string;actor?:string;id:string;payment_number:string;customer:string;amount:number;currency:string;status:string;paid_at:string;methods:number}
type List={credit_notes:CorrectionDocument[];refund_documents:CorrectionDocument[];pending:BillingOrder[];advances:BillingOrder[];unbilled:BillingOrder[];drafts:BillingOrder[];issued:BillingOrder[];history:History[];funds:AvailableFund[]}
const empty:List={credit_notes:[],refund_documents:[],pending:[],advances:[],unbilled:[],drafts:[],issued:[],history:[],funds:[]}
const invoiceTabs=['unbilled','drafts','issued','credit_notes']
export type SalesLink={id:string;advance:boolean;auto?:boolean}
export type InvoiceLink={order:string;invoice?:string;draft?:boolean}
export function BillingPage({laundry,branch,sales=false,onMovement,apiOverride,onSales,initialOrder,initialInvoice,initialHistory}:{laundry:Laundry;branch:string;sales?:boolean;onMovement?:()=>void;apiOverride?:BillingApi;onSales?:(link?:SalesLink)=>void;initialOrder?:SalesLink;initialInvoice?:InvoiceLink;initialHistory?:string}){
  const api=useMemo(()=>apiOverride??billingApi(laundry.id,branch),[apiOverride,laundry.id,branch])
  const [correctionPaper,setCorrectionPaper]=useState<CorrectionDocument>()
  const [allocation,setAllocation]=useState<AllocationContext>()
  const [batch,setBatch]=useState<BatchSelection>()
  const recovery=useCollectionRecovery(laundry.id,branch,!!apiOverride)
  const corrections=useCorrectionRecovery(laundry.id,!!apiOverride)
  const {ask,confirmation}=useConfirmation()
  const success=useActionSuccess()
  const [tab,setTab]=useState<keyof List>(sales?(initialHistory?'history':initialOrder?.advance?'advances':'pending'):initialInvoice?.draft?'drafts':initialInvoice?.invoice?'issued':'unbilled'),[search,setSearch]=useState(initialHistory??initialOrder?.id??initialInvoice?.order??''),[page,setPage]=useState(0),[version,setVersion]=useState(0)
  const [filters,setFilters]=useState<SalesFilter>(emptySalesFilter),[hasMore,setHasMore]=useState(false)
  const [list,setList]=useState<List>(empty),[loading,setLoading]=useState(true),[error,setError]=useState(''),[busy,setBusy]=useState(false)
  const [order,setOrder]=useState<BillingOrder>(),[receipt,setReceipt]=useState<Receipt>(),[invoice,setInvoice]=useState<Invoice>()
  const [draft,setDraft]=useState<BillingOrder>()
  const opened=useRef(false)
  useEffect(()=>{
    if(opened.current||!sales||!initialOrder?.auto||recovery.attempt)return
    const target=list.pending.find(row=>row.id===initialOrder.id)
    if(target){opened.current=true;setOrder(target)}
  },[initialOrder,list.pending,recovery.attempt,sales])
  useEffect(()=>{
    if(!initialInvoice||sales||opened.current||initialInvoice.invoice&&!initialInvoice.draft)return
    const target=[...list.unbilled,...list.drafts].find(row=>row.id===initialInvoice.order)
    if(target){opened.current=true;setDraft(target)}
  },[initialInvoice,list.unbilled,list.drafts,sales])
  useEffect(()=>{
    if(!initialInvoice?.invoice||initialInvoice.draft||sales)return
    let current=true
    api<Invoice>('invoice',initialInvoice).then(value=>{if(current)setInvoice(value)})
      .catch(e=>{if(current)setError(e instanceof Error?e.message:'No se pudo abrir la factura.')})
    return ()=>{current=false}
  },[api,initialInvoice,sales])
  const [canCorrect,setCanCorrect]=useState(false),[correction,setCorrection]=useState<CorrectionTarget>(),[notice,setNotice]=useState('')
  const [correctionRetry,setCorrectionRetry]=useState<PendingCorrection>()
  const correctionCheck=useRef(false)
  useEffect(()=>{
    let current=true
    api<boolean>('correction_access',{}).then(allowed=>{if(current)setCanCorrect(allowed===true)}).catch(()=>{if(current)setCanCorrect(false)})
    return ()=>{current=false}
  },[api])
  useEffect(()=>{
    let current=true
    setLoading(true);setError('');setList(empty);setHasMore(false)
    if(filters.from&&filters.to&&filters.to<filters.from){setLoading(false);return}
    const stage=tab==='drafts'?'draft':tab
    const command=invoiceTabs.includes(tab)?tab==='credit_notes'?'invoice_notes':'invoice_queue':tab==='pending'?'sales_due':tab==='advances'?'sales_advance':tab==='history'?'sales_history':tab
    const params={search,page,stage,from:filters.from||null,to:filters.to||null,state:filters.state,method:filters.method,operation:filters.operation,condition:filters.condition}
    const timer=setTimeout(()=>{
      api<List[keyof List]>(command,params).then(rows=>{
        if(current){setList({...empty,[tab]:rows.slice(0,25)});setHasMore(rows.length>25)}
      }).catch(e=>{if(current)setError(e.message)}).finally(()=>{if(current)setLoading(false)})
    },180)
    return ()=>{current=false;clearTimeout(timer)}
  },[api,tab,sales,search,page,version,filters])
  async function act(task:()=>Promise<void>){if(busy)return;setBusy(true);setError('');try{await task()}catch(e){setError(e instanceof Error?e.message:'No se pudo completar la operación.')}finally{setBusy(false)}}
  function viewCorrection(kind:'credit'|'refund',id:string){
    void act(async()=>setCorrectionPaper(await api<CorrectionDocument>(kind==='credit'?'credit_document':'refund_document',{id})))
  }
  function viewInvoice(id:string,order:string){void act(async()=>setInvoice(await api<Invoice>('invoice',{invoice:id,order})))}
  async function checkAttempt(close:boolean){
    const key=recovery.attempt
    if(!key)return
    if(close&&!await ask({title:'Cerrar intento de cobro',message:'Se consultará el resultado en el servidor. Si el cobro no llegó a registrarse, este intento quedará cerrado definitivamente.',action:'Consultar y cerrar',danger:true}))return
    void act(async()=>{
      const result=await api<{state:'processed'|'unconfirmed'|'closed';receipt?:Receipt}>(close?'collection_close':'collection_status',{key})
      if(result.state==='unconfirmed'){
        setNotice('El servidor todavía no confirma este intento. Puedes volver a consultar o cerrarlo desde aquí.')
        return
      }
      recovery.tracker?.resolved(key)
      if(result.receipt){setReceipt(result.receipt);onMovement?.()}
      setNotice(result.state==='processed'?'Recibo recuperado.':'Intento cerrado. Puedes iniciar un nuevo cobro.')
      setVersion(v=>v+1)
    })
  }
  async function checkCorrection(action:'check'|'retry'|'stop'){
    const attempt=corrections.attempt
    if(!attempt||busy||correctionCheck.current)return
    correctionCheck.current=true
    try{
      if(action==='stop'&&!await ask({title:'Dejar de esperar',message:'Si la corrección ya se registró, se conserva. Si sigue pendiente, se bloqueará cualquier envío tardío.',action:'Consultar y cerrar'}))return
      await act(async()=>{
        const result=await resolveCashRequest(laundry.id,'correction',attempt.key,action==='stop')
        if(result.status!=='unknown'){
          corrections.resolved(attempt.key)
          setVersion(v=>v+1)
          if(result.status==='rejected'){setNotice('Solicitud cerrada sin registrar la corrección.');return}
          const doc=result.document
          success('Corrección confirmada.',doc&&result.branch===branch?()=>viewCorrection('refund',doc):undefined)
          onMovement?.()
          return
        }
        if(action==='retry'&&attempt.branch===branch&&canCorrect){
          setCorrectionRetry(attempt)
          setCorrection({kind:'payment',payment:attempt.payment,label:'Solicitud pendiente',currency:attempt.currency})
          return
        }
        setNotice('La corrección sigue sin confirmar. Puedes volver a verificarla o cerrar la solicitud.')
      })
    }finally{correctionCheck.current=false}
  }
  const activeTab=billingTabs.find(item=>item.key===tab)!
  const tabs=billingTabs.filter(item=>invoiceTabs.includes(item.key)!==sales)
  const count=list[tab].length
  return <section className="bill-page">
    <BillingToolbar sales={sales} onSales={onSales&&(()=>onSales())}/>
    {sales?<SalesMetrics api={api} version={version}/>:<InvoiceMetrics api={api} version={version} currency={laundry.currency}/>}
    {corrections.attempt&&!correction&&<div className="billing-message" role="status">
      <span>Hay una devolución o anulación pendiente de confirmar.</span>
      <div className="bill-actions">
        <button className="secondary" disabled={busy} onClick={()=>void checkCorrection('check')}>Verificar corrección</button>
        {canCorrect&&corrections.attempt.branch===branch&&<button className="secondary" disabled={busy} onClick={()=>void checkCorrection('retry')}>Reintentar corrección</button>}
        <button className="secondary" disabled={busy} onClick={()=>void checkCorrection('stop')}>Dejar de esperar</button>
      </div>
    </div>}
    <nav className="billing-tabs" aria-label="Consultas de facturación">{tabs.map(({key,label,icon:Icon})=>
      <button type="button" aria-current={tab===key?'page':undefined} key={key} onClick={()=>{setTab(key);setSearch('');setPage(0);setFilters(key==='history'?salesHistoryToday():emptySalesFilter)}}>
        <Icon size={17} aria-hidden="true"/>{label}
      </button>)}</nav>
    {sales&&recovery.attempt&&!order&&!batch&&<div className="billing-message is-error" role="status">
      <span>Hay un intento de cobro por verificar en esta sucursal.</span>
      <div className="bill-actions">
        <button className="secondary" disabled={busy} onClick={()=>void checkAttempt(false)}>Verificar resultado</button>
        <button className="secondary" disabled={busy} onClick={()=>void checkAttempt(true)}>Cerrar intento</button>
      </div>
    </div>}
    <div className="billing-results panel">
      <header className="billing-results-header">
        <div><h3>{activeTab.label}</h3><p>{loading?'Consultando…':count===25?'25 en esta página':count===1?'1 resultado':count+' resultados'}</p></div>
        <BillingSearch label={activeTab.search} value={search} onChange={value=>{setSearch(value);setPage(0)}}/>
      </header>
      {sales&&tab!=='funds'&&tab!=='refund_documents'&&<SalesFilters history={tab==='history'} filters={filters} change={value=>{setFilters(value);setPage(0)}}/>}
      {!sales&&<InvoiceFilters documentDates={tab==='issued'||tab==='credit_notes'} condition={tab==='drafts'||tab==='issued'} filters={filters} change={value=>{setFilters(value);setPage(0)}}/>}
      {error&&<div role="alert" className="billing-message is-error"><span>{error}</span><button className="secondary" onClick={()=>setVersion(v=>v+1)}>Actualizar</button></div>}
      {notice&&<p className="billing-message is-success" role="status">{notice}</p>}
      {loading&&<Skeleton kind="table">Cargando {activeTab.label.toLowerCase()}…</Skeleton>}
      {!loading&&!error&&!count&&<div className="billing-empty">
        <activeTab.icon size={24} aria-hidden="true"/>
        <strong>{search.trim()?'La búsqueda no encontró coincidencias.':activeTab.empty}</strong>
        {search.trim()&&<button className="secondary" onClick={()=>{setSearch('');setPage(0)}}>Ver todos</button>}
      </div>}
      {!!count&&<ul className="billing-list" aria-label={activeTab.label}>
        {[...list.unbilled,...list.drafts,...list.issued,...list.pending,...list.advances].map(o=><li key={o.id}>
          <div className="billing-cell"><strong>{o.customer}</strong><span>{o.invoice_number?o.invoice_number+' · ':''}Orden {o.order_number??o.financial?.order_number??'sin folio'}</span>
            {o.services&&<small>{o.services}</small>}
            {(o.issued_at??o.created_at)&&<small>{new Date((o.issued_at??o.created_at)!).toLocaleDateString('es-DO',{timeZone:'America/Santo_Domingo'})}{o.payment_condition?' · '+(o.payment_condition==='credit'?'Crédito':'Contado'):''}</small>}
          </div>
          <OrderBalance order={o} currency={o.currency??laundry.currency}/>
          <div className="bill-actions">
            {!sales&&o.status!=='issued'&&<button className="primary" disabled={busy} onClick={()=>setDraft(o)}>{o.status==='draft'?'Continuar factura':'Facturar'}</button>}
            {sales&&o.balance>0&&<button data-action="payment" className="primary" disabled={busy||!!recovery.attempt} onClick={()=>setOrder(o)}>{o.status==='issued'?'Cobrar':'Registrar anticipo'}</button>}
            {o.status==='issued'&&o.invoice&&<button className={sales?'secondary':'primary'} disabled={busy} onClick={()=>viewInvoice(o.invoice!,o.id)}>Ver factura</button>}
            {!sales&&o.status==='issued'&&o.balance>0&&onSales&&<button className="secondary" onClick={()=>onSales({id:o.id,advance:false})}>Ir al cobro</button>}
            {((sales&&o.invoice&&o.customer_id)||(!sales&&canCorrect&&o.status==='issued'&&o.invoice))&&<details className="billing-more">
              <summary>Más acciones</summary>
              {sales?<button className="secondary" disabled={busy||!!recovery.attempt} onClick={()=>setAllocation({
                customerId:o.customer_id!,customer:o.customer,currency:o.currency??laundry.currency,
              })}>Seleccionar varias facturas</button>
              :<button data-action="edit" className="secondary" disabled={busy} onClick={()=>{setNotice('');setCorrection({kind:'credit',invoice:o.invoice!,label:o.invoice_number??o.customer,currency:o.currency??laundry.currency})}}>Nota de crédito</button>}
            </details>}
          </div>
        </li>)}
        {list.history.map(r=><li key={r.id}>
          <div className="billing-cell"><strong>{r.payment_number} · {r.customer}</strong><span>{new Date(r.paid_at).toLocaleString('es-DO')} · {r.method_names??(r.methods+' '+(r.methods===1?'método':'métodos'))}</span></div>
          <div className="billing-cell billing-amount"><strong>{money(r.net??r.amount,r.currency)}</strong>{!!r.refunded&&<small>Original {money(r.amount,r.currency)} · Devuelto {money(r.refunded,r.currency)}</small>}<span className="billing-badge" data-tone={r.status==='voided'?'neutral':'green'}>{r.status==='voided'?'Anulado':r.refunded?'Con devolución':'Confirmado'}</span></div>
          <div className="bill-actions">
            <button data-action="view" className="secondary" disabled={busy} onClick={()=>void act(async()=>setReceipt(await api<Receipt>('receipt',{payment:r.id})))}>Ver recibo</button>
          </div>
        </li>)}
        {[...list.credit_notes,...list.refund_documents].map(d=><li key={d.id}>
          <div className="billing-cell"><strong>{d.number??'Registro histórico'} · {d.customer??'Cliente'}</strong>
            <span>{d.original} · {new Date(d.issued_at).toLocaleDateString('es-DO',{timeZone:'America/Santo_Domingo'})}</span>{d.reason&&<small>{d.reason}</small>}</div>
          <div className="billing-cell billing-amount"><strong>{money(d.total,d.currency)}</strong></div>
          <div className="bill-actions"><button className="secondary" disabled={busy} onClick={()=>viewCorrection(d.kind,d.id)}>Ver documento</button></div>
        </li>)}
        {list.funds.map(f=><li key={f.id}>
          <div className="billing-cell"><strong>{f.customer} · {f.payment_number}</strong>
            <span>{new Date(f.paid_at).toLocaleDateString('es-DO')} · Cobrado {money(f.amount,f.currency)}</span>
            {f.refunded>0&&<span>Devuelto {money(f.refunded,f.currency)}</span>}
          </div>
          <div className="billing-cell billing-amount"><strong>{money(f.available,f.currency)}</strong>
            <span className="billing-badge" data-tone={f.reserved?'amber':'green'}>{f.reserved?'Anticipo reservado':'Disponible'}</span>
          </div>
          <div className="bill-actions">
            <button data-action="view" className="secondary" disabled={busy} onClick={()=>void act(async()=>setReceipt(await api<Receipt>('receipt',{payment:f.id})))}>Ver recibo</button>
            {canCorrect&&!f.reserved&&<button className="primary" disabled={busy} onClick={()=>setAllocation({
              customerId:f.customer_id,customer:f.customer,currency:f.currency,fund:f,
            })}>Aplicar a facturas</button>}
          </div>
        </li>)}
      </ul>}
      <BillingPager hasMore={hasMore} loading={loading} page={page} change={setPage}/>
    </div>
    {allocation&&<AllocationDialog context={allocation} api={api} close={()=>setAllocation(undefined)}
      continueToPayment={selection=>{setAllocation(undefined);setBatch(selection)}}
      applied={()=>{setAllocation(undefined);success('Fondos aplicados correctamente.');setVersion(v=>v+1);onMovement?.()}}/>}
    {batch&&<PaymentModal batch={batch} currency={batch.currency} api={api} tracker={recovery.tracker}
      close={()=>{setBatch(undefined);setVersion(v=>v+1)}} done={r=>{setBatch(undefined);success('Cobro registrado correctamente.',()=>setReceipt(r));setVersion(v=>v+1);onMovement?.()}}/>}
    {order&&<PaymentModal tracker={recovery.tracker} order={order} currency={order.currency??laundry.currency} api={api} close={()=>{setOrder(undefined);setVersion(v=>v+1)}} done={r=>{setOrder(undefined);success(r.advance?'Anticipo registrado correctamente.':'Cobro registrado correctamente.',()=>setReceipt(r));setVersion(v=>v+1);onMovement?.()}}/>}
    {receipt&&<DocumentDialog title="Recibo" close={()=>setReceipt(undefined)}
      actions={canCorrect&&receipt.status==='confirmed'&&receipt.source!=='legacy'&&
        <button data-action="edit" className="secondary" onClick={()=>{
          setCorrection({kind:'payment',payment:receipt.id,label:receipt.number,currency:receipt.currency})
          setReceipt(undefined)
          setNotice('')
        }}>Corregir cobro</button>}>
      <PaymentReceipt receipt={receipt}/>
    </DocumentDialog>}
    {correctionPaper&&<DocumentDialog title={correctionPaper.kind==='credit'?'Nota de crédito':'Devolución'} close={()=>setCorrectionPaper(undefined)}><CorrectionPaper document={correctionPaper}/></DocumentDialog>}
    {invoice&&<DocumentDialog title="Factura" close={()=>setInvoice(undefined)}><InvoiceDocument invoice={invoice}/></DocumentDialog>}
    {correction&&<CorrectionDialog target={correction} api={api} branch={branch} recovery={correctionRetry}
      record={corrections.record} resolved={corrections.resolved}
      close={refresh=>{setCorrection(undefined);setCorrectionRetry(undefined);if(refresh)setVersion(v=>v+1)}}
      done={(message,doc)=>{setCorrection(undefined);setCorrectionRetry(undefined);success(message,doc?()=>viewCorrection(doc.kind,doc.id):undefined);setVersion(v=>v+1);onMovement?.()}}/>}
    {draft&&<DraftReview order={draft} currency={draft.currency??laundry.currency} api={api} canDiscount={canCorrect} canCharge={!!onSales}
      close={saved=>{setDraft(undefined);setVersion(v=>v+1);if(saved)success('Borrador guardado correctamente.')}}
      discarded={()=>{setDraft(undefined);success('Borrador descartado correctamente.');setVersion(v=>v+1)}}
      issued={(id,charge)=>{setDraft(undefined);setVersion(v=>v+1);onMovement?.()
        if(charge&&onSales)onSales({id:draft.id,advance:false,auto:true})
        else success('Factura interna emitida correctamente.',()=>viewInvoice(id,draft.id))
      }}/>}
    {confirmation}
  </section>
}
