import {field} from '../../../components/Actions'
import type {Row} from './api'

export function Receipt({row,busy,submit,warn}:{row:Row;busy:boolean;submit:(p:object)=>Promise<void>;warn:(v:string)=>void}){
 const resolve=row.phase==='review'
 return <form className="dv-stack" onSubmit={e=>{
  e.preventDefault()
  const data=new FormData(e.currentTarget)
  const count=data.has('count')?Number(data.get('count')):undefined
  const note=field(data,'note'),issue=field(data,'issue')
  if(!resolve&&count!==row.bags&&!issue){warn('Indica la incidencia de cantidad y explica el motivo.');return}
  if((resolve||issue)&&note.length<(resolve?8:5)){warn('Describe la incidencia o resolución con suficiente detalle.');return}
  if(!data.has('verified')){warn('Comprueba el código y confirma la sucursal física.');return}
  void submit({leg:row.id,revision:row.revision,visit_revision:row.route_version,count,note,issue})
 }}>
  <strong>{row.person} · {row.bags} bultos declarados</strong>
  <p>Repartidor · {row.driver}</p>
  <code>{row.tag}</code>
  {resolve&&<div className="dv-alert"><b>{row.issue}</b><p>Conteo guardado: {row.counted}. La revisión quedará en el historial.</p></div>}
  {!row.arrival&&<label>Bultos recibidos en esta sucursal<input name="count" type="number" min={resolve?1:0} max={1000} inputMode="numeric" step="1" required/></label>}
  {!resolve&&<label>Incidencia<select name="issue">
    <option value="">Coincide y está conforme</option>
    {['Faltante','Adicional','Etiqueta incorrecta','Daño','Parcial','Otra sucursal','Rechazo'].map(reason=><option key={reason}>{reason}</option>)}
   </select><small>Si no se recibe nada, registra cero y elige rechazo u otra sucursal.</small></label>}
  <label>{resolve?'Resolución y verificación final':'Observaciones'}<textarea name="note" required={resolve} maxLength={400} rows={3}/></label>
  <label className="wh-check"><input name="verified" type="checkbox" required/> Comprobé el código de transporte y el conteo en la sucursal indicada.</label>
  <button className="primary" disabled={busy}>{resolve?'Confirmar resolución':'Confirmar recepción'}</button>
 </form>
}
