import {useState} from 'react'
import {Pages} from './Pages'
import {MapPin,Plus,History,Layers3,Coins} from 'lucide-react'
import {modes,type Scope} from './agenda'
import {useCommerce,money,dateLabel,type Settings,type Zone,type Price} from './commerce'
import {PriceDialog} from './PriceDialog'
import {CostLinks} from './CostLinks'
import {StatementPanel} from './StatementPanel'
import './commerce.css'

export const periods={current:'Vigente',future:'Próxima',expired:'Vencida',inactive:'Inactiva'}
type Editor={zone?:Zone;rate?:Price;kind:'zone'|'rate'}
type LogRow={seq:number;happened:string;operation:string;staff_name:string;before_data?:Record<string,unknown>;after_data:Record<string,unknown>}
const fields:Record<string,string>={km_from:'Desde km',km_to:'Hasta km',code:'Código',name:'Zona',sectors:'Sectores',description:'Descripción',priority:'Prioridad',active:'Activa',mode:'Modalidad',amount:'Importe',start_day:'Inicio',end_day:'Final',free_reason:'Motivo',service_id:'Servicio',linked:'Asociado a Delivery'}
function showValue(k:string,v:unknown){
 if(v==null)return '—'
 if(k==='amount')return money(Number(v))
 if(k==='mode')return modes[v as keyof typeof modes]
 if(typeof v==='boolean')return v?'Sí':'No'
 return String(v)
}
function HistoryList({scope}:{scope:Scope}){
 const [page,go]=useState(0)
 const {data,error,refresh}=useCommerce<LogRow[]>(scope,'changes',{},page)
 if(error)return <button onClick={refresh}>{error} · Reintentar</button>
 if(!data)return <p role="status">Consultando cambios…</p>
 return <section className="dv-pricebox">
 <strong>Historial de la sucursal</strong>
 {!data.length&&<p>Aún no hay modificaciones.</p>}
 {data.slice(0,20).map(x=><details key={x.seq}><summary>{dateLabel(x.happened)} · {x.staff_name} · {x.operation==='zone'?'Zona':x.operation==='rate'?'Tarifa':'Clasificación de gasto'}</summary>
 {Object.entries(x.after_data).filter(([k,v])=>fields[k]&&v!==x.before_data?.[k]).map(([k,v])=><p key={k}>{fields[k]} · {showValue(k,x.before_data?.[k])} → {showValue(k,v)}</p>)}</details>)}
 <Pages page={page} set={go} more={data.length>20}/>
 </section>
}
export function RatePanel({shop,branch,branches}:{shop:string;branch?:string;branches?:{id:string;name:string}[]}){
 const [seat,select]=useState(branch??'')
 return <section className="dv-stack dv-commerce">
 <div className="dv-top"><div><h2>Zonas y tarifas</h2><small>Precios por sucursal · DOP · Hora de Santo Domingo</small></div>
 {!branch&&<label>Sucursal comercial<select value={seat} onChange={e=>select(e.target.value)}><option value="">Elige una sucursal</option>{branches?.map(x=><option key={x.id} value={x.id}>{x.name}</option>)}</select></label>}</div>
 {seat?<Coverage key={shop+seat} scope={{shop,branch:seat}}/>:<p>Selecciona la sucursal para consultar su cobertura.</p>}
 </section>
}

function Coverage({scope}:{scope:Scope}){
 const start={q:'',mode:'',period:'',from:'',to:''}
 const [filters,set]=useState(start)
 const [page,go]=useState(0)
 const [tab,focus]=useState('zones')
 const [editor,edit]=useState<Editor>()
 const invalid=!!(filters.from&&filters.to&&filters.from>filters.to)
 const {data,error,refresh}=useCommerce<Settings>(scope,'coverage',filters,page,!invalid)
 const patch=(next:Partial<typeof start>)=>{set({...filters,...next});go(0)}
 const manage=data?.manage
 return <>
 <div className="dv-wrap">
 <button aria-pressed={tab==='zones'} onClick={()=>focus('zones')}><Layers3 size={16}/>Cobertura</button>
 <button aria-pressed={tab==='statement'} onClick={()=>focus('statement')}>Resumen financiero</button>
 {manage&&<><button aria-pressed={tab==='changes'} onClick={()=>focus('changes')}><History size={16}/>Historial</button>
 <button aria-pressed={tab==='costs'} onClick={()=>focus('costs')}><Coins size={16}/>Gastos de Delivery</button></>}
 </div>
 {tab==='statement'?<StatementPanel scope={scope}/>:tab==='changes'&&manage?<HistoryList scope={scope}/>:tab==='costs'&&manage?<CostLinks scope={scope}/>:<>
 <div className="dv-top"><strong>{data?.active??'…'} zonas activas</strong>
 {manage&&<button className="primary" onClick={()=>edit({kind:'zone'})}><Plus size={16}/>Nueva zona</button>}</div>
 <section className="dv-filters">
 <label>Buscar zona<input type="search" value={filters.q} maxLength={100} placeholder="Código, nombre o sector" onChange={e=>patch({q:e.target.value})}/></label>
 <label>Modalidad<select value={filters.mode} onChange={e=>patch({mode:e.target.value})}><option value="">Todas</option>{Object.entries(modes).map(([k,title])=><option key={k} value={k}>{title}</option>)}</select></label>
 <label>Vigencia<select value={filters.period} onChange={e=>patch({period:e.target.value})}><option value="">Todas</option>{Object.entries(periods).map(([k,t])=><option key={k} value={k}>{t}</option>)}</select></label>
 <label>Desde<input type="date" lang="es-DO" value={filters.from} onChange={e=>patch({from:e.target.value})}/></label>
 <label>Hasta<input type="date" lang="es-DO" value={filters.to} onChange={e=>patch({to:e.target.value})}/></label>
 <button onClick={()=>patch(start)}>Limpiar filtros</button>
 </section>
 {invalid?<p role="alert">Revisa el intervalo de vigencia.</p>:error?<button onClick={refresh}>{error} · Reintentar</button>:!data?<p role="status">Consultando zonas…</p>:<>
 {!data.items.length&&<p className="dv-note">Sin zonas con estos filtros. Crea una zona manual para comenzar.</p>}
 <div className="dv-grid">{data.items.slice(0,20).map(z=><article className="dv-card" key={z.id}>
 <div className="dv-top"><strong><MapPin size={17}/> {z.code} · {z.name}</strong><span className="dv-stage">{z.active?'Activa':'Inactiva'}</span></div>
 <div><p>{z.sectors}</p><small>{z.description}</small></div>
 <small>Prioridad {z.priority} · {z.km_from==null?'Por sectores':z.km_from+' a menos de '+z.km_to+' km'} · Creada el {dateLabel(z.created_at)}</small>
 {z.rates.length===0&&<small>Aún sin tarifa.</small>}
 {z.rates.map(r=><section key={r.id} className="dv-rate">
 <strong>{modes[r.mode]} · {periods[r.state]}</strong><b>{money(r.amount)}</b>
 <small>{r.concept} · {dateLabel(r.start_day)} – {r.end_day?dateLabel(r.end_day):'Abierta'}</small>
 {manage&&z.active&&<button onClick={()=>edit({kind:'rate',zone:z,rate:r})}>Editar tarifa</button>}</section>)}
 {manage&&<footer className="dv-wrap"><button onClick={()=>edit({kind:'zone',zone:z})}>Editar zona</button>
 {z.active&&<button onClick={()=>edit({kind:'rate',zone:z})}>Añadir tarifa</button>}</footer>}
 </article>)}</div>
 <Pages page={page} set={go} more={data.items.length>20}/>
 </>}
 </>}
 {editor&&<PriceDialog scope={scope} {...editor} close={()=>edit(undefined)} done={()=>{edit(undefined);refresh()}}/>}
 </>
}
