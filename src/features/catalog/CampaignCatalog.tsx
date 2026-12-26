import {Skeleton} from '../../components/Loading'
import {useEffect,useRef,useState} from 'react'
import {ArrowLeft,ArrowRight,BadgePercent,Clock3,Copy,Ellipsis,Pencil,Plus,Search,Ticket,X} from 'lucide-react'
import {ManagementSelect} from '../../components/ManagementForm'
import {useConfirmation} from '../../components/useConfirmation'
import {useActionSuccess} from '../../components/ActionFeedback'
import type {Customer,Laundry} from '../../lib/models'
import {money} from '../../lib/formatting'
import {timestamp,loadReferencedCustomers} from './commercialApi'
import {discountCommand,normalizeDiscount,type Discount} from './discountApi'
import {loadCatalogOptions,type Unit} from './catalogApi'
import {CampaignEditor} from './CampaignEditor'
import {availableCoupons,campaignAction,campaignState,isCampaign,type Campaign,type CampaignEntity,type CampaignRow,type Coupon,type Redemption} from './campaignApi'

const states={active:'Activa',inactive:'Inactiva',finished:'Finalizada',future:'Programada',expired:'Vencida',
  off_hours:'Fuera de horario',exhausted:'Agotada',discount_inactive:'Descuento desactivado',manual_only:'Descuento de uso manual'}
const size=15
const labels={promotion:{title:'Promociones',add:'Nueva promoción',icon:BadgePercent,search:'Nombre o código',nothing:'Aún no hay campañas registradas.'},
  coupon:{title:'Cupones',add:'Nuevo cupón',icon:Ticket,search:'Código o campaña',nothing:'Aún no hay cupones registrados.'}}
function Pagination({page,prev,next}:{page:number;prev:()=>void;next?:()=>void}){
  return <footer className="catalog-pages">
    <button className="secondary" aria-label="Página anterior" disabled={!page} onClick={prev}><ArrowLeft size={16}/></button>
    <span aria-live="polite">Página {page+1}</span>
    <button className="secondary" aria-label="Página siguiente" disabled={!next} onClick={next}><ArrowRight size={16}/></button>
  </footer>
}

function History({row,entity,laundry,close}:{row:CampaignRow;entity:CampaignEntity;laundry:Laundry;close:()=>void}){
  const dialog=useRef<HTMLDialogElement>(null)
  const [page,setPage]=useState(0)
  const [response,setResponse]=useState<{page:number;rows?:Redemption[];error?:string}>()
  const [retry,setRetry]=useState(0)
  useEffect(()=>{dialog.current?.showModal()},[])
  useEffect(()=>{
    let live=true
    void campaignAction<Redemption[]>(laundry.id,entity,'history',row.id,{page})
      .then(rows=>{if(live)setResponse({page,rows})}).catch((error:Error)=>{if(live)setResponse({page,error:error.message})})
    return ()=>{live=false}
  },[laundry.id,entity,row.id,page,retry])
  const result=response?.page===page?response:undefined
  return <dialog ref={dialog} className="order-editor management-dialog catalog-editor catalog-discount-editor" aria-labelledby="campaign-history-title"
    onCancel={event=>{event.preventDefault();close()}}>
    <header className="management-heading"><span className="management-icon"><Clock3 size={20}/></span><div>
      <h2 id="campaign-history-title">Historial de canjes</h2><p>{row.code}{isCampaign(row)?' · '+row.name:''}</p></div>
      <button type="button" aria-label="Cerrar" onClick={close}><X size={19}/></button></header>
    {!result&&<Skeleton kind="list">Consultando canjes…</Skeleton>}
    {result?.error&&<p role="alert" className="catalog-empty">{result.error} <button className="secondary" onClick={()=>setRetry(n=>n+1)}>Reintentar</button></p>}
    {result?.rows&&(result.rows.length?<div className="catalog-table"><table>
      <thead><tr>{['Factura','Cupón','Descontado','Canje y estado'].map(value=><th key={value} scope="col">{value}</th>)}</tr></thead>
      <tbody>{result.rows.slice(0,20).map(item=><tr key={item.invoice_id}>
        <td data-label="Factura">{item.invoice_number}</td><td data-label="Cupón">{item.coupon_code??'Automático'}</td>
        <td data-label="Descontado" className="catalog-price">{money(item.amount,item.currency)}</td>
        <td data-label="Canje y estado">{timestamp.format(new Date(item.redeemed_at))}<small className="muted">{item.reversed_at?'Revertido · '+timestamp.format(new Date(item.reversed_at)):'Confirmado'}</small></td>
      </tr>)}</tbody></table></div>:<p className="catalog-empty muted">Todavía no se registran canjes.</p>)}
    {!!(page||result?.rows&&result.rows.length>20)&&<Pagination page={page} prev={()=>setPage(n=>n-1)} next={result?.rows&&result.rows.length>20?()=>setPage(n=>n+1):undefined}/>}
  </dialog>
}

export function CampaignCatalog({entity,laundry}:{entity:CampaignEntity;laundry:Laundry}){
  const [loaded,setLoaded]=useState<{rows:CampaignRow[];campaigns:Campaign[];discounts:Discount[];customers:Customer[];units:Unit[]}>()
  const [search,setSearch]=useState('')
  const [status,setStatus]=useState('')
  const [filter,setFilter]=useState('')
  const [page,setPage]=useState(0)
  const [version,setVersion]=useState(0)
  const [err,setError]=useState('')
  const [busy,setBusy]=useState(false)
  const [editor,setEditor]=useState<{row?:CampaignRow}>()
  const [history,setHistory]=useState<CampaignRow>()
  const inFlight=useRef(false)
  const {ask,confirmation}=useConfirmation()
  const success=useActionSuccess()
  const shop=laundry.id
  const {title,icon:Icon,add,nothing,search:placeholder}=labels[entity]
  useEffect(()=>{
    let live=true
    const campaigns=campaignAction<Campaign[]>(shop,'promotion','list')
    Promise.all([entity==='promotion'?campaigns:campaignAction<Coupon[]>(shop,'coupon','list'),campaigns,
      entity==='promotion'?discountCommand(shop,'list'):Promise.resolve([]),
      entity==='promotion'?loadCatalogOptions(shop).then(options=>options.units):Promise.resolve([])])
      .then(async([rows,p,d,units])=>{
        const customers=entity==='coupon'?await loadReferencedCustomers(shop,rows.flatMap(row=>!isCampaign(row)&&row.customer_id?[row.customer_id]:[])):[]
        if(live)setLoaded({rows,campaigns:p,discounts:d as Discount[],customers,units})
      })
      .catch((error:Error)=>{if(live)setError(error.message)})
    return ()=>{live=false}
  },[shop,entity,version])
  const refresh=()=>{setError('');setVersion(v=>v+1)}
  async function change(row:CampaignRow,operation:'toggle'|'duplicate'|'finish'){
    if(inFlight.current)return
    inFlight.current=true
    setBusy(true)
    const active=isCampaign(row)?row.status==='active':row.active
    const action=operation==='duplicate'?'Duplicar':operation==='finish'?'Finalizar':active?'Desactivar':'Activar'
    try{
      if(!await ask({title:action+' '+(entity==='promotion'?'promoción':'cupón'),message:operation==='finish'
        ?'¿Finalizar «'+row.code+'»? La finalización es permanente y sus canjes seguirán disponibles.'
        :'¿'+action+' «'+row.code+'»?'+(operation==='toggle'&&active
           ?isCampaign(row)?' La promoción y sus cupones dejarán de otorgar beneficios nuevos.':' El código dejará de aceptar nuevos canjes.'
           :''),action,danger:operation==='finish'||operation==='toggle'&&active}))return
      await campaignAction(shop,entity,operation,row.id,{revision:row.revision})
      refresh()
      success(operation==='duplicate'?'Copia creada como inactiva.':'Estado actualizado correctamente.')
    }catch(error){setError(error instanceof Error?error.message:'No se pudo realizar la operación.')}
    finally{setBusy(false);inFlight.current=false}
  }
  const rows=loaded?.rows??[]
  const result=rows.filter(row=>
    normalizeDiscount(row.code+' '+(isCampaign(row)?row.name:row.promotion_name)).includes(normalizeDiscount(search))
    &&(!status||campaignState(row)===status)&&(!filter||(isCampaign(row)?row.mode===filter:row.promotion_id===filter)))
  const displayPage=Math.min(page,Math.max(0,Math.ceil(result.length/size)-1))
  return <>
    <section className="panel management-page catalog-results catalog-commercial catalog-campaigns">
      <header className="catalog-commercial-heading"><span className="management-icon"><Icon size={21}/></span><div>
        <h3>{title}</h3><p className="muted">{entity==='promotion'?'Programa beneficios automáticos o mediante cupones.':'Administra códigos, límites e historial de canjes.'}</p></div>
        <button className="primary catalog-inline-action" data-action="create" disabled={!loaded||busy} onClick={()=>setEditor({})}><Plus size={16}/> {add}</button>
      </header>
      {loaded&&<dl className="catalog-discount-metrics">
        <div><dt>{entity==='promotion'?'Campañas':'Códigos'}</dt><dd>{rows.length}</dd></div>
        <div><dt>Vigentes</dt><dd>{rows.filter(row=>campaignState(row)==='active').length}</dd></div>
        <div><dt>Descontado en canjes</dt><dd>{money(rows.reduce((sum,row)=>sum+Math.round(row.discounted*100),0)/100,laundry.currency)}</dd></div>
      </dl>}
      <div className="catalog-filters catalog-commercial-filters">
        <label className="catalog-search">Buscar<span><Search size={16}/><input type="search" maxLength={100} value={search} placeholder={placeholder}
          onChange={e=>{setSearch(e.target.value);setPage(0)}}/></span></label>
        <label>Estado<ManagementSelect value={status} onChange={e=>{setStatus(e.target.value);setPage(0)}}><option value="">Todos</option>
          {Object.entries(states).map(([key,label])=><option key={key} value={key}>{label}</option>)}</ManagementSelect></label>
        <label>{entity==='promotion'?'Modalidad':'Campaña'}<ManagementSelect value={filter} onChange={e=>{setFilter(e.target.value);setPage(0)}}>
          <option value="">Todas</option>{entity==='promotion'?<><option value="automatic">Automática</option><option value="coupon">Mediante cupón</option></>
            :loaded?.campaigns.filter(row=>row.mode==='coupon').map(row=><option value={row.id} key={row.id}>{row.name}</option>)}</ManagementSelect></label>
      </div>
      {err&&<p className="management-alert" role="alert">{err} <button className="secondary" onClick={refresh}>Reintentar</button></p>}
      {!loaded&&!err&&<Skeleton kind="list">Cargando {title.toLowerCase()}…</Skeleton>}
      {loaded&&(!result.length?<p className="catalog-empty muted">{rows.length?'No hay resultados con estos filtros.':nothing}</p>:
        <div className="catalog-table"><table>
          <thead><tr>{['Código',entity==='promotion'?'Promoción':'Campaña',entity==='promotion'?'Beneficio':'Disponibles','Vigencia','Usos','Estado','Acciones'].map(label=><th key={label} scope="col">{label}</th>)}</tr></thead>
          <tbody>{result.slice(displayPage*size,(displayPage+1)*size).map(row=>{
            const state=campaignState(row),promotion=isCampaign(row)
            const limit=promotion?row.total_limit:row.usage_limit
            const from=row.starts_on??(!promotion?row.campaign_start:null),until=row.ends_on??(!promotion?row.campaign_end:null)
            const active=promotion?row.status==='active':row.active
            return <tr key={row.id}>
              <td data-label="Código" className="catalog-code">{row.code}</td>
              <td data-label="Nombre"><strong>{promotion?row.name:row.promotion_name}</strong>
                {promotion&&<small className="muted">{row.mode==='automatic'?'Automática':'Mediante cupón'} · Prioridad {row.priority}</small>}</td>
              <td data-label={promotion?'Beneficio':'Disponibles'}>{promotion?<>{row.discount_kind==='percent'?row.discount_value+' %':money(row.discount_value,laundry.currency)}
                <small className="muted">{row.discount_name}</small></>:availableCoupons(row)??'Sin límite'}</td>
              <td data-label="Vigencia">{from} a {until}{promotion&&row.starts_at&&row.ends_at&&<small className="muted">{row.starts_at.slice(0,5)} a {row.ends_at.slice(0,5)} · Santo Domingo</small>}</td>
              <td data-label="Usos"><strong>{row.uses}{limit===null?'':' / '+limit}</strong>
                {limit!==null&&<progress max={limit} value={Math.min(limit,row.uses)} aria-label={'Usos de '+row.code}/>}
                <small className="muted">{money(row.discounted,laundry.currency)} descontados</small></td>
              <td data-label="Estado"><span className="catalog-status" data-validity={state} data-active={state==='active'}>{states[state]}</span>
                {active&&state!=='active'&&state!=='finished'&&<small className="muted">Activada en administración</small>}</td>
              <td data-label="Acciones"><details className="catalog-actions"><summary aria-label={'Acciones de '+row.code}><Ellipsis size={18}/></summary><div>
                {state!=='finished'&&<button className="secondary" data-action="edit" disabled={busy} onClick={()=>setEditor({row})}><Pencil size={14}/> Editar</button>}
                {promotion&&<button className="secondary" disabled={busy} onClick={()=>void change(row,'duplicate')}><Copy size={14}/> Duplicar</button>}
                {!promotion&&<button className="secondary" onClick={()=>void navigator.clipboard.writeText(row.code)
                  .then(()=>success('Código copiado.')).catch(()=>setError('No se pudo copiar el código.'))}><Copy size={14}/> Copiar código</button>}
                <button className="secondary" onClick={()=>setHistory(row)}><Clock3 size={14}/> Canjes</button>
                {state!=='finished'&&<button className="secondary" data-action={active?'delete':'advance'} disabled={busy}
                  onClick={()=>void change(row,'toggle')}>{active?'Desactivar':'Activar'}</button>}
                {promotion&&row.status!=='finished'&&<button className="secondary" data-action="delete" disabled={busy} onClick={()=>void change(row,'finish')}>Finalizar</button>}
              </div></details></td>
            </tr>
          })}</tbody>
        </table></div>)}
      {result.length>size&&<Pagination page={displayPage} prev={()=>setPage(displayPage-1)}
        next={(displayPage+1)*size<result.length?()=>setPage(displayPage+1):undefined}/>}
    </section>
    {editor&&loaded&&<CampaignEditor {...loaded} entity={entity} row={editor.row} laundry={laundry} close={()=>setEditor(undefined)}
      saved={()=>{setEditor(undefined);refresh();success('Registro guardado correctamente.')}}/>}
    {history&&<History row={history} entity={entity} laundry={laundry} close={()=>setHistory(undefined)}/>}
    {confirmation}
  </>
}
