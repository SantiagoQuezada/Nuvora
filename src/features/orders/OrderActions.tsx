import {OrderLabels} from './OrderLabels'
import {useEffect,useRef} from 'react'
import {ClipboardList,X} from 'lucide-react'
import {financialLabels,orderLabel,type OrderFinance} from './orderFinance'
import type {FinancialSummary,Order} from '../../lib/models'
import {money} from '../../lib/formatting'
export function OrderActions({order,currency,onClose,cancel,edit,payment,financeMode,openInvoice,openPayments,openCollection}:{order:Order;payment?:FinancialSummary;financeMode:OrderFinance['kind'];openInvoice?:()=>void;openPayments?:()=>void;openCollection?:()=>void;currency:string;onClose:()=>void;edit?:()=>void;cancel?:()=>void}){
  const dialog=useRef<HTMLDialogElement>(null)
  useEffect(()=>{dialog.current?.showModal()},[])
  return <dialog ref={dialog} className="order-editor payment-dialog" aria-label="Detalle de la orden" onCancel={e=>{e.preventDefault();onClose()}}>
    <header><h2><ClipboardList size={16}/> Detalle de la orden</h2><button aria-label="Cerrar" onClick={onClose}><X size={18}/></button></header>
    <div className="payment-body"><strong>{orderLabel(order)}</strong>
      {order.reference&&<OrderLabels order={order}/>}
      {!order.reference&&order.order_items?.map(item=><p key={item.position}>{item.article&&item.article+' · '}{item.service_name} × {item.quantity} {item.unit}</p>)}
      <p>Total · {money(order.total,currency)}</p>{payment?<section className="order-financial-detail">
        <h3>{financialLabels[payment.financial_status]}</h3>
        <p>{payment.invoice_number??(payment.document_status==='draft'?'Borrador de factura':'Sin factura emitida')}</p>
        <dl>
          <div><dt>Total provisional</dt><dd>{money(payment.provisional,payment.currency)}</dd></div>
          {payment.document_status==='issued'&&<>
            <div><dt>Importe facturado</dt><dd>{money(payment.invoice_total??0,payment.currency)}</dd></div>
            <div><dt>Descuentos</dt><dd>{money(payment.discount,payment.currency)}</dd></div>
            <div><dt>Impuestos</dt><dd>{money(payment.tax,payment.currency)}</dd></div>
            <div><dt>Notas de crédito</dt><dd>{money(payment.credits,payment.currency)}</dd></div>
            <div><dt>Aplicado a la factura</dt><dd>{money(payment.applied,payment.currency)}</dd></div>
          </>}
          <div><dt>Cobros netos</dt><dd>{money(payment.received,payment.currency)}</dd></div>
          {payment.available!==0&&<div><dt>Fondos sin aplicar</dt><dd>{money(payment.available,payment.currency)}</dd></div>}
          {payment.balance!=null&&<div><dt>Saldo</dt><dd>{money(payment.balance,payment.currency)}</dd></div>}
        </dl>
        {(openInvoice||openPayments||openCollection)&&<div className="row-actions">
          {openInvoice&&<button className="secondary" onClick={openInvoice}>{payment.document_status==='issued'?'Ver factura':payment.document_status==='draft'?'Continuar factura':'Facturar'}</button>}
          {openCollection&&<button className="secondary" onClick={openCollection}>Ir a Ventas</button>}
          {openPayments&&<button className="secondary" onClick={openPayments}>Ver cobros</button>}
        </div>}
        {payment.lock_reason&&<p>{payment.lock_reason}</p>}
        {payment.document_status==='draft'&&payment.can_edit&&<p>Al editar esta orden se descartará el borrador actual.</p>}
      </section>:<p>{financeMode==='legacy'?(order.paid_at?'Pagado':'Pendiente de pago'):'Saldo sin verificar'}</p>}
      {order.notes&&<p>{order.notes}</p>}{edit&&<button data-action="edit" className="primary" onClick={edit}>Editar orden</button>}{cancel&&<button data-action="delete" className="cancel-order" onClick={cancel}>Cancelar orden</button>}</div>
  </dialog>
}
