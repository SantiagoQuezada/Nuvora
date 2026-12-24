import {useCallback,useEffect,useRef,useState,type ReactNode} from 'react'
import {Building2,ListChecks,Tag,UserRound,X} from 'lucide-react'
import {field} from '../../components/Actions'
import {FieldError,ManagementForm,ManagementSelect} from '../../components/ManagementForm'
import {CustomerPicker} from '../customers/CustomerPicker'
import {searchWorkspaceCustomers} from '../customers/customerSearchApi'
import {money} from '../../lib/formatting'
import {changeCommercial,commercialDate,type CommercialData,type CommercialService,type PriceList,type Rate} from './commercialApi'

export type CommercialEdit=
  | {kind:'availability';service:CommercialService}
  | {kind:'list';list?:PriceList}
  | {kind:'rate';list?:PriceList;rate?:Rate}
  | {kind:'assignment';list:PriceList}

export function CommercialEditor({edit,data,shop,currency,close,saved}:{edit:CommercialEdit;data:CommercialData;shop:string;currency:string;close:()=>void;saved:(id:string)=>void}){
  const dialog=useRef<HTMLDialogElement>(null)
  const service=edit.kind==='availability'?edit.service:undefined
  const list='list' in edit?edit.list:undefined
  const rate=edit.kind==='rate'?edit.rate:undefined
  const [general,setGeneral]=useState(service?.available_everywhere??true)
  const [customer,setCustomer]=useState('')
  const [customerActive,setCustomerActive]=useState(false)
  const searchCustomers=useCallback((search:string,signal:AbortSignal)=>searchWorkspaceCustomers(shop,search,signal),[shop])
  const [assign,setAssign]=useState(true)
  const [selectedService,setSelectedService]=useState(rate?.service_id??'')
  const branches=data.branches.filter(branch=>branch.active||branch.id===rate?.branch_id)
  const selected=data.services.find(item=>item.id===selectedService)
  const previous=data.assignments.find(item=>item.customer_id===customer)
  const previousList=data.lists.find(item=>item.id===previous?.list_id)
  const title=edit.kind==='availability'?'Editar disponibilidad':edit.kind==='list'?(list?'Editar lista':'Nueva lista de precios'):
    edit.kind==='rate'?(rate?'Editar tarifa':'Nueva tarifa'):'Asignar clientes'
  const Icon=edit.kind==='availability'?Building2:edit.kind==='rate'?Tag:edit.kind==='assignment'?UserRound:ListChecks
  const isEditing=!!(rate||service||edit.kind==='list'&&list||edit.kind==='assignment')
  const dismiss=()=>{if(!dialog.current?.querySelector('fieldset:disabled'))close()}
  useEffect(()=>{dialog.current?.showModal()},[])
  function validate(values:FormData){
    const errors:Record<string,string>={}
    const read=(key:string)=>field(values,key)
    if(edit.kind==='availability'&&!general&&!values.getAll('branches').length)errors.branches='Selecciona al menos una sucursal activa.'
    if(edit.kind==='list'){
      if(!/^[A-Z0-9][A-Z0-9_-]{1,23}$/.test(read('code').toUpperCase()))errors.code='Usa de 2 a 24 letras, números, guiones o guiones bajos.'
      if(read('name').length<2||read('name').length>100)errors.name='Ingresa un nombre de 2 a 100 caracteres.'
      if(read('description').length>500)errors.description='Usa hasta 500 caracteres.'
    }
    if(edit.kind==='rate'){
      if(!selected)errors.service_id='Selecciona un servicio.'
      if(!list&&!rate?.branch_id&&!read('branch_id'))errors.branch_id='Selecciona la sucursal de esta tarifa.'
      if(!/^\d{1,10}([.,]\d{1,2})?$/.test(read('price')))errors.price='Ingresa un precio válido con hasta dos decimales.'
      if(!/^\d{4}-\d{2}-\d{2}$/.test(read('valid_from')))errors.valid_from='Selecciona una fecha de inicio válida.'
      if(read('valid_until')&&read('valid_until')<read('valid_from'))errors.valid_until='La fecha final debe ser igual o posterior a la inicial.'
      if(read('reason').length<3||read('reason').length>500)errors.reason='Escribe un motivo de 3 a 500 caracteres.'
    }
    if(edit.kind==='assignment'&&(!customer||!customerActive))errors.customer='Selecciona un cliente activo.'
    return errors
  }
  async function save(values:FormData){
    const read=(key:string)=>field(values,key)
    if(edit.kind==='availability'){
      saved(await changeCommercial(shop,'availability',edit.service.id,{general,branches:values.getAll('branches'),updated_at:edit.service.updated_at}))
    }else if(edit.kind==='list'){
      saved(await changeCommercial(shop,'list',list?.id??null,{code:read('code'),name:read('name'),description:read('description'),active:read('active')==='true',updated_at:list?.updated_at}))
    }else if(edit.kind==='rate'){
      saved(await changeCommercial(shop,'rate',rate?.id??null,{list_id:list?.id,branch_id:rate?rate.branch_id:read('branch_id')||null,
        service_id:selectedService,price:read('price').replace(',','.'),valid_from:read('valid_from'),valid_until:read('valid_until'),
        reason:read('reason'),active:read('active')==='true',updated_at:rate?.updated_at}))
    }else{
      saved(await changeCommercial(shop,'assignment',customer,{list_id:assign?edit.list.id:null,previous_list_id:previous?.list_id}))
    }
  }
  const confirm=edit.kind==='assignment'?{title:'Actualizar lista del cliente',
    message:assign?'¿Asignar la lista «'+list?.name+'» al cliente seleccionado?':'¿Quitar la lista de precios del cliente seleccionado?',action:'Confirmar'}
    :isEditing?{title,message:'¿Guardar los cambios?',action:'Guardar cambios'}:undefined
  return <dialog ref={dialog} className="order-editor management-dialog catalog-editor catalog-commercial-editor" aria-labelledby="commercial-editor-title"
    onCancel={event=>{event.preventDefault();dismiss()}}>
    <header className="management-heading"><span className="management-icon"><Icon size={20}/></span>
      <div><h2 id="commercial-editor-title">{title}</h2>{(service||list)&&<p>{service?.name??list?.name}</p>}</div>
      <button type="button" aria-label="Cerrar" onClick={dismiss}><X size={19}/></button>
    </header>
    <ManagementForm validate={validate} save={save} confirm={confirm}>{errors=>{
      const attrs=(name:string)=>({name,'aria-invalid':!!errors[name],'aria-describedby':errors[name]?'commercial-error-'+name:undefined})
      const feedback=(name:string)=><FieldError id={'commercial-error-'+name} message={errors[name]}/>
      let fields:ReactNode
      if(edit.kind==='availability'){
        fields=<>
          <label className="management-wide">Disponibilidad<ManagementSelect value={general?'general':'selected'} onChange={e=>setGeneral(e.target.value==='general')}>
            <option value="general">Todas las sucursales activas</option><option value="selected">Solo sucursales seleccionadas</option>
          </ManagementSelect></label>
          {!general&&<div className="management-wide catalog-choices" role="group" aria-label="Sucursales disponibles">
            {branches.map(branch=><label key={branch.id}><input type="checkbox" name="branches" value={branch.id}
              defaultChecked={data.availability.some(row=>row.service_id===service?.id&&row.branch_id===branch.id)}/>{branch.name}</label>)}
            {!branches.length&&<p className="muted">No hay sucursales activas.</p>}
            {feedback('branches')}
          </div>}
        </>
      }else if(edit.kind==='list'){
        fields=<>
          <label>Código<input {...attrs('code')} defaultValue={list?.code} maxLength={24} placeholder="EMPRESAS" autoFocus/>{feedback('code')}</label>
          <label>Nombre<input {...attrs('name')} defaultValue={list?.name} maxLength={100} placeholder="Ej. Convenios empresariales"/>{feedback('name')}</label>
          <label className="management-wide">Descripción<textarea {...attrs('description')} defaultValue={list?.description??''} maxLength={500}/>{feedback('description')}</label>
          <label>Estado<ManagementSelect name="active" defaultValue={String(list?.active??true)}><option value="true">Activa</option><option value="false">Inactiva</option></ManagementSelect>
            {list?.active&&<small className="muted">Al desactivarla, sus {data.rates.filter(row=>row.list_id===list.id&&row.active).length} tarifas habilitadas dejarán de cotizarse. Las asignaciones se conservan.</small>}</label>
        </>
      }else if(edit.kind==='rate'){
        fields=<>
          <label>Servicio<ManagementSelect {...attrs('service_id')} value={selectedService} disabled={!!rate} onChange={e=>setSelectedService(e.target.value)}>
            <option value="">Seleccionar</option>{data.services.map(item=><option key={item.id} value={item.id}>{item.name}{item.active?'':' · Inactivo'}</option>)}
          </ManagementSelect>{feedback('service_id')}</label>
          <label>Sucursal<ManagementSelect {...attrs('branch_id')} disabled={!!rate} defaultValue={rate?.branch_id??''}>
            <option value="">{list?'Tarifa general de la lista':'Seleccionar sucursal'}</option>
            {branches.map(branch=><option key={branch.id} value={branch.id}>{branch.name}{branch.active?'':' · Inactiva'}</option>)}
          </ManagementSelect>{feedback('branch_id')}</label>
          <label>Precio base<output className="catalog-base-price">{selected?money(selected.price,currency)+' / '+selected.unit:'—'}</output></label>
          <label>Precio especial ({currency})<input {...attrs('price')} inputMode="decimal" maxLength={13} defaultValue={rate?.price}/>{feedback('price')}</label>
          <label>Vigente desde<input {...attrs('valid_from')} type="date" defaultValue={rate?.valid_from??commercialDate.format(new Date())}/>{feedback('valid_from')}</label>
          <label>Vigente hasta<input {...attrs('valid_until')} type="date" defaultValue={rate?.valid_until??undefined}/>{feedback('valid_until')}</label>
          <label>Estado<ManagementSelect name="active" defaultValue={String(rate?.active??true)}><option value="true">Activa</option><option value="false">Inactiva</option></ManagementSelect>
            {rate?.active&&<small className="muted">Al desactivarla, las nuevas órdenes usarán la siguiente tarifa aplicable.</small>}</label>
          <label className="management-wide">Motivo del cambio<textarea {...attrs('reason')} maxLength={500} placeholder="Ej. Actualización de tarifa del convenio"/>{feedback('reason')}</label>
        </>
      }else{
        fields=<div className="management-wide catalog-assignment">
          <CustomerPicker customers={data.customers} selected={data.customers.find(item=>item.id===customer)} searchCustomers={searchCustomers} onSelect={(id,item)=>{setCustomer(id);setCustomerActive(!!item&&!item.archived);setAssign(true)}}/>
          {feedback('customer')}
          {customer&&<p className="muted">Lista actual · {previousList?.name??'Sin lista'}</p>}
          {previousList?.id===list?.id&&customer&&<label>Acción<ManagementSelect value={assign?'keep':'remove'} onChange={e=>setAssign(e.target.value==='keep')}>
            <option value="keep">Mantener asignación</option><option value="remove">Quitar asignación</option>
          </ManagementSelect></label>}
        </div>
      }
      return <>{fields}<div className="management-actions"><button type="button" className="secondary" onClick={dismiss}>Cancelar</button>
        <button className="primary" data-action={isEditing?'edit':'create'} disabled={edit.kind==='assignment'&&(!customer||assign&&(list?.active===false||previous?.list_id===list?.id))}>
          {isEditing?'Guardar cambios':edit.kind==='list'?'Crear lista':'Crear tarifa'}</button></div></>
    }}</ManagementForm>
  </dialog>
}
