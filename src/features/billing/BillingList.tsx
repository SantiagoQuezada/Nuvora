import {ArrowLeft,ArrowRight,ClipboardList,CreditCard,FileText,Receipt,Search,Wallet} from 'lucide-react'
import {financialLabels} from '../orders/orderFinance'
import {money} from '../../lib/formatting'
import type {BillingOrder} from './billingApi'

export const billingTabs=[
  {key:'pending',label:'Por cobrar',icon:Receipt,search:'Cliente, orden o factura',empty:'No hay facturas por cobrar.'},
  {key:'advances',label:'Anticipos',icon:Wallet,search:'Cliente o número de orden',empty:'No hay órdenes pendientes de anticipo.'},
  {key:'unbilled',label:'Por facturar',icon:ClipboardList,search:'Cliente o número de orden',empty:'No hay órdenes por facturar.'},
  {key:'drafts',label:'Borradores',icon:FileText,search:'Cliente o número de orden',empty:'No hay borradores.'},
  {key:'issued',label:'Emitidas',icon:Receipt,search:'Cliente, orden o factura',empty:'No hay facturas emitidas.'},
  {key:'credit_notes',label:'Notas de crédito',icon:FileText,search:'Cliente o número de nota',empty:'No hay notas de crédito.'},
  {key:'refund_documents',label:'Devoluciones',icon:Receipt,search:'Cliente o número de comprobante',empty:'No hay devoluciones registradas.'},
  {key:'history',label:'Historial de cobros',icon:Receipt,search:'Cliente o número de recibo',empty:'Aún no hay cobros registrados.'},
  {key:'funds',label:'Fondos disponibles',icon:Wallet,search:'Cliente o número de recibo',empty:'No hay fondos sin aplicar en esta sucursal.'},
] as const

export function BillingToolbar({sales,onSales}:{sales:boolean;onSales?:()=>void}){
  const Icon=sales?CreditCard:FileText
  return <header className="billing-heading">
    <div className="billing-heading-copy"><span className="billing-icon"><Icon size={22}/></span><div>
      <h2>{sales?'Ventas y cobros':'Facturación interna'}</h2>
      <p>{sales?'Registra anticipos y pagos. Consulta sus recibos.':'Prepara, emite y consulta tus facturas internas.'}</p>
    </div></div>
    {!sales&&onSales&&<button className="secondary" onClick={onSales}><Wallet size={16}/> Cuentas por cobrar</button>}
  </header>
}

export function BillingSearch({label,value,onChange}:{label:string;value:string;onChange:(value:string)=>void}){
  return <div className="billing-search-row">
    <div className="billing-search"><Search size={17} aria-hidden="true"/>
      <input aria-label="Buscar" type="search" maxLength={100} value={value} placeholder={label} onChange={e=>onChange(e.target.value)}/>
    </div>
    {value&&<button className="secondary" onClick={()=>onChange('')}>Limpiar búsqueda</button>}
  </div>
}

export function BillingPager({page,hasMore,loading,change}:{page:number;hasMore:boolean;loading:boolean;change:(page:number)=>void}){
  if(!page&&!hasMore)return null
  return <footer className="billing-pager" aria-label="Páginas de resultados">
    <button aria-label="Anterior" className="secondary" disabled={!page||loading} onClick={()=>change(page-1)}><ArrowLeft size={16}/></button>
    <span>Página {page+1}</span>
    <button aria-label="Siguiente" className="secondary" disabled={!hasMore||loading} onClick={()=>change(page+1)}><ArrowRight size={16}/></button>
  </footer>
}

const orderStates={
  none:{label:'Sin factura',tone:'neutral'},draft:{label:'Borrador',tone:'amber'},
  paid:{label:'Saldada',tone:'green'},partial:{label:'Pago parcial',tone:'blue'},pending:{label:'Por cobrar',tone:'amber'},
} as const

export function OrderBalance({order,currency}:{order:BillingOrder;currency:string}){
  const state=order.status==='issued'?(order.balance<=0?'paid':order.balance<(order.invoice_total??order.provisional)?'partial':'pending')
    :order.status==='draft'?'draft':'none'
  return <div className="billing-cell billing-amount" data-label="Total y saldo">
    <strong>{money(order.invoice_total??order.provisional,currency)}</strong>
    {order.status==='issued'&&order.financial&&<>
      {order.financial.credits>0&&<small>Crédito {money(order.financial.credits,currency)} · Neto {money((Math.round((order.invoice_total??0)*100)-Math.round(order.financial.credits*100))/100,currency)}</small>}
      <small>Pagado y aplicado {money(order.financial.applied,currency)}</small>
    </>}
    {order.status!=='issued'&&<small>Total provisional · Anticipos {money(order.received,currency)}</small>}
    <span>Saldo {money(order.balance,currency)}</span>
    <span className="billing-badge" data-tone={orderStates[state].tone}>{order.financial?financialLabels[order.financial.financial_status]:orderStates[state].label}</span>
  </div>
}
