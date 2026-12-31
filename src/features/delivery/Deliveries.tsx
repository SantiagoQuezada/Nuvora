import {useEffect,useState} from 'react'
import {Boxes,Truck,Clock3,CheckCircle2,UserRoundMinus,Route,AlarmClock,Plus,LayoutGrid,CalendarDays} from 'lucide-react'
import {Skeleton} from '../../components/Loading'
import type {Laundry} from '../../lib/models'
import {day,modes,stages,useReceipts,useView,type Board,type Card,type Driver} from './agenda'
import {Search} from './Search'
import {ServiceCard} from './ServiceCard'
import {ServiceEditor,type Selection} from './ServiceEditor'
import {RatePanel} from './RatePanel'
import './agenda.css'
import {Custody} from './custody/Custody'
import './commerce.css'

const metrics=[
 ['total','Servicios',Boxes],['active','Activos',Route],['route','En ruta',Truck],['open','Pendientes',Clock3],['done','Completados',CheckCircle2],['unassigned','Sin asignar',UserRoundMinus],['late','Atrasados',AlarmClock]
] as const
const initial={q:'',phase:'',mode:'',from:'',to:'',late:false,empty:false,driver:''}
export function Deliveries(props:Parameters<typeof BranchAgenda>[0]){
 // Reset scope synchronously, including open dialogs and debounced lookups.
 return <BranchAgenda key={props.laundry.id+':'+(props.branchId??'all')} {...props}/>
}
function BranchAgenda({laundry,branchId,branches,refresh}:{laundry:Laundry;branchId?:string;branches?:{id:string;name:string}[];refresh:()=>Promise<void>}){
 const [filters,set]=useState(initial)
 const [driver,choose]=useState<Driver>()
 const [page,go]=useState(0)
 const [list,toggle]=useState(false)
 const [selection,show]=useState<Selection>()
 const [pricing,prices]=useState(false)
 const [intake,visit]=useState(false)
 const scope={shop:laundry.id,branch:branchId}
 const receipt=useReceipts(scope)
 const invalid=Boolean(filters.from&&filters.to&&filters.from>filters.to)
 const {data,reload}=useView<Board>(scope,'board',invalid?{}:filters,page*16)
 const count=data?.count
 useEffect(()=>{if(count!==undefined&&page&&page*16>=count)go(Math.max(0,Math.ceil(count/16)-1))},[page,count])
 function patch(change:Partial<typeof filters>){go(0);set({...filters,...change})}
 function pressed(key:string){
  if(key==='unassigned')return filters.empty
  if(key==='late')return filters.late
  if(key==='total')return !filters.phase&&!filters.empty&&!filters.late
  return filters.phase===key
 }
 function metric(key:string){
  // Facets are independent. Never leave a status or courier contradicting the selected total.
  if(key==='unassigned')choose(undefined)
  patch({empty:key==='unassigned'&&!filters.empty,late:key==='late'&&!filters.late,
    driver:key==='unassigned'?'':filters.driver,phase:['total','unassigned','late'].includes(key)||pressed(key)?'':key})
 }
 function open(card:Card,action:string){show({card,action,leg:card.legs.find(item=>item.id===card.main)})}
 return <div className="dv">
 <div className="dv-wrap" role="group" aria-label="Sección de Delivery">
 <button aria-pressed={!pricing&&!intake} onClick={()=>{prices(false);visit(false)}}>Operación</button>
 <button aria-pressed={intake} onClick={()=>{visit(true);prices(false)}}>Recepción de Delivery</button>
 <button aria-pressed={pricing} onClick={()=>{prices(true);visit(false)}}>Zonas y tarifas</button></div>
 {intake?<Custody shop={laundry.id} branch={branchId} branches={branches} refresh={refresh} changed={reload}/>:pricing?<RatePanel shop={laundry.id} branch={branchId} branches={branches}/>:<>
 <div className="dv-top"><div><strong>Agenda de servicios</strong><small>Horario de República Dominicana · {branchId?'Sucursal seleccionada':'Sucursales autorizadas'}</small></div>
 <button className="primary" onClick={()=>show({action:'create'})}><Plus size={18}/>Nuevo Delivery</button></div>
 {receipt&&<p className="dv-note" role="status">{receipt}</p>}
 <div className="dv-stats">{metrics.map(([key,label,Icon])=><button key={key} aria-pressed={pressed(key)} onClick={()=>metric(key)}>
 <span><Icon size={17}/></span><b>{invalid?'—':data?.metrics[key]??'…'}</b>{label}</button>)}</div>
 <section className="dv-filters" aria-label="Filtros de Delivery">
 <label>Buscar servicio<input type="search" placeholder="Orden, código, ID, cliente o teléfono" value={filters.q} maxLength={120} onChange={e=>patch({q:e.target.value})}/></label>
 <label>Tipo de servicio<select value={filters.mode} onChange={e=>patch({mode:e.target.value})}><option value="">Todos los tipos</option>{Object.entries(modes).map(([v,t])=><option value={v} key={v}>{t}</option>)}</select></label>
 {branchId?<Search scope={scope} current={driver} label="Repartidor" change={x=>{choose(x);patch({driver:x?.id??'',empty:false})}}/>:<small>Elige una sucursal para filtrar por repartidor.</small>}
 <label>Desde<input type="date" lang="es-DO" value={filters.from} onChange={e=>patch({from:e.target.value})}/></label>
 <label>Hasta<input type="date" lang="es-DO" value={filters.to} onChange={e=>patch({to:e.target.value})}/></label>
 <div className="dv-wrap"><button aria-pressed={filters.from===day()&&filters.to===day()} onClick={()=>patch({from:day(),to:day()})}>Hoy</button>
 <button aria-pressed={filters.from===day(Date.now()+86400000)&&!filters.to} onClick={()=>patch({from:day(Date.now()+86400000),to:''})}>Próximos días</button>
 <button aria-pressed={filters.empty} onClick={()=>{choose(undefined);metric('unassigned')}}>Sin asignar</button>
 <button aria-pressed={filters.late} onClick={()=>metric('late')}>Atrasados</button>
 <button onClick={()=>{choose(undefined);patch(initial)}}>Limpiar filtros</button></div>
 </section>
 <div className="dv-wrap">{Object.entries({'':'Todos',...stages}).map(([id,title])=><button key={id} aria-pressed={filters.phase===id&&!filters.empty&&!filters.late} onClick={()=>patch({phase:id,empty:false,late:false})}>{title} ({(id?data?.counts?.[id]:data?.metrics.total)??0})</button>)}</div>
 <div className="dv-top"><strong role="status">{data&&!invalid?data.count+' servicios · Página '+(page+1):'Agenda'}</strong>
 <div className="dv-wrap"><button aria-pressed={!list} onClick={()=>toggle(false)}><LayoutGrid size={15}/> Tarjetas</button><button aria-pressed={list} onClick={()=>toggle(true)}><CalendarDays size={15}/> Agenda</button><button onClick={reload}>Actualizar</button></div></div>
 {invalid?<p role="alert">La fecha final debe ser igual o posterior a la inicial.</p>:data===undefined?<Skeleton kind="list">Consultando agenda…</Skeleton>:!data?<p role="alert">No se pudo cargar Delivery. <button onClick={reload}>Reintentar</button></p>:!data.count?<div className="panel">No hay servicios para esta selección. Revisa los filtros o programa un retiro o entrega.</div>:
 <div className={list?'dv-list':'dv-grid'}>{data.rows.map(card=><ServiceCard key={card.id} card={card} open={action=>open(card,action)} compact={list}/>)}</div>}
 {data&&data.count>16&&<footer className="order-list-pages"><button disabled={!page} onClick={()=>go(page-1)}>Anterior</button>Página {page+1} de {Math.ceil(data.count/16)}<button disabled={(page+1)*16>=data.count} onClick={()=>go(page+1)}>Siguiente</button></footer>}
 {selection&&<ServiceEditor scope={scope} branches={branches} selection={selection} close={()=>show(undefined)} updated={()=>{show(undefined);reload();void refresh().catch(()=>{})}}/>}
 </>}
 </div>
}
