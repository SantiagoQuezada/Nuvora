import type {ReactNode} from 'react'
import {FieldError,ManagementForm} from '../../components/ManagementForm'
import {DocumentDialog} from '../billing/BillingDocuments'
import '../billing/billing.css'
import {dateTime,shiftCode} from './cashApi'
import {closureMoney,closureNumber,countNumber,type HistoryRow} from './cashClosureApi'
import {CountTotals} from './CashClosureForm'

const movementLabels:Record<string,string>={collection:'Cobro',advance:'Anticipo',refund:'Devolución',manual_in:'Entrada manual',
  manual_out:'Retiro manual',compensation:'Compensación manual',void:'Anulación de cobro',expense_payment:'Gasto pagado',
  expense_recovery:'Recuperación de gasto',expense_correction:'Corrección de gasto'}
const instant=(value:string)=>dateTime.format(new Date(value))

export function CashClosureDocument({row,close,children,review}:{row:HistoryRow;close:()=>void;children?:ReactNode;review?:(reason:string)=>Promise<void>}){
  const {snapshot,number,resolution,adjustments}=row.detail
  const code=snapshot?closureNumber(number):countNumber(number)
  const format=(value:number)=>closureMoney(value,row.currency)
  const reason=(data:FormData)=>String(data.get('resolution')??'').trim()
  const reviewAction=review&&<details className="cash-close-review-action"><summary>Revisar diferencia</summary>
    <ManagementForm validate={(data):Record<string,string>=>reason(data).length<3?{resolution:'Escribe el motivo y la resolución de la diferencia.'}:{}}
      confirm={{title:'Autorizar diferencia',message:'La revisión quedará registrada junto con el arqueo original.',action:'Autorizar',tone:'advance'}}
      save={data=>review(reason(data))}>{errors=><>
      <label>Resolución administrativa<textarea name="resolution" maxLength={500} aria-invalid={!!errors.resolution}
        aria-describedby={errors.resolution?'cash-review-error':undefined}/><FieldError id="cash-review-error" message={errors.resolution}/></label>
      <button className="primary" data-action="advance">Autorizar diferencia</button>
    </>}</ManagementForm>
  </details>
  return <DocumentDialog title={(snapshot?'Cierre definitivo ':'Arqueo ')+code} close={close} actions={reviewAction}>
    <article className="bill-document cash-close-document">
      <header className="bill-doc-head">
        <div className="bill-doc-issuer"><div><strong>{row.register}</strong><p>{row.branch} · {row.currency}</p></div></div>
        <div className="bill-doc-identification"><strong>{code}</strong><p>{shiftCode(row.shift_number)} · {instant(row.occurred_at)}</p></div>
      </header>
      <p><strong>Responsable</strong> {row.responsible_name}</p>
      {snapshot?<>
        <dl className="cash-close-doc-meta">
          <div><dt>Apertura</dt><dd>{instant(snapshot.opened_at)}</dd></div>
          <div><dt>Fondo inicial</dt><dd>{format(snapshot.opening_fund)}</dd></div>
          <div><dt>Solicitado por</dt><dd>{snapshot.requester} · {instant(snapshot.requested_at)}</dd></div>
          <div><dt>Conteo realizado por</dt><dd>{snapshot.counter}</dd></div>
          <div><dt>Confirmado por</dt><dd>{snapshot.supervisor}</dd></div>
        </dl>
        <CountTotals {...snapshot} currency={row.currency}/>
        {snapshot.count_source==='supervised_total'&&<p className="cash-close-prose"><strong>Conteo supervisado en moneda histórica</strong> {snapshot.count_justification}</p>}
        {resolution&&<p className="cash-close-prose"><strong>Resolución administrativa</strong> {resolution}</p>}
        {snapshot.movements.length>0&&<table className="bill-receipt-allocations">
          <caption>Movimientos incluidos en el corte</caption>
          <thead><tr><th scope="col">Operación</th><th scope="col">Medio</th><th scope="col">Importe</th></tr></thead>
          <tbody>{snapshot.movements.map((item,index)=><tr key={index}><td>{movementLabels[item.kind]??item.kind}</td>
            <td>{item.method_name??item.method_code}</td><td>{format(item.direction*item.amount)}</td></tr>)}</tbody>
        </table>}
        {!!adjustments?.length&&<section className="cash-close-adjustments">
          <h4>Correcciones administrativas posteriores</h4><p>Registradas después del corte, sin efecto sobre sus saldos.</p>
          {adjustments.map(item=><div key={item.id} className="cash-close-prose">
            <strong>{item.payment?'Anulación de cobro':'Corrección de gasto'} · {format(item.amount)}</strong>
            <p>{item.method} · {item.actor} · {instant(item.date)}</p><p>{item.reason}</p>
            <p className="cash-close-reference">Movimiento de origen {item.origin}</p>
          </div>)}
        </section>}
      </>:<>
        <p><strong>Conteo realizado por</strong> {row.detail.actor_name}</p>
        {row.detail.request_id&&<p>Arqueo final {row.detail.close_status==='cancelled'?'· Solicitud cancelada':''}</p>}
        {children}
        {row.detail.review?<p className="cash-close-prose"><strong>Revisión de {row.detail.review.supervisor} · {instant(row.detail.review.date)}</strong> {row.detail.review.resolution}</p>:
          !row.detail.request_id&&row.difference!==0&&<p>Pendiente de revisión administrativa.</p>}
        {row.detail.denominations&&Object.keys(row.detail.denominations).length===0&&<p>Conteo por total físico supervisado.</p>}
        {!!Object.keys(row.detail.denominations??{}).length&&<table className="bill-receipt-allocations">
          <caption>Denominaciones contadas</caption><thead><tr><th scope="col">Denominación</th><th scope="col">Cantidad</th></tr></thead>
          <tbody>{Object.entries(row.detail.denominations??{}).sort(([a],[b])=>Number(b)-Number(a)).map(([key,quantity])=>
            <tr key={key}><td>{format(Number(key))}</td><td>{quantity}</td></tr>)}</tbody>
        </table>}
        {row.detail.notes&&<p className="cash-close-prose"><strong>Observaciones</strong> {row.detail.notes}</p>}
        {row.detail.justification&&<p className="cash-close-prose"><strong>Justificación</strong> {row.detail.justification}</p>}
      </>}
    </article>
  </DocumentDialog>
}
