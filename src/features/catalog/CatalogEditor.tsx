import {useEffect,useRef,useState} from 'react'
import {Tags,X} from 'lucide-react'
import {field} from '../../components/Actions'
import {FieldError,ManagementForm,ManagementSelect} from '../../components/ManagementForm'
import {changeCatalog,type CatalogEntry,type CatalogSection,type CatalogService,type Category,type Unit} from './catalogApi'

export const catalogLabels={services:{noun:'servicio',new:'Nuevo servicio'},categories:{noun:'categoría',new:'Nueva categoría'},units:{noun:'unidad',new:'Nueva unidad'}}
export function CatalogEditor({shop,currency,section,entry,categories,units,close,saved}:{
  shop:string;currency:string;section:CatalogSection;entry?:CatalogEntry;categories:Category[];units:Unit[];close:()=>void;saved:()=>void
}){
  const dialog=useRef<HTMLDialogElement>(null)
  useEffect(()=>{dialog.current?.showModal()},[])
  const service=section==='services'?entry as CatalogService|undefined:undefined
  const category=section==='categories'?entry as Category|undefined:undefined
  const unit=section==='units'?entry as Unit|undefined:undefined
  const [priceInput,setPriceInput]=useState(String(service?.price??''))
  const changedPrice=!!service&&Number(priceInput.replace(',','.'))!==Number(service.price)
  const labels=catalogLabels[section]
  const title=entry?'Editar '+labels.noun:labels.new
  const availableCategories=categories.filter(option=>option.active||option.id===service?.category_id)
  const availableUnits=units.filter(option=>option.active||option.id===service?.unit_id)
  const dismiss=()=>{if(!dialog.current?.querySelector('fieldset:disabled'))close()}
  const validation=(data:FormData)=>{
    const errors:Record<string,string>={}
    const read=(name:string)=>field(data,name)
    const number=(name:string,min:number,max:number)=>/^\d+$/.test(read(name))&&Number(read(name))>=min&&Number(read(name))<=max
    if(read('name').length<2||read('name').length>100)errors.name='Escribe un nombre de 2 a 100 caracteres.'
    if(read('description').length>500)errors.description='Usa hasta 500 caracteres.'
    if(section==='services'){
      if(!availableCategories.some(option=>option.id===read('category_id')))errors.category_id='Selecciona una categoría disponible.'
      if(!availableUnits.some(option=>option.id===read('unit_id')))errors.unit_id='Selecciona una unidad disponible.'
      if(!/^\d{1,10}([.,]\d{1,2})?$/.test(read('price')))errors.price='Ingresa un importe válido con hasta dos decimales.'
      if(changedPrice&&(read('price_reason').length<3||read('price_reason').length>500))errors.price_reason='Escribe un motivo de 3 a 500 caracteres.'
      if(read('duration_minutes')&&!number('duration_minutes',1,10080))errors.duration_minutes='Ingresa entre 1 y 10 080 minutos.'
      if(read('instructions').length>1000)errors.instructions='Usa hasta 1 000 caracteres.'
    }else if(section==='categories'&&!number('sort_order',0,9999))errors.sort_order='Ingresa un número entero entre 0 y 9999.'
    else if(section==='units'){
      if(!read('abbreviation')||read('abbreviation').length>16)errors.abbreviation='Usa de 1 a 16 caracteres.'
      if(!number('decimal_places',0,2))errors.decimal_places='Selecciona entre 0 y 2 decimales.'
    }
    return errors
  }
  return <dialog ref={dialog} className="order-editor management-dialog catalog-editor" aria-labelledby="catalog-editor-title"
    onCancel={event=>{event.preventDefault();dismiss()}}>
    <header className="management-heading"><span className="management-icon"><Tags size={20}/></span>
      <div><h2 id="catalog-editor-title">{title}</h2>{entry&&'code' in entry&&<p>{entry.code}</p>}</div>
      <button type="button" aria-label="Cerrar" onClick={dismiss}><X size={19}/></button>
    </header>
    <ManagementForm validate={validation} confirm={entry?{title,message:'¿Guardar los cambios de '+entry.name+'?',action:'Guardar cambios'}:undefined}
      save={async data=>{
        const values:Record<string,string|null>={}
        data.forEach((value,name)=>{values[name]=String(value).trim()||null})
        if(values.price)values.price=values.price.replace(',','.')
        if(service)values.updated_at=service.updated_at
        await changeCatalog(shop,section,entry?.id??null,'save',values)
        saved()
      }}>{errors=>{
        const attributes=(name:string)=>({name,'aria-invalid':!!errors[name],'aria-describedby':errors[name]?'catalog-error-'+name:undefined})
        const feedback=(name:string)=><FieldError id={'catalog-error-'+name} message={errors[name]}/>
        return <>
          {service&&<dl className="catalog-service-meta management-wide">
            <div><dt>ID interno</dt><dd>{service.id}</dd></div>
            <div><dt>Creado</dt><dd>{new Date(service.created_at).toLocaleDateString('es-DO')}</dd></div>
            <div><dt>Modificado</dt><dd>{new Date(service.updated_at).toLocaleDateString('es-DO')}</dd></div>
          </dl>}
          <label className="management-wide">Nombre<input {...attributes('name')} defaultValue={entry?.name} maxLength={100} required autoFocus/>{feedback('name')}</label>
          {section==='services'&&<>
            <label>Categoría<ManagementSelect {...attributes('category_id')} defaultValue={service?.category_id??''} required>
              <option value="">Seleccionar</option>{availableCategories.map(row=><option key={row.id} value={row.id}>{row.name}{!row.active?' · Inactiva':''}</option>)}
            </ManagementSelect>{feedback('category_id')}</label>
            <label>Unidad<ManagementSelect {...attributes('unit_id')} defaultValue={service?.unit_id??''} required>
              <option value="">Seleccionar</option>{availableUnits.map(row=><option key={row.id} value={row.id}>{row.name} · {row.abbreviation}{!row.active?' · Inactiva':''}</option>)}
            </ManagementSelect>{feedback('unit_id')}</label>
            <label>Precio base ({currency})<input {...attributes('price')} inputMode="decimal" value={priceInput} onChange={e=>setPriceInput(e.target.value)} placeholder="0.00" maxLength={13} required/>{feedback('price')}</label>
            <label>Duración estimada (minutos)<input {...attributes('duration_minutes')} type="number" min={1} max={10080} defaultValue={service?.duration_minutes??undefined}/>{feedback('duration_minutes')}</label>
            {changedPrice&&<label className="management-wide">Motivo del cambio de precio<textarea {...attributes('price_reason')} maxLength={500}/>{feedback('price_reason')}</label>}
          </>}
          {section==='categories'&&<label>Orden visual<input {...attributes('sort_order')} type="number" min={0} max={9999} defaultValue={category?.sort_order??0}/>{feedback('sort_order')}</label>}
          {section==='units'&&<>
            <label>Abreviatura<input {...attributes('abbreviation')} maxLength={16} defaultValue={unit?.abbreviation} required/>{feedback('abbreviation')}</label>
            <label>Decimales<ManagementSelect {...attributes('decimal_places')} defaultValue={unit?.decimal_places??0}>
              <option value={0}>0 · solo enteros</option><option value={1}>1 decimal</option><option value={2}>2 decimales</option>
            </ManagementSelect>{feedback('decimal_places')}</label>
          </>}
          {section!=='units'&&<label className="management-wide">Descripción<textarea {...attributes('description')} maxLength={500} defaultValue={entry?.description??''}/>{feedback('description')}</label>}
          {section==='services'&&<label className="management-wide">Instrucciones operativas<textarea {...attributes('instructions')} maxLength={1000} defaultValue={service?.instructions??''}/>{feedback('instructions')}</label>}
          <div className="management-actions"><button type="button" className="secondary" onClick={dismiss}>Cancelar</button>
            <button data-action={entry?'edit':'create'} className="primary">{entry?'Guardar cambios':labels.new}</button></div>
        </>
      }}</ManagementForm>
  </dialog>
}
