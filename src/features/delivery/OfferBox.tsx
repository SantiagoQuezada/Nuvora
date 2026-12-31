import {serviceLegs} from './Schedule'
import {useEffect,useState} from 'react'
import {useCommerce,commerce,dateLabel,money,type Offer,type ZoneRef} from './commerce'
import {modes,type Mode,type Scope} from './agenda'
import type {Ticket} from './Search'

function Legacy({set}:{set:(o?:Offer)=>void}){
 useEffect(()=>{set({configured:false} as Offer)},[set])
 return <small>La sucursal aún no tiene tarifario. Se registrará sin tarifa documentada.</small>
}
export function OfferBox({scope,ticket,mode,offer,set}:{scope:Scope;ticket:Ticket;mode:Mode;offer?:Offer;set:(x?:Offer)=>void}){
 const [q,search]=useState('')
 const [index,go]=useState(0)
 const [zone,pick]=useState<ZoneRef>()
 const [error,warn]=useState('')
 const [busy,flag]=useState(false)
 const {data,error:issue,refresh}=useCommerce<{configured:boolean;zones:ZoneRef[]}>(scope,'selectors',{q},index)
 if(issue)return <p role="alert">{issue} <button type="button" onClick={refresh}>Reintentar</button></p>
 if(!data)return <small role="status">Consultando cobertura…</small>
 if(!data.configured)return <Legacy set={set}/>

 return <div className="dv-pricebox">
 <strong>Zona y cargo · {modes[mode]}</strong>
 {zone?<button type="button" onClick={()=>{set(undefined);pick(undefined);search('');go(0)}}>{zone.name} · Cambiar zona</button>:<>
 <label>Sector o zona<input type="search" value={q} placeholder="Filtrar por nombre, código o sector" maxLength={90} onChange={e=>{search(e.target.value);go(0)}}/></label>
 <div className="dv-choice">{data.zones.slice(0,20).map(x=><button type="button" key={x.id} onClick={()=>{pick(x);set(undefined);warn('')}}>{x.code} · {x.name}<small>{x.sectors}{x.km_from!=null&&' · '+x.km_from+' a menos de '+x.km_to+' km'}</small></button>)}
 {!data.zones.length&&<p>Sin zonas disponibles. Revisa la cobertura con administración.</p>}</div>
 <div className="dv-wrap">{index>0&&<button type="button" onClick={()=>go(index-1)}>Anteriores</button>}{data.zones.length>20&&<button type="button" onClick={()=>go(index+1)}>Siguientes</button>}</div>
 </>}
 <input type="hidden" name="zone" value={zone?.id??''}/>
 {zone&&<button type="button" className="secondary" disabled={busy} onClick={async e=>{
  const form=e.currentTarget.form!
  flag(true);warn('');set(undefined)
  try{
   const legs=serviceLegs(new FormData(form),mode)
   if(legs.some(leg=>!leg.day||!leg.start||!leg.end))throw Error('Completa fecha y horario de cada trayecto.')
   const result=await commerce<Offer>(scope,'quote',{zone:zone.id,order:ticket.id||null,customer:ticket.customer,mode,legs})
   const current=new FormData(form)
   if(current.get('zone')!==zone.id||JSON.stringify(serviceLegs(current,mode))!==JSON.stringify(legs)){
    throw Error('Cambiaste el trayecto. Consulta nuevamente la tarifa.')
   }
   if(form.isConnected)set(result)
  }
  catch(e){warn(e instanceof Error?e.message:'Reintenta la consulta.')}finally{flag(false)}
 }}>{busy?'Calculando…':'Consultar tarifa'}</button>}
 {error&&<p role="alert">{error}</p>}
 {offer?.configured&&<div role="status"><strong>{money(offer.final)} · Un cargo por servicio</strong>
 <p>{offer.concept} · Tarifa {money(offer.amount)} · {offer.tax?.name??'Sin impuesto configurado'} {money(offer.tax_amount)} {offer.tax?.included?'incluido':''}</p>
 <small>Vigente el {dateLabel(offer.day)} · Los beneficios y el impuesto definitivo se revisan en Facturación. {offer.reason}</small></div>}
 </div>
}
