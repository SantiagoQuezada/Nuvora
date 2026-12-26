import {Skeleton} from '../../components/Loading'
import {useEffect,useState} from 'react'
import {ArrowDownRight,ArrowUpRight,ClipboardList,FileText,Receipt,Wallet} from 'lucide-react'
import {money} from '../../lib/formatting'
import type {BillingApi} from './billingApi'
import {invoiceBusinessDay} from './InvoiceTerms'

type Metric={currency:string;net:number;gross:number;voided:number;refunded:number;pending:number;partial:number;invoiced:number;provisional:number;reserved:number;recorded:number}
type Overview={date:string;currencies:Metric[]}
type InvoiceOverview={date:string;unbilled:number;drafts:number;currencies:{currency:string;billed:number|null;issued:number;credits:number}[]}
export type SalesFilter={from:string;to:string;state:string;method:string;operation:string;condition:string}
export const emptySalesFilter:SalesFilter={from:'',to:'',state:'',method:'',operation:'',condition:''}
export function salesHistoryToday():SalesFilter{
  const today=invoiceBusinessDay()
  return {...emptySalesFilter,from:today,to:today}
}

function useMetrics<T>(api:BillingApi,version:number,command:string){
  const [overview,setOverview]=useState<T>()
  const [error,setError]=useState('')
  useEffect(()=>{
    let active=true
    setError('')
    api<T>(command,{}).then(data=>{if(active)setOverview(data)})
      .catch(()=>{if(active){setOverview(undefined);setError('No se pudieron consultar los indicadores.')}})
    return ()=>{active=false}
  },[api,version,command])
  return {overview,error}
}

export function SalesMetrics({api,version}:{api:BillingApi;version:number}){
  const {overview,error}=useMetrics<Overview>(api,version,'sales_indicators')
  if(error)return <p className="billing-message is-error" role="alert">{error}</p>
  if(!overview)return <Skeleton kind="metrics">Consultando indicadores de ventas…</Skeleton>
  return <section className="billing-sales-metrics" aria-label="Indicadores de ventas">
    {overview.currencies.map(m=>{
      const cash=(v:number)=>money(v,m.currency)
      return <div className="billing-metric-grid" key={m.currency}>
        <article><span className="billing-icon"><ArrowUpRight size={19}/></span><div><p>Ingresos netos del día · {m.currency}</p>
          <strong>{cash(m.net)}</strong><small>{overview.date} · Santo Domingo</small>
          {(m.voided>0||m.refunded>0)&&<small>Bruto {cash(m.gross)} · Anulado {cash(m.voided)} · Devuelto {cash(m.refunded)}</small>}
        </div></article>
        <article><span className="billing-icon"><Receipt size={19}/></span><div><p>Cobros registrados hoy</p><strong>{m.recorded}</strong><small>Santo Domingo</small></div></article>
        <article><span className="billing-icon"><ArrowDownRight size={19}/></span><div><p>Saldo facturado por cobrar</p>
          <strong>{cash(m.invoiced)}</strong><small>Saldo provisional {cash(m.provisional)}</small></div></article>
        <article><span className="billing-icon"><Wallet size={19}/></span><div><p>Anticipos pendientes de aplicar</p>
          <strong>{cash(m.reserved)}</strong></div></article>
      </div>
    })}
  </section>
}

export function InvoiceMetrics({api,version,currency}:{api:BillingApi;version:number;currency:string}){
  const {overview,error}=useMetrics<InvoiceOverview>(api,version,'invoice_metrics')
  if(error)return <p className="billing-message is-error" role="alert">{error}</p>
  if(!overview)return <Skeleton kind="metrics">Consultando indicadores de facturación…</Skeleton>
  const monetary=overview.currencies.length?overview.currencies:[{currency,billed:0,issued:0,credits:0}]
  return <section className="billing-metric-grid" aria-label="Indicadores de facturación">
    <article><span className="billing-icon"><ClipboardList size={19}/></span><div><p>Órdenes por facturar</p><strong>{overview.unbilled}</strong></div></article>
    <article><span className="billing-icon"><FileText size={19}/></span><div><p>Borradores</p><strong>{overview.drafts}</strong></div></article>
    <article><span className="billing-icon"><Receipt size={19}/></span><div><p>Facturas emitidas hoy</p>
      <strong>{monetary.reduce((count,row)=>count+row.issued,0)}</strong><small>{monetary.reduce((count,row)=>count+row.credits,0)} notas de crédito hoy</small></div></article>
    <article><span className="billing-icon"><ArrowUpRight size={19}/></span><div><p>Importe facturado hoy</p>
      {monetary.map(row=><strong key={row.currency}>{money(row.billed??0,row.currency)}</strong>)}<small>{overview.date} · Santo Domingo</small></div></article>
  </section>
}

export function InvoiceFilters({documentDates,condition,filters,change}:{documentDates:boolean;condition:boolean;filters:SalesFilter;change:(filters:SalesFilter)=>void}){
  const invalid=!!filters.from&&!!filters.to&&filters.to<filters.from
  return <fieldset className="billing-sales-filters">
    <legend>{documentDates?'Fecha de emisión':'Fecha de recepción'}</legend>
    <label>Desde<input type="date" max={filters.to||undefined} value={filters.from} onChange={e=>change({...filters,from:e.target.value})}/></label>
    <label>Hasta<input type="date" min={filters.from||undefined} value={filters.to} aria-invalid={invalid} onChange={e=>change({...filters,to:e.target.value})}/></label>
    {condition&&<label>Condición<select value={filters.condition} onChange={e=>change({...filters,condition:e.target.value})}>
      <option value="">Todas</option><option value="cash">Contado</option><option value="credit">Crédito</option>
    </select></label>}
    {(filters.from||filters.to||filters.condition)&&<button className="secondary" onClick={()=>change(emptySalesFilter)}>Limpiar filtros</button>}
    {invalid&&<p className="billing-field-error" role="alert">La fecha final no puede ser anterior a la inicial.</p>}
  </fieldset>
}

export function SalesFilters({history,filters,change}:{history:boolean;filters:SalesFilter;change:(filters:SalesFilter)=>void}){
  const invalid=!!filters.from&&!!filters.to&&filters.to<filters.from
  const defaults=history?salesHistoryToday():emptySalesFilter
  const modified=Object.entries(defaults).some(([key,value])=>filters[key as keyof SalesFilter]!==value)
  return <fieldset className="billing-sales-filters">
    <legend>{history?'Filtrar por fecha de cobro':'Filtrar por fecha de recepción de la orden'}</legend>
    <label>Desde<input type="date" max={filters.to||undefined} value={filters.from} onChange={e=>change({...filters,from:e.target.value})}/></label>
    <label>Hasta<input type="date" min={filters.from||undefined} value={filters.to} aria-invalid={invalid} onChange={e=>change({...filters,to:e.target.value})}/></label>
    <label>Estado<select value={filters.state} onChange={e=>change({...filters,state:e.target.value})}>
      <option value="">Todos</option>
      {history?<><option value="confirmed">Confirmado</option><option value="voided">Anulado</option><option value="refunded">Con devolución</option></>
        :<><option value="unpaid">Sin pago</option><option value="partial">Con pago parcial</option></>}
    </select></label>
    {history&&<label>Método<select value={filters.method} onChange={e=>change({...filters,method:e.target.value})}>
      <option value="">Todos</option><option value="cash">Efectivo</option><option value="debit">Débito</option>
      <option value="credit">Crédito</option><option value="transfer">Transferencia</option>
      <option value="card">Tarjeta histórica</option><option value="wallet">Billetera histórica</option>
    </select></label>}
    {!history&&<label>Estado de la orden<select value={filters.operation} onChange={e=>change({...filters,operation:e.target.value})}>
      <option value="">Todos</option><option value="received">Recibido</option><option value="washing">En proceso</option>
      <option value="ready">Listo</option><option value="completed">Entregado</option>
    </select></label>}
    {modified&&<button className="secondary" onClick={()=>change(defaults)}>{history?'Volver a hoy':'Limpiar filtros'}</button>}
    {invalid&&<p className="billing-field-error" role="alert">La fecha final no puede ser anterior a la inicial.</p>}
  </fieldset>
}
