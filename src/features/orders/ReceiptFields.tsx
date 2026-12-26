import {useEffect,useState} from 'react'
import type {Intake,Service} from '../../lib/models'

const dayFormat=new Intl.DateTimeFormat('sv-SE',{year:'numeric',month:'2-digit',day:'2-digit',timeZone:'America/Santo_Domingo'})
export const dominicanDay=(date:Date)=>dayFormat.format(date)
export const fields={color:'Color',traits:'Características',condition:'Condición al recibir',stains:'Manchas',damage:'Daños previos',accessories:'Accesorios',instructions:'Instrucciones especiales'}
export const individual=(s:Pick<Service,'unit'|'quantity_precision'>)=>!s.quantity_precision&&['pieza','piezas','prenda','unidad','ud'].includes(s.unit.toLowerCase())
export function ReceiptFields({index,line,change}:{index:number;line:{intake?:Intake;service:Service;quantity:string};change:(next:Intake)=>void}){
  const meta=line.intake??{}
  const piece=individual(line.service)
  return <details className="nv-reception">
    <summary>Recepción · {meta.mode==='individual'?'Prenda individual':piece?'Prenda o grupo':'Lote por '+line.service.unit}
      {meta.color&&' · '+meta.color}{(meta.damage||meta.stains)&&' · Revisar condición'}</summary>
    <div>
      {piece&&<label>Identificación<select value={meta.mode??'lot'} onChange={e=>change({...meta,mode:e.target.value==='individual'?'individual':'lot'})}>
        <option value="lot">Una etiqueta para el renglón</option>
        <option value="individual" disabled={Number(line.quantity)!==1}>Individual · 1 prenda</option>
      </select></label>}
      {Object.entries(fields).map(([key,label])=><label key={key}>{label}
        <input aria-label={label+' '+(index+1)} maxLength={key==='color'?50:160} value={meta[key as keyof typeof fields]??''} onChange={e=>change({...meta,[key]:e.target.value})}/>
      </label>)}
    </div>
    <p className="intake-hint">Para identificar prendas por separado, añade una línea por prenda. El precio depende del servicio y su unidad.</p>
  </details>
}
export function PreferenceNote({customer,load}:{customer:string;load:(id:string,signal:AbortSignal)=>Promise<string>}){
  const [value,setValue]=useState<string>()
  const [attempt,retry]=useState(0)
  useEffect(()=>{
    const controller=new AbortController()
    load(customer,controller.signal).then(note=>{if(!controller.signal.aborted)setValue(note)})
      .catch(()=>{if(!controller.signal.aborted)setValue(undefined)})
    return ()=>controller.abort()
  },[customer,load,attempt])
  if(value==='')return null
  return <aside className="nv-preference"><strong>Preferencias de la ficha</strong>
    {value?<p>{value}</p>:<button type="button" className="secondary" onClick={()=>retry(i=>i+1)}>Consultar preferencias</button>}
  </aside>
}
