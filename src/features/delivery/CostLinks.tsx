import {useState} from 'react'
import {useConfirmation} from '../../components/useConfirmation'
import {useActionSuccess} from '../../components/ActionFeedback'
import type {Scope} from './agenda'
import {commerce,useCommerce,money,dateLabel} from './commerce'
import {Pages} from './Pages'
type Cost={id:string;number:string;concept:string;spent_on:string;amount:number;outflow:number;linked:boolean;state:string}
export function CostLinks({scope}:{scope:Scope}){
 const [filter,set]=useState({q:'',from:'',to:'',linked:true})
 const [page,go]=useState(0)
 const [busy,wait]=useState(false)
 const [issue,warn]=useState('')
 const {ask,confirmation}=useConfirmation()
 const notify=useActionSuccess()
 const {data,error,refresh}=useCommerce<Cost[]>(scope,'costs',filter,page)
 const patch=(next:Partial<typeof filter>)=>{go(0);set({...filter,...next})}
 async function link(row:Cost){
  wait(true);warn('')
  try{
   if(!await ask({title:'Clasificación del gasto',message:row.concept+' · '+money(row.amount)+' · El documento y la Caja permanecerán intactos.',action:row.linked?'Quitar etiqueta':'Asociar a Delivery'}))return
   await commerce(scope,'link_cost',{id:row.id,active:!row.linked})
   notify('Clasificación actualizada.');refresh()
  }catch(e){warn(e instanceof Error?e.message:'Revisa la clasificación.')}finally{wait(false)}
 }
 return <section className="dv-stack">
 <div className="dv-pricebox"><b>Gastos registrados en esta sucursal</b><small>Selecciona documentos existentes. Los pagos, recuperaciones y ajustes siguen en Gastos y Caja.</small>
 <div className="dv-filters"><label>Concepto o número<input type="search" value={filter.q} onChange={e=>patch({q:e.target.value})}/></label>
 <label>Desde<input type="date" value={filter.from} onChange={e=>patch({from:e.target.value})}/></label><label>Hasta<input type="date" value={filter.to} onChange={e=>patch({to:e.target.value})}/></label>
 <button aria-pressed={filter.linked} onClick={()=>patch({linked:!filter.linked})}>{filter.linked?'Explorar gastos':'Ver solo vinculados'}</button></div></div>
 {issue&&<p role="alert">{issue}</p>}
 {error?<button onClick={refresh}>{error} · Reintentar</button>:!data?<p role="status">Consultando gastos…</p>:<>
 {!data.length&&<p>No hay documentos para esta selección.</p>}
 {data.slice(0,20).map(row=><article className="dv-card" key={row.id}>
 <div className="dv-top"><b>{row.number} · {row.concept}</b><small>{dateLabel(row.spent_on)}</small></div>
 <div className="dv-top"><p>Registrado · {money(row.amount)} <small>Desembolso neto · {money(row.outflow)}</small></p>
 <button onClick={()=>void link(row)} disabled={busy}>{row.linked?'Quitar etiqueta':'Asociar a Delivery'}</button></div>
 </article>)}
 <Pages set={go} page={page} more={data.length>20}/></>}
 {confirmation}
 </section>
}
