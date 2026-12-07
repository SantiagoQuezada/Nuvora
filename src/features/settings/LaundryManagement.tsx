import {useState} from 'react'
import {Building2,Check,Plus} from 'lucide-react'
import {field} from '../../components/Actions'
import {FieldError,ManagementForm,ManagementSelect} from '../../components/ManagementForm'
import {roles,type Membership} from '../../lib/models'

const currencies=['DOP','USD','EUR','BOB','PEN','MXN','COP','ARS','CLP','CRC','GTQ','HNL','NIO','PAB','PYG','UYU','VES','BRL','CAD','GBP','CHF','CNY','JPY','AED','ANG','AWG','BBD','BMD','BSD','CUC','CUP','GYD','HTG','JMD','SRD','TTD','XCD']
const currencyNames=new Intl.DisplayNames('es',{type:'currency'})

export function LaundryManagement({memberships,activeId,select,create}:{memberships:Membership[];activeId?:string;select:(id:string)=>void;create:(name:string,currency:string)=>Promise<void>}){
  const [adding,setAdding]=useState(!activeId)
  const [notice,setNotice]=useState('')
  return <section className="panel management-page" aria-labelledby="laundry-title">
    <header className="management-heading">
      <span className="management-icon"><Building2 size={20}/></span>
      <div><h1 id="laundry-title">{activeId?'Lavanderías':'Configura tu lavandería'}</h1><p>Administra las lavanderías a las que tienes acceso.</p></div>
      {activeId&&!adding&&<button type="button" data-action="create" className="primary" onClick={()=>{setNotice('');setAdding(true)}}><Plus size={16}/> Nueva lavandería</button>}
    </header>
    {notice&&<p role="status" className="management-success">{notice}</p>}
    {memberships.length>0&&<ul className="laundry-list">
      {memberships.map(({laundries:laundry,role})=>laundry&&<li key={laundry.id}>
        <div><strong>{laundry.name}</strong><small>{roles[role]} · {laundry.currency}</small></div>
        {activeId===laundry.id?<span className="laundry-active"><Check size={15}/> Activa</span>:<button type="button" className="secondary" aria-label={'Abrir '+laundry.name} onClick={()=>select(laundry.id)}>Abrir</button>}
      </li>)}
    </ul>}
    {adding&&<section className="laundry-create" aria-label="Nueva lavandería">
      {activeId&&<h2>Nueva lavandería</h2>}
      <ManagementForm success="Lavandería creada correctamente." validate={data=>{
        const name=field(data,'name')
        const errors:Record<string,string>={}
        if(name.length<2||name.length>100)errors.name='Escribe un nombre de 2 a 100 caracteres.'
        else if(memberships.some(item=>item.laundries?.name.toLocaleLowerCase('es')===name.toLocaleLowerCase('es')))errors.name='Ya tienes una lavandería con ese nombre.'
        if(!currencies.includes(field(data,'currency')))errors.currency='Selecciona una moneda válida.'
        return errors
      }} save={async data=>{await create(field(data,'name'),field(data,'currency'));setAdding(false);setNotice('Lavandería registrada correctamente.')}}>{errors=><>
        <label>Nombre de la lavandería *<input name="name" required maxLength={100} placeholder="Ej. Nuvora Lavandería" aria-invalid={!!errors.name} aria-describedby={errors.name?'laundry-name-error':undefined}/><FieldError id="laundry-name-error" message={errors.name}/></label>
        <label>Moneda *<ManagementSelect name="currency" required defaultValue="DOP" aria-invalid={!!errors.currency} aria-describedby={errors.currency?'laundry-currency-error':undefined}>{currencies.map(code=><option value={code} key={code}>{code} · {currencyNames.of(code)}</option>)}</ManagementSelect><FieldError id="laundry-currency-error" message={errors.currency}/></label>
        <div className="management-actions">{activeId&&<button type="button" className="secondary" onClick={()=>setAdding(false)}>Cancelar</button>}<button data-action="create" type="submit" className="primary">Crear lavandería</button></div>
      </>}</ManagementForm>
    </section>}
  </section>
}
