import {useState,useEffect} from 'react'
import {ArrowLeft, ChevronDown, ListFilter, Printer} from 'lucide-react'
import {Skeleton} from '../../components/Loading'
import {money} from '../../lib/formatting'
import {financialLabels} from '../orders/orderFinance'
import {CustomerProfile} from './CustomerProfile'
import {OrderHistoryCard} from './OrderHistoryCard'
import {fetchTimeline,initialCriteria,orderStates,type Criteria} from './timelineApi'
import {HistoryPapers,DocumentLink} from './HistoryPapers'
import './timeline.css'

export type TimelineScope={shop:string;branch?:string;branches?:{id:string;name:string}[];commercial:boolean}
type Page=Awaited<ReturnType<typeof fetchTimeline>>
const actions={invoice:'Factura interna',payment:'Recibo',payment_void:'Anulación de cobro',credit_note:'Nota de crédito',refund:'Devolución'}
function stamp(at:string){
  return new Date(at).toLocaleString('es-DO',{dateStyle:'medium',timeStyle:'short',timeZone:'America/Santo_Domingo'})
}
function options(labels:Record<string,string>){
  return Object.entries(labels).map(([id,name])=><option key={id} value={id}>{name}</option>)
}

export function Timeline({scope,person,back,backLabel,openReceivable}:{scope:TimelineScope;person:string;back:()=>void;backLabel:string;openReceivable?:(id:string)=>void}){
  const [criteria,setCriteria]=useState(initialCriteria)
  const [branch,setBranch]=useState(scope.branch)
  const [page,setPage]=useState(0)
  const [revision,retry]=useState(0)
  const [response,setResponse]=useState<{key:string;data?:Page}>()
  const [selected,select]=useState<string[]>([])
  const [paper,setPaper]=useState('A4')
  const invalid=!!criteria.from&&!!criteria.to&&criteria.from>criteria.to
  const key=JSON.stringify([scope.shop,branch,person,criteria,page,revision])
  const data=response?.key===key?response.data:undefined
  function update(next:Partial<Criteria>){
    setCriteria(current=>({...current,...next}))
    setPage(0)
    select([])
  }
  useEffect(()=>{
    if(invalid)return
    const controller=new AbortController()
    const timer=setTimeout(()=>{
      fetchTimeline(scope.shop,branch,person,criteria,page,controller.signal).then(value=>{
        if(!controller.signal.aborted)setResponse({key,data:value})
      }).catch(()=>{if(!controller.signal.aborted)setResponse({key})})
    },criteria.order||criteria.service?180:0)
    return ()=>{clearTimeout(timer);controller.abort()}
  },[scope.shop,branch,person,criteria,page,key,invalid])
  const customer=data?.customer
  const visits=data?.visits??[]
  const commercial=scope.commercial&&customer?.finance!=null
  const visible=selected.filter(id=>visits.some(v=>v.id===id))
  return <div className="stack nv-timeline" lang="es-DO">
    <button className="row-action justify-self-start" onClick={back}><ArrowLeft size={16}/> {backLabel}</button>
    {customer&&<section className="panel nv-profile"><CustomerProfile customer={customer}/></section>}
    <section className="panel nv-filters">
      <h2><ListFilter size={17}/> Filtrar órdenes</h2>
      <div>
        <label>Número de orden<input type="search" placeholder="Número completo o parcial" maxLength={120} value={criteria.order} onChange={e=>update({order:e.target.value})}/></label>
        <label>Servicio<input type="search" placeholder="Nombre del servicio" maxLength={120} value={criteria.service} onChange={e=>update({service:e.target.value})}/></label>
        <label>Pedido desde<input type="date" value={criteria.from} onChange={e=>update({from:e.target.value})}/></label>
        <label>Pedido hasta<input type="date" min={criteria.from} value={criteria.to} onChange={e=>update({to:e.target.value})}/></label>
        {scope.branches?.length&& !scope.branch?<label>Sucursal<select value={branch??''} onChange={e=>{setBranch(e.target.value||undefined);update({})}}>
          <option value="">Todas las autorizadas</option>{scope.branches.map(b=><option key={b.id} value={b.id}>{b.name}</option>)}</select></label>:null}
        <label>Estado operativo<select value={criteria.state} onChange={e=>update({state:e.target.value})}><option value="">Todos los estados</option>{options(orderStates)}</select></label>
        {scope.commercial&&<><label>Estado financiero<select value={criteria.financial} onChange={e=>update({financial:e.target.value})}><option value="">Todos los estados</option>{options(financialLabels)}</select></label>
          <label>Factura<select value={criteria.document} onChange={e=>update({document:e.target.value})}>{options({'':'Todas',issued:'Emitida',draft:'Borrador',none:'Sin factura'})}</select></label></>}
        <label>Ordenar por<select value={criteria.sort} onChange={e=>update({sort:e.target.value})}><option value="newest">Más recientes</option><option value="oldest">Más antiguas</option></select></label>
        <button className="secondary" onClick={()=>{setBranch(scope.branch);update(initialCriteria)}}>Limpiar filtros</button>
      </div>
    </section>
    {invalid?<p role="alert">La fecha final debe ser igual o posterior a la inicial.</p>:response?.key!==key?<><Skeleton kind="profile">Consultando perfil…</Skeleton><Skeleton kind="list">Consultando órdenes…</Skeleton></>:!data?
      <section className="panel" role="alert">No se pudo consultar el historial. Verifica tu conexión y acceso. <button className="secondary" onClick={()=>retry(n=>n+1)}>Reintentar</button></section>:
      <>
        <section className="panel nv-matches" aria-live="polite"><h2>{data.count} {data.count===1?'orden encontrada':'órdenes encontradas'}</h2>
          {commercial&&data.totals?.map(t=><dl key={t.currency}><div><dt>Facturado neto</dt><dd>{money(t.billed,t.currency)}</dd></div><div><dt>Cobros vinculados netos</dt><dd>{money(t.collected,t.currency)}</dd></div><div><dt>Por cobrar</dt><dd>{money(t.pending,t.currency)}</dd></div></dl>)}
          {commercial&&<small>Los filtros afectan solo a este resumen. Cada recibo compartido se cuenta una vez por su valor completo.</small>}
        </section>
        {!visits.length&&<p className="panel">{customer?.totalOrders?'No hay órdenes con estos filtros.':'Este cliente aún no tiene órdenes en este ámbito.'}</p>}
        {commercial&&visits.length>0&&<div className="receipt-toolbar"><label>Formato <select value={paper} onChange={e=>setPaper(e.target.value)}><option>A4</option><option>80 mm</option></select></label>
          <button className="primary" disabled={!visible.length} onClick={()=>window.print()}><Printer size={16}/> Imprimir servicios ({visible.length})</button></div>}
        {visits.map(v=><section key={key+v.id} className="select-receipt">
          {commercial&&<label><input type="checkbox" checked={selected.includes(v.id)} onChange={e=>select(e.target.checked?[...selected,v.id]:selected.filter(id=>id!==v.id))}/> <span className="sr-only">Seleccionar comprobante de servicio {v.orderNumber}</span><span aria-hidden="true">Incluir en impresión</span></label>}
          <details open={visits.length===1}>
            <summary><ChevronDown size={16}/><strong>{v.orderNumber}</strong> <time dateTime={v.date}>{stamp(v.date)}</time> <span className="nv-branch-name">{v.branchName}</span> <span>{v.status}</span>
              {commercial&&v.financial&&<small>{financialLabels[v.financial.financial_status]}</small>}</summary>
            <OrderHistoryCard visit={v} currency={v.financial?.currency??'DOP'}/>
            {commercial&&v.events?.length?<ol className="nv-events">{v.events.map(e=><li key={e.kind+e.id}>
              <time dateTime={e.at_time}>{stamp(e.at_time)}</time><div>{actions[e.kind]} {e.label} · {money(e.amount,e.currency)} {e.actor&&' · '+e.actor}</div>
              {(e.kind==='invoice'||e.kind==='payment')&&<DocumentLink shop={scope.shop} visit={v} event={e}/>}
            </li>)}</ol>:null}
            {commercial&&openReceivable&&v.financial?.document_status==='issued'&&(v.financial.balance??0)>0&&<button className="secondary m-3" onClick={()=>openReceivable(v.id)}>Ver cuenta por cobrar en Ventas</button>}
          </details>
        </section>)}
        {commercial&&customer&&visible.length>0&&<HistoryPapers name={customer.name} paper={paper} visits={visits.filter(v=>selected.includes(v.id))}/>}
        {data.count>20||page>0?<footer className="order-list-pages"><button className="secondary" disabled={!page} onClick={()=>{select([]);setPage(page-1)}}>Anterior</button>
          Página {page+1} de {Math.max(1,Math.ceil(data.count/20))}<button className="secondary" disabled={(page+1)*20>=data.count} onClick={()=>{select([]);setPage(page+1)}}>Siguiente</button></footer>:null}
      </>}
  </div>
}
