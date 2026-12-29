import {useEffect,useRef,useState} from 'react'
import {OfferBox} from './OfferBox'
import {money,type Offer} from './commerce'
import {X} from 'lucide-react'
import {field} from '../../components/Actions'
import {useConfirmation} from '../../components/useConfirmation'
import {useActionSuccess} from '../../components/ActionFeedback'
import {useCommand,modes,slot,type Card,type Driver,type Mode,type Leg,type Scope} from './agenda'
import {Search,type Ticket} from './Search'
import {RouteFields,WindowFields,serviceLegs,interval} from './Schedule'
import {labels} from './ServiceCard'
import {RecordView} from './RecordView'
import {IssueDeliveryCode} from './IssueDeliveryCode'

export type Selection={action:string;card?:Card;leg?:Leg}
type Props={scope:Scope;branches?:{id:string;name:string}[];selection:Selection;close:()=>void;updated:()=>void}
export function ServiceEditor({scope,branches,selection,close,updated}:Props){
 const ref=useRef<HTMLDialogElement>(null)
 const {card,leg}=selection
 const [action,change]=useState(selection.action)
 const [branch,pick]=useState(card?.branch_id??scope.branch??'')
 const [mode,type]=useState<Mode>('both')
 const [ticket,select]=useState<Ticket>()
 const [offer,quote]=useState<Offer>()
 const [driver,assign]=useState<Driver>()
 const [error,warn]=useState('')
 const [busy,set]=useState(false)
 const {ask,confirmation}=useConfirmation()
 const request=useCommand()
 const notify=useActionSuccess()
 useEffect(()=>{ref.current?.showModal()},[])
 const local={shop:scope.shop,branch}
 const title=labels[action as keyof typeof labels]
 const reason=['cancel','fail','recover'].includes(action)||action==='assign'&&leg?.courier
 const readonly=['code','detail','order'].includes(action)
 async function submit(data:FormData){
  warn('')
  set(true)
  try{
   const why=field(data,'reason')
   if(reason&&why.length<4)throw Error('Escribe un motivo de al menos cuatro caracteres.')
   const create=action==='create'
   const legs=create?serviceLegs(data,mode):[]
   if(legs.length===2&&legs[0].day+legs[0].end>legs[1].day+legs[1].start)throw Error('La entrega debe comenzar después de finalizar el retiro.')
   const window:Partial<ReturnType<typeof interval>>=['schedule','recover'].includes(action)?interval(data):{}
   if(create&&!offer)throw Error('Consulta y confirma la tarifa vigente.')
   const price=create&&offer?.configured?{zone:offer.zone,confirmation:offer.confirmation}:{}
   const decision=action==='cancel'?field(data,'decision'):''
   const body=create?{order:ticket?.id,customer:ticket?.customer,mode,legs,...price}:{id:leg?.id,status:leg?.status,revision:leg?.revision,reason:why,...(decision?{decision}:{}),courier:driver?.id??'',...window}
   const summary=legs.map(l=>[l.contact,l.address,l.day,l.start+' – '+l.end,l.courier?'Asignado':'Sin asignar'].join(' · ')).join(' / ')
   if(!await ask({title,action:'Confirmar',message:[ticket?.order_number??card?.order_number,create&&offer?.configured?offer.name+' · '+money(offer.final)+' · '+offer.concept:'',summary||[driver?.name,window.day,window.start,window.end,why].filter(Boolean).join(' · ')||'¿Confirmas la operación?',action==='cancel'?'Se cancelarán los trayectos pendientes. '+(decision==='retain'?'Conservar cargo.':decision==='withdraw'?'Retirar cargo.':'Sin excepción comercial.'):'' ].join(' · '),danger:action==='cancel'}))return
   const outcome=await request(local,action,body)
   notify(outcome==='recovered'?'Ya se había confirmado la operación anterior. Revisa la agenda antes de hacer otros cambios.':create?'Delivery programado correctamente.':'Servicio actualizado correctamente.')
   updated()
  }catch(e){if(e instanceof Error&&e.cause==='requote')quote(undefined);warn(e instanceof Error?e.message:'Reintenta la operación.')}finally{set(false)}
 }
 return <dialog className="dv-dialog" ref={ref} aria-labelledby="dv-title" onCancel={e=>{e.preventDefault();if(!busy)close()}}>
 <header className="dv-top"><h2 id="dv-title">{action==='create'?'Nuevo Delivery':title}</h2><button aria-label="Cerrar" disabled={busy} onClick={close}><X size={18}/></button></header>
 {readonly&&card&&leg?<>{action==='code'?<IssueDeliveryCode laundryId={scope.shop} deliveryId={leg.id}/>:<RecordView card={card} scope={local} order={action==='order'} change={change}/>}
 <button className="secondary" onClick={close}>Volver a Delivery</button></>:
 <form onChange={()=>{if(action==='create'&&offer?.configured)quote(undefined)}} onSubmit={e=>{e.preventDefault();if(!busy)void submit(new FormData(e.currentTarget))}}>
 <fieldset disabled={busy} className="dv-stack">
 {card&&leg?<><strong>{card.order_number} · {card.person} · {card.branch}</strong><p>{modes[leg.direction]} · {slot(leg)} · {leg.driver||'Sin asignar'}</p>
 {action==='assign'&&<><Search label="Nuevo repartidor" scope={local} change={assign} current={driver}/>{!driver&&leg.courier&&<p>Si confirmas sin seleccionar, se retirará la asignación actual.</p>}</>}
 {['schedule','recover'].includes(action)&&<WindowFields/>}
 {reason&&<label>Motivo<input name="reason" minLength={4} maxLength={300} required/></label>}
 {action==='cancel'&&<>
 <label>Tratamiento del cargo<select name="decision" defaultValue="">
 <option value="">Cancelación previa al retiro y a la factura</option>
 <option value="retain">Administrador · Conservar cargo acordado</option>
 <option value="withdraw">Administrador · Retirar cargo tras corrección</option>
 </select></label>
 <small>Si hubo retiro o factura, el administrador debe revisar el caso con MFA. Corrige el documento y los pagos en Facturación antes de retirar un cargo emitido. La cancelación solo afecta trayectos pendientes.</small>
 </>}
 </>:<>
 {!scope.branch&&<label>Sucursal<select value={branch} required onChange={e=>{pick(e.target.value);select(undefined);quote(undefined)}}><option value="">Seleccionar sucursal</option>{branches?.map(b=><option key={b.id} value={b.id}>{b.name}</option>)}</select></label>}
 <label>Modalidad<select value={mode} onChange={e=>{type(e.target.value as Mode);select(undefined)}}>{Object.entries(modes).map(([v,t])=><option key={v} value={v}>{t}</option>)}</select></label>
 {branch&&<Search key={branch+mode} mode={mode} label="Orden del cliente" scope={local} current={ticket} change={next=>{select(next);quote(undefined)}}/>}
 {ticket&&<div key={ticket.id} className="dv-stack">{mode!=='dropoff'&&<RouteFields ticket={ticket} scope={local} prefix="pickup" title="Retiro"/>}{mode!=='pickup'&&<RouteFields ticket={ticket} scope={local} prefix="dropoff" title="Entrega"/>}<OfferBox key={branch+ticket.id+mode} ticket={ticket} scope={local} mode={mode} offer={offer} set={quote}/></div>}
 </>}
 <small>Hora local de Santo Domingo · Puedes revisar antes de confirmar.</small>
 {error&&<div role="alert">{error}</div>}
 <button type="submit" className={action==='cancel'?'dv-danger':'primary'} disabled={(action==='create'&&!offer)||(!card&&!ticket)||(action==='assign'&&(!driver&&!leg?.courier||driver?.id===leg?.courier))}>{busy?'Procesando…':action==='assign'&&!driver?'Retirar asignación':title}</button>
 </fieldset></form>}
 {confirmation}
 </dialog>
}
