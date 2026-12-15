import {useEffect,useRef,useState} from 'react'
import {X} from 'lucide-react'
import {billingApi,type Invoice,type Receipt} from '../billing/billingApi'
import {CorrectionPaper,DocumentDialog,InvoiceDocument,PaymentReceipt,type CorrectionDocument} from '../billing/BillingDocuments'
import {ExpenseDetails} from '../expenses/ExpenseDialogs'
import {expenseRead,type ExpenseDetail} from '../expenses/expenseApi'
import {CashClosureDocument} from './CashClosureDocument'
import {blankClosureFilters,closureMoney,readClosures,type HistoryRow} from './cashClosureApi'
import {dateTime,shiftCode} from './cashApi'
import type {Evidence} from './cashReconciliationApi'

export const outcomes={matched:'Conciliado',difference:'Discrepancia',historical:'Histórico sin verificar'}
export const reconciliationKinds:Record<string,string>={collection:'Cobro',advance:'Anticipo recibido',allocation:'Aplicación de fondos',
  refund:'Devolución real',payment_void:'Anulación de cobro',void:'Anulación de cobro',expense_payment:'Desembolso',expense_correction:'Corrección de gasto',
  expense_recovery:'Recuperación real de gasto',expense_historical:'Gasto histórico',manual_in:'Entrada manual',manual_out:'Retiro manual',
  compensation:'Compensación',count:'Arqueo',closure:'Cierre definitivo',post_close:'Corrección posterior al cierre',orphan_movement:'Movimiento con origen inconsistente'}
const issues:Record<string,string>={movement_match:'El movimiento falta, está duplicado o difiere de su origen.',
  missing_receipt:'Falta el recibo del cobro.',component_total:'Los componentes no suman el importe del cobro.',over_original:'El total aplicado o revertido supera el importe disponible.',
  count_ledger:'El efectivo esperado del arqueo difiere del libro en su revisión.',count_total:'El efectivo contado difiere de las denominaciones.',
  activation_unknown:'Falta la fecha de activación para verificar si esta operación es anterior a Caja.',
  invalid_origin:'No se pudo verificar el origen de este movimiento.',before_integration:'El registro es anterior a la integración con Caja.'}
const text=(data:Record<string,unknown>,key:string)=>typeof data[key]==='string'?data[key] as string:undefined
type Source={type:'receipt';value:Receipt}|{type:'invoice';value:Invoice}|{type:'refund';value:CorrectionDocument}|
  {type:'expense';value:ExpenseDetail}|{type:'closure';value:HistoryRow}

export function ReconciliationDetail({shop,row,administrative,close}:{shop:string;row:Evidence;administrative:boolean;close:()=>void}){
  const dialog=useRef<HTMLDialogElement>(null),active=useRef(true)
  const [source,setSource]=useState<Source>(),[error,setError]=useState(''),[busy,setBusy]=useState(false)
  const detail=row.detail
  useEffect(()=>{
    active.current=true
    return ()=>{active.current=false}
  },[])
  useEffect(()=>{if(!source&&!dialog.current?.open)dialog.current?.showModal()},[source])
  const fmt=(value:number)=>closureMoney(value,row.currency)
  const api=billingApi(shop,row.branch_id)
  const proof=row.kind==='collection'||row.kind==='advance'?row.id:text(detail,'payment')
  async function show(load:()=>Promise<Source>){
    if(busy)return
    setBusy(true);setError('')
    try{const result=await load();if(active.current)setSource(result)}
    catch(e){if(active.current)setError((e as Error).message)}
    finally{if(active.current)setBusy(false)}
  }
  const sourceClose=()=>setSource(undefined)
  if(source?.type==='closure')return <CashClosureDocument row={source.value} close={sourceClose}/>
  if(source?.type==='expense')return <ExpenseDetails shop={shop} expense={source.value} close={sourceClose} changed={()=>{}} readOnly/>
  if(source)return <DocumentDialog title={source.type==='invoice'?'Factura de origen':source.type==='refund'?'Comprobante de devolución':'Recibo de origen'} close={sourceClose}>
    {source.type==='invoice'?<InvoiceDocument invoice={source.value}/>:source.type==='refund'?<CorrectionPaper document={source.value}/>:<PaymentReceipt receipt={source.value}/>}
  </DocumentDialog>

  const linked=[['Cobro',text(detail,'payment')],['Factura',text(detail,'invoice')],['Movimiento',text(detail,'movement')],
    ['Movimiento original',text(detail,'original_movement')],['Movimiento de reversión',text(detail,'reversing_movement')],
    ['Desembolso original',text(detail,'original_disbursement')],['Ajuste posterior',text(detail,'post_close')],['Gasto',text(detail,'expense')]]
  const components=Array.isArray(detail.components)?detail.components as {id:string;amount:number;method:string;movement?:string;movement_number?:number;ledger_amount?:number}[]:[]
  const movements=Array.isArray(detail.movements)?detail.movements as {id:string;number:number;method:string;amount:number}[]:[]
  const fact=text(detail,'invoice'),order=text(detail,'order'),expense=text(detail,'expense'),closure=row.closure_id
  return <dialog ref={dialog} className="order-editor cash-editor cash-reconciliation-dialog" aria-label="Detalle de conciliación"
    onCancel={e=>{e.preventDefault();close()}}>
    <header><div><h2>{row.document??reconciliationKinds[row.kind]??row.kind}</h2><p>{outcomes[row.status]} · {reconciliationKinds[row.kind]??row.kind}</p></div>
      <button className="secondary" type="button" onClick={close} aria-label="Cerrar detalle"><X size={18}/></button></header>
    <div className="cash-reconciliation-content">
      {row.status!=='matched'&&<p className="management-alert" role="status">{issues[row.issue??'']??'El origen y el libro de Caja contienen valores diferentes.'}</p>}
      <dl className="cash-close-doc-meta">
        <div><dt>Importe</dt><dd>{fmt(row.amount)}</dd></div><div><dt>Fecha de la operación</dt><dd>{dateTime.format(new Date(row.occurred_at))}</dd></div>
        <div><dt>Sucursal</dt><dd>{row.branch}</dd></div>
        {row.status==='difference'&&row.shift_id==null&&<div><dt>Turno</dt><dd>Sin turno asignable</dd></div>}
        {row.shift_number!=null&&<div><dt>Turno</dt><dd>{shiftCode(row.shift_number)} · {row.register_name}</dd></div>}
        {row.responsible_name&&<div><dt>Responsable</dt><dd>{row.responsible_name}</dd></div>}
        {row.actor_name&&<div><dt>Registró</dt><dd>{row.actor_name}</dd></div>}
        {row.authorizer_name&&<div><dt>Autorizó</dt><dd>{row.authorizer_name}</dd></div>}
        {typeof detail.cash_difference==='number'&&<div><dt>Diferencia del conteo</dt><dd>{fmt(detail.cash_difference)}</dd></div>}
        {typeof detail.ledger_expected==='number'&&<div><dt>Esperado en el libro</dt><dd>{fmt(detail.ledger_expected)}</dd></div>}
        {typeof detail.issued_at==='string'&&<div><dt>Emisión</dt><dd>{dateTime.format(new Date(detail.issued_at))}</dd></div>}
        {typeof detail.paid_at==='string'&&<div><dt>Cobro original</dt><dd>{dateTime.format(new Date(detail.paid_at))}</dd></div>}
      </dl>
      {!!components.length&&<section><h3>Componentes del cobro</h3><ul>{components.map(item=><li key={item.id+item.movement}>
        {item.method} · {fmt(item.amount)} · {item.movement_number!=null?'MOV-'+item.movement_number:'Sin movimiento vinculado'}
        {item.ledger_amount!=null&&item.ledger_amount!==item.amount&&' · Libro '+fmt(item.ledger_amount)}</li>)}</ul></section>}
      {!!movements.length&&<section><h3>Movimientos vinculados</h3><ul>{movements.map(item=><li key={item.id}>MOV-{item.number} · {item.method} · {fmt(item.amount)}</li>)}</ul></section>}
      {typeof detail.reason==='string'&&<p>{detail.reason}</p>}
      <details><summary>Identificadores de trazabilidad</summary><dl className="cash-reconciliation-ids"><dt>Operación</dt><dd>{row.id}</dd>
        {linked.map(([label,value])=>value&&<div key={label}><dt>{label}</dt><dd>{value}</dd></div>)}</dl></details>
      {error&&<p className="management-alert" role="alert">{error}</p>}
      <div className="cash-close-actions">
        {administrative&&proof&&<button className="secondary" disabled={busy} onClick={()=>void show(async()=>({type:'receipt',
          value:await api<Receipt>('receipt',{payment:proof})}))}>Ver recibo original</button>}
        {administrative&&fact&&order&&<button className="secondary" disabled={busy} onClick={()=>void show(async()=>({type:'invoice',
          value:await api<Invoice>('invoice',{invoice:fact,order})}))}>Ver factura</button>}
        {administrative&&row.kind==='refund'&&row.document&&<button className="secondary" disabled={busy} onClick={()=>void show(async()=>({type:'refund',
          value:await api<CorrectionDocument>('refund_document',{id:row.id})}))}>Ver comprobante de devolución</button>}
        {administrative&&expense&&<button className="secondary" disabled={busy} onClick={()=>void show(async()=>({type:'expense',
          value:await expenseRead<ExpenseDetail>(shop,row.branch_id,'detail',{id:expense})}))}>Ver detalle del gasto</button>}
        {administrative&&closure&&<button className="secondary" disabled={busy} onClick={()=>void show(async()=>{
          const data=await readClosures(shop,row.branch_id,'closures',blankClosureFilters,0,closure)
          if(!data.rows[0])throw Error('El cierre ya no está disponible para tu cuenta.')
          return {type:'closure',value:data.rows[0]}
        })}>Ver cierre histórico</button>}
      </div>
    </div>
  </dialog>
}
