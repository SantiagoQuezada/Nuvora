import {useEffect,useState} from 'react'
import {ArrowDownRight,ArrowUpRight,Wallet} from 'lucide-react'
import {money} from '../../lib/supabase'
import type {BillingApi} from './billingApi'
import {invoiceBusinessDay} from './InvoiceTerms'

type Metric={currency:string;net:number;gross:number;voided:number;refunded:number;pending:number;partial:number;invoiced:number;provisional:number}
type Overview={date:string;currencies:Metric[]}
export type SalesFilter={from:string;to:string;state:string;method:string;operation:string}
export const emptySalesFilter:SalesFilter={from:'',to:'',state:'',method:'',operation:''}
export function salesHistoryToday():SalesFilter{
  const today=invoiceBusinessDay()
  return {...emptySalesFilter,from:today,to:today}
}

export function SalesMetrics({api,version}:{api:BillingApi;version:number}){
  const [overview,setOverview]=useState<Overview>()
  const [error,setError]=useState('')
  useEffect(()=>{
    let active=true
    setError('')
    api<Overview>('sales_metrics',{}).then(data=>{if(active)setOverview(data)})
      .catch(()=>{if(active){setOverview(undefined);setError('No se pudieron consultar los indicadores de ventas.')}})
    return ()=>{active=false}
  },[api,version])
  if(error)return <p className="billing-message is-error" role="alert">{error}</p>
  if(!overview)return <p className="billing-hint" role="status">Consultando indicadores de ventas…</p>
  return <section className="billing-sales-metrics" aria-label="Indicadores de ventas">
    {overview.currencies.map(m=>{
      const cash=(v:number)=>money(v,m.currency)
      return <div className="billing-metric-grid" key={m.currency}>
        <article><span className="billing-icon"><ArrowUpRight size={19}/></span><div><p>Ingresos netos del día · {m.currency}</p>
          <strong>{cash(m.net)}</strong><small>{overview.date} · Santo Domingo</small>
          {(m.voided>0||m.refunded>0)&&<small>Bruto {cash(m.gross)} · Anulado {cash(m.voided)} · Devuelto {cash(m.refunded)}</small>}
        </div></article>
        <article><span className="billing-icon"><Wallet size={19}/></span><div><p>Órdenes y facturas por cobrar</p>
          <strong>{m.pending}</strong><small>{m.partial} con abonos o anticipos</small></div></article>
        <article><span className="billing-icon"><ArrowDownRight size={19}/></span><div><p>Balance total pendiente · {m.currency}</p>
          <strong>{cash((Math.round(m.invoiced*100)+Math.round(m.provisional*100))/100)}</strong>
          <small>Facturado {cash(m.invoiced)} · Provisional {cash(m.provisional)}</small></div></article>
      </div>
    })}
  </section>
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
