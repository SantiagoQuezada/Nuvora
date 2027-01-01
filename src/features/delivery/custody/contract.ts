import type {Ticket} from '../Search'
import type {List,Row,Audit} from './api'


function record(value:unknown):value is Record<string,unknown>{
 return typeof value==='object'&&value!==null&&!Array.isArray(value)
}
function count(value:unknown){
 return Number.isSafeInteger(value)&&Number(value)>=0
}
function validRow(row:unknown,phases:object,modes:object):row is Row{
 if(!record(row)||typeof row.phase!=='string'||!Object.hasOwn(phases,row.phase))return false
 const historical=row.phase==='archive'
 if(!['id','scheduled_at','status','person','contact','address','run'].every(k=>typeof row[k]==='string'))return false
 if(!count(row.route_version)||(!historical&&!count(row.revision)))return false
 if(!historical&&(typeof row.mode!=='string'||!Object.hasOwn(modes,row.mode)||typeof row.requested!=='boolean'||typeof row.customer!=='string'))return false
 if(!['driver','assignee','tag','ticket','issue','instructions'].every(k=>row[k]===null||typeof row[k]==='string'))return false
 if(!['taken','arrival','cleared','window','revoked','scheduled_at'].every(k=>row[k]===null||typeof row[k]==='string'&&Number.isFinite(Date.parse(row[k]))))return false
 if(!['bags','counted'].every(k=>row[k]===null||count(row[k])))return false
 if(row.order_number!==null&&typeof row.order_number!=='string'&&!count(row.order_number))return false
 if(row.charged!==null&&typeof row.charged!=='number')return false
 const offer=row.offer
 return offer===null||record(offer)&&typeof offer.configured==='boolean'&&
  (!offer.configured||typeof offer.name==='string'&&typeof offer.amount==='number')
}

export function parseCustody(input:unknown,phases:object,modes:object):List|null{
 if(!record(input)||!(input.counts===null||record(input.counts))||!count(input.total)||!Array.isArray(input.rows))return null
 if(!Object.entries(input.counts??{}).every(([key,n])=>Object.hasOwn(phases,key)&&count(n)))return null
 const rows:Row[]=[]
 for(const raw of input.rows){
  if(!record(raw))return null
  const row={...raw,status:raw.stage,arrival:raw.arrived}
  if(!validRow(row,phases,modes))return null
  rows.push(row)
 }
 return {total:Number(input.total),counts:input.counts??{},rows}
}

export function parsePeople(input:unknown):Ticket[]|null{
 if(!Array.isArray(input))return null
 return input.every((r:unknown):r is Ticket=>record(r)&&
  ['id','customer','name','order_number','status'].every(k=>typeof r[k]==='string')&&
  ['phone','address','district','location_hint','contact_phone'].every(k=>r[k]===null||typeof r[k]==='string'))?input:null
}

export function parseTrail(input:unknown):Audit[]|null{
 if(!Array.isArray(input))return null
 return input.every((r:unknown):r is Audit=>record(r)&&count(r.id)&&typeof r.operation==='string'&&
  typeof r.time==='string'&&Number.isFinite(Date.parse(r.time))&&
  ['note','name'].every(k=>r[k]===null||typeof r[k]==='string')&&
  ['original','checked'].every(k=>r[k]===null||count(r[k])))?input:null
}