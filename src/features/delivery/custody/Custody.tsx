import {modes} from '../agenda'
import {parseCustody,parseTrail} from './contract'
import {useRecovery} from './recovery'
import {useEffect,useRef,useState} from 'react'
import {AlertCircle,ArrowRight,Box,CheckCircle2,ClipboardList,History,PackageCheck,Plus,Truck} from 'lucide-react'
import {moment} from '../agenda'
import {IssueDeliveryCode} from '../IssueDeliveryCode'
import {useCustody,useCustodyCommand,phases,type Row,type Audit,type Phase,type Seat,type List} from './api'
import {Booking} from './Booking'
import {Receipt} from './Receipt'
import {Convert} from './Convert'
import {VisitActions} from './VisitActions'
import './custody.css'

const counts=[
 ['queue',Truck],['review',AlertCircle],['accepted',PackageCheck],['convert',ClipboardList]
] as const
type Options={shop:string;branch?:string;branches?:{id:string;name:string}[];refresh:()=>Promise<void>;changed:()=>void}
type Screen='book'|'receive'|'resolve'|'convert'|'trail'|'manage'
type Task={action:Screen;row?:Row}

function Trail({row,scope}:{row:Row;scope:Seat}){
 const [page,move]=useState(0)
 const {result}=useCustody<Audit[]>(scope,'trail',row.id,page,parseTrail)
 return <section className="wh-trace">
 <h3>Historial de custodia</h3><p>{row.tag}</p>
 {result?.slice(0,20).map(x=><div key={x.id}>
  <strong>{x.operation}</strong>
  <small>{moment(x.time)} · {x.name??'Usuario registrado'}</small>
  {x.original!=null&&<p>Declarados {x.original}{x.checked!=null?' · Verificados '+x.checked:''}</p>}
  {x.note&&<p>{x.note}</p>}
 </div>)}
 {!result&&<p role="status">{result===null?'Acceso no disponible':'Consultando movimientos…'}</p>}
 <div className="dv-wrap">{page>0&&<button onClick={()=>move(page-1)}>Anterior</button>}{result&&result.length>20&&<button onClick={()=>move(page+1)}>Siguientes</button>}</div>
 </section>
}
function ReceptionDialog({task,scope,close,success}:{task:Task;scope:Seat;close:()=>void;success:(id:string)=>void}){
 const {row,action}=task
 const ref=useRef<HTMLDialogElement>(null)
 const {busy,error,execute,warn}=useCustodyCommand(scope,success)
 useEffect(()=>{
  const element=ref.current
  if(!element)return
  element.showModal()
  return ()=>element.close()
 },[])
 const exit=()=>{if(!busy)close()}
 if(row&&action==='convert')return <Convert scope={scope} row={row} cancel={exit} submit={x=>execute(action,x)}/>
 return <dialog className="dv-dialog" ref={ref} aria-labelledby="wh-dialog" onCancel={e=>{e.preventDefault();exit()}}>
  <header className="dv-top"><h2 id="wh-dialog">{{book:'Programar retiro',receive:'Recibir en sucursal',resolve:'Resolver incidencia',trail:'Trazabilidad',manage:'Gestionar visita',convert:'Abrir orden'}[action]}</h2>
   <button type="button" aria-label="Cerrar ventana" onClick={exit} disabled={busy}>Cerrar</button></header>
  <div className="wh-body">
   {action==='book'?<Booking scope={scope} submit={x=>execute(action,x)} warn={warn} busy={busy}/>
    :row&&action==='trail'?<Trail row={row} scope={scope}/>
    :row&&action==='manage'?<VisitActions row={row} scope={scope} finish={()=>success(row.id)}/>
    :row&&<Receipt row={row} submit={x=>execute(action,x)} warn={warn} busy={busy}/>}
   {error&&<p role="alert" className="wh-alert">{error}</p>}
  </div>
 </dialog>
}
export function Custody({shop,branch,branches,refresh,changed}:Options){
 const [selected,pick]=useState(branch??(branches?.length===1?branches[0].id:''))
 return <section className="wh">
  {!branch&&<label>Sucursal de recepción<select value={selected} onChange={e=>pick(e.target.value)}>
   <option value="">Selecciona la sucursal</option>{branches?.map(x=><option key={x.id} value={x.id}>{x.name}</option>)}
  </select></label>}
  {selected?<Queue key={shop+selected} scope={{shop,branch:selected}} sync={()=>{changed();void refresh().catch(()=>{})}}/>:<p>Elige dónde se entregarán los bultos.</p>}
 </section>
}
const decodeRows=(data:unknown)=>parseCustody(data,phases,modes)
function Queue({scope,sync}:{scope:Seat;sync:()=>void}){
 const [phase,tab]=useState<Phase>('queue')
 const [term,search]=useState('')
 const [page,step]=useState(0)
 const [task,set]=useState<Task>()
 const recovered=useRecovery(scope)
 const [notice,say]=useState('')
 const {result,reload}=useCustody<List>(scope,phase,term.trim(),page,decodeRows)
 const jump=(kind:Phase)=>{tab(kind);step(0);say('')}
 const total=result?.total
 useEffect(()=>{
  if(total!==undefined&&page&&page*12>=total)step(Math.max(0,Math.ceil(total/12)-1))
 },[page,total])
 useEffect(()=>{
  const check=()=>{if(!task&&!document.hidden&&navigator.onLine)reload()}
  window.addEventListener('focus',check)
  const timer=setInterval(check,35000)
  return ()=>{clearInterval(timer);window.removeEventListener('focus',check)}
 },[task,reload])
 return <>
  <div className="dv-top"><div><h2>Recepción de Delivery</h2><small>Del domicilio a la sucursal · Bultos transportados</small></div>
  <button className="primary" onClick={()=>set({action:'book'})}><Plus size={17}/> Solicitar retiro</button></div>
  <div className="wh-summary">{counts.map(([key,Icon])=><button key={key} data-value={key} aria-pressed={phase===key} onClick={()=>jump(key)}>
   <Icon size={19}/><b>{result?result.counts[key]??0:'—'}</b><span>{phases[key]}</span>
  </button>)}</div>
  <div className="wh-filter">
   <input aria-label="Buscar retiro por cliente, transporte u orden" type="search" placeholder="Código, cliente u orden" value={term} maxLength={100} onChange={e=>{search(e.target.value);step(0)}}/>
   <select aria-label="Etapa del retiro" value={phase} onChange={e=>jump(e.target.value as Phase)}>
    {Object.entries(phases).map(([key,title])=><option key={key} value={key}>{title}</option>)}
   </select>
   <button onClick={reload}>Actualizar</button>
  </div>
  {(notice||recovered)&&<p className="wh-saved" role="status"><CheckCircle2 size={18}/>{notice||recovered}</p>}
  {result===undefined?<p role="status">Consultando recepción…</p>:!result?<p role="alert">No se pudo consultar la sucursal. Revisa el acceso y reintenta.</p>:
    !result.total?<p className="wh-empty">Sin retiros en esta vista. Selecciona Todos o revisa la búsqueda.</p>:<>
    <small>{result.total} registros · {phases[phase]}</small>
    <div className="wh-cards">{result.rows.map(r=>{
     const act=(action:Screen)=>()=>set({row:r,action})
     return <article key={r.id} data-value={r.phase}>
       <header><span><Box size={18}/>{r.mode==='both'?'Retiro y entrega':'Retiro'}</span><strong>{phases[r.phase]}</strong></header>
       <div><h3>{r.person}</h3>
       <small>{r.order_number?'Orden #'+r.order_number:r.requested?'Solicitud sin orden':'Visita histórica'} · {moment(r.scheduled_at)}</small></div>
       {r.tag?<code>{r.tag}</code>:<small>Histórico sin verificación de custodia</small>}
       <div className="wh-tally">
        <span>Repartidor<b>{r.driver??'Sin asignar'}</b></span>
        <span>Retirados<b>{r.bags??'—'}</b></span>
        <span>Recibidos<b>{r.counted??'—'}</b></span>
       </div>
       {r.issue&&<div className={r.cleared?'wh-saved':'wh-alert'}>{r.issue} · {r.cleared?'Resuelto':'En revisión'}</div>}
       {r.arrival&&<small>Recepción · {moment(r.arrival)}</small>}
       {r.offer?.configured&&<small>{r.offer.name} · {Number(r.offer.amount).toLocaleString('es-DO',{style:'currency',currency:'DOP'})} · {r.revoked?'Anulado':r.ticket?'Vinculado a la orden':'Tarifa pactada'}</small>}
       {r.phase==='planned'&&r.requested&&<>
        <div>{r.contact} · {r.address}</div>
        {r.status!=='failed'&&r.assignee&&<IssueDeliveryCode laundryId={scope.shop} deliveryId={r.id}/>}
        <button onClick={act('manage')}>Gestionar retiro</button>
       </>}
       {r.tag&&<button onClick={act('trail')}><History size={16}/> Ver trazabilidad</button>}
       {r.phase==='queue'&&<button className="primary" onClick={act('receive')}>Verificar recepción <ArrowRight size={15}/></button>}
       {r.phase==='review'&&<button className="primary" onClick={act('resolve')}>Resolver incidencia</button>}
       {r.phase==='convert'&&<button className="primary" onClick={act('convert')}>Crear orden</button>}
     </article>
    })}</div>
    {result.total>12&&<div className="dv-wrap">
     <button disabled={!page} onClick={()=>step(page-1)}>Anterior</button>
     <small>Página {page+1} de {Math.ceil(result.total/12)}</small>
     <button disabled={(page+1)*12>=result.total} onClick={()=>step(page+1)}>Siguiente</button>
    </div>}
   </>}
   {task&&<ReceptionDialog task={task} scope={scope} close={()=>set(undefined)} success={()=>{
    const op=task.action
    set(undefined);step(0)
    say(op==='convert'?'Orden creada y vinculada. Las etiquetas están disponibles en Órdenes.':op==='book'?'Retiro programado. Busca el servicio en Programados.':'Custodia actualizada. Revisa el estado en la lista.')
    if(op==='book'){tab('planned');search('')}
    if(op==='convert'){search(task.row?.tag??'');tab('accepted')}
    else if(op!=='book')tab('all')
    reload();sync()
   }}/>}
 </>
}
