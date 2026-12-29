import {CalendarDays,Clock3,MailWarning,PackageCheck,RefreshCw,Truck,WifiOff} from 'lucide-react'
import {useState} from 'react'
import {Skeleton} from '../../components/Loading'
import {Empty} from '../../components/Actions'
import type {Laundry} from '../../lib/models'
import {useReceipts} from './agenda'
import {tabs,useDeliveryPage,type Filters} from './useDeliveryPage'
import {useProof} from './useCourierProof'
import {CourierStop} from './CourierStop'
import './courier.css'

const counters=[
 ['scheduled','Pendientes',CalendarDays],['in_transit','En ruta',Truck],
 ['late','Atrasados',Clock3],['delivered','Completados',PackageCheck]
] as const
export function CourierWorkspace({laundry,branchId,refresh}:{laundry:Laundry;branchId?:string;refresh:()=>Promise<void>}){
 const scope={shop:laundry.id,branch:branchId}
 const agenda=useDeliveryPage(scope)
 const prior=useReceipts(scope)
 const proof=useProof(scope,agenda.reload)
 const {data,filters,change,online,page,setPage}=agenda
 const [details,show]=useState(false)
 const update=()=>{agenda.reload();void refresh().catch(()=>{})}
 return <section className="courier-agenda" aria-label="Agenda personal">
  <header className="courier-header">
   <div><span className="courier-kicker"><Truck size={17}/> Agenda personal</span><h1>Mis recorridos</h1>
   <p>{data?.name||laundry.name}</p></div>
   <button type="button" onClick={update} disabled={!online} aria-label="Actualizar recorridos"><RefreshCw size={20}/></button>
  </header>
  {!online&&<p className="courier-notice" role="status"><WifiOff size={17}/> Sin conexión. Volveremos a consultar tu agenda al recuperar la red.</p>}
  {prior&&<p className="courier-notice" role="status">{prior}</p>}
  {proof.notice&&<div className="courier-notice" role="status">{proof.notice}
   {proof.waiting&&<button disabled={!online} onClick={()=>void proof.resolve()}>Recuperar resultado</button>}
  </div>}
  {data&&<div className="courier-counts">
   {counters.map(([key,label,Icon])=><button key={key} aria-pressed={filters.status===key}
     onClick={()=>change({tab:key==='delivered'?'history':'active',status:key,day:'',direction:''})}>
    <Icon size={19}/><strong>{data.counts[key]??0}</strong><span>{label}</span>
   </button>)}
  </div>}
  <div className="courier-tabs" aria-label="Vistas de la agenda">
   {(Object.entries(tabs) as [Filters['tab'],string][]).map(([key,label])=>
    <button key={key} aria-pressed={filters.tab===key} onClick={()=>change({tab:key,status:'',day:''})}>{label}</button>)}
  </div>
  <button className="courier-filter-toggle" aria-expanded={details} aria-controls="courier-filter-fields" onClick={()=>show(!details)}>
   <CalendarDays size={18}/> Filtrar recorridos
  </button>
  {details&&<div id="courier-filter-fields" className="courier-filters">
   <label>Tipo<select value={filters.direction} onChange={e=>change({direction:e.target.value})}><option value="">Todos</option>
    <option value="pickup">Retiro</option><option value="dropoff">Entrega</option></select></label>
   <label>Fecha<input lang="es-DO" type="date" value={filters.day} onChange={e=>change({day:e.target.value})}/></label>
   <label>Estado<select value={filters.status} onChange={e=>change({status:e.target.value})}><option value="">Todos</option>
    <option value="scheduled">Pendiente</option><option value="in_transit">En ruta</option><option value="late">Atrasado</option>
    <option value="delivered">Completado</option><option value="failed">Incidencia</option></select></label>
  </div>}
  {online&&(data===undefined?<Skeleton kind="list">Cargando tus recorridos…</Skeleton>:!data?
   <p role="alert" className="courier-notice"><MailWarning size={17}/> No se pudo consultar la agenda. <button onClick={agenda.reload}>Reintentar</button></p>:
   !data.rows.length?<Empty>No hay recorridos para los filtros seleccionados.</Empty>:<>
   <div className="courier-list">{data.rows.map(item=><CourierStop key={item.id+':'+item.revision} shop={scope.shop}
    item={item} online={online} updated={update} proof={proof}/>)}</div>
   {data.total>12&&<div className="courier-tabs">
     <button disabled={page===0} onClick={()=>setPage(p=>p-1)}>Anterior</button>
     <span>Página {page+1} de {Math.ceil(data.total/12)}</span>
     <button disabled={(page+1)*12>=data.total} onClick={()=>setPage(p=>p+1)}>Siguiente</button>
   </div>}
  </>)}
 </section>
}
