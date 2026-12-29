import {money} from './commerce'
import {Phone,MapPin,CalendarClock,UserRound,PackageCheck,Truck,House,Send,Check,Clock3,ArrowUpRight,Ellipsis} from 'lucide-react'
import {modes,stages,slot,type Card} from './agenda'

const steps=[
 ['Pendiente',Clock3],['Retiro',Truck],['Lavandería',House],['Listo',PackageCheck],['Entrega',Send],['Completado',Check]
] as const
export const labels={create:'Programar servicio',assign:'Asignar repartidor',schedule:'Reprogramar',cancel:'Cancelar servicio',start:'Iniciar recorrido',fail:'Registrar intento fallido',recover:'Reprogramar intento',detail:'Ver detalle',order:'Consultar orden',code:'Ver confirmación'}
export function ServiceCard({card:c,open,compact}:{card:Card;open:(a:string)=>void;compact:boolean}){
 const leg=c.legs.find(l=>l.id===c.main)!
 const closed=['cancelled','done'].includes(c.stage)
 const phase=leg.status==='in_transit'?(leg.direction==='pickup'?'collecting':'distributing'):c.stage
 const index=['pending','collecting','processing','ready','distributing','done'].indexOf(phase)
 const active=leg.status==='in_transit'
 const action=closed?'detail':active?(!leg.enabled||c.stage==='blocked'?'fail':'code'):c.stage==='blocked'?'order':!leg.enabled||!leg.courier?'assign':c.stage==='failed'?'recover':c.stage==='processing'?'order':'start'
 const actions=['detail','order',...closed?[]:active?leg.enabled&&c.stage!=='blocked'?['code','fail']:['fail']:c.stage==='blocked'?['cancel']:['assign',leg.status==='failed'?'recover':'schedule','cancel']]
 return <article className="dv-card" data-stage={c.stage}>
 <div className="dv-top"><div className="dv-wrap"><span className="dv-stage">{stages[c.stage]}</span>{c.late&&<strong className="dv-red">Atrasado</strong>}<small>{modes[c.mode]}</small></div>
 <details className="dv-more" onBlur={e=>{if(!e.currentTarget.contains(e.relatedTarget))e.currentTarget.open=false}}>
 <summary aria-label={'Acciones de '+c.order_number}><Ellipsis/></summary><div>{actions.map(a=><button key={a} className={a==='cancel'?'dv-red':''} onClick={e=>{e.currentTarget.closest('details')!.open=false;open(a)}}>{labels[a as keyof typeof labels]}</button>)}</div></details></div>
 <div><button className="dv-link" onClick={()=>open('order')}>{c.order_number} ↗</button> · <button title={c.id} className="dv-link" onClick={()=>open('detail')}>DL-{c.id.slice(0,8)}</button><h3>{c.person}</h3>
 <small>{c.branch}</small></div>
 <div className="dv-lines">
 <span><MapPin/>{leg.address}{leg.landmark&&' · '+leg.landmark}</span>
 <span><Phone/>{leg.phone||'Sin teléfono'}</span>
 {c.zone&&<span><strong>{c.zone} · {money(c.amount)}</strong></span>}
 <span><CalendarClock/>{slot(leg)}</span>
 <span><UserRound/>{leg.driver||'Sin asignar'}{leg.courier&&!leg.enabled?' · Revisar acceso':''}</span></div>
 {!compact&&<ol aria-label="Progreso del servicio">{steps.map(([label,Icon],i)=>({label,Icon,i})).filter(({i})=>c.mode==='both'||(c.mode==='pickup'?i<=1||i===5:i>=2)).map(({i,Icon,label})=><li key={i} aria-current={index===i?'step':undefined} className={index>i?'passed':''}><Icon size={23}/>{label}</li>)}</ol>}
 <button className="primary" onClick={()=>open(action)}><ArrowUpRight size={16}/>{action==='start'?leg.direction==='pickup'?'Iniciar retiro':'Iniciar entrega':labels[action]}</button>
 </article>
}
