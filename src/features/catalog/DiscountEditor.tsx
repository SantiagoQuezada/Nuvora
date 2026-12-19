import {useEffect,useRef,useState} from 'react'
import {BadgePercent,Calculator,Search,X} from 'lucide-react'
import {field} from '../../components/Actions'
import {FieldError,ManagementForm,ManagementSelect} from '../../components/ManagementForm'
import {money} from '../../lib/formatting'
import {timestamp} from './commercialApi'
import {discountCommand,discountUsageLabels,emptyScope,matchesScope,scopeKeys,scopeLabels,type Discount,type DiscountOptions,type ScopeKey} from './discountApi'

const decimal=/^\d{1,12}(\.\d{1,2})?$/
const parse=(text:string)=>text.replace(',','.')
export function DiscountEditor({shop,currency,discount,options,close,saved}:{
  shop:string;currency:string;discount?:Discount;options:DiscountOptions;close:()=>void;saved:()=>void
}){
  const dialog=useRef<HTMLDialogElement>(null)
  const [kind,setKind]=useState(discount?.kind??'percent')
  const [value,setValue]=useState(discount?String(discount.value):'')
  const [maximum,setMaximum]=useState(discount?.maximum_amount==null?'':String(discount.maximum_amount))
  const [minimum,setMinimum]=useState(discount?String(discount.minimum_amount):'')
  const [scope,setScope]=useState(discount?.scope??emptyScope)
  const [terms,setTerms]=useState<Partial<Record<ScopeKey,string>>>({})
  const dismiss=()=>{if(!dialog.current?.querySelector('fieldset:disabled'))close()}
  useEffect(()=>{dialog.current?.showModal()},[])
  const title=discount?'Editar descuento':'Nuevo descuento'
  const base=1000
  const numeric=Number(parse(value))
  const eligible=base>=Number(parse(minimum))
  const example=eligible&&numeric>0?Math.max(0,Math.min(base,kind==='percent'?base*numeric/100:numeric,maximum?Number(parse(maximum)):base)):0

  function validate(form:FormData){
    const errors:Record<string,string>={}
    const read=(key:string)=>field(form,key)
    if(read('name').length<2||read('name').length>100)errors.name='Usa un nombre de 2 a 100 caracteres.'
    if(!decimal.test(parse(value))||numeric<=0||kind==='percent'&&numeric>100)
      errors.value=kind==='percent'?'Ingresa un porcentaje mayor que 0 y de hasta 100 %.':'Ingresa un monto positivo de hasta dos decimales.'
    if(maximum&&(!decimal.test(parse(maximum))||Number(parse(maximum))<=0))errors.maximum_amount='Ingresa un límite positivo con hasta dos decimales.'
    if(minimum&&!decimal.test(parse(minimum)))errors.minimum_amount='Ingresa un importe desde cero con hasta dos decimales.'
    if(read('starts_on')&&read('ends_on')&&read('starts_on')>read('ends_on'))errors.ends_on='La fecha final debe ser igual o posterior a la inicial.'
    if(scopeKeys.some(key=>scope[key].length>500))errors.scope='Selecciona hasta 500 elementos por tipo de alcance.'
    return errors
  }

  return <dialog ref={dialog} className="order-editor management-dialog catalog-editor catalog-discount-editor" aria-labelledby="discount-title"
    onCancel={event=>{event.preventDefault();dismiss()}}>
    <header className="management-heading"><span className="management-icon"><BadgePercent size={21}/></span>
      <div><h2 id="discount-title">{title}</h2><p>{discount?.code??'Configura el valor y las condiciones de aplicación.'}</p></div>
      <button type="button" aria-label="Cerrar" onClick={dismiss}><X size={19}/></button>
    </header>
    <ManagementForm validate={validate} confirm={discount?{title,message:'¿Guardar los cambios de «'+discount.name+'»?',action:'Guardar cambios'}:undefined}
      save={async form=>{
        const read=(key:string)=>field(form,key)
        await discountCommand(shop,'save',discount?.id??null,{revision:discount?.revision,name:read('name'),description:read('description'),
          kind,value:parse(value),maximum_amount:parse(maximum)||null,minimum_amount:parse(minimum)||'0',
          starts_on:read('starts_on')||null,ends_on:read('ends_on')||null,needs_approval:form.has('needs_approval'),stackable:form.has('stackable'),
          active:read('active')==='true',usage_mode:read('usage_mode'),scope})
        saved()
      }}>{errors=>{
        const props=(name:string)=>({name,'aria-invalid':!!errors[name],'aria-describedby':errors[name]?'discount-error-'+name:undefined})
        const feedback=(name:string)=><FieldError id={'discount-error-'+name} message={errors[name]}/>
        return <>
          <section className="catalog-discount-group management-wide" aria-labelledby="discount-info">
            <h3 id="discount-info">Información general</h3>
            {discount&&<dl className="catalog-service-meta">
              <div><dt>ID interno</dt><dd>{discount.id}</dd></div><div><dt>Creado</dt><dd>{timestamp.format(new Date(discount.created_at))}</dd></div>
              <div><dt>Modificado</dt><dd>{timestamp.format(new Date(discount.updated_at))}</dd></div>
            </dl>}
            <div className="catalog-discount-grid">
              <label>Nombre<input {...props('name')} defaultValue={discount?.name} maxLength={100} autoFocus/>{feedback('name')}</label>
              <label>Estado<ManagementSelect name="active" defaultValue={String(discount?.active??true)}><option value="true">Activo</option><option value="false">Inactivo</option></ManagementSelect></label>
              <label className="management-wide">Modalidad de utilización<ManagementSelect name="usage_mode" defaultValue={discount?.usage_mode??'manual'}>
                {Object.entries(discountUsageLabels).map(([id,label])=><option key={id} value={id}>{label}</option>)}
              </ManagementSelect></label>
              <label className="management-wide">Descripción<textarea name="description" maxLength={500} defaultValue={discount?.description??''}/></label>
            </div>
          </section>
          <section className="catalog-discount-group management-wide" aria-labelledby="discount-value">
            <h3 id="discount-value">Valor</h3>
            <div className="catalog-discount-grid">
              <label>Tipo<ManagementSelect value={kind} onChange={e=>setKind(e.target.value as Discount['kind'])}><option value="percent">Porcentaje</option><option value="fixed">Monto fijo</option></ManagementSelect></label>
              <label>Valor {kind==='percent'?'(%)':'('+currency+')'}<input {...props('value')} inputMode="decimal" maxLength={15} value={value} onChange={e=>setValue(e.target.value)}/>{feedback('value')}</label>
              <label>Límite máximo<input {...props('maximum_amount')} inputMode="decimal" maxLength={15} placeholder="Sin límite adicional" value={maximum} onChange={e=>setMaximum(e.target.value)}/>{feedback('maximum_amount')}</label>
              <label>Importe mínimo<input {...props('minimum_amount')} inputMode="decimal" maxLength={15} placeholder="0.00" value={minimum} onChange={e=>setMinimum(e.target.value)}/>{feedback('minimum_amount')}</label>
            </div>
            <div className="catalog-discount-preview"><Calculator size={18}/><div><strong>Ejemplo con {money(base,currency)} elegibles</strong>
              <p className="muted">Descuento {money(Number.isFinite(example)?example:0,currency)} antes de impuestos.</p></div></div>
          </section>
          <section className="catalog-discount-group management-wide" aria-labelledby="discount-conditions">
            <h3 id="discount-conditions">Vigencia y alcance</h3>
            <div className="catalog-discount-grid">
              <label>Fecha inicial<input name="starts_on" type="date" defaultValue={discount?.starts_on??''}/></label>
              <label>Fecha final<input {...props('ends_on')} type="date" defaultValue={discount?.ends_on??''}/>{feedback('ends_on')}</label>
            </div>
            <p className="muted">{scopeKeys.every(key=>!scope[key].length)?'Aplica a la factura completa. Puedes añadir restricciones.':'Se deben cumplir todas las restricciones seleccionadas.'}</p>
            <div className="catalog-discount-scopes">{scopeKeys.map(key=>{
              const query=terms[key]??''
              const results=options[key].filter(row=>(row.active!==false&&!row.archived||scope[key].includes(row.id))&&matchesScope(key,row,query))
              return <details key={key}><summary>{scopeLabels[key]} <span>{scope[key].length||'Todos'}</span></summary>
                <label className="catalog-search">Buscar {scopeLabels[key].toLowerCase()}<span><Search size={15}/><input type="search" maxLength={100} value={query}
                  onChange={e=>setTerms(current=>({...current,[key]:e.target.value}))}/></span></label>
                <div className="catalog-choices">{results.slice(0,35).map(row=><label key={row.id}>
                  <input type="checkbox" checked={scope[key].includes(row.id)} onChange={e=>setScope(current=>({...current,
                    [key]:e.target.checked?[...current[key],row.id]:current[key].filter(id=>id!==row.id)}))}/>{row.name}</label>)}</div>
                {results.length>35&&<small className="muted">Afina la búsqueda para encontrar más resultados.</small>}
                {!results.length&&<small className="muted">Sin resultados.</small>}
              </details>
            })}</div>{feedback('scope')}
          </section>
          <section className="catalog-discount-group management-wide" aria-labelledby="discount-auth">
            <h3 id="discount-auth">Autorización y acumulación</h3>
            <div className="catalog-choices">
              <label><input name="needs_approval" type="checkbox" defaultChecked={discount?.needs_approval}/> Requiere autorización</label>
              <label><input name="stackable" type="checkbox" defaultChecked={discount?.stackable}/> Permite combinar descuentos</label>
            </div>
          </section>
          <div className="management-actions"><button className="secondary" type="button" onClick={dismiss}>Cancelar</button>
            <button className="primary" data-action={discount?'edit':'create'}>{discount?'Guardar cambios':'Crear descuento'}</button></div>
        </>
      }}</ManagementForm>
  </dialog>
}
