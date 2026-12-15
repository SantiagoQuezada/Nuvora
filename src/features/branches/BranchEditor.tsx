import {useEffect,useRef} from 'react'
import {Building2,X} from 'lucide-react'
import {field} from '../../components/Actions'
import {FieldError,ManagementForm,ManagementSelect} from '../../components/ManagementForm'
import {client} from '../../lib/supabase'

export function BranchEditor({shop,names,people,close,created}:{shop:string;names:string[];people:{id:string;name:string}[];close:()=>void;created:(id:string)=>void}){
  const dialog=useRef<HTMLDialogElement>(null)
  useEffect(()=>{dialog.current?.showModal()},[])
  function dismiss(){if(!dialog.current?.querySelector('fieldset:disabled'))close()}
  return <dialog ref={dialog} className="order-editor management-dialog" aria-labelledby="branch-title" onCancel={event=>{event.preventDefault();dismiss()}}>
    <header className="management-heading"><div className="management-icon"><Building2 size={20}/></div><div><h2 id="branch-title">Nueva sucursal</h2><p>Completa los datos de la sede que vas a abrir.</p></div><button type="button" aria-label="Cerrar" onClick={dismiss}><X size={19}/></button></header>
    <ManagementForm success="Sucursal creada correctamente." validate={data=>{
      const errors:Record<string,string>={}
      const name=field(data,'name'),phone=field(data,'phone'),manager=field(data,'manager')
      if(name.length<2||name.length>100)errors.name='Escribe un nombre de 2 a 100 caracteres.'
      else if(names.some(value=>value.toLocaleLowerCase('es')===name.toLocaleLowerCase('es')))errors.name='Ya existe una sucursal con ese nombre.'
      if(field(data,'address').length>300)errors.address='Usa hasta 300 caracteres.'
      if(phone&&(!/^\+?[\d ()-]+$/.test(phone)||!/^\d{7,15}$/.test(phone.replace(/\D/g,''))))errors.phone='Escribe un teléfono válido de 7 a 15 dígitos.'
      if(field(data,'hours').length>160)errors.hours='Usa hasta 160 caracteres.'
      if(manager&&!people.some(person=>person.id===manager))errors.manager='Elige un administrador disponible.'
      return errors
    }} save={async form=>{
      const {data,error}=await client().rpc('open_branch',{p_shop:shop,p_name:field(form,'name'),p_address:field(form,'address'),
        p_phone:field(form,'phone'),p_hours:field(form,'hours'),p_manager:field(form,'manager')||null})
      if(error?.code==='42501')throw Error('Solo el propietario puede crear sucursales.')
      if(error?.code==='23505')throw Error('Ya existe una sucursal con ese nombre.')
      if(error?.message.includes('administrador activo'))throw Error('El administrador seleccionado ya no está activo. Cierra el formulario y vuelve a abrirlo.')
      if(error||typeof data!=='string')throw Error('No se pudo registrar la sucursal. Comprueba la conexión y vuelve a intentarlo.')
      created(data)
    }}>{errors=><>
      <label className="management-wide">Nombre de la sucursal *<input name="name" placeholder="Ej. Santiago" required autoFocus maxLength={100} aria-invalid={!!errors.name} aria-describedby={errors.name?'branch-name-error':undefined}/><FieldError id="branch-name-error" message={errors.name}/></label>
      <label className="management-wide">Dirección<input name="address" maxLength={300} placeholder="Calle y número" aria-invalid={!!errors.address} aria-describedby={errors.address?'branch-address-error':undefined}/><FieldError id="branch-address-error" message={errors.address}/></label>
      <label>Teléfono<input name="phone" type="tel" maxLength={24} placeholder="809 555 0100" aria-invalid={!!errors.phone} aria-describedby={errors.phone?'branch-phone-error':undefined}/><FieldError id="branch-phone-error" message={errors.phone}/></label>
      <label>Horario<input name="hours" maxLength={160} placeholder="Lun. a sáb. · 8:00 a. m. – 6:00 p. m." aria-invalid={!!errors.hours} aria-describedby={errors.hours?'branch-hours-error':undefined}/><FieldError id="branch-hours-error" message={errors.hours}/></label>
      <label className="management-wide">Gerente inicial (opcional)<ManagementSelect name="manager" aria-invalid={!!errors.manager} aria-describedby={errors.manager?'branch-manager-error':undefined} defaultValue=""><option value="">Supervisión del administrador general</option>
        {people.map(person=><option key={person.id} value={person.id}>{person.name}</option>)}</ManagementSelect><FieldError id="branch-manager-error" message={errors.manager}/></label>
      <div className="management-actions"><button type="button" className="secondary" onClick={close}>Cancelar</button><button data-action="create" className="primary">Crear sucursal</button></div>
    </>}</ManagementForm>
  </dialog>
}
