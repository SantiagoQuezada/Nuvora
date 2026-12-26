import {Skeleton} from '../../components/Loading'
import {useEffect,useState} from 'react'
import {money} from '../../lib/formatting'
import type {Laundry} from '../../lib/models'
import {billingOverview,type BillingTotals} from './billingApi'
import {invoiceBusinessDay} from './InvoiceTerms'

type Period={from:string;to:string}
const dayMs=86400000
const columns=['Fecha','Moneda','Facturado','Notas de crédito','Facturación neta','Cobros','Anulaciones','Devoluciones','Cobros netos','Cantidad de cobros']
const period=(days:number):Period=>({from:invoiceBusinessDay(1-days),to:invoiceBusinessDay()})
const dayNumber=(day:string)=>Date.parse(day+'T00:00:00Z')/dayMs
const cashValues=(r:BillingTotals)=>[r.billed,r.credited,r.billed-r.credited,r.received,r.voided,r.refunded,
  (Math.round(r.received*100)-Math.round(r.voided*100)-Math.round(r.refunded*100))/100]

function exportCsv(rows:BillingTotals[],range:Period){
  const cell=(value:string|number)=>{
    if(typeof value==='number')return String(value)
    const safe=/^[\s\uFEFF]*[=+\-@]|^[\t\r\n]/.test(value)?"'"+value:value
    return '"'+safe.replace(/"/g,'""')+'"'
  }
  const lines=[columns,...rows.map(row=>[row.day??'',row.currency,...cashValues(row),row.payments])]
  const href=URL.createObjectURL(new Blob(['\uFEFF',lines.map(row=>row.map(cell).join(',')).join('\r\n')],{type:'text/csv;charset=utf-8'}))
  const link=document.createElement('a')
  link.href=href
  link.download='nuvora-reporte-'+range.from+'-'+range.to+'.csv'
  link.click()
  setTimeout(()=>URL.revokeObjectURL(href),0)
}

function ActivityChart({rows,range}:{rows:BillingTotals[];range:Period}){
  const currencies=Array.from(new Set(rows.map(row=>row.currency)))
  const days=Array.from({length:dayNumber(range.to)-dayNumber(range.from)+1},(_,index)=>
    new Date((dayNumber(range.from)+index)*dayMs).toISOString().slice(0,10))
  return <div className="billing-report-charts">{currencies.map(currency=>{
    const lookup=new Map(rows.filter(row=>row.currency===currency).map(row=>[row.day,row]))
    const height=Math.max(1,...Array.from(lookup.values(),row=>Math.max(row.billed,row.received)))
    return <figure key={currency} className="billing-report-chart">
      <figcaption><strong>Actividad diaria · {currency}</strong><span>Facturado y cobrado antes de ajustes</span></figcaption>
      <div className="billing-report-scroll">
        <div className="billing-report-bars" style={{minWidth:Math.max(300,days.length*25)}}>
          {days.map(day=>{
            const row=lookup.get(day)
            const billed=row?.billed??0,received=row?.received??0
            const label=day+' · Facturado '+money(billed,currency)+' · Cobrado '+money(received,currency)
            return <div className="billing-report-day" key={day} title={label}>
              <div aria-hidden="true"><i style={{height:(billed/height*100)+'%'}}/><i style={{height:(received/height*100)+'%'}}/></div>
              <span aria-hidden="true">{day.slice(8)}</span><span className="sr-only">{label}</span>
            </div>
          })}
        </div>
      </div>
    </figure>
  })}</div>
}

export function BillingReport({laundry,branch,branchName}:{laundry:Laundry;branch?:string;branchName?:string}){
  const [range,setRange]=useState<Period>(()=>period(7))
  const [report,setReport]=useState<{key:string;rows:BillingTotals[];error:boolean}>()
  const {from,to}=range
  const span=dayNumber(to)-dayNumber(from)
  const valid=Number.isFinite(span)&&span>=0&&span<=366
  const key=[laundry.id,branch,from,to].join(':')
  useEffect(()=>{
    if(!valid)return
    let active=true
    billingOverview(laundry.id,branch,{from,to}).then(data=>{
      if(active)setReport({key,rows:data.rows??[],error:false})
    }).catch(()=>{if(active)setReport({key,rows:[],error:true})})
    return ()=>{active=false}
  },[laundry.id,branch,from,to,key,valid])
  const rows=report?.key===key?report.rows:undefined
  return <section className="panel bill-page">
    <header className="billing-results-header"><div><h2>Facturación y cobros</h2><p>{branchName??(branch?'Sucursal seleccionada':'Sucursales autorizadas')} · Santo Domingo</p></div>
      <button className="secondary workspace-secondary" disabled={!valid||!rows?.length} onClick={()=>rows&&exportCsv(rows,range)}>Descargar CSV</button>
    </header>
    <fieldset className="billing-sales-filters"><legend>Período de movimientos</legend>
      <label>Desde<input type="date" value={from} max={to||undefined} onChange={event=>setRange({...range,from:event.target.value})}/></label>
      <label>Hasta<input type="date" value={to} min={from||undefined} aria-invalid={!!from&&!!to&&!valid} onChange={event=>setRange({...range,to:event.target.value})}/></label>
      <button className="secondary" type="button" onClick={()=>setRange(period(7))}>Últimos 7 días</button>
      <button className="secondary" type="button" onClick={()=>setRange(period(30))}>Últimos 30 días</button>
      {!valid&&<p role="alert" className="billing-field-error">Selecciona dos fechas en orden, con un máximo de 366 días entre ellas.</p>}
    </fieldset>
    {valid&&(!rows?<Skeleton kind="chart">Cargando movimientos…</Skeleton>:report?.error?<p role="alert">No se pudieron cargar los movimientos.</p>:!rows.length?<p>Sin movimientos en este período.</p>:<>
      <ActivityChart rows={rows} range={range}/>
      <div className="overflow-x-auto"><table><thead><tr>{columns.map(column=><th scope="col" key={column}>{column}</th>)}</tr></thead><tbody>
        {rows.map(row=><tr key={row.day+row.currency}><td>{row.day}</td><td>{row.currency}</td>
          {cashValues(row).map((amount,index)=><td key={index}>{money(amount,row.currency)}</td>)}<td>{row.payments}</td></tr>)}
      </tbody></table></div>
    </>)}
  </section>
}
