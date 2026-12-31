import {Clock3,MapPin,PackageCheck,Phone,Truck} from 'lucide-react'
import {useState} from 'react'
import {ActionForm,field} from '../../components/Actions'
import {slot,useCommand} from './agenda'
import type {Stop} from './useDeliveryPage'
import type {useProof} from './useCourierProof'

const state={scheduled:'Pendiente',in_transit:'En ruta',delivered:'Completado',failed:'Incidencia'}
const reasons=['Cliente ausente','Dirección incorrecta','Cliente no disponible','Servicio rechazado','Problema de transporte','Otro motivo']
export function CourierStop({shop,item,online,updated,proof}:{shop:string;item:Stop;online:boolean;updated:()=>void;proof:ReturnType<typeof useProof>}){
 const [panel,show]=useState<'code'|'issue'>()
 const [reason,select]=useState(reasons[0])
 const [sending,send]=useState(false)
 const request=useCommand()
 const {branch_id:branch,id,status,revision}=item
 const phone=item.phone?.replace(/[ .()\-]/g,'')
 const pickup=item.direction==='pickup'
 async function command(action:string,note=''){
   if(!online)throw Error('Necesitas conexión para registrar el cambio.')
   await request({shop,branch},action,{id,status,revision,reason:note})
   updated()
 }
 return <article className="courier-stop" data-state={status} data-late={item.late}>
  <header><span className="courier-icon">{pickup?<Truck size={20}/>:<PackageCheck size={20}/>}</span>
   <div><h2>{pickup?'Retiro':'Entrega'} · {item.number?.toString().startsWith('NV-')?'Solicitud':'#'+item.number}</h2><small>{item.branchName}</small></div>
   <span className="courier-badge">{item.bags&&!item.arrival?'En custodia':state[status]}</span>
  </header>
  {item.transport&&<div className="courier-place"><small>Código de transporte</small>
   <strong>{item.transport}</strong>
   {item.bags?<p>{item.bags} bultos · {item.arrival?'Recibido en la sucursal':item.review?'Incidencia de recepción. Contacta con la sucursal.':'Pendiente de entregar en la sucursal'}</p>:status==='delivered'?<small>Histórico sin recepción verificada</small>:null}
  </div>}
  {item.late&&<p className="courier-late"><Clock3 size={16}/> Atrasado</p>}
  <p className="courier-window"><Clock3 size={17}/> {slot(item)}</p>
  {item.contact_name&&<div className="courier-place">
   <strong>{item.contact_name}</strong>
   <p><MapPin size={17}/>{item.address}</p>
   {item.landmark&&<small>Referencia · {item.landmark}</small>}
   {item.instructions&&<small>Instrucciones · {item.instructions}</small>}
   {phone&&/^\+?\d{10,15}$/.test(phone)&&<a href={'tel:'+phone} aria-label={'Llamar al contacto '+phone}><Phone size={17}/> {item.phone}</a>}
  </div>}
  {status==='scheduled'&&(item.can_start?
   <ActionForm label="Iniciar recorrido" tone="advance" success="Recorrido iniciado." confirm={{title:'Iniciar recorrido',message:'Confirma que saliste hacia el domicilio.',action:'Iniciar recorrido'}}
     onSubmit={()=>command('start')}>{null}</ActionForm>:<small>La orden aún no está lista para este recorrido.</small>)}
  {status==='in_transit'&&online&&<>
   <div className="courier-actions">
    <button className="primary" type="button" aria-expanded={panel==='code'} onClick={()=>{proof.clear();show(panel==='code'?undefined:'code')}}>Confirmar con código</button>
    <button type="button" aria-expanded={panel==='issue'} onClick={()=>show(panel==='issue'?undefined:'issue')}>Registrar incidencia</button>
   </div>
   {panel==='code'&&<form className="courier-inline" onSubmit={async e=>{
    e.preventDefault()
    if(sending||proof.waiting)return
    const form=e.currentTarget
    const inputs=new FormData(form)
    const value=field(inputs,'code')
    const packages=inputs.has('packages')?Number(inputs.get('packages')):undefined
    form.reset()
    send(true)
    try{await proof.resolve(item,value,packages)}finally{send(false)}
   }}>
    {pickup&&item.transport&&<label>Bultos retirados<input required type="number" inputMode="numeric" name="packages" min={1} max={1000} step={1} aria-describedby={'bolsas-'+item.id}/><small id={'bolsas-'+item.id}>Cuenta bolsas o paquetes, no prendas sueltas.</small></label>}
    <label>Código de ocho dígitos<input name="code" inputMode="numeric" pattern="[0-9]{8}" minLength={8} maxLength={8}
      autoComplete="off" enterKeyHint="done" required/></label>
    <small>{pickup?'Confirma que recibiste las prendas del cliente. La sucursal confirma la recepción por separado.':'Solicita el código al cliente después de entregarle las prendas.'}</small>
    <button className="primary" type="submit" disabled={sending||proof.waiting}>{sending?'Verificando…':'Registrar confirmación'}</button>
   </form>}
   {panel==='issue'&&<ActionForm label="Guardar incidencia" tone="edit" success="Incidencia registrada en la agenda."
    confirm={{title:'Guardar incidencia',message:'El recorrido quedará pendiente de revisión en la sucursal.',action:'Guardar incidencia'}}
    onSubmit={data=>command('fail',[reason,field(data,'notes')].filter(Boolean).join(' · '))}>
    <label>Motivo<select value={reason} onChange={e=>select(e.target.value)}>{reasons.map(r=><option key={r}>{r}</option>)}</select></label>
    <label>Observaciones<textarea name="notes" minLength={reason==='Otro motivo'?4:0} maxLength={200} required={reason==='Otro motivo'}/></label>
   </ActionForm>}
  </>}
 </article>
}
