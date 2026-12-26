import {Skeleton} from '../../components/Loading'
import {useEffect,useState} from 'react'
import {ArrowLeft,ArrowRight,BadgePercent,Building2,Clock3,ListChecks,Megaphone,Tags} from 'lucide-react'
import {money} from '../../lib/formatting'
import {discountUsageLabels} from './discountApi'
import {timestamp} from './commercialApi'
import {loadServiceDetail,type ServiceDetail} from './catalogIntegrationApi'
import type {CatalogService} from './catalogApi'

export type DetailSection='availability'|'pricing'|'discounts'|'promotion'
const historySize=10

export function CatalogServiceDetail({shop,service,currency,back,open}:{shop:string;service:CatalogService;currency:string;
  back:()=>void;open:(section:DetailSection)=>void}){
  const [page,setPage]=useState(0)
  const [attempt,setAttempt]=useState(0)
  const [loaded,setLoaded]=useState<{page:number;attempt:number;data?:ServiceDetail;error?:string}>()
  const current=loaded?.page===page&&loaded.attempt===attempt?loaded:undefined
  useEffect(()=>{
    let active=true
    void loadServiceDetail(shop,service.id,page*historySize)
      .then(data=>{if(active)setLoaded({page,attempt,data})})
      .catch((error:Error)=>{if(active)setLoaded({page,attempt,error:error.message})})
    return ()=>{active=false}
  },[shop,service.id,page,attempt])
  const data=current?.data
  const format=(value:number|null)=>value===null?'—':money(value,currency)
  return <section className="catalog-insight stack" aria-label="Detalle comercial del servicio">
    <div className="catalog-context-bar">
      <button type="button" className="secondary catalog-inline-action" onClick={back}><ArrowLeft size={15}/> Servicios</button>
      <span className="catalog-status" data-active={service.active}>{service.active?'Activo':'Inactivo'}</span>
    </div>
    <section className="panel management-page catalog-results">
      <header><span className="management-icon"><Tags size={20}/></span><div>
        <h3>{service.name}</h3>{service.description&&<p className="muted">{service.description}</p>}
      </div></header>
      <dl className="catalog-insight-summary">
        <div><dt>Código</dt><dd>{service.code}</dd></div><div><dt>Categoría</dt><dd>{service.category}</dd></div>
        <div><dt>Unidad de medida</dt><dd>{service.unit}</dd></div><div><dt>Precio base</dt><dd>{format(service.price)}</dd></div>
      </dl>
      {(service.duration_minutes||service.instructions)&&<dl className="catalog-insight-summary">
        {service.duration_minutes&&<div><dt>Duración</dt><dd>{service.duration_minutes} minutos</dd></div>}
        {service.instructions&&<div><dt>Instrucciones</dt><dd>{service.instructions}</dd></div>}
      </dl>}
    </section>
    {!current&&<Skeleton kind="profile">Cargando condiciones comerciales…</Skeleton>}
    {current?.error&&<p role="alert" className="management-alert">{current.error} <button className="secondary" onClick={()=>setAttempt(n=>n+1)}>Reintentar</button></p>}
    {data&&<>
      <div className="catalog-insight-grid">
        <section className="panel management-page catalog-results">
          <header><span className="management-icon"><Building2 size={18}/></span><h3>Disponibilidad</h3></header>
          <div className="catalog-insight-content">
            <p>{service.available_everywhere?'General · Todas las sucursales activas':'Restringida a las sucursales indicadas'}</p>
            <p className="muted">{data.branches.join(' · ')||'Ninguna sucursal activa'}</p>
            {!service.active&&<p className="muted">El servicio inactivo no admite pedidos nuevos.</p>}
            <button className="secondary catalog-inline-action" onClick={()=>open('availability')}>Ver disponibilidad <ArrowRight size={14}/></button>
          </div>
        </section>
        <section className="panel management-page catalog-results">
          <header><span className="management-icon"><ListChecks size={18}/></span><h3>Tarifas y listas de precios</h3></header>
          <div className="catalog-insight-content">
            {data.lists.length>0&&<p className="muted">Listas relacionadas · {data.lists.join(' · ')}</p>}
            {data.rates.length?<ul className="catalog-insight-list">{data.rates.map((rate,index)=><li key={index}>
              <div><strong>{rate.list??'Tarifa de sucursal'}</strong><small className="muted">{rate.branch} · {rate.valid_from}{rate.valid_until&&' a '+rate.valid_until}</small></div>
              <div><strong>{format(rate.price)}</strong><small className="muted">{rate.status}</small></div>
            </li>)}</ul>:<p className="muted">Sin tarifas especiales vigentes o futuras.</p>}
            <button className="secondary catalog-inline-action" onClick={()=>open('pricing')}>Ver listas y tarifas <ArrowRight size={14}/></button>
          </div>
        </section>
        <section className="panel management-page catalog-results">
          <header><span className="management-icon"><BadgePercent size={18}/></span><h3>Descuentos relacionados</h3></header>
          <div className="catalog-insight-content">
            {data.discounts.length?<ul className="catalog-insight-list">{data.discounts.map(row=><li key={row.code}>
              <div><strong>{row.name}</strong><small className="muted">{discountUsageLabels[row.mode]} · {row.restrictions.join(', ')||'Condición general'}</small></div>
              <span className="catalog-status">{row.status}</span>
            </li>)}</ul>:<p className="muted">Sin descuentos relacionados.</p>}
            <button className="secondary catalog-inline-action" onClick={()=>open('discounts')}>Ver descuentos <ArrowRight size={14}/></button>
          </div>
        </section>
        <section className="panel management-page catalog-results">
          <header><span className="management-icon"><Megaphone size={18}/></span><h3>Promociones relacionadas</h3></header>
          <div className="catalog-insight-content">
            {data.campaigns.length?<ul className="catalog-insight-list">{data.campaigns.map(row=><li key={row.code}>
              <div><strong>{row.name}</strong><small className="muted">{row.starts_on} a {row.ends_on} · {row.conditions.join(', ')||'Automática'}</small></div>
              <span className="catalog-status">{row.status}</span>
            </li>)}</ul>:<p className="muted">Sin promociones relacionadas.</p>}
            <button className="secondary catalog-inline-action" onClick={()=>open('promotion')}>Ver promociones <ArrowRight size={14}/></button>
          </div>
        </section>
      </div>
      <section className="panel management-page catalog-results">
        <header><span className="management-icon"><Clock3 size={18}/></span><h3>Historial comercial</h3></header>
        <div className="catalog-insight-content">
          {data.history.length?<ul className="catalog-insight-list">{data.history.slice(0,historySize).map((change,index)=><li key={index}>
            <div><strong>{change.reason}</strong><small className="muted">{timestamp.format(new Date(change.occurred_at))}</small></div>
            {(change.previous_price!==null||change.new_price!==null)&&<span>{format(change.previous_price)} → {format(change.new_price)}</span>}
          </li>)}</ul>:<p className="muted">Sin cambios comerciales registrados.</p>}
        </div>
        {(page>0||data.history.length>historySize)&&<footer className="catalog-pages">
          <button className="secondary" aria-label="Cambios más recientes" disabled={page===0} onClick={()=>setPage(page-1)}><ArrowLeft size={16}/></button>
          <span>Página {page+1}</span>
          <button className="secondary" aria-label="Cambios anteriores" disabled={data.history.length<=historySize} onClick={()=>setPage(page+1)}><ArrowRight size={16}/></button>
        </footer>}
      </section>
    </>}
  </section>
}
