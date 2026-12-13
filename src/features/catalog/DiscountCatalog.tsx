import {useEffect,useState} from 'react'
import {ArrowLeft,ArrowRight,BadgePercent,Copy,Ellipsis,Pencil,Plus,Search} from 'lucide-react'
import {ManagementSelect} from '../../components/ManagementForm'
import {useActionSuccess} from '../../components/ActionFeedback'
import {useConfirmation} from '../../components/useConfirmation'
import type {Laundry} from '../../lib/models'
import {money} from '../../lib/supabase'
import {commercialDate} from './commercialApi'
import {DiscountEditor} from './DiscountEditor'
import {campaignAction,type Campaign} from './campaignApi'
import {discountCommand,loadDiscountOptions,normalizeDiscount,scopeKeys,scopeLabels,type Discount,type DiscountOptions} from './discountApi'

const statuses={current:'Activo',disabled:'Inactivo',future:'Futuro',expired:'Vencido'} as const
const pageSize=15
const state=(row:Discount,today:string)=>!row.active?'disabled':row.starts_on&&row.starts_on>today?'future':row.ends_on&&row.ends_on<today?'expired':'current'

export function DiscountCatalog({laundry}:{laundry:Laundry}){
  const [rows,setRows]=useState<Discount[]>()
  const [options,setOptions]=useState<DiscountOptions>()
  const [reserved,setReserved]=useState<Set<string>>(new Set())
  const [update,setUpdate]=useState(0)
  const [error,setError]=useState('')
  const [search,setSearch]=useState('')
  const [kind,setKind]=useState('')
  const [status,setStatus]=useState('')
  const [page,setPage]=useState(0)
  const [busy,setBusy]=useState(false)
  const [editor,setEditor]=useState<{discount?:Discount}>()
  const {ask,confirmation}=useConfirmation()
  const success=useActionSuccess()
  const today=commercialDate.format(new Date())
  const shop=laundry.id
  useEffect(()=>{
    let alive=true
    void Promise.all([discountCommand(shop,'list'),loadDiscountOptions(shop),campaignAction<Campaign[]>(shop,'promotion','list')]).then(([data,lookups,campaigns])=>{
      if(alive){setRows(data as Discount[]);setOptions(lookups);setReserved(new Set(campaigns.map(item=>item.discount_id)))}
    }).catch((e:Error)=>{if(alive)setError(e.message)})
    return ()=>{alive=false}
  },[shop,update])
  function refresh(){setError('');setUpdate(n=>n+1)}
  async function change(row:Discount,operation:'toggle'|'duplicate'){
    if(busy)return
    setBusy(true);setError('')
    const label=operation==='duplicate'?'Duplicar':row.active?'Desactivar':'Activar'
    try{
      if(!await ask({title:label+' descuento',message:'¿'+label+' «'+row.name+'»?',action:label,danger:operation==='toggle'&&row.active}))return
      await discountCommand(shop,operation,row.id,{revision:row.revision})
      refresh();success(operation==='duplicate'?'Descuento duplicado correctamente.':'Estado actualizado correctamente.')
    }catch(e){setError(e instanceof Error?e.message:'No se pudo actualizar el descuento.')}
    finally{setBusy(false)}
  }
  const list=rows?.filter(row=>normalizeDiscount(row.code+' '+row.name).includes(normalizeDiscount(search))
    &&(!kind||row.kind===kind)&&(!status||state(row,today)===status))??[]
  const last=Math.max(0,Math.ceil(list.length/pageSize)-1)
  const current=Math.min(page,last)
  const price=(value:number)=>money(value,laundry.currency)
  return <>
    <section className="panel management-page catalog-results catalog-commercial catalog-discounts">
      <header className="catalog-commercial-heading"><span className="management-icon"><BadgePercent size={21}/></span><div><h3>Descuentos configurables</h3>
        <p className="muted">Define descuentos reutilizables para seleccionar al preparar una factura.</p></div>
        <button className="primary catalog-inline-action" data-action="create" disabled={!options||busy} onClick={()=>setEditor({})}><Plus size={16}/> Nuevo descuento</button>
      </header>
      {rows&&<dl className="catalog-discount-metrics">
        <div><dt>Registrados</dt><dd>{rows.length}</dd></div><div><dt>Vigentes</dt><dd>{rows.filter(row=>state(row,today)==='current').length}</dd></div>
        <div><dt>Requieren autorización</dt><dd>{rows.filter(row=>row.needs_approval&&row.active).length}</dd></div>
      </dl>}
      <div className="catalog-filters catalog-commercial-filters">
        <label className="catalog-search">Buscar descuento<span><Search size={16}/><input type="search" placeholder="Nombre o código" maxLength={100} value={search}
          onChange={e=>{setSearch(e.target.value);setPage(0)}}/></span></label>
        <label>Tipo<ManagementSelect value={kind} onChange={e=>{setKind(e.target.value);setPage(0)}}><option value="">Todos</option><option value="percent">Porcentaje</option><option value="fixed">Monto fijo</option></ManagementSelect></label>
        <label>Estado<ManagementSelect value={status} onChange={e=>{setStatus(e.target.value);setPage(0)}}><option value="">Todos</option>
          {Object.entries(statuses).map(([id,label])=><option key={id} value={id}>{label}</option>)}</ManagementSelect></label>
      </div>
      {error&&<p role="alert" className="management-alert">{error} <button className="secondary" onClick={refresh}>Reintentar</button></p>}
      {!rows&&!error&&<p role="status" className="catalog-empty muted">Cargando descuentos…</p>}
      {rows&&(!list.length?<p className="catalog-empty muted">{rows.length?'No se encontraron descuentos con estos filtros.':'Aún no hay descuentos configurados.'}</p>:
        <div className="catalog-table"><table>
          <thead><tr>{['Código','Nombre','Tipo','Valor','Alcance','Vigencia','Estado','Acciones'].map(label=><th key={label} scope="col">{label}</th>)}</tr></thead>
          <tbody>{list.slice(current*pageSize,(current+1)*pageSize).map(row=>{
            const rowState=state(row,today)
            const scopes=scopeKeys.filter(key=>row.scope[key].length)
            return <tr key={row.id}>
              <td data-label="Código" className="catalog-code">{row.code}</td>
              <td data-label="Nombre"><strong>{row.name}</strong>{row.description&&<small className="muted">{row.description}</small>}
                {reserved.has(row.id)&&<small className="muted">Reservado para campañas</small>}</td>
              <td data-label="Tipo">{row.kind==='percent'?'Porcentaje':'Monto fijo'}</td>
              <td data-label="Valor" className="catalog-price">{row.kind==='percent'?row.value+' %':price(row.value)}</td>
              <td data-label="Alcance">{scopes.length?scopes.map(key=>scopeLabels[key]).join(' · '):'Factura completa'}</td>
              <td data-label="Vigencia">{row.starts_on||row.ends_on?<small>{row.starts_on??'Sin inicio'} → {row.ends_on??'Sin vencimiento'}</small>:'Sin fechas'}</td>
              <td data-label="Estado"><span className="catalog-status" data-validity={rowState} data-active={rowState==='current'}>{statuses[rowState]}</span>
                {row.needs_approval&&<small className="muted">Requiere autorización</small>}</td>
              <td data-label="Acciones"><details className="catalog-actions"><summary aria-label={'Acciones de '+row.name}><Ellipsis size={18}/></summary><div>
                <button className="secondary" data-action="edit" disabled={busy||!options} onClick={()=>setEditor({discount:row})}><Pencil size={14}/> Editar</button>
                <button className="secondary" disabled={busy} onClick={()=>void change(row,'duplicate')}><Copy size={14}/> Duplicar</button>
                <button className="secondary" data-action={row.active?'delete':'advance'} disabled={busy} onClick={()=>void change(row,'toggle')}>{row.active?'Desactivar':'Activar'}</button>
              </div></details></td>
            </tr>
          })}</tbody>
        </table></div>)}
      {last>0&&<footer className="catalog-pages">
        <button className="secondary" aria-label="Página anterior" disabled={current===0} onClick={()=>setPage(current-1)}><ArrowLeft size={16}/></button>
        <span aria-live="polite">Página {current+1} de {last+1}</span>
        <button className="secondary" aria-label="Página siguiente" disabled={current===last} onClick={()=>setPage(current+1)}><ArrowRight size={16}/></button>
      </footer>}
    </section>
    {editor&&options&&<DiscountEditor shop={shop} currency={laundry.currency} discount={editor.discount} options={options}
      close={()=>setEditor(undefined)} saved={()=>{setEditor(undefined);refresh();success('Descuento guardado correctamente.')}}/>}
    {confirmation}
  </>
}
