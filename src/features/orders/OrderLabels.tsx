import {useState} from 'react'
import {createPortal} from 'react-dom'
import {Printer,Tag} from 'lucide-react'
import type {Order} from '../../lib/models'
import {ticketBars} from './ticketCode'
import {fields} from './ReceiptFields'
import './order-labels.css'

const states={received:'Recibida',washing:'En proceso',ready:'Lista para entrega',completed:'Entregada',cancelled:'Cancelada'}
const time=new Intl.DateTimeFormat('es-DO',{dateStyle:'medium',timeStyle:'short',timeZone:'America/Santo_Domingo'})
function Label({code,title}:{code:string;title:string}){
  const bars=ticketBars(code)
  return <section className="nv-tag">
    <strong>Nuvora · {title}</strong>
    <svg viewBox={'0 0 '+bars.width+' 32'} role="img" aria-label={'Código de barras '+code} preserveAspectRatio="none">
      <path fill="black" d={bars.path}/>
    </svg>
    <code>{code}</code>
  </section>
}

export function OrderLabels({order}:{order:Order}){
  const [format,setFormat]=useState('sheet')
  const [checked,choose]=useState<string[]>([])
  const entries=(order.order_items??[]).flatMap(item=>item.receipt_code?[{code:item.receipt_code,title:(item.intake?.mode==='individual'?'Prenda ':'Lote ')+item.position,description:item.article||item.service_name}]:[])
  if(order.reference)entries.unshift({code:order.reference,title:'Orden',description:'Identificador general'})
  const chosen=entries.filter(item=>checked.includes(item.code))
  const latest=order.steps?.at(-1)
  return <div className="nv-tracking">
    <div className="nv-reception-state"><strong>{states[order.status]}</strong> · {order.priority==='urgent'?'Urgente':'Normal'}
      <p>{order.branchName} · Recepción {time.format(new Date(order.created_at))}</p>
      <p>Compromiso · {order.due_at?time.format(new Date(order.due_at)):'Sin fecha registrada'}</p>
      {latest&&<p>Último cambio · {time.format(new Date(latest.at))}</p>}
    </div>
    {entries.length>0&&<details><summary><Tag size={15}/> Etiquetas y códigos ({entries.length})</summary>
      <p>Identificación interna. Escanea el código en Buscar órdenes con un lector ITF de 18 dígitos.</p>
      <div className="nv-tag-tools">
        <label>Formato<select value={format} onChange={e=>setFormat(e.target.value)}>
          <option value="sheet">A4 · 2 columnas</option><option value="roll">Rollo 80 × 40 mm</option><option value="small">Rollo 58 × 40 mm</option>
        </select></label>
        <button type="button" className="secondary" onClick={()=>choose(chosen.length===entries.length?[]:entries.map(i=>i.code))}>{chosen.length===entries.length?'Quitar selección':'Seleccionar todas'}</button>
      </div>
      <div className="nv-tag-grid">{entries.map(item=><label key={item.code}>
        <span><input type="checkbox" checked={checked.includes(item.code)} onChange={e=>choose(e.target.checked?[...checked,item.code]:checked.filter(k=>k!==item.code))}/> {item.description}</span>
        <Label {...item}/>
      </label>)}</div>
      <button type="button" className="primary" disabled={!chosen.length} onClick={()=>window.print()}><Printer size={16}/> Imprimir etiquetas ({chosen.length})</button>
      {chosen.length>0&&createPortal(<div className="nv-tag-print" data-format={format}>
        <style media="print">{'@page{size:'+({sheet:'A4',roll:'80mm 40mm',small:'58mm 40mm'}[format])+';margin:'+(format==='sheet'?'10mm':'2mm')+'}'}</style>
        {chosen.map(i=><Label key={i.code} {...i}/>)}
      </div>,document.body)}
    </details>}
    <details><summary>Cronología de la orden</summary>
      <ol>{!order.steps?.some(s=>s.action==='received')&&<li>Recepción registrada · {time.format(new Date(order.created_at))} · Sin responsable documentado</li>}
        {order.steps?.map((s,i)=><li key={s.at+i}><strong>{s.action==='edited'?'Orden corregida':s.previous?states[s.previous]+' → '+states[s.state]:states[s.state]}</strong>
          <p>{time.format(new Date(s.at))} · {s.responsible||'Sin responsable registrado'}</p></li>)}
      </ol>
    </details>
    {order.order_items?.map(item=><article key={item.position}>
      <strong>{item.position}. {item.article||item.service_name}</strong>
      <p>{item.service_name} · {item.quantity} {item.unit} · {item.intake?.mode==='individual'?'Individual':'Por renglón'}</p>
      {Object.entries(fields).map(([field,label])=>{
        const value=item.intake?.[field as keyof typeof fields]
        return value?<p key={field}><b>{label}</b> · {value}</p>:null
      })}
    </article>)}
  </div>
}
