import {useEffect,useState} from 'react'
import {ArrowLeft,ArrowRight,Building2,Clock3,Layers3,ListChecks,Pencil,Plus,Search,Tag,UserRound} from 'lucide-react'
import {ManagementSelect} from '../../components/ManagementForm'
import {useActionSuccess} from '../../components/ActionFeedback'
import type {Laundry} from '../../lib/models'
import {money} from '../../lib/formatting'
import {CommercialEditor,type CommercialEdit} from './CommercialEditors'
import {commercialDate,loadCommercial,loadPriceHistory,timestamp,validity,type CommercialData} from './commercialApi'

export type CommercialTab='availability'|'pricing'
const rateStatus={current:'Vigente',future:'Futura',expired:'Vencida',disabled:'Desactivada'}
const normalize=(value:string)=>value.normalize('NFD').replace(/\p{M}/gu,'').toLocaleLowerCase('es').trim()
const period=(from?:string|null,until?:string|null)=>from?from+' → '+(until??'Sin vencimiento'):'—'
const pageSize=15
const countLabel=(count:number,singular:string,plural:string)=>count+' '+(count===1?singular:plural)

export function CommercialCatalog({section,laundry,onChange}:{section:CommercialTab;laundry:Laundry;onChange:()=>void}){
  const [version,setVersion]=useState(0)
  const [loaded,setLoaded]=useState<{shop:string;version:number;data?:CommercialData;error?:string}>()
  const [edit,setEdit]=useState<CommercialEdit>()
  const [view,setView]=useState('branch')
  const success=useActionSuccess()
  const state=loaded?.shop===laundry.id&&loaded.version===version?loaded:undefined
  useEffect(()=>{
    let open=true
    void loadCommercial(laundry.id)
      .then(data=>{if(open)setLoaded({shop:laundry.id,version,data})})
      .catch((error:Error)=>{if(open)setLoaded({shop:laundry.id,version,error:error.message})})
    return ()=>{open=false}
  },[laundry.id,version])
  const refresh=()=>setVersion(value=>value+1)
  return <>
    {!state&&<p role="status" className="panel management-page catalog-empty">Cargando configuración comercial…</p>}
    {state?.error&&<p role="alert" className="panel management-alert">{state.error} <button className="secondary" onClick={refresh}>Reintentar</button></p>}
    {state?.data&&(section==='availability'
      ?<AvailabilityPanel data={state.data} edit={setEdit}/>
      :<PricingPanel data={state.data} shop={laundry.id} currency={laundry.currency} view={view} setView={setView} edit={setEdit}/>)}
    {edit&&state?.data&&<CommercialEditor data={state.data} edit={edit} shop={laundry.id} currency={laundry.currency}
      close={()=>setEdit(undefined)} saved={id=>{
        if(edit.kind==='list')setView(id)
        setEdit(undefined);refresh();onChange();success('Cambios guardados correctamente.')
      }}/>}
  </>
}

function AvailabilityPanel({data,edit}:{data:CommercialData;edit:(value:CommercialEdit)=>void}){
  const [search,setSearch]=useState('')
  const [scope,setScope]=useState('')
  const [branch,setBranch]=useState('')
  const [page,setPage]=useState(0)
  const branches=data.branches.filter(item=>item.active)
  const memberships=new Map<string,Set<string>>()
  for(const row of data.availability){
    if(!memberships.has(row.service_id))memberships.set(row.service_id,new Set())
    memberships.get(row.service_id)!.add(row.branch_id)
  }
  const filter=normalize(search)
  const rows=data.services.filter(service=>
    normalize(service.name+' '+service.code+' '+service.category).includes(filter)&&
    (!scope||service.available_everywhere===(scope==='general'))&&
    (!branch||service.available_everywhere||memberships.get(service.id)?.has(branch)))
  const last=Math.max(0,Math.ceil(rows.length/pageSize)-1)
  const current=Math.min(page,last)
  return <section className="panel management-page catalog-results catalog-commercial">
    <header><span className="management-icon"><Building2 size={19}/></span><div>
      <h3>Disponibilidad por sucursal</h3><p className="muted">Define en qué sucursales activas se puede agregar cada servicio a una orden.</p>
    </div></header>
    <div className="catalog-filters catalog-commercial-filters">
      <label className="catalog-search">Buscar servicio<span><Search size={16}/><input type="search" value={search} maxLength={100}
        placeholder="Nombre, código o categoría" onChange={e=>{setSearch(e.target.value);setPage(0)}}/></span></label>
      <label>Disponibilidad<ManagementSelect value={scope} onChange={e=>{setScope(e.target.value);setPage(0)}}>
        <option value="">Todos los servicios</option><option value="general">Todas las sucursales</option><option value="limited">Sucursales seleccionadas</option>
      </ManagementSelect></label>
      <label>Sucursal<ManagementSelect value={branch} onChange={e=>{setBranch(e.target.value);setPage(0)}}>
        <option value="">Cualquier sucursal</option>{branches.map(item=><option key={item.id} value={item.id}>{item.name}</option>)}
      </ManagementSelect></label>
    </div>
    {rows.length?<div className="catalog-table"><table>
      <thead><tr>{['Servicio','Estado','Disponibilidad','Acciones'].map(label=><th key={label} scope="col">{label}</th>)}</tr></thead>
      <tbody>{rows.slice(current*pageSize,(current+1)*pageSize).map(service=>{
        const selected=branches.filter(item=>memberships.get(service.id)?.has(item.id))
        return <tr key={service.id}><td data-label="Nombre"><strong>{service.name}</strong><small className="muted">{service.code} · {service.category}</small></td>
          <td data-label="Estado"><span className="catalog-status" data-active={service.active}>{service.active?'Activo':'Inactivo'}</span></td>
          <td data-label="Disponibilidad">{service.available_everywhere?<span className="catalog-status" data-active="true">Todas las sucursales activas</span>
            :<><span className="catalog-status">{selected.length} {selected.length===1?'sucursal activa':'sucursales activas'}</span>
              {selected.length>0&&<small className="muted">{selected.map(item=>item.name).join(', ')}</small>}</>}</td>
          <td data-label="Acciones"><button className="secondary catalog-inline-action" data-action="edit" aria-label={'Editar disponibilidad de '+service.name}
            onClick={()=>edit({kind:'availability',service})}><Pencil size={15}/> Editar</button></td></tr>
      })}</tbody>
    </table></div>:<p className="catalog-empty muted">No se encontraron servicios con estos filtros.</p>}
    <Pages page={current} last={last} setPage={setPage}/>
  </section>
}

function Pages({page,last,setPage}:{page:number;last:number;setPage:(page:number)=>void}){
  if(last===0)return null
  return <footer className="catalog-pages">
    <button className="secondary" aria-label="Página anterior" disabled={page===0} onClick={()=>setPage(page-1)}><ArrowLeft size={16}/></button>
    <span aria-live="polite">Página {page+1} de {last+1}</span>
    <button className="secondary" aria-label="Página siguiente" disabled={page>=last} onClick={()=>setPage(page+1)}><ArrowRight size={16}/></button>
  </footer>
}

function PricingPanel({data,shop,currency,view,setView,edit}:{data:CommercialData;shop:string;currency:string;view:string;setView:(value:string)=>void;edit:(value:CommercialEdit)=>void}){
  const [status,setStatus]=useState('')
  const [page,setPage]=useState(0)
  const today=commercialDate.format(new Date())
  const list=data.lists.find(item=>item.id===view)
  const activeCustomers=new Set(data.customers.filter(item=>!item.archived).map(item=>item.id))
  const relevant=data.rates.filter(rate=>rate.list_id===(list?.id??null))
  const rows=relevant.filter(rate=>!status||validity(rate,today)===status)
  const currentPage=Math.min(page,Math.max(0,Math.ceil(rows.length/pageSize)-1))
  function select(id:string){setView(id);setStatus('');setPage(0)}
  return <div className="stack">
    <section className="panel management-page catalog-results catalog-commercial">
      <header className="catalog-commercial-heading"><span className="management-icon"><ListChecks size={19}/></span><div>
        <h3>Listas de precios</h3><p className="muted">Administra convenios con clientes y tarifas propias de cada sucursal.</p></div>
        <button className="primary catalog-inline-action" data-action="create" onClick={()=>edit({kind:'list'})}><Plus size={16}/> Nueva lista</button>
      </header>
      <div className="catalog-price-list">
        <button className="catalog-list-card" aria-pressed={view==='branch'} onClick={()=>select('branch')}>
          <Building2 size={18}/><span><strong>Tarifas por sucursal</strong><small>{data.rates.filter(rate=>!rate.list_id).length} tarifas registradas</small></span>
        </button>
        {data.lists.map(item=>{
          const rates=data.rates.filter(rate=>rate.list_id===item.id)
          const current=rates.filter(rate=>validity(rate,today)==='current').length
          const future=rates.filter(rate=>validity(rate,today)==='future').length
          const customers=data.assignments.filter(row=>row.list_id===item.id&&activeCustomers.has(row.customer_id)).length
          return <button className="catalog-list-card" aria-pressed={view===item.id} key={item.id} onClick={()=>select(item.id)}>
            <Layers3 size={18}/><span><strong>{item.name}</strong>
              <small>{item.code} · {countLabel(new Set(rates.map(rate=>rate.service_id)).size,'servicio','servicios')} · {countLabel(customers,'cliente','clientes')}</small>
              <small>{countLabel(current,'vigente','vigentes')} · {countLabel(future,'futura','futuras')}</small></span>
            <span className="catalog-status" data-active={item.active}>{item.active?'Activa':'Inactiva'}</span>
          </button>
        })}
      </div>
      <div className="catalog-quick-actions">
        <button className="secondary catalog-inline-action" aria-pressed={view==='history'} onClick={()=>select('history')}><Clock3 size={16}/> Historial de precios</button>
      </div>
    </section>
    {view==='history'?<PriceHistory shop={shop} data={data}/>:<section className="panel management-page catalog-results catalog-commercial">
      <header className="catalog-commercial-heading"><span className="management-icon"><Tag size={18}/></span><div><h3>{list?.name??'Tarifas por sucursal'}</h3>
        {(list?.description||!list)&&<p className="muted">{list?.description??'Se aplican cuando el cliente no tiene una tarifa de lista vigente.'}</p>}</div>
        <button className="primary catalog-inline-action" data-action="create" onClick={()=>edit({kind:'rate',list})}><Plus size={16}/> Nueva tarifa</button></header>
      <div className="catalog-rate-toolbar">
        <label>Vigencia<ManagementSelect value={status} onChange={e=>{setStatus(e.target.value);setPage(0)}}>
          <option value="">Todas</option>{Object.entries(rateStatus).map(([id,label])=><option key={id} value={id}>{label}</option>)}
        </ManagementSelect></label>
        {list&&<div className="catalog-rate-actions">
          <button className="secondary catalog-inline-action" data-action="edit" onClick={()=>edit({kind:'list',list})}><Pencil size={15}/> Editar lista</button>
          <button className="secondary catalog-inline-action" onClick={()=>edit({kind:'assignment',list})}><UserRound size={15}/> Asignar clientes</button>
        </div>}
      </div>
      {list?.active===false&&<p className="catalog-list-note muted">Las tarifas de esta lista se aplicarán cuando se active.</p>}
      {rows.length?<div className="catalog-table"><table>
        <thead><tr>{['Servicio','Sucursal','Precio especial','Vigencia','Acciones'].map(label=><th key={label} scope="col">{label}</th>)}</tr></thead>
        <tbody>{rows.slice(currentPage*pageSize,(currentPage+1)*pageSize).map(rate=>{
          const service=data.services.find(item=>item.id===rate.service_id)
          const state=validity(rate,today)
          return <tr key={rate.id}><td data-label="Nombre"><strong>{service?.name??'Servicio'}</strong>
            {service&&<small className="muted">Base · {money(service.price,currency)} / {service.unit}</small>}</td>
            <td data-label="Sucursal">{rate.branch_id?data.branches.find(item=>item.id===rate.branch_id)?.name??'Sucursal retirada':'General'}</td>
            <td data-label="Precio especial" className="catalog-price">{money(rate.price,currency)}</td>
            <td data-label="Vigencia"><span className="catalog-status" data-validity={state} data-active={state==='current'}>{rateStatus[state]}</span>
              <small className="muted">{period(rate.valid_from,rate.valid_until)}</small></td>
            <td data-label="Acciones"><button className="secondary catalog-inline-action" data-action="edit" aria-label={'Editar tarifa de '+service?.name}
              onClick={()=>edit({kind:'rate',list,rate})}><Pencil size={15}/> Editar</button></td></tr>
        })}</tbody></table></div>:<p className="catalog-empty muted">{status?'No hay tarifas con esta vigencia.':'Todavía no hay tarifas configuradas.'}</p>}
      <Pages page={currentPage} last={Math.max(0,Math.ceil(rows.length/pageSize)-1)} setPage={setPage}/>
    </section>}
  </div>
}

function PriceHistory({shop,data}:{shop:string;data:CommercialData}){
  const [page,setPage]=useState(0)
  const [version,setVersion]=useState(0)
  const [response,setResponse]=useState<{page:number;version:number;data?:Awaited<ReturnType<typeof loadPriceHistory>>;error?:string}>()
  const state=response?.page===page&&response.version===version?response:undefined
  useEffect(()=>{
    let active=true
    void loadPriceHistory(shop,page).then(data=>{if(active)setResponse({page,version,data})})
      .catch((error:Error)=>{if(active)setResponse({page,version,error:error.message})})
    return ()=>{active=false}
  },[shop,page,version])
  return <section className="panel management-page catalog-results catalog-commercial">
    <header><span className="management-icon"><Clock3 size={19}/></span><div><h3>Historial de precios</h3>
      <p className="muted">Cambios en precios base y tarifas especiales, con su vigencia y responsable.</p></div></header>
    {!state&&<p role="status" className="catalog-empty muted">Cargando historial…</p>}
    {state?.error&&<p role="alert" className="management-alert">{state.error} <button className="secondary" onClick={()=>setVersion(value=>value+1)}>Reintentar</button></p>}
    {state?.data&&(state.data.rows.length?<div className="catalog-table"><table>
      <thead><tr>{['Servicio y alcance','Precio anterior','Precio nuevo','Motivo','Registro'].map(label=><th key={label} scope="col">{label}</th>)}</tr></thead>
      <tbody>{state.data.rows.map(row=>{
        const context=row.after_context
        const branch=context?.branch_id&&data.branches.find(item=>item.id===context.branch_id)
        const scope=[context?.list_code,branch?branch.name:context?.branch_id?'Sucursal retirada':null].filter(Boolean).join(' · ')||'Precio base'
        return <tr key={row.audit_id}><td data-label="Nombre"><strong>{data.services.find(item=>item.id===row.service_id)?.name??'Servicio'}</strong>
          <small className="muted">{scope}</small><small className="muted">{period(context?.valid_from,context?.valid_until)}</small></td>
          <td data-label="Precio anterior">{row.previous_price===null?'—':money(row.previous_price,row.currency)}</td>
          <td data-label="Precio nuevo" className="catalog-price">{row.new_price===null?'—':money(row.new_price,row.currency)}</td>
          <td data-label="Motivo">{row.reason}</td><td data-label="Registro">{timestamp.format(new Date(row.audit_log.occurred_at))}
            <small className="muted">{row.audit_log.actor_id}</small></td></tr>
      })}</tbody>
    </table></div>:<p className="catalog-empty muted">Aún no hay cambios de precio registrados.</p>)}
    {state?.data&&<Pages page={page} last={Math.max(0,Math.ceil(state.data.total/20)-1)} setPage={setPage}/>}
  </section>
}
