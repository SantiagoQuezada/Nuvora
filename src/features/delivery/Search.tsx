import {useId,useState} from 'react'
import {useView,type Scope,type Driver,type Mode} from './agenda'

export type Ticket={id:string;customer:string;order_number:string;name:string;phone:string|null;address:string|null;district:string|null;location_hint:string|null;contact_phone:string|null;status:string}
type Item=Driver|Ticket
function display(x:Item){return 'load' in x?x.name+' · '+x.load+' asignados':x.order_number+' · '+x.name+' · '+(x.phone??'Sin teléfono')}
function Results<T extends Item>({scope,mode,q,choose}:{scope:Scope;mode?:Mode;q:string;choose:(x:T)=>void}){
 const [start,set]=useState(0)
 const {data,reload}=useView<T[]>(scope,mode?'orders':'drivers',{q,mode},start)
 if(data===undefined)return <small role="status">Buscando…</small>
 if(!data)return <button type="button" onClick={reload}>Reintentar búsqueda</button>
 return <div className="dv-options">{data.length===0&&<p>Sin coincidencias disponibles</p>}
  {data.slice(0,20).map(x=><button type="button" key={x.id} onClick={()=>choose(x)}>{display(x)}</button>)}
  {start>0&&<button type="button" onClick={()=>set(start-20)}>Anteriores</button>}
  {data.length>20&&<button type="button" onClick={()=>set(start+20)}>Siguientes</button>}
 </div>
}
export function Search<T extends Item>({scope,mode,label,current,change}:{scope:Scope;mode?:Mode;label:string;current?:T;change:(x?:T)=>void}){
 const [q,set]=useState('')
 const [open,toggle]=useState(false)
 const id=useId()
 return <div className="dv-search" onBlur={e=>{if(!e.currentTarget.contains(e.relatedTarget))toggle(false)}} onKeyDown={e=>{if(e.key==='Escape'&&open){e.preventDefault();toggle(false)}}}>
 {current?<><small>{label}</small><button type="button" onClick={()=>{change();set('');toggle(true)}}>{display(current)} · Cambiar</button></>:<>
 <label htmlFor={id}>{label}</label><input id={id} type="search" maxLength={120} placeholder={mode?'N.º, código, cliente o teléfono':'Buscar por nombre'} value={q} onFocus={()=>toggle(true)} onChange={e=>{set(e.target.value);toggle(true)}}/>
 {open&&<Results scope={scope} q={q} mode={mode} key={q} choose={(x:T)=>{change(x);toggle(false)}}/>}
 </>}
 </div>
}
