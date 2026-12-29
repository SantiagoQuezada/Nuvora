import {useState} from 'react'
import {field} from '../../components/Actions'
import {type Mode,day,type Driver,type Scope} from './agenda'
import {Search,type Ticket} from './Search'

export function interval(data:FormData,prefix=''){
 const read=(key:string)=>field(data,prefix+key)
 const start=read('start'),end=read('end')
 if(end<=start)throw Error('La ventana debe terminar después del inicio.')
 return {day:read('day'),start,end}
}
export function route(data:FormData,prefix:string){
 const read=(key:string)=>field(data,prefix+key)
 const phone=read('phone')
 if(!/^[0-9]{10,15}$/.test(phone.replace(/[^0-9]/g,'')))throw Error('Verifica el número de teléfono (10 a 15 dígitos).')
 return {...interval(data,prefix),contact:read('contact'),phone,address:read('address'),landmark:read('landmark'),instructions:read('instructions'),courier:read('courier')}
}
export function WindowFields({prefix=''}:{prefix?:string}){
 return <div className="dv-times">
 <label>Fecha<input name={prefix+'day'} required type="date" min={day()} lang="es-DO"/></label>
 <label>Inicio<input name={prefix+'start'} required type="time"/></label>
 <label>Fin<input name={prefix+'end'} required type="time"/></label>
 </div>
}
export function RouteFields({ticket,scope,prefix,title}:{ticket:Ticket;scope:Scope;prefix:string;title:string}){
 const [driver,set]=useState<Driver>()
 return <fieldset className="dv-fields">
 <legend>{title}</legend>
 <WindowFields prefix={prefix}/>
 <label>Contacto<input name={prefix+'contact'} defaultValue={ticket.name} required minLength={2} maxLength={120}/></label>
 <label>Teléfono<input name={prefix+'phone'} type="tel" defaultValue={ticket.contact_phone||ticket.phone||''} required maxLength={28} pattern="[+]?[0-9 \(\).\-]{10,28}"/></label>
 <label className="dv-full">Dirección<input name={prefix+'address'} required minLength={5} maxLength={300} defaultValue={[ticket.address,ticket.district].filter(Boolean).join(', ')}/></label>
 <label>Referencia<input name={prefix+'landmark'} maxLength={200} defaultValue={ticket.location_hint??''}/></label>
 <label>Instrucciones<input name={prefix+'instructions'} maxLength={400}/></label>
 <input type="hidden" name={prefix+'courier'} value={driver?.id??''}/>
 <Search label="Repartidor opcional" scope={scope} current={driver} change={set}/>
 </fieldset>
}

export function serviceLegs(data:FormData,mode:Mode){
 const prefixes=mode==='both'?['pickup','dropoff']:[mode]
 return prefixes.map(prefix=>route(data,prefix))
}
