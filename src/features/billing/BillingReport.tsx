import {useEffect,useState} from 'react'
import {money} from '../../lib/supabase'
import type {Laundry} from '../../lib/models'
import {billingOverview,type BillingTotals} from './billingApi'

function businessPeriod(days:number){
  const today=new Intl.DateTimeFormat('sv-SE',{timeZone:'America/Santo_Domingo',year:'numeric',month:'2-digit',day:'2-digit'}).format(new Date())
  const start=new Date(today+'T00:00:00Z')
  start.setUTCDate(start.getUTCDate()-days+1)
  return {from:start.toISOString().slice(0,10),to:today}
}

export function BillingReport({laundry,branch}:{laundry:Laundry;branch?:string}){
  const [days,setDays]=useState(7)
  const [report,setReport]=useState<{days:number;rows:BillingTotals[];error:boolean}>()
  useEffect(()=>{
    let active=true
    billingOverview(laundry.id,branch,businessPeriod(days)).then(data=>{
      if(active)setReport({days,rows:data.rows??[],error:false})
    }).catch(()=>{if(active)setReport({days,rows:[],error:true})})
    return ()=>{active=false}
  },[laundry.id,branch,days])
  const rows=report?.days===days?report.rows:undefined
  return <section className="panel bill-page"><h2>Facturación y cobros</h2>
    <label>Período<select value={days} onChange={event=>setDays(Number(event.target.value))}><option value={7}>Últimos 7 días</option><option value={30}>Últimos 30 días</option></select></label>
    {!rows?<p role="status">Cargando movimientos…</p>:report?.error?<p role="alert">No se pudieron cargar los movimientos.</p>:!rows.length?<p>Sin movimientos en este período.</p>:
    <div className="overflow-x-auto"><table><thead><tr><th>Fecha</th><th>Facturado</th><th>Notas de crédito</th><th>Facturación neta</th><th>Cobros</th><th>Anulaciones</th><th>Devoluciones</th><th>Cobros netos</th></tr></thead><tbody>
      {rows.map(row=>{
        const format=(value:number)=>money(value,row.currency)
        return <tr key={row.day+row.currency}><td>{row.day}</td><td>{format(row.billed)}</td><td>{format(row.credited)}</td><td>{format(row.billed-row.credited)}</td><td>{format(row.received)}</td><td>{format(row.voided)}</td><td>{format(row.refunded)}</td><td>{format(row.received-row.voided-row.refunded)}</td></tr>
      })}
    </tbody></table></div>}
  </section>
}
