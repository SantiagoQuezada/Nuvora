import {ReceiptFields,PreferenceNote,dominicanDay} from './ReceiptFields'
import type {Intake} from '../../lib/models'
import './intake.css'
import {Skeleton} from '../../components/Loading'
import {useConfirmation} from '../../components/useConfirmation'
import {useEffect,useRef,useState,type FormEvent} from 'react'
import { ClipboardList, Plus, Trash2, X } from 'lucide-react'
import { CustomerPicker,type SearchCustomers } from '../customers/CustomerPicker'
import {money} from '../../lib/formatting'
import {priceSourceLabels} from '../catalog/catalogIntegrationApi'
import type { Customer,Order,OrderQuote,PriceSource,Service } from '../../lib/models'

export type OrderDraft={
  requestId:string;customerId:string; due:string; priority:'normal'|'urgent'; notes:string
  lines:{intake?:Intake;original_position?:number;service_id:string; quantity:number; article:string;quote_key?:string;retain_original_prices?:boolean}[]
}
export type LoadOrderQuote=(customer:string,order?:Order)=>Promise<OrderQuote[]>
const articles=['Ropa variada','Camisa','Camiseta','Pantalón','Saco','Vestido','Abrigo','Tenis','Zapatos','Colcha','Cubrecama','Edredón','Manta','Sábana','Toalla','Cortina','Alfombra']
type PricedService=Service&{price_source?:PriceSource;quote_key?:string}
type DraftLine={intake?:Intake;position?:number;key:string; service:PricedService; quantity:string; article:string}

const precision=(service:Service)=>service.quantity_precision??(service.unit==='kg'?2:0)

export function OrderEditor({source,customers,services,currency,close,save,order,quote,searchCustomers,readPreference,discardDraftOnSave=false}:{
  source?:{id:string;name:string;note:string};readPreference?:(id:string,signal:AbortSignal)=>Promise<string>;discardDraftOnSave?:boolean;order?:Order;customers:Customer[];services:Service[];currency:string;close:()=>void;save:(draft:OrderDraft)=>Promise<void>;quote?:LoadOrderQuote;searchCustomers?:SearchCustomers
}){
  const {ask,confirmation}=useConfirmation()
  const dialog=useRef<HTMLDialogElement>(null)
  const requestQuote=useRef(quote)
  requestQuote.current=quote
  const [customerId,setCustomerId]=useState(source?.id??order?.customer_id??'')
  const [searchedCustomer,setSearchedCustomer]=useState<string>()
  const [requestId,renewRequest]=useState(()=>crypto.randomUUID())
  const submitting=useRef(false)
  const [catalogQuery,setCatalogQuery]=useState('')
  const [timed,setTimed]=useState(false)
  const originalDay=order?.due_at?dominicanDay(new Date(order.due_at)):''
  const [category,setCategory]=useState('')
  const [lines,setLines]=useState<DraftLine[]>(()=>{
    if(!order)return []
    const original=order.order_items?.length?order.order_items:[{position:1,service_id:order.service_id,service_name:order.service_name,unit_price:order.unit_price??order.total/order.quantity,unit:undefined,quantity:order.quantity,article:'',quantity_precision:null}]
    return [...original].sort((a,b)=>a.position-b.position).map(item=>{
      const id=item.service_id??services.find(s=>s.name===item.service_name)?.id??order.service_id
      const catalogItem=services.find(s=>s.id===id)
      const unit=item.unit??catalogItem?.initial_unit??catalogItem?.unit??'pieza'
      return {key:crypto.randomUUID(),position:item.position,intake:'intake' in item?item.intake:undefined,article:item.article??'',quantity:String(item.quantity),
        service:{id,name:item.service_name??catalogItem?.name??'Servicio',unit,quantity_precision:item.quantity_precision??(unit==='kg'?2:0),price:item.unit_price,active:catalogItem?.active??false}}
    })
  })
  const [message,setMessage]=useState('')
  const [busy,setBusy]=useState(false)
  const [version,setVersion]=useState(0)
  const [quoted,setQuoted]=useState<{customer:string;version:number;prices?:OrderQuote[];error?:string}>()
  const quoteState=quoted?.customer===customerId&&quoted.version===version?quoted:undefined
  const quotedServices=quoteState?.prices?.map(({sort_order,...service})=>({...service,active:true,catalog_category:{sort_order}}))??[]
  const prices=new Map(quotedServices.map(service=>[service.id,service]))
  const activeServices:PricedService[]=quote?quotedServices:services.filter(service=>service.active)
  const reviewedLines=lines.map(line=>{
    if(!quote||line.position!==undefined)return line
    const price=prices.get(line.service.id)
    return {...line,service:{...line.service,...price},unavailable:!price}
  })
  const quoteRequired=!order||reviewedLines.some(line=>line.position===undefined)
  const quoteBlocked=!!quote&&quoteRequired&&(!quoteState?.prices||reviewedLines.some(line=>'unavailable' in line&&line.unavailable))
  const categories=[...new Map(activeServices.map(service=>[service.category??'Básico',service.catalog_category?.sort_order??0])).entries()]
    .sort(([nameA,sortA],[nameB,sortB])=>sortA-sortB||nameA.localeCompare(nameB,'es')).map(([name])=>name)
  const selectedCategory=categories.includes(category)?category:categories[0]
  const needle=catalogQuery.trim().toLocaleLowerCase('es-DO')
  const catalog=activeServices.filter(service=>needle?service.name.toLocaleLowerCase('es-DO').includes(needle):(service.category??'Básico')===selectedCategory)
  const total=reviewedLines.reduce((sum,line)=>sum+Math.round(Number(line.quantity)*Math.round(line.service.price*100)),0)/100
  useEffect(()=>{dialog.current?.showModal()},[])
  useEffect(()=>{
    let current=true
    if(!customerId||!requestQuote.current)return
    void requestQuote.current(customerId,order).then(prices=>{if(current)setQuoted({customer:customerId,version,prices})})
      .catch(error=>{if(current)setQuoted({customer:customerId,version,error:error.message})})
    return ()=>{current=false}
  },[customerId,version,order])
  function append(service:PricedService){
    if(lines.length===30){setMessage('La orden admite hasta 30 renglones.');return}
    setLines(prev=>[...prev,{key:crypto.randomUUID(),service,quantity:'1',article:''}]);setMessage('')
  }
  function edit(key:string,changes:Partial<Pick<DraftLine,'quantity'|'article'|'intake'>>){
    setLines(prev=>prev.map(line=>line.key===key?{...line,...changes}:line))
  }
  async function submit(event:FormEvent<HTMLFormElement>){
    event.preventDefault()
    if(busy||submitting.current||quoteBlocked)return
    const form=new FormData(event.currentTarget)
    const date=String(form.get('due')??'')
    const due=new Date(!timed&&date===originalDay&&order?.due_at?order.due_at:date+'T'+(String(form.get('hour')||'23:59')+':'+(form.get('hour')?'00':'59'))+'-04:00')
    const validCustomer=source?customerId===source.id:
      customers.some(customer=>customer.id===customerId&&!customer.archived)||searchedCustomer===customerId
    if(!customerId||!validCustomer){setMessage('Selecciona un cliente activo.');return}
    if(!lines.length || reviewedLines.some(line=>{const value=Number(line.quantity),parts=line.quantity.split('.');return !/^\d+(\.\d+)?$/.test(line.quantity)||
      value<.01||value>9999||(parts[1]?.length??0)>precision(line.service)})){
      setMessage('Añade servicios y revisa la precisión permitida por cada unidad.');return
    }
    if(!date||!Number.isFinite(due.getTime())||((timed||date!==originalDay)&&due.getTime()<Date.now())){setMessage('Selecciona una fecha estimada válida.');return}
    const retaining=!!order&&order.customer_id!==customerId&&reviewedLines.some(line=>line.position!==undefined)
    if(order&&!await ask({title:'Editar orden',message:'¿Guardar las correcciones con un total de '+money(total,currency)+'?'+(retaining?' Las líneas originales conservarán sus precios al cambiar de cliente.':'')+(discardDraftOnSave?' Se descartarán el borrador y sus descuentos.':''),action:'Guardar cambios'}))return
    if(submitting.current)return
    if(reviewedLines.some(l=>l.intake?.mode==='individual'&&Number(l.quantity)!==1)){setMessage('Una etiqueta individual requiere una sola prenda. Separa la línea o usa un lote.');return}
    submitting.current=true
    setMessage('');setBusy(true)
    try{
      await save({requestId,customerId,due:due.toISOString(),priority:form.get('priority')==='urgent'?'urgent':'normal',
        notes:String(form.get('notes')??'').trim(),lines:reviewedLines.map(line=>({intake:line.intake,original_position:line.position,service_id:line.service.id,
          quantity:Number(line.quantity),article:line.article.trim(),quote_key:line.position===undefined?line.service.quote_key:undefined,
          retain_original_prices:line.position!==undefined&&retaining?true:undefined}))})
      close()
    }catch(error){
      if(error instanceof Error&&error.cause!=='unconfirmed')renewRequest(crypto.randomUUID())
      if(error instanceof Error&&error.cause==='catalog-quote')setVersion(value=>value+1)
      setMessage(error instanceof Error?error.message:'No se pudo guardar la orden. Revisa el cliente, el catálogo y la conexión.')
    }
    finally{submitting.current=false;setBusy(false)}
  }
  return <dialog ref={dialog} className="order-editor intake-form" aria-labelledby="order-title" onCancel={event=>{event.preventDefault();if(!busy)close()}}>
    <header className="flex items-center justify-between gap-3 border-b border-slate-200 p-5">
      <h2 id="order-title" className="flex items-center gap-2 text-base"><ClipboardList size={18}/> {order?'Editar orden':'Nueva Orden'}</h2>
      <button type="button" aria-label="Cerrar" disabled={busy} onClick={close}><X size={18}/></button>
    </header>
    <form onSubmit={submit}>
      <fieldset className="space-y-4 p-5" disabled={busy}>
        {source?<p>Cliente de la solicitud · <strong>{source.name}</strong></p>:<CustomerPicker customers={customers} selected={customers.find(customer=>customer.id===customerId)} onSelect={(id,customer)=>{setCustomerId(id);setSearchedCustomer(customer&&!customer.archived?customer.id:undefined)}} searchCustomers={searchCustomers}/>}
        {readPreference&&customerId&&<PreferenceNote key={customerId} customer={customerId} load={readPreference}/>}
        <section aria-label="Catálogo de servicios">
          <label className="intake-find">Buscar servicio<input type="search" maxLength={100} placeholder="Nombre en cualquier categoría" value={catalogQuery} onChange={e=>setCatalogQuery(e.target.value)} onKeyDown={e=>{if(e.key==='Enter')e.preventDefault()}}/></label>
          <h3 className="text-sm font-semibold">Servicios ({lines.length} seleccionados)</h3>
          <div className="my-2 flex flex-wrap gap-2">{categories.map(name=><button type="button" key={name}
            aria-pressed={!needle&&selectedCategory===name} className="order-pill" onClick={()=>{setCategory(name);setCatalogQuery('')}}>{name}</button>)}</div>
          <div className="order-catalog">{catalog.map(service=><button type="button" className="order-service" key={service.id} onClick={()=>append(service)}>
            <span><strong>{service.name}</strong><small>{money(service.price,currency)} / {service.unit}</small>{service.price_source&&<small>{priceSourceLabels[service.price_source]}</small>}</span><Plus size={15}/>
          </button>)}</div>
          {quote&&!customerId&&<p className="muted">Selecciona un cliente para consultar los servicios de la sucursal.</p>}
          {quote&&customerId&&!quoteState&&<Skeleton kind="form">Consultando disponibilidad y precios…</Skeleton>}
          {quoteState?.error&&<p className="error" role="alert">{quoteState.error} <button type="button" className="secondary" onClick={()=>setVersion(value=>value+1)}>Reintentar</button></p>}
          {!catalog.length&&(!quote||quoteState?.prices)&&<p className="muted">No hay servicios disponibles para esta sucursal.</p>}
        </section>
        {lines.length>0 && <section className="space-y-2" aria-label="Renglones de la orden">
          <datalist id="order-articles">{articles.map(article=><option key={article} value={article}/>)}</datalist>
          {reviewedLines.map((line,index)=><div key={line.key} className="order-line">
            <div><strong>{line.service.name}</strong>{'unavailable' in line&&line.unavailable&&quoteState?.prices
              ?<small className="error">Quita este servicio, ya no está disponible.</small>
              :<small className="muted block">{money(line.service.price,currency)} · {line.position!==undefined?'Precio original':line.service.price_source?priceSourceLabels[line.service.price_source]:'Precio base'}</small>}</div>
            <label>Artículo<input aria-label={'Artículo '+(index+1)} list="order-articles" maxLength={120} placeholder="Ej. saco azul" value={line.article} onChange={e=>edit(line.key,{article:e.target.value})}/></label>
            <label>Cantidad ({line.service.unit})<input aria-label={'Cantidad '+(index+1)} type="number" required min={10**-precision(line.service)} max="9999" step={10**-precision(line.service)} value={line.quantity} onChange={e=>edit(line.key,{quantity:e.target.value})}/></label>
            <button type="button" data-action="delete" aria-label={'Quitar renglón '+(index+1)} onClick={()=>setLines(prev=>prev.filter(item=>item.key!==line.key))}><Trash2 size={16}/></button>
            <ReceiptFields index={index} line={line} change={intake=>edit(line.key,{intake})}/>
          </div>)}
        </section>}
        <div className="grid gap-3 sm:grid-cols-2">
          <label>Fecha estimada<input type="date" name="due" onChange={()=>setTimed(true)} defaultValue={originalDay} min={originalDay&&originalDay<dominicanDay(new Date())?originalDay:dominicanDay(new Date())} required/></label>
          <label>Hora de entrega · RD<input type="time" name="hour" onChange={()=>setTimed(true)} defaultValue={order?.due_at?new Date(Date.parse(order.due_at)-4*3600000).toISOString().slice(11,16):''}/></label>
          <label>Prioridad<select name="priority" defaultValue={order?.priority}><option value="normal">Normal</option><option value="urgent">Urgente</option></select></label>
        </div>
        <p className="intake-hint">Hora de Santo Domingo. Sin hora, se usa el final del día. La prioridad urgente no añade recargos.</p>
        <label>Notas especiales<textarea name="notes" defaultValue={source?.note??order?.notes??''} className="rounded-xl border border-slate-300 p-3" placeholder="Manchas, cuidados, accesorios o instrucciones" maxLength={600}/></label>
        {message && <p role="alert" className="error">{message}</p>}
      </fieldset>
      <footer className="space-y-3 border-t border-slate-200 p-5">
        <div className="flex justify-between"><span>{lines.length} renglones</span><strong>Total {money(total,currency)}</strong></div>
        <div className="grid grid-cols-2 gap-2"><button type="button" className="secondary" onClick={close} disabled={busy}>Cancelar</button>
          <button data-action={order?'edit':'create'} className="primary" disabled={busy||!customerId||!lines.length||quoteBlocked}>{busy?'Guardando…' :order?'Guardar cambios':'Crear orden'}</button></div>
      </footer>
    </form>
    {confirmation}
  </dialog>
}
