import {useCommerce,money,dateLabel,type Charge} from './commerce'
import type {Scope} from './agenda'

export function ChargeDetails({scope,run}:{scope:Scope;run:string}){
 const {data,error,refresh}=useCommerce<Record<string,Charge>>(scope,'charges',{ids:[run]})
 if(error)return <button onClick={refresh}>Reintentar desglose</button>
 if(!data)return <small>Consultando cargos…</small>
 const c=data[run]
 if(!c)return <small>Sin tarifa documentada. No se asignó un precio histórico.</small>
 const issued=c.invoiced!=null
 return <section className="dv-pricebox">
 <strong>{c.label}</strong><small>{c.concept} · {dateLabel(c.day)}</small>
 <dl className="dv-balance">
 <div><dt>Programado</dt><dd>{money(c.programmed)}</dd></div>
 <div><dt>Facturado</dt><dd>{money(c.invoiced)}</dd></div>
 <div><dt>Bonificación</dt><dd>{money(c.discount)}</dd></div>
 <div><dt>Impuestos de la línea</dt><dd>{money(c.tax)}</dd></div>
 <div><dt>Notas de crédito</dt><dd>{money(c.credit)}</dd></div>
 <div><dt>Cobro atribuible</dt><dd>{issued&&c.settled==null?'Sin distribuir':money(c.settled)}</dd></div>
 </dl>
 <small>{c.reason||''} {c.state==='cancelled'?'Programación anulada antes de facturar.':c.state==='voided'?'Factura anulada · '+money(c.gross):c.state==='draft'?'En borrador.':!issued?'Pendiente de facturar.':''}</small>
 {issued&&<><strong>Factura {c.invoice}</strong>
 <p>Cobros y anticipos aplicados al documento · {money(c.bill_paid)}<br/>Saldo de la factura · {money(c.bill_remaining)}</p>
 {c.settled==null&&<small>El abono parcial corresponde a la factura completa. Aún no se atribuye a un servicio específico.</small>}</>}
 </section>
}
