import {parsePeople} from './contract'
import {useId,useState,type FormEvent} from 'react'
import {type Ticket} from '../Search'
import {serviceLegs,RouteFields} from '../Schedule'
import {OfferBox} from '../OfferBox'
import {money,type Offer} from '../commerce'
import {useCustody,type Seat} from './api'

function People({scope,choose}:{scope:Seat;choose:(t:Ticket)=>void}){
 const [query,search]=useState('')
 const [step,page]=useState(0)
 const {result}=useCustody<Ticket[]>(scope,'people',query.trim(),step,parsePeople)
 return <div className="dv-stack">
  <label>Buscar cliente registrado<input type="search" placeholder="Nombre o teléfono" value={query} maxLength={100} onChange={e=>{search(e.target.value);page(0)}}/></label>
  <div className="dv-options">
  {query.trim().length<2?<small>Escribe al menos dos caracteres</small>:!result?<small>Consultando clientes…</small>:!result.length?<p>Sin coincidencias</p>:
   result.slice(0,20).map(person=><button type="button" key={person.customer} onClick={()=>choose(person)}>
    <b>{person.name}</b> · {person.phone}
   </button>)}
  </div>
  {(step>0||result&&result.length>20)&&<div className="dv-wrap">
   <button type="button" disabled={!step} onClick={()=>page(n=>n-1)}>Anterior</button>
   <button type="button" disabled={!result||result.length<21} onClick={()=>page(n=>n+1)}>Siguiente</button>
  </div>}
 </div>
}

type Props={scope:Seat;busy:boolean;submit:(p:object)=>Promise<void>;warn:(s:string)=>void}
export function Booking({scope,busy,submit,warn}:Props){
 const [person,choose]=useState<Ticket>()
 const [mode,select]=useState<'pickup'|'both'>('pickup')
 const [offer,set]=useState<Offer>()
 const identity=useId()
 const confirm=async(e:FormEvent<HTMLFormElement>)=>{
  e.preventDefault()
  if(!person||!offer||busy)return
  try{
   const legs=serviceLegs(new FormData(e.currentTarget),mode)
   if(legs.some(x=>!x.courier))throw Error('Selecciona un repartidor para cada recorrido.')
   if(legs.length>1&&legs[1].day+legs[1].start<legs[0].day+legs[0].end)throw Error('La entrega debe ser posterior al retiro.')
   const pricing=offer.configured?{zone:offer.zone,confirmation:offer.confirmation}:{}
   await submit({customer:person.customer,mode,legs,...pricing})
  }catch(error){warn(error instanceof Error?error.message:'Revisa la solicitud')}
 }
 return <form className="dv-stack" onChange={()=>{if(offer?.configured)set(undefined)}} onSubmit={confirm}>
  <fieldset disabled={busy} className="dv-stack">
   <legend>Retiro sin orden previa</legend>
   <p>Se reserva el transporte. El equipo identificará las prendas y definirá los servicios al recibirlas en la sucursal.</p>
   {person?<div className="dv-wrap"><strong>{person.name}</strong><button type="button" onClick={()=>{choose(undefined);set(undefined)}}>Cambiar cliente</button></div>
    :<People scope={scope} choose={choose}/>}
   <label htmlFor={identity}>Modalidad</label>
   <select id={identity} value={mode} onChange={e=>{select(e.target.value as typeof mode);set(undefined)}}>
    <option value="pickup">Solo retiro</option><option value="both">Retiro y entrega</option>
   </select>
   {person&&<div key={person.customer} className="dv-stack">
    <RouteFields ticket={person} scope={scope} prefix="pickup" title="Retiro"/>
    {mode==='both'&&<RouteFields ticket={person} scope={scope} prefix="dropoff" title="Entrega prevista tras el procesamiento"/>}
    <OfferBox key={person.customer+mode} ticket={person} scope={scope} mode={mode} offer={offer} set={set}/>
   </div>}
   <button className="primary" type="submit" disabled={!offer}>{offer?.configured?'Confirmar tarifa y programar · '+money(offer.final):'Programar retiro'}</button>
  </fieldset>
 </form>
}
