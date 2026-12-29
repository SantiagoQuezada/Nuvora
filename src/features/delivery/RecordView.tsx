import {ChargeDetails} from './ChargeDetails'
import {useState} from 'react'
import {stages,modes,slot,moment,useView,type Scope,type Card} from './agenda'
import {labels} from './ServiceCard'
type Event={seq:number;happened:string;responsible:string;operation:string;before_state:string;after_state:string;before_name:string;after_name:string;reason:string;old_start:string;new_start:string}
type RecordData={ticket:{reference:string;status:string;created_at:string;notes:string;order_items:{position:number;article:string;receipt_code:string;service_name:string;quantity:number;unit:string}[];steps:{action:string;at:string;responsible:string}[]};events:Event[];total:number}
const operations:Record<string,string>={...labels,reassign:'Reasignación',remove:'Asignación retirada',confirm:'Confirmación',create:'Programación',start:'Inicio',schedule:'Reprogramación',fail:'Intento fallido',recover:'Recuperación',assign:'Asignación',cancel:'Cancelación',scheduled:'Programado',in_transit:'En ruta',failed:'Fallido',delivered:'Confirmado',cancelled:'Cancelado',received:'Recibida',washing:'En proceso',ready:'Lista',completed:'Completada'}
const describe=(s:string)=>operations[s]??s
export function RecordView({scope,card,order,change}:{scope:Scope;card:Card;order:boolean;change:(value:string)=>void}){
 const [leg,set]=useState(card.main)
 const [page,go]=useState(0)
 const {data,reload}=useView<RecordData>(scope,'detail',{id:leg},page*20)
 const item=card.legs.find(x=>x.id===leg)!
 if(data===undefined)return <p role="status">Consultando actividad…</p>
 if(!data)return <button onClick={reload}>Reintentar consulta</button>
 const {ticket,events,total}=data
 return <div className="dv-stack"><strong>{card.order_number} · {card.person} · {card.branch}</strong>
 {order?<><p>{describe(ticket.status)} · {moment(ticket.created_at)} · {ticket.reference}</p>
 <h3>Prendas y servicios</h3>{ticket.order_items.map(i=><div className="dv-note" key={i.position}>{i.article} · {i.service_name} × {i.quantity} {i.unit}<br/>{i.receipt_code}</div>)}<p>{ticket.notes}</p>
 {ticket.steps.map((x,i)=><small key={i}>{moment(x.at)} · {describe(x.action)} · {x.responsible}</small>)}
 <button onClick={()=>change('detail')}>Ver trayectos</button></>:<>
 <p>DL-{card.id} · {stages[card.stage]}</p>
 <ChargeDetails scope={scope} run={card.id}/>
 <button onClick={()=>change('order')}>Consultar orden vinculada</button>
 <div className="dv-wrap">{card.legs.map(x=><button key={x.id} aria-pressed={leg===x.id} onClick={()=>{set(x.id);go(0)}}>{modes[x.direction]}</button>)}</div>
 <section className="dv-note"><b>{slot(item)}</b><p>{item.contact} · {item.phone} · {item.address}</p><p>{item.landmark} {item.instructions}</p>
 {item.driver||'Sin asignar'} {item.completed_at&&<p>Confirmado por {item.completed_by_name} · {moment(item.completed_at)}</p>}</section>
 <h3>Historial del trayecto</h3>
 {!total&&<small>Servicio anterior a la agenda. Sin cambios registrados.</small>}
 {events.map(x=><section key={x.seq} className="dv-note"><strong>{describe(x.operation)} · {x.responsible}</strong><small>{moment(x.happened)}</small>
 {[x.before_name,describe(x.before_state)].filter(Boolean).join(' · ')} → {[x.after_name,describe(x.after_state)].filter(Boolean).join(' · ')}
 {x.new_start&&x.old_start!==x.new_start&&<small>{x.old_start&&moment(x.old_start)+' → '}{moment(x.new_start)}</small>}{x.reason&&<p>{x.reason}</p>}</section>)}
 {total>20&&<div><button disabled={!page} onClick={()=>go(page-1)}>Anterior</button><button disabled={(page+1)*20>=total} onClick={()=>go(page+1)}>Siguiente</button></div>}
 </>}
 </div>
}
