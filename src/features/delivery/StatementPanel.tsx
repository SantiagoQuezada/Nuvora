import {useState} from 'react'
import {modes,type Scope,type Mode} from './agenda'
import {dateLabel,money,useCommerce,type Charge} from './commerce'
import {Pages} from './Pages'

type Totals={count:number;programmed:number;invoiced:number;discount:number;tax:number;credited:number;cancelled:number;settled:number;unpaid:number;partial:number}
type Statement={totals:Totals;documents:{count:number;paid:number;balance:number};rows:{id:string;order:string;mode:Mode;at:string;name:string}[];charges:Record<string,Charge>}
const stageNames:Record<string,string>={issued:'Facturado',draft:'Borrador',cancelled:'Cancelado',voided:'Anulado',scheduled:'Programado'}
export function StatementPanel({scope}:{scope:Scope}){
 const initial={from:'',to:'',q:'',mode:''}
 const [criteria,update]=useState(initial)
 const [page,go]=useState(0)
 const invalid=Boolean(criteria.from&&criteria.to&&criteria.from>criteria.to)
 const {data,error,refresh}=useCommerce<Statement>(scope,'statement',criteria,page,!invalid)
 const totals=data?.totals
 const set=(changes:Partial<typeof initial>)=>{go(0);update({...criteria,...changes})}
 return <section className="dv-stack">
 <h3>Importes de Delivery</h3>
 <small>Servicios por día de programación. Los saldos se consultan al momento. Los históricos sin tarifa no se valorizan.</small>
 <div className="dv-filters">
 <label>Zona u orden<input type="search" maxLength={100} value={criteria.q} onChange={e=>set({q:e.target.value})}/></label>
 <label>Tipo<select value={criteria.mode} onChange={e=>set({mode:e.target.value})}><option value="">Todos</option>{Object.entries(modes).map(([v,label])=><option key={v} value={v}>{label}</option>)}</select></label>
 <label>Desde<input type="date" value={criteria.from} onChange={e=>set({from:e.target.value})}/></label>
 <label>Hasta<input type="date" value={criteria.to} onChange={e=>set({to:e.target.value})}/></label>
 <button onClick={()=>set(initial)}>Limpiar</button>
 </div>
 {invalid?<p role="alert">Rango de fechas incorrecto.</p>:error?<button onClick={refresh}>{error} · Reintentar</button>:!totals||!data?<p role="status">Consultando importes…</p>:<>
 <section className="dv-pricebox"><b>{totals.count} servicios con tarifa</b>
 <div className="dv-balance">{Object.entries({programmed:'Programado vigente',invoiced:'Facturado',cancelled:'Programación anulada',credited:'Notas de crédito',settled:'Líneas liquidadas',unpaid:'Líneas sin pago',partial:'Líneas con abono sin distribuir',discount:'Descuentos',tax:'Impuestos'}).map(([k,v])=><dl key={k}><dt>{v}</dt><dd>{money(totals[k as keyof Totals])}</dd></dl>)}</div>
 <small>{data.documents.count} facturas vinculadas · Cobros y anticipos aplicados {money(data.documents.paid)} · Saldo del documento {money(data.documents.balance)}. Estos dos importes incluyen lavandería y se cuentan una sola vez por documento.</small></section>
 <div className="dv-grid">{data.rows.map(x=>{const c=data.charges[x.id]
 return <article className="dv-card" key={x.id}><strong>{x.order} · {x.name}</strong>
 <small>{modes[x.mode]} · {dateLabel(x.at)} · {stageNames[c.state]}</small>
 <div>Programado · {money(c.programmed)}<br/>Facturado · {money(c.invoiced)}<br/>Crédito · {money(c.credit)}</div>
 {c.invoice&&<small>{c.invoice} · Saldo de la factura {money(c.bill_remaining)}</small>}</article>})}</div>
 <Pages page={page} set={go} more={(page+1)*20<totals.count}/>
 </>}
 </section>
}
