import {useEffect,useRef,useState} from 'react'
import {BadgePercent,CalendarClock,Calculator,Ticket,X} from 'lucide-react'
import type {Customer,Laundry} from '../../lib/models'
import {money} from '../../lib/formatting'
import {field} from '../../components/Actions'
import {FieldError,ManagementForm,ManagementSelect} from '../../components/ManagementForm'
import {matchesCustomer} from '../customers/CustomerPicker'
import {campaignAction,isCampaign,type Campaign,type CampaignEntity,type CampaignRow} from './campaignApi'
import {commercialDate} from './commercialApi'
import {discountUsageLabels,type Discount} from './discountApi'
import type {Unit} from './catalogApi'

const days=['Lun','Mar','Mié','Jue','Vie','Sáb','Dom']
const decimal=(value:string)=>value.replace(',','.')
export function CampaignEditor({laundry,entity,row,discounts,campaigns,customers,units,close,saved}:{
  laundry:Laundry;entity:CampaignEntity;row?:CampaignRow;discounts:Discount[];campaigns:Campaign[];customers:Customer[];units:Unit[];close:()=>void;saved:()=>void
}){
  const dialog=useRef<HTMLDialogElement>(null)
  const promotion=row&&isCampaign(row)?row:undefined
  const coupon=row&&!isCampaign(row)?row:undefined
  const [discount,setDiscount]=useState(promotion?.discount_id??'')
  const [campaign,setCampaign]=useState(coupon?.promotion_id??'')
  const [customerSearch,setCustomerSearch]=useState('')
  const [customer,setCustomer]=useState(coupon?.customer_id??'')
  const [targetUnit,setTargetUnit]=useState(promotion?.target_unit_id??'')
  const isPromo=entity==='promotion'
  const title=isPromo?(row?'Editar promoción':'Nueva promoción'):(row?'Editar cupón':'Nuevo cupón')
  const selectedDiscount=discounts.find(d=>d.id===discount)
  const selectedCampaign=campaigns.find(p=>p.id===campaign)
  const selectedUnit=units.find(unit=>unit.id===targetUnit)
  const today=commercialDate.format(new Date())
  const example=selectedDiscount?Math.min(1000,selectedDiscount.maximum_amount??1000,selectedDiscount.kind==='fixed'?selectedDiscount.value:1000*selectedDiscount.value/100):0
  const dismiss=()=>{if(!dialog.current?.querySelector('fieldset:disabled'))close()}
  useEffect(()=>{dialog.current?.showModal()},[])
  function validate(form:FormData){
    const errors:Record<string,string>={}
    const read=(name:string)=>field(form,name)
    const validInteger=(value:string,min:number,max:number)=>/^\d+$/.test(value)&&Number(value)>=min&&Number(value)<=max
    const start=read('starts_on'),end=read('ends_on')
    if(isPromo){
      if(read('name').length<2||read('name').length>100)errors.name='Usa un nombre de 2 a 100 caracteres.'
      if(!selectedDiscount)errors.discount_id='Selecciona un descuento.'
      if(!start)errors.starts_on='Selecciona la fecha de inicio.'
      if(!end)errors.ends_on='Selecciona la fecha de fin.'
      if(!form.getAll('weekday').length)errors.weekday='Selecciona al menos un día.'
      if(Boolean(read('starts_at'))!==Boolean(read('ends_at'))||read('starts_at')&&read('starts_at')===read('ends_at'))errors.ends_at='Indica dos horas distintas.'
      for(const [key,rule,max] of [['minimum_amount',/^\d{1,12}(\.\d{1,2})?$/,999999999999.99],['minimum_quantity',/^\d{1,7}(\.\d{1,3})?$/,9999999]] as const){
        const value=decimal(read(key))
        if(value&&(!rule.test(value)||Number(value)>max))errors[key]='Ingresa un mínimo válido.'
      }
      if(!validInteger(read('priority')||'0',0,10000))errors.priority='Usa un entero entre 0 y 10 000.'
      const quantity=decimal(read('minimum_quantity'))
      const decimalPlaces=quantity.split('.')[1]?.replace(/0+$/,'').length??0
      if(targetUnit&&(!selectedUnit||!(Number(quantity)>0)))errors.minimum_quantity='Indica una cantidad positiva para la unidad seleccionada.'
      else if(selectedUnit&&decimalPlaces>selectedUnit.decimal_places)
        errors.minimum_quantity='La cantidad admite hasta '+selectedUnit.decimal_places+' decimales en esta unidad.'
    }else{
      if(!selectedCampaign)errors.promotion_id='Selecciona una promoción mediante cupón.'
      if(read('code')&&!/^[A-Z0-9][A-Z0-9_-]{2,31}$/.test(read('code').toUpperCase()))errors.code='Usa de 3 a 32 letras, números, guiones o guiones bajos.'
      if(selectedCampaign){
        if(start&&(start<selectedCampaign.starts_on||start>selectedCampaign.ends_on))errors.starts_on='Usa una fecha dentro de la vigencia de la campaña.'
        if(end&&(end<selectedCampaign.starts_on||end>selectedCampaign.ends_on))errors.ends_on='Usa una fecha dentro de la vigencia de la campaña.'
      }
    }
    if(start&&end&&end<start)errors.ends_on='La fecha final debe ser igual o posterior a la inicial.'
    for(const key of isPromo?['total_limit','customer_limit']:['usage_limit']){
      if(read(key)&&!validInteger(read(key),1,10000000))errors[key]='Usa un entero entre 1 y 10 000 000.'
    }
    return errors
  }
  return <dialog ref={dialog} className="order-editor management-dialog catalog-editor catalog-discount-editor" aria-labelledby="campaign-dialog-title"
    onCancel={event=>{event.preventDefault();dismiss()}}>
    <header className="management-heading"><span className="management-icon">{isPromo?<BadgePercent size={20}/>:<Ticket size={20}/>}</span>
      <div><h2 id="campaign-dialog-title">{title}</h2><p>{row?.code??(isPromo?'Programa un beneficio del catálogo.':'Vincula un código a una campaña mediante cupón.')}</p></div>
      <button type="button" aria-label="Cerrar" onClick={dismiss}><X size={19}/></button></header>
    <ManagementForm validate={validate} confirm={row?{title,message:'¿Guardar los cambios de «'+row.code+'»?',action:'Guardar cambios'}:undefined}
      save={async form=>{
        const read=(name:string)=>field(form,name)
        const optional=(name:string)=>read(name)||null
        const values=isPromo?{name:read('name'),description:optional('description'),discount_id:discount,mode:promotion?.mode??read('mode'),status:read('status'),
          weekdays:form.getAll('weekday').map(Number),starts_at:optional('starts_at'),ends_at:optional('ends_at'),
          minimum_amount:decimal(read('minimum_amount'))||'0',minimum_quantity:decimal(read('minimum_quantity'))||'0',target_unit_id:targetUnit||null,first_purchase:form.has('first_purchase'),
          total_limit:optional('total_limit'),customer_limit:optional('customer_limit'),priority:read('priority')||'0'}:
          {promotion_id:campaign,code:coupon?.code??optional('code'),customer_id:customer||null,usage_limit:optional('usage_limit'),active:read('active')==='true'}
        await campaignAction(laundry.id,entity,'save',row?.id??null,{...values,starts_on:optional('starts_on'),ends_on:optional('ends_on'),revision:row?.revision})
        saved()
      }}>{errors=>{
        const props=(name:string)=>({name,'aria-invalid':!!errors[name],'aria-describedby':errors[name]?'campaign-error-'+name:undefined})
        const feedback=(name:string)=><FieldError id={'campaign-error-'+name} message={errors[name]}/>
        const allowed=customers.filter(row=>!row.archived&&matchesCustomer(row,customerSearch))
        const visibleCustomer=customers.find(row=>row.id===customer)
        return <>
          <section className="catalog-discount-group management-wide"><h3>Información</h3>
            {row&&<dl className="catalog-service-meta"><div><dt>ID interno</dt><dd>{row.id}</dd></div></dl>}
            <div className="catalog-discount-grid">{isPromo?<><label>Nombre<input {...props('name')} maxLength={100} defaultValue={promotion?.name} autoFocus/>{feedback('name')}</label>
              <label>Modalidad<ManagementSelect name="mode" disabled={!!promotion} defaultValue={promotion?.mode??'automatic'}>
                <option value="automatic">Automática</option><option value="coupon">Mediante cupón</option></ManagementSelect></label>
              <label className="management-wide">Descripción<textarea name="description" maxLength={500} defaultValue={promotion?.description??''}/></label>
              <label>Descuento asociado<ManagementSelect {...props('discount_id')} value={discount} disabled={!!promotion} onChange={e=>setDiscount(e.target.value)}>
                <option value="">Seleccionar</option>{discounts.map(d=><option value={d.id} key={d.id}>{d.code} · {d.name} · {discountUsageLabels[d.usage_mode]}{d.active?'':' · Inactivo'}</option>)}</ManagementSelect>{feedback('discount_id')}</label>
              <label>Estado<ManagementSelect name="status" defaultValue={promotion?.status??'inactive'}><option value="inactive">Inactiva</option><option value="active">Activa</option></ManagementSelect></label>
              </>:<><label>Código<input {...props('code')} maxLength={32} defaultValue={coupon?.code} readOnly={!!coupon} placeholder="Generar automáticamente si queda vacío" autoFocus/>{feedback('code')}</label>
              <label>Campaña<ManagementSelect {...props('promotion_id')} value={campaign} disabled={!!coupon} onChange={e=>setCampaign(e.target.value)}>
                <option value="">Seleccionar</option>{campaigns.filter(p=>p.mode==='coupon'&&(p.status!=='finished'||p.id===campaign)).map(p=><option value={p.id} key={p.id}>{p.name}</option>)}</ManagementSelect>{feedback('promotion_id')}</label>
              <label>Estado<ManagementSelect name="active" defaultValue={String(coupon?.active??true)}><option value="true">Activo</option><option value="false">Inactivo</option></ManagementSelect></label></>}</div>
            {isPromo&&selectedDiscount&&<div className="catalog-discount-preview"><Calculator size={18}/><div><strong>Ejemplo con {money(1000,laundry.currency)} elegibles</strong>
              <p>{selectedDiscount.usage_mode==='manual'?'Este descuento está configurado para uso manual. Habilita su uso en promociones desde Descuentos.':
                'Beneficio de '+money(example,laundry.currency)+' antes de impuestos.'}</p></div></div>}
          </section>
          <section className="catalog-discount-group management-wide"><h3>Condiciones</h3>
            {isPromo?<><div className="catalog-discount-grid">
              <label>Importe mínimo<input {...props('minimum_amount')} inputMode="decimal" maxLength={15} defaultValue={promotion?.minimum_amount??0}/>{feedback('minimum_amount')}</label>
              <label>Cantidad mínima<input {...props('minimum_quantity')} inputMode="decimal" maxLength={11} defaultValue={promotion?.minimum_quantity??0}/>{feedback('minimum_quantity')}</label>
              <label>Unidad de la cantidad mínima<ManagementSelect name="target_unit_id" value={targetUnit} onChange={e=>setTargetUnit(e.target.value)}>
                <option value="">Cualquier grupo compatible</option>{units.filter(unit=>unit.active||unit.id===targetUnit).map(unit=>
                  <option value={unit.id} key={unit.id}>{unit.name} · {unit.abbreviation}</option>)}</ManagementSelect></label>
            </div><div className="catalog-choices"><label><input name="first_purchase" type="checkbox" defaultChecked={promotion?.first_purchase}/> Solo primera compra</label></div></>:
              <div className="catalog-discount-grid">
                <label>Buscar cliente<input type="search" maxLength={100} value={customerSearch} onChange={e=>setCustomerSearch(e.target.value)} placeholder="Nombre, documento o teléfono"/></label>
                <label>Cliente elegible<ManagementSelect value={customer} onChange={e=>setCustomer(e.target.value)}><option value="">Cualquier cliente</option>
                  {visibleCustomer&&!allowed.slice(0,35).some(row=>row.id===visibleCustomer.id)&&<option value={visibleCustomer.id}>{visibleCustomer.name}</option>}
                  {allowed.slice(0,35).map(item=><option key={item.id} value={item.id}>{item.name}</option>)}</ManagementSelect></label>
              </div>}
          </section>
          <section className="catalog-discount-group management-wide"><h3 className="catalog-inline-action"><CalendarClock size={16}/> Calendario</h3>
            <div className="catalog-discount-grid">
              <label>Inicio<input {...props('starts_on')} type="date" defaultValue={row?.starts_on??(isPromo?today:'')}/>{feedback('starts_on')}</label>
              <label>Fin<input {...props('ends_on')} type="date" defaultValue={row?.ends_on??(isPromo?today:'')}/>{feedback('ends_on')}</label>
              {isPromo&&<><label>Hora de inicio<input name="starts_at" type="time" defaultValue={promotion?.starts_at?.slice(0,5)}/></label>
                <label>Hora de fin<input {...props('ends_at')} type="time" defaultValue={promotion?.ends_at?.slice(0,5)}/>{feedback('ends_at')}</label></>}
            </div>
            {isPromo&&<div className="catalog-choices campaign-weekdays" role="group" aria-label="Días de vigencia">{days.map((day,i)=>
              <label key={day}><input name="weekday" type="checkbox" value={i+1} defaultChecked={promotion?.weekdays.includes(i+1)??true}/>{day}</label>)}{feedback('weekday')}</div>}
            <p className="muted">{isPromo?'Horario de Santo Domingo. Un horario nocturno continúa en la madrugada del día siguiente.':selectedCampaign?'Vigencia de la campaña · '+selectedCampaign.starts_on+' a '+selectedCampaign.ends_on:'Selecciona una campaña para consultar su vigencia.'}</p>
          </section>
          <section className="catalog-discount-group management-wide"><h3>Límites de utilización</h3>
            <div className="catalog-discount-grid">{isPromo?<>
              <label>Usos totales<input {...props('total_limit')} inputMode="numeric" maxLength={8} defaultValue={promotion?.total_limit??''} placeholder="Sin límite"/>{feedback('total_limit')}</label>
              <label>Usos por cliente<input {...props('customer_limit')} inputMode="numeric" maxLength={8} defaultValue={promotion?.customer_limit??''} placeholder="Sin límite"/>{feedback('customer_limit')}</label>
              <label>Prioridad<input {...props('priority')} inputMode="numeric" maxLength={5} defaultValue={promotion?.priority??0}/>{feedback('priority')}</label>
              </>:<label>Usos del código<input {...props('usage_limit')} inputMode="numeric" maxLength={8} defaultValue={coupon?.usage_limit??''} placeholder="Sin límite"/>{feedback('usage_limit')}</label>}</div>
          </section>
          <div className="management-actions"><button type="button" className="secondary" onClick={dismiss}>Cancelar</button>
            <button className="primary" data-action={row?'edit':'create'}>{row?'Guardar cambios':isPromo?'Crear promoción':'Crear cupón'}</button></div>
        </>
      }}</ManagementForm>
  </dialog>
}
