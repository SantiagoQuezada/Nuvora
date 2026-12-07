import {useConfirmation} from '../../components/useConfirmation'
import {useEffect,useRef,useState,type FormEvent} from 'react'
import { ClipboardList, Plus, Trash2, X } from 'lucide-react'
import { CustomerPicker } from '../customers/CustomerPicker'
import { localDay,money } from '../../lib/supabase'
import type { Customer,Order,Service } from '../../lib/models'

export type OrderDraft={
  customerId:string; due:string; priority:'normal'|'urgent'; notes:string
  lines:{original_position?:number;service_id:string; quantity:number; article:string}[]
}
const articles=['Ropa variada','Camisa','Camiseta','Pantalón','Saco','Vestido','Abrigo','Tenis','Zapatos','Colcha','Cubrecama','Edredón','Manta','Sábana','Toalla','Cortina','Alfombra']
type DraftLine={position?:number;key:string; service:Service; quantity:string; article:string}

const precision=(service:Service)=>service.quantity_precision??(service.unit==='kg'?2:0)

export function OrderEditor({customers,services,currency,close,save,order,discardDraftOnSave=false}:{
  discardDraftOnSave?:boolean;order?:Order;customers:Customer[];services:Service[];currency:string;close:()=>void;save:(draft:OrderDraft)=>Promise<void>
}){
  const {ask,confirmation}=useConfirmation()
  const dialog=useRef<HTMLDialogElement>(null)
  const [customerId,setCustomerId]=useState(order?.customer_id??'')
  const originalDay=order?.due_at?localDay(new Date(order.due_at)):''
  const [category,setCategory]=useState('')
  const [lines,setLines]=useState<DraftLine[]>(()=>{
    if(!order)return []
    const original=order.order_items?.length?order.order_items:[{position:1,service_id:order.service_id,service_name:order.service_name,unit_price:order.unit_price??order.total/order.quantity,unit:undefined,quantity:order.quantity,article:'',quantity_precision:null}]
    return [...original].sort((a,b)=>a.position-b.position).map(item=>{
      const id=item.service_id??services.find(s=>s.name===item.service_name)?.id??order.service_id
      const catalogItem=services.find(s=>s.id===id)
      const unit=item.unit??catalogItem?.initial_unit??catalogItem?.unit??'pieza'
      return {key:crypto.randomUUID(),position:item.position,article:item.article??'',quantity:String(item.quantity),
        service:{id,name:item.service_name??catalogItem?.name??'Servicio',unit,quantity_precision:item.quantity_precision??(unit==='kg'?2:0),price:item.unit_price,active:catalogItem?.active??false}}
    })
  })
  const [message,setMessage]=useState('')
  const [busy,setBusy]=useState(false)
  const activeServices=services.filter(service=>service.active)
  const categories=[...new Map(activeServices.map(service=>[service.category??'Básico',service.catalog_category?.sort_order??0])).entries()]
    .sort(([nameA,sortA],[nameB,sortB])=>sortA-sortB||nameA.localeCompare(nameB,'es')).map(([name])=>name)
  const selectedCategory=categories.includes(category)?category:categories[0]
  const catalog=activeServices.filter(service=>(service.category??'Básico')===selectedCategory)
  const total=lines.reduce((sum,line)=>sum+Math.round(Number(line.quantity)*Math.round(line.service.price*100)),0)/100
  useEffect(()=>{dialog.current?.showModal()},[])
  function append(service:Service){
    if(lines.length===30){setMessage('La orden admite hasta 30 renglones.');return}
    setLines(prev=>[...prev,{key:crypto.randomUUID(),service,quantity:'1',article:''}]);setMessage('')
  }
  function edit(key:string,changes:Partial<Pick<DraftLine,'quantity'|'article'>>){
    setLines(prev=>prev.map(line=>line.key===key?{...line,...changes}:line))
  }
  async function submit(event:FormEvent<HTMLFormElement>){
    event.preventDefault()
    if(busy)return
    const form=new FormData(event.currentTarget)
    const date=String(form.get('due')??'')
    const due=new Date(date===originalDay&&order?.due_at?order.due_at:date+'T23:59:59')
    if(!customers.some(customer=>customer.id===customerId&&!customer.archived)){setMessage('Selecciona un cliente activo.');return}
    if(!lines.length || lines.some(line=>{const value=Number(line.quantity),parts=line.quantity.split('.');return !/^\d+(\.\d+)?$/.test(line.quantity)||
      value<.01||value>9999||(parts[1]?.length??0)>precision(line.service)})){
      setMessage('Añade servicios y revisa la precisión permitida por cada unidad.');return
    }
    if(!date||!Number.isFinite(due.getTime())||(date!==originalDay&&due.getTime()<Date.now())){setMessage('Selecciona una fecha estimada válida.');return}
    if(order&&!await ask({title:'Editar orden',message:'¿Guardar las correcciones con un total de '+money(total,currency)+'?'+(discardDraftOnSave?' Se descartarán el borrador y sus descuentos.':''),action:'Guardar cambios'}))return
    setMessage('');setBusy(true)
    try{
      await save({customerId,due:due.toISOString(),priority:form.get('priority')==='urgent'?'urgent':'normal',
        notes:String(form.get('notes')??'').trim(),lines:lines.map(line=>({original_position:line.position,service_id:line.service.id,quantity:Number(line.quantity),article:line.article.trim()}))})
      close()
    }catch(error){setMessage(error instanceof Error?error.message:'No se pudo guardar la orden. Revisa el cliente, el catálogo y la conexión.')}
    finally{setBusy(false)}
  }
  return <dialog ref={dialog} className="order-editor" aria-labelledby="order-title" onCancel={event=>{event.preventDefault();if(!busy)close()}}>
    <header className="flex items-center justify-between gap-3 border-b border-slate-200 p-5">
      <h2 id="order-title" className="flex items-center gap-2 text-base"><ClipboardList size={18}/> {order?'Editar orden':'Nueva Orden'}</h2>
      <button type="button" aria-label="Cerrar" disabled={busy} onClick={close}><X size={18}/></button>
    </header>
    <form onSubmit={submit}>
      <fieldset className="space-y-4 p-5" disabled={busy}>
        <CustomerPicker customers={customers} selected={customers.find(customer=>customer.id===customerId)} onSelect={setCustomerId}/>
        <section aria-label="Catálogo de servicios">
          <h3 className="text-sm font-semibold">Servicios ({lines.length} seleccionados)</h3>
          <div className="my-2 flex flex-wrap gap-2">{categories.map(name=><button type="button" key={name}
            aria-pressed={selectedCategory===name} className="order-pill" onClick={()=>setCategory(name)}>{name}</button>)}</div>
          <div className="order-catalog">{catalog.map(service=><button type="button" className="order-service" key={service.id} onClick={()=>append(service)}>
            <span><strong>{service.name}</strong><small>{money(service.price,currency)} / {service.unit}</small></span><Plus size={15}/>
          </button>)}</div>
          {!catalog.length && <p className="muted">No hay servicios activos en esta categoría.</p>}
        </section>
        {lines.length>0 && <section className="space-y-2" aria-label="Renglones de la orden">
          <datalist id="order-articles">{articles.map(article=><option key={article} value={article}/>)}</datalist>
          {lines.map((line,index)=><div key={line.key} className="order-line">
            <strong>{line.service.name}</strong>
            <label>Artículo<input aria-label={'Artículo '+(index+1)} list="order-articles" maxLength={120} placeholder="Ej. saco azul" value={line.article} onChange={e=>edit(line.key,{article:e.target.value})}/></label>
            <label>Cantidad ({line.service.unit})<input aria-label={'Cantidad '+(index+1)} type="number" required min={10**-precision(line.service)} max="9999" step={10**-precision(line.service)} value={line.quantity} onChange={e=>edit(line.key,{quantity:e.target.value})}/></label>
            <button type="button" data-action="delete" aria-label={'Quitar renglón '+(index+1)} onClick={()=>setLines(prev=>prev.filter(item=>item.key!==line.key))}><Trash2 size={16}/></button>
          </div>)}
        </section>}
        <div className="grid gap-3 sm:grid-cols-2">
          <label>Fecha estimada<input type="date" name="due" defaultValue={originalDay} min={originalDay&&originalDay<localDay(new Date())?originalDay:localDay(new Date())} required/></label>
          <label>Prioridad<select name="priority" defaultValue={order?.priority}><option value="normal">Normal</option><option value="urgent">Urgente</option></select></label>
        </div>
        <label>Notas especiales<textarea name="notes" defaultValue={order?.notes??''} className="rounded-xl border border-slate-300 p-3" placeholder="Manchas, cuidados, accesorios o instrucciones" maxLength={600}/></label>
        {message && <p role="alert" className="error">{message}</p>}
      </fieldset>
      <footer className="space-y-3 border-t border-slate-200 p-5">
        <div className="flex justify-between"><span>{lines.length} renglones</span><strong>Total {money(total,currency)}</strong></div>
        <div className="grid grid-cols-2 gap-2"><button type="button" className="secondary" onClick={close} disabled={busy}>Cancelar</button>
          <button data-action={order?'edit':'create'} className="primary" disabled={busy||!customerId||!lines.length}>{busy?'Guardando…' :order?'Guardar cambios':'Crear orden'}</button></div>
      </footer>
    </form>
    {confirmation}
  </dialog>
}
