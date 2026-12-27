import {useEffect,useState} from 'react'
import type {Order} from '../../lib/models'

export const operationalTitles={urgent:'Urgentes activas',soon:'Entrega en 24 h',late:'Atrasadas'}
export function operationalState(order:Order,key:string,now=Date.now()){
  if(order.status==='completed'||order.status==='cancelled')return false
  if(key==='urgent')return order.priority==='urgent'
  if(!order.due_at)return false
  const delta=Date.parse(order.due_at)-now
  return key==='late'?delta<0:key==='soon'&&delta>=0&&delta<=86400000
}
const format=new Intl.DateTimeFormat('es-DO',{timeZone:'America/Santo_Domingo',day:'numeric',month:'short',year:'numeric',hour:'2-digit',minute:'2-digit'})
export function Deadline({order}:{order:Order}){
  const [now,setNow]=useState(Date.now)
  useEffect(()=>{
    if(!order.due_at||['completed','cancelled'].includes(order.status))return
    const delta=Date.parse(order.due_at)-now
    if(delta<0)return
    const timer=setTimeout(()=>setNow(Date.now()),Math.min(2147483647,Math.max(1,delta>86400000?delta-86400000:delta+1)))
    return()=>clearTimeout(timer)
  },[now,order.status,order.due_at])
  if(!order.due_at)return <>Sin compromiso</>
  return <><time dateTime={order.due_at}>{format.format(new Date(order.due_at))}</time>
    {operationalState(order,'late',now)?<small className="nv-past">Atrasada</small>:operationalState(order,'soon',now)?<small>En 24 h</small>:null}</>
}
