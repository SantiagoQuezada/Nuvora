import {useEffect,useRef,useState} from 'react'
import {ArrowLeft,ArrowRight,BadgePercent,Building2,Calculator,Copy,Ellipsis,Eye,Layers3,ListChecks,Megaphone,Pencil,Plus,Ruler,Search,Tags,Ticket} from 'lucide-react'
import {ManagementSelect} from '../../components/ManagementForm'
import {useActionSuccess} from '../../components/ActionFeedback'
import {useConfirmation} from '../../components/useConfirmation'
import type {Laundry} from '../../lib/models'
import {money} from '../../lib/supabase'
import {CatalogEditor,catalogLabels} from './CatalogEditor'
import {CommercialCatalog,type CommercialTab} from './CommercialCatalog'
import {DiscountCatalog} from './DiscountCatalog'
import {CampaignCatalog} from './CampaignCatalog'
import {CatalogServiceDetail} from './CatalogServiceDetail'
import {CatalogSimulator} from './CatalogSimulator'
import {loadServiceDetail} from './catalogIntegrationApi'
import {changeCatalog,loadCatalogCounts,loadCatalogOptions,loadCatalogServices,pageSize,type CatalogEntry,type CatalogSection,type CatalogService,type ServiceFilters} from './catalogApi'
import './catalog.css'

const tabs=[{id:'services',label:'Servicios',icon:Tags},{id:'categories',label:'Categorías',icon:Layers3},{id:'units',label:'Unidades de medida',icon:Ruler},
  {id:'availability',label:'Disponibilidad',icon:Building2},{id:'pricing',label:'Listas de precios',icon:ListChecks},{id:'discounts',label:'Descuentos',icon:BadgePercent},
  {id:'promotion',label:'Promociones',icon:Megaphone},{id:'coupon',label:'Cupones',icon:Ticket},{id:'simulator',label:'Simulador',icon:Calculator}] as const
const defaultFilters={search:'',category:'',unit:'',state:'',sort:'name',page:0}

export function CatalogPage({laundry,onChange}:{laundry:Laundry;onChange:()=>Promise<void>}){
  const [section,setSection]=useState<CatalogSection>('services')
  const [commercial,setCommercial]=useState<CommercialTab|'discounts'|'promotion'|'coupon'|'simulator'>()
  const [detail,setDetail]=useState<CatalogService>()
  const [filters,setFilters]=useState<ServiceFilters>(defaultFilters)
  const [version,setVersion]=useState(0)
  const [options,setOptions]=useState<Awaited<ReturnType<typeof loadCatalogOptions>>>()
  const [rows,setRows]=useState<Awaited<ReturnType<typeof loadCatalogServices>>>()
  const [counts,setCounts]=useState<Awaited<ReturnType<typeof loadCatalogCounts>>>()
  const [loading,setLoading]=useState(true)
  const [loadError,setLoadError]=useState('')
  const [listError,setListError]=useState('')
  const [actionError,setActionError]=useState('')
  const [saving,setSaving]=useState(false)
  const pending=useRef(false)
  const [editor,setEditor]=useState<{section:CatalogSection;entry?:CatalogEntry}>()
  const {ask,confirmation}=useConfirmation()
  const success=useActionSuccess()
  const shop=laundry.id
  const tab=tabs.find(item=>item.id===section)!
  const labels=catalogLabels[section]

  useEffect(()=>{
    let current=true
    setLoadError('')
    Promise.all([loadCatalogOptions(shop),loadCatalogCounts(shop)])
      .then(([lookups,totals])=>{if(current){setOptions(lookups);setCounts(totals)}})
      .catch(error=>{if(current)setLoadError(error.message)})
    return ()=>{current=false}
  },[shop,version])

  useEffect(()=>{
    if(section!=='services'||commercial||detail)return
    let current=true
    setLoading(true);setListError('')
    const timer=setTimeout(()=>{
      void loadCatalogServices(shop,filters).then(result=>{
        if(!current)return
        if(filters.page>0&&filters.page*pageSize>=result.count){
          setFilters(value=>({...value,page:Math.max(0,Math.ceil(result.count/pageSize)-1)}))
        }else setRows(result)
      }).catch(error=>{if(current)setListError(error.message)}).finally(()=>{if(current)setLoading(false)})
    },180)
    return ()=>{current=false;clearTimeout(timer)}
  },[shop,version,section,commercial,filters,detail])

  function filter(patch:Partial<ServiceFilters>){setFilters(value=>({...value,page:0,...patch}))}
  function refreshed(){setVersion(value=>value+1);void onChange()}
  async function change(entry:CatalogEntry,operation:'duplicate'|'toggle'){
    if(pending.current)return
    pending.current=true
    setSaving(true)
    setActionError('')
    const verb=operation==='duplicate'?'Duplicar':entry.active?'Desactivar':'Activar'
    try{
      let impact=''
      if(operation==='toggle'&&entry.active){
        if('price' in entry){
          const details=await loadServiceDetail(shop,entry.id)
          impact=' Ya no estará disponible para órdenes nuevas.'
          if(details.rates.length||details.discounts.length||details.campaigns.length)
            impact+=' Sus tarifas y beneficios relacionados dejarán de aplicarse a nuevas líneas de este servicio.'
        }else{
          const count=entry.services?.[0]?.count??0
          impact=' Ya no se podrá asignar a otros servicios.'+(count?' Hay '+count+' servicios vinculados. El servidor validará si todavía está en uso.':'')
        }
      }
      if(!await ask({title:verb+' '+labels.noun,message:'¿'+verb+' «'+entry.name+'»?'+impact,action:verb,danger:operation==='toggle'&&entry.active}))return
      await changeCatalog(shop,section,entry.id,operation,operation==='toggle'?{active:!entry.active}:{})
      refreshed()
      success(operation==='duplicate'?'Servicio duplicado correctamente.':'Estado actualizado correctamente.')
    }catch(error){setActionError(error instanceof Error?error.message:'No se pudo actualizar el catálogo.')}
    finally{pending.current=false;setSaving(false)}
  }

  function actions(entry:CatalogEntry){
    return <details className="catalog-actions">
      <summary aria-label={'Acciones de '+entry.name}><Ellipsis size={18}/></summary>
      <div>
        {'price' in entry&&<button className="secondary" onClick={()=>setDetail(entry)}><Eye size={14}/> Ver detalle</button>}
        <button className="secondary" data-action="edit" disabled={saving} onClick={()=>setEditor({section,entry})}><Pencil size={14}/> Editar</button>
        {section==='services'&&<button className="secondary" disabled={saving} onClick={()=>void change(entry,'duplicate')}><Copy size={14}/> Duplicar</button>}
        <button className="secondary" data-action={entry.active?'delete':'advance'} disabled={saving}
          onClick={()=>void change(entry,'toggle')}>{entry.active?'Desactivar':'Activar'}</button>
      </div>
    </details>
  }
  const headers=section==='services'?['Código','Nombre','Categoría','Unidad','Precio base','Estado','Acciones']:
    section==='categories'?['Código','Nombre','Orden visual','Servicios','Estado','Acciones']:['Nombre','Abreviatura','Decimales','Servicios','Estado','Acciones']
  const waiting=section==='services'?loading:!options&&!loadError
  const error=loadError||listError
  const records=section==='services'?rows?.data:options?.[section]
  const status=(entry:CatalogEntry)=><td data-label="Estado"><span className="catalog-status" data-active={entry.active}>{entry.active?'Activo':'Inactivo'}</span></td>
  return <section className="catalog-page stack" aria-label="Catálogo comercial">
    <header className="panel management-page catalog-heading">
      <div className="catalog-heading-copy"><span className="management-icon"><Tags size={22}/></span>
        <div><h2>Catálogo comercial</h2><p className="muted">Administra los servicios, sus unidades, disponibilidad y precios para las órdenes.</p></div></div>
      {!commercial&&!detail&&<button className="primary" data-action="create" disabled={!options||!!loadError||saving} onClick={()=>{setActionError('');setEditor({section})}}><Plus size={17}/> {labels.new}</button>}
    </header>
    <nav className="catalog-tabs panel management-page" aria-label="Secciones del catálogo">{tabs.map(({id,label,icon:Icon})=>
      <button key={id} type="button" className="order-pill" aria-pressed={(commercial??section)===id} disabled={saving}
        onClick={()=>{
          setDetail(undefined)
          if(id==='simulator'||id==='availability'||id==='pricing'||id==='discounts'||id==='promotion'||id==='coupon')setCommercial(id)
          else {setCommercial(undefined);setSection(id)}
          setActionError('');setListError('')
        }}><Icon size={16}/>{label}</button>)}</nav>
    {detail?<CatalogServiceDetail key={shop+detail.id} shop={shop} service={detail} currency={laundry.currency}
      back={()=>setDetail(undefined)} open={destination=>{setDetail(undefined);setCommercial(destination)}}/>
      :commercial==='simulator'?<CatalogSimulator key={shop} laundry={laundry}/>
      :commercial==='discounts'?<DiscountCatalog key={shop} laundry={laundry}/>
      :commercial==='promotion'||commercial==='coupon'?<CampaignCatalog key={shop+commercial} entity={commercial} laundry={laundry}/>
      :commercial?<CommercialCatalog laundry={laundry} section={commercial} onChange={refreshed}/>:<>
    {section==='services'&&counts&&<dl className="catalog-metrics">
      <div className="panel management-page"><dt>Total de servicios</dt><dd>{counts.total}</dd></div>
      <div className="panel management-page"><dt>Activos</dt><dd>{counts.active}</dd></div>
      <div className="panel management-page"><dt>Inactivos</dt><dd>{counts.total-counts.active}</dd></div>
    </dl>}
    <section className="panel management-page catalog-results">
      <header><h3><tab.icon size={17}/> {tab.label}</h3>
        {section==='services'&&rows&&!waiting&&<small className="muted" aria-live="polite">{rows.count} {rows.count===1?'resultado':'resultados'}</small>}
      </header>
      {section==='services'&&<div className="catalog-filters">
        <label className="catalog-search">Buscar<span><Search size={16}/><input type="search" maxLength={100} value={filters.search} placeholder="Nombre o código" onChange={e=>filter({search:e.target.value})}/></span></label>
        <label>Categoría<ManagementSelect value={filters.category} onChange={e=>filter({category:e.target.value})}><option value="">Todas</option>
          {options?.categories.map(row=><option key={row.id} value={row.id}>{row.name}</option>)}</ManagementSelect></label>
        <label>Unidad<ManagementSelect value={filters.unit} onChange={e=>filter({unit:e.target.value})}><option value="">Todas</option>
          {options?.units.map(row=><option key={row.id} value={row.id}>{row.name}</option>)}</ManagementSelect></label>
        <label>Estado<ManagementSelect value={filters.state} onChange={e=>filter({state:e.target.value})}>
          <option value="">Todos</option><option value="active">Activos</option><option value="inactive">Inactivos</option></ManagementSelect></label>
        <label>Ordenar por<ManagementSelect value={filters.sort} onChange={e=>filter({sort:e.target.value})}>
          <option value="name">Nombre</option><option value="price">Precio</option><option value="recent">Más recientes</option></ManagementSelect></label>
      </div>}
      {error&&<p className="management-alert" role="alert">{error} <button className="secondary" onClick={()=>setVersion(value=>value+1)}>Reintentar</button></p>}
      {actionError&&<p className="management-alert" role="alert">{actionError}</p>}
      {waiting&&<p className="catalog-empty muted" role="status">Cargando {tab.label.toLowerCase()}…</p>}
      {!waiting&&!error&&(records?.length?<div className="catalog-table"><table>
        <thead><tr>{headers.map(header=><th key={header} scope="col">{header}</th>)}</tr></thead>
        <tbody>{records.map(entry=><tr key={entry.id}>
          {'code' in entry&&<td data-label="Código"><strong className="catalog-code">{entry.code}</strong></td>}
          <td data-label="Nombre"><strong>{entry.name}</strong>{entry.description&&<small className="muted">{entry.description}</small>}</td>
          {'price' in entry?<><td data-label="Categoría">{entry.category}</td><td data-label="Unidad">{entry.unit}</td>
            <td data-label="Precio base" className="catalog-price">{money(entry.price,laundry.currency)}</td></>
            :<>{'sort_order' in entry?<td data-label="Orden visual">{entry.sort_order}</td>
              :<><td data-label="Abreviatura">{entry.abbreviation}</td><td data-label="Decimales">{entry.decimal_places}</td></>}
              <td data-label="Servicios">{entry.services?.[0]?.count??0}</td></>}
          {status(entry)}<td data-label="Acciones">{actions(entry)}</td>
        </tr>)}</tbody>
      </table></div>:<p className="catalog-empty muted">No hay {tab.label.toLowerCase()} que mostrar.</p>)}
      {section==='services'&&rows&&rows.count>pageSize&&<footer className="catalog-pages" aria-label="Paginación de servicios">
        <button className="secondary" aria-label="Página anterior" disabled={waiting||filters.page===0} onClick={()=>filter({page:filters.page-1})}><ArrowLeft size={16}/></button>
        <span>Página {filters.page+1} de {Math.ceil(rows.count/pageSize)}</span>
        <button className="secondary" aria-label="Página siguiente" disabled={waiting||(filters.page+1)*pageSize>=rows.count}
          onClick={()=>filter({page:filters.page+1})}><ArrowRight size={16}/></button>
      </footer>}
    </section>
    </>}
    {editor&&options&&<CatalogEditor shop={shop} currency={laundry.currency} {...editor} {...options} close={()=>setEditor(undefined)}
      saved={()=>{setEditor(undefined);refreshed();success(editor.entry?'Cambios guardados correctamente.':'Registro creado correctamente.')}}/>}
    {confirmation}
  </section>
}
