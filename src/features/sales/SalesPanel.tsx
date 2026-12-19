import { useEffect, useState } from 'react'
import { Empty } from '../../components/Actions'
import type { Laundry, Sales } from '../../lib/models'
import {localDay, money} from '../../lib/formatting'
import {client, result} from '../../lib/supabase'

export function SalesPanel({laundry,branchId}:{laundry:Laundry;branchId?:string}) {
  const [days, setDays] = useState(7)
  const [sales, setSales] = useState<Sales[]>([])
  const [error, setError] = useState('')
  const [loading, setLoading] = useState(true)
  useEffect(() => {
    let active = true
    setSales([])
    setLoading(true)
    setError('')
    const end = new Date()
    const start = new Date(end)
    start.setDate(end.getDate() - days + 1)
    const timezone = Intl.DateTimeFormat().resolvedOptions().timeZone
    result(client().rpc(branchId?'branch_daily_sales':'daily_sales',{...(branchId?{p_branch:branchId}:{}), p_laundry: laundry.id, p_from: localDay(start), p_to: localDay(end), p_timezone: timezone }))
      .then((data: Sales[] | null) => {
        if (!active) return
        const indexed = new Map((data ?? []).map(row => [row.day,row]))
        setSales(Array.from({ length: days }, (_, offset) => {
          const date = new Date(start)
          date.setDate(start.getDate() + offset)
          const day = localDay(date)
          return indexed.get(day) ?? { day, sales: 0, payments: 0 }
        }))
      })
      .catch((failure: Error) => { if (active) setError(failure.message) })
      .finally(() => { if (active) setLoading(false) })
    return () => { active = false }
  }, [laundry.id,branchId,days])
  const max = Math.max(1,...sales.map(row => Number(row.sales)))
  const total = sales.reduce((value,row) => value + Number(row.sales),0)
  return <section className="panel">
    <div className="heading-row"><div><h2>Ventas cobradas</h2><p className="muted">Importes por fecha de cobro</p></div>
      <label>Período<select value={days} onChange={event => { setLoading(true); setError(''); setDays(Number(event.target.value)) }}>
        <option value={7}>Últimos 7 días</option><option value={30}>Últimos 30 días</option>
      </select></label>
    </div>
    {error ? <p role="alert" className="error">{error}</p> : loading ? <Empty>Cargando ventas…</Empty> : <>
      <div className="stats"><div><span>Ingresos</span><strong>{money(total,laundry.currency)}</strong></div>
        <div><span>Cobros</span><strong>{sales.reduce((value,row) => value + Number(row.payments),0)}</strong></div></div>
      <div className="bars" aria-hidden="true">{sales.map(row => <div key={row.day} className="bar-column"
        title={row.day + ' · ' + money(row.sales,laundry.currency)}><div className="bar" style={{ height: Math.max(1, Number(row.sales)/max*100) + '%' }} /></div>)}</div>
      <div className="heading-row muted"><span>{sales[0]?.day}</span><span>{sales.at(-1)?.day}</span></div>
      <details><summary>Ver tabla de ventas</summary><table><thead><tr><th>Fecha</th><th>Ingresos</th><th>Cobros</th></tr></thead>
        <tbody>{sales.map(row => <tr key={row.day}><td>{row.day}</td><td>{money(row.sales,laundry.currency)}</td><td>{row.payments}</td></tr>)}</tbody>
      </table></details>
    </>}
  </section>
}
