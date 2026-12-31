import {useState} from 'react'
import {field} from '../../../components/Actions'
import {Search} from '../Search'
import {WindowFields,interval} from '../Schedule'
import {useCommand,type Driver} from '../agenda'
import type {Row,Seat} from './api'

export function VisitActions({row,scope,finish}:{row:Row;scope:Seat;finish:()=>void}){
 const [driver,select]=useState<Driver>()
 const [command,choose]=useState(row.status==='failed'?'recover':'schedule')
 const [pending,save]=useState(false)
 const [error,warn]=useState('')
 const submit=useCommand()
 return <form onSubmit={async e=>{
  e.preventDefault();if(pending)return
  const form=new FormData(e.currentTarget)
  warn('');save(true)
  try{
    const slot=command==='schedule'||command==='recover'?interval(form):{}
    const reason=field(form,'reason')
    if(reason.length<4)throw Error('Escribe el motivo del cambio.')
    if(command==='assign'&&!driver)throw Error('Elige otro repartidor.')
    await submit(scope,command,{id:row.id,revision:row.route_version,status:row.status,reason,courier:driver?.id??'',...slot})
    finish()
  }catch(e){warn(e instanceof Error?e.message:'Actualiza la lista e inténtalo de nuevo.')}finally{save(false)}
 }}>
  <fieldset className="dv-stack" disabled={pending}>
   <legend>{row.tag} · {row.driver}</legend>
   <p>Se mantiene la tarifa contratada. Si cambias la fecha, debe estar dentro de la vigencia acordada.</p>
   <label>Operación<select value={command} onChange={e=>choose(e.target.value)}>
    {row.status==='failed'?<option value="recover">Recuperar visita</option>:<option value="schedule">Cambiar fecha y horario</option>}
    <option value="assign">Reasignar repartidor</option>
    {row.status!=='in_transit'&&<option value="cancel">Cancelar solicitud</option>}
   </select></label>
   {command==='assign'?<Search label="Nuevo repartidor" scope={scope} current={driver} change={select}/>:command==='cancel'?
    <p className="wh-alert">Se cancelará el retiro pendiente sin crear una orden ni un movimiento de dinero.</p>:<WindowFields/>}
   <label>Motivo<input name="reason" required minLength={4} maxLength={280}/></label>
   {error&&<strong role="alert">{error}</strong>}
   <button className={command==='cancel'?'dv-danger':'primary'}>Confirmar cambio</button>
  </fieldset>
 </form>
}
