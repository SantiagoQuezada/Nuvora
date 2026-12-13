import {BillingError,type BillingApi,type BillingOrder,type CollectionMethod,type Invoice,type Receipt} from './billingApi'
import {billingCents} from './billingAmounts'
import {createDemoCollections} from './demoCollections'
import {invoiceBusinessDay} from './InvoiceTerms'

export const demoLaundry={id:'demo',name:'Lavandería de demostración',currency:'DOP'}
const demoCustomer={id:'customer-demo',name:'María Pérez · Ejemplo'}
const names:Record<CollectionMethod['method'],string>={cash:'Efectivo',debit:'Débito',credit:'Crédito',transfer:'Transferencia'}
const dayFormatter=new Intl.DateTimeFormat('en-CA',{timeZone:'America/Santo_Domingo',year:'numeric',month:'2-digit',day:'2-digit'})
const localDay=(iso:string)=>dayFormatter.format(new Date(iso))
const searchKey=(value:string)=>value.toLocaleLowerCase('es-DO').normalize('NFD').replace(/\p{M}/gu,'')

function example(index:number,name:string,total:number,issued:boolean){
  const id='ORD-DEMO-0'+index
  const order:BillingOrder={
    id,customer:demoCustomer.name,customer_id:demoCustomer.id,currency:'DOP',balance:total,received:0,provisional:total,
    revision:0,invoice:null,invoice_total:null,invoice_number:null,status:null,order_number:id,created_at:new Date().toISOString(),services:name,
  }
  const invoice:Invoice={
    id:'FAC-DEMO-0'+index,invoice_number:null,status:'draft',customer_name_snapshot:order.customer,
    issuer_snapshot:{name:demoLaundry.name,branch:'Sucursal de demostración'},currency:'DOP',payment_condition:'cash',order_id:id,order_number:id,
    subtotal:total,discount_total:0,tax_total:0,total,issued_at:null,
    lines:[{id:'L-DEMO-0'+index,description_snapshot:name,quantity:1,unit_snapshot:'pieza',unit_price:total,total}],
  }
  if(issued){
    order.invoice=invoice.id
    order.invoice_total=total
    order.invoice_number=invoice.invoice_number='FAC-DEMO-000'+index
    order.status=invoice.status='issued'
    invoice.issued_at=new Date().toISOString()
  }
  const operation=index===1?'received':index===2?'ready':'washing'
  return {order,invoice,number:index,operation,review:crypto.randomUUID(),discounts:new Map<string,{kind:'fixed'|'percent';value:number}>()}
}

export function createDemoBilling():BillingApi{
  const examples=[example(1,'Lavado y secado',2000,false),example(2,'Lavado de edredones',5000,true),example(3,'Planchado por lote',7000,true)]
  const ledger=createDemoCollections(examples,demoCustomer.name)
  const attempts=new Map<unknown,Receipt>()

  return async <T,>(command:string,payload:Record<string,unknown>):Promise<T>=>{
    const search=searchKey(String(payload.search??'').trim())
    const matches=(...values:string[])=>values.some(value=>searchKey(value).includes(search))
    const selected=examples.find(({order,invoice})=>order.id===payload.order||invoice.id===payload.invoice)??examples[0]
    const {order,invoice,number}=selected
    const containsDate=(date:string)=>(!payload.from||date>=String(payload.from))&&(!payload.to||date<=String(payload.to))
    const pendingState=(row:BillingOrder)=>!payload.state||payload.state===(row.received>0?'partial':'unpaid')
    const review=()=>({subtotal:invoice.subtotal,discount:invoice.discount_total,tax:0,total:invoice.total,review:selected.review,
      condition:invoice.payment_condition,due:invoice.due_at??null,advances:order.received,
      discounts:Array.from(selected.discounts,([line,value])=>({line:line||null,...value})),
      lines:invoice.lines.map(l=>({id:l.id,name:l.description_snapshot,discount:l.discount_amount??0,tax:0,total:l.total}))})
    function setTerms(){
      const due=String(payload.due??'')
      if(payload.condition==='credit'&&(!/^\d{4}-\d{2}-\d{2}$/.test(due)||due<invoiceBusinessDay()))throw new BillingError('Selecciona un vencimiento válido.','validation')
      invoice.payment_condition=payload.condition==='credit'?'credit':'cash'
      invoice.due_at=invoice.payment_condition==='credit'?due:undefined
      selected.review=crypto.randomUUID()
    }
    let result:unknown
    switch(command){
      case 'invoice_metrics': {
        const date=invoiceBusinessDay()
        const issued=examples.filter(({invoice})=>invoice.issued_at&&localDay(invoice.issued_at)===date)
        result={date,unbilled:examples.filter(({order})=>!order.status).length,drafts:examples.filter(({order})=>order.status==='draft').length,
          currencies:[{currency:'DOP',issued:issued.length,billed:issued.reduce((sum,{invoice})=>sum+Math.round(invoice.total*100),0)/100,
            credits:ledger.documents.filter(doc=>doc.kind==='credit'&&localDay(doc.issued_at)===date).length}]}
        break
      }
      case 'invoice_queue':
        result=payload.page?[]:examples.flatMap(({order,invoice})=>
          (order.status??'unbilled')===payload.stage&&matches(order.id,order.customer,order.invoice_number??'')&&
          containsDate(localDay(invoice.issued_at??order.created_at!))&&(!payload.condition||invoice.payment_condition===payload.condition)
          ?[{...order,issued_at:invoice.issued_at,payment_condition:order.status?invoice.payment_condition:undefined}]:[])
        break
      case 'collection_context':
        result={branch:'Sucursal de demostración',order_number:order.id,
          lines:invoice.lines.map(line=>({name:line.description_snapshot,quantity:line.quantity,unit:line.unit_snapshot,price:line.unit_price})),
          history:ledger.payments.filter(({receipt})=>receipt.order===order.id||receipt.allocations?.some(row=>row.number===invoice.invoice_number))
            .slice(Number(payload.page??0)*5,Number(payload.page??0)*5+6).map(payment=>{
              const {receipt}=payment
              return {number:receipt.number,paid_at:receipt.paid_at,amount:receipt.status==='voided'?0:receipt.amount-ledger.refundTotal(payment)/100,
                currency:receipt.currency,status:receipt.status,methods:receipt.methods.map(m=>m.name).join(', ')}
            })}
        break
      case 'sales_indicators':
      case 'sales_metrics': {
        const businessDay=invoiceBusinessDay()
        const payments=ledger.payments.filter(({receipt})=>localDay(receipt.paid_at)===businessDay)
        const gross=payments.reduce((sum,{receipt})=>sum+Math.round(receipt.amount*100),0)/100
        const voided=payments.filter(({receipt})=>receipt.status==='voided').reduce((sum,{receipt})=>sum+Math.round(receipt.amount*100),0)/100
        const refunded=payments.reduce((sum,payment)=>sum+ledger.refundTotal(payment),0)/100
        const pending=examples.filter(({order})=>order.balance>0)
        const totals=(issued:boolean)=>pending.filter(({order})=>(order.status==='issued')===issued).reduce((sum,{order})=>sum+Math.round(order.balance*100),0)/100
        result={date:businessDay,currencies:[{
          currency:'DOP',net:gross-voided-refunded,gross,voided,refunded,pending:pending.length,
          partial:pending.filter(({order})=>order.received>0).length,invoiced:totals(true),provisional:totals(false),recorded:payments.length,
          reserved:examples.filter(({order})=>order.status!=='issued').reduce((sum,{order})=>sum+Math.round(order.received*100),0)/100,
        }]}
        break
      }
      case 'funds':
        result=payload.page?[]:ledger.payments.filter(({receipt})=>receipt.status==='confirmed'&&matches(receipt.number,receipt.customer??'')).flatMap(payment=>{
          const remaining=ledger.remaining(payment)
          const r=payment.receipt
          return remaining.available>0?[{id:r.id,customer_id:demoCustomer.id,customer:r.customer,payment_number:r.number,paid_at:r.paid_at,
            amount:r.amount,currency:r.currency,refunded:ledger.refundTotal(payment)/100,...remaining}]:[]
        })
        break
      case 'invoice_notes':
      case 'credit_notes':
      case 'refund_documents':
        result=payload.page?[]:ledger.documents.filter(document=>document.kind===(command==='refund_documents'?'refund':'credit')
          &&matches(document.number??'',document.original,document.customer??'')&&containsDate(localDay(document.issued_at)))
        break
      case 'credit_document':
      case 'refund_document':
        result=ledger.documents.find(document=>document.id===payload.id&&document.kind===(command==='credit_document'?'credit':'refund'))
        if(!result)throw new BillingError('Documento de prueba no disponible.','validation')
        break
      case 'credit_options':
      case 'payment_options':
      case 'credit_batch':
      case 'refund_item':
      case 'void_payment':
        result=ledger.corrections(command,payload,invoice)
        break
      case 'cash_turns': result={enabled:false,turns:[]}; break
      case 'sales_due':
      case 'sales_advance':
      case 'orders':
        result=payload.page?[]:examples.filter(e=>!payload.operation||e.operation===payload.operation).map(e=>e.order).filter(o=>matches(o.id,o.customer,o.invoice_number??'')
          &&(command==='orders'||(o.balance>0&&pendingState(o)&&containsDate(invoiceBusinessDay())&&(o.status==='issued')===(command==='sales_due')))).map(o=>({...o}))
        break
      case 'sales_history':
      case 'history':
        result=payload.page?[]:ledger.payments.flatMap(payment=>{
          const r=payment.receipt
          const refunded=ledger.refundTotal(payment)/100
          const state=r.status==='voided'?'voided':refunded?'refunded':'confirmed'
          const matchesMethod=!payload.method||r.methods.some(method=>method.name===names[payload.method as CollectionMethod['method']])
          return matches(r.number,r.customer??'',r.invoice??'',r.order??'',...(r.allocations??[]).map(row=>row.number))&&
            containsDate(localDay(r.paid_at))&&matchesMethod&&(!payload.state||payload.state===state)
            ?[{id:r.id,payment_number:r.number,customer:r.customer,paid_at:r.paid_at,amount:r.amount,net:state==='voided'?0:r.amount-refunded,
              refunded,currency:r.currency,status:r.status,methods:r.methods.length}]:[]
        })
        break
      case 'batch_targets':
      case 'receivables':
        result=payload.page?[]:examples.filter(e=>e.order.status==='issued'&&e.order.balance>0)
          .map(({order,invoice})=>({id:invoice.id,order_id:order.id,order_number:order.id,invoice_number:invoice.invoice_number,
            customer_id:demoCustomer.id,customer_name_snapshot:order.customer,balance:order.balance,net_total:invoice.total,
            currency:'DOP',due_at:invoice.due_at??null,overdue_days:0}))
        break
      case 'receipt':
        result=ledger.payments.find(({receipt})=>receipt.id===payload.payment)?.receipt
        if(!result)throw Error('Recibo de prueba no disponible.')
        break
      case 'invoice':
        result=structuredClone(invoice)
        break
      case 'correction_access':
        result=true
        break
      case 'tax_access':
        result=false
        break
      case 'draft':
        setTerms()
        order.invoice=invoice.id
        order.invoice_total=invoice.total
        order.status='draft'
        result=invoice.id
        break
      case 'draft_discard':
        if(order.received>0||order.status!=='draft')throw Error('Este borrador no se puede descartar.')
        order.invoice=order.invoice_number=order.status=null
        order.invoice_total=null
        selected.discounts.clear()
        invoice.total=invoice.lines[0].total=invoice.subtotal
        invoice.discount_total=invoice.lines[0].discount_amount=0
        result=true
        break
      case 'draft_review':
        result=review()
        break
      case 'draft_update_terms':
        if(order.status!=='draft')throw new BillingError('El documento ya no es un borrador.','stale_order')
        setTerms()
        result=review()
        break
      case 'draft_discount': {
        if(order.status!=='draft')throw new BillingError('El documento ya no es un borrador.','stale_order')
        const line=String(payload.line??'')
        const kind=payload.kind
        const value=billingCents(String(payload.value))
        if(line&&line!==invoice.lines[0].id)throw new BillingError('Concepto no disponible.','validation')
        if(kind!=='remove'&&((kind!=='fixed'&&kind!=='percent')||!(value>0&&(kind!=='percent'||value<=10000))||
          String(payload.reason??'').trim().length<3))throw new BillingError('Revisa el descuento.','validation')
        const next=new Map(selected.discounts)
        if(kind==='remove')next.delete(line)
        else if(kind==='fixed'||kind==='percent')next.set(line,{kind,value:value/100})
        const amount=Array.from(next.values()).reduce((left,entry)=>left-(entry.kind==='fixed'?Math.round(entry.value*100):Math.round(left*entry.value/100)),Math.round(invoice.subtotal*100))
        if(amount<0)throw new BillingError('El descuento supera el subtotal.','validation')
        selected.discounts=next
        selected.review=crypto.randomUUID()
        invoice.total=invoice.lines[0].total=order.invoice_total=amount/100
        invoice.discount_total=invoice.lines[0].discount_amount=invoice.subtotal-amount/100
        result=review()
        break
      }
      case 'issue':
        if(payload.review!==selected.review||!order.invoice||order.status!=='draft')throw new BillingError('Revisa la factura de prueba.','stale_order')
        if(order.received>invoice.total)throw new BillingError('Devuelve el excedente del anticipo antes de emitir.','validation')
        invoice.status=order.status='issued'
        invoice.invoice_number=order.invoice_number='FAC-DEMO-000'+number
        invoice.issued_at=new Date().toISOString()
        ledger.refresh()
        result=invoice.invoice_number
        break
      case 'collect':
      case 'collect_batch':
      case 'apply_funds': {
        if(command==='apply_funds'&&ledger.applications.has(payload.key))return true as T
        const previous=attempts.get(payload.key)
        if(previous)return previous as T
        const methodRows=(payload.methods??[]) as CollectionMethod[]
        const cents=methodRows.reduce((total,line)=>total+billingCents(line.amount),0)
        if(command!=='apply_funds'&&(!methodRows.length||methodRows.some(line=>!Object.hasOwn(names,line.method)||
          !(billingCents(line.amount)>0)||(line.method==='transfer'&&!line.reference.trim()))||
          (command==='collect'&&payload.mode==='full'&&cents!==Math.round(order.balance*100)))){
          throw new BillingError('Revisa los métodos y el importe del cobro.','validation')
        }
        const targets=command!=='collect'?(payload.targets as {invoice:string;amount:string;balance:string}[])
          :[{invoice:invoice.id,amount:(cents/100).toFixed(2),balance:String(payload.balance)}]
        const destinations=targets.map(target=>({...target,sample:examples.find(e=>e.invoice.id===target.invoice),cents:billingCents(target.amount)}))
        if(!destinations.length||new Set(destinations.map(t=>t.invoice)).size!==destinations.length||
          (command!=='apply_funds'&&(!Number.isSafeInteger(cents)||destinations.reduce((total,t)=>total+t.cents,0)!==cents))||
          destinations.some(t=>!t.sample||!(t.cents>0&&t.cents<=Math.round(t.sample.order.balance*100))||
            (command!=='collect'&&t.sample.order.status!=='issued')||Number(t.balance)!==t.sample.order.balance)){
          throw new BillingError('El saldo cambió. Actualiza el cobro.','stale_balance')
        }
        const rows=destinations.map(target=>({invoice:target.invoice,cents:target.cents}))
        if(command==='apply_funds'){
          result=ledger.distribute(rows,payload)
          break
        }
        const allocations=destinations.flatMap(target=>{
          const sample=target.sample!
          return sample.invoice.invoice_number?[{invoice:sample.invoice.id,number:sample.invoice.invoice_number,
            order:sample.order.id,amount:target.cents/100,balance_after:(Math.round(sample.order.balance*100)-target.cents)/100}]:[]
        })
        const single=command==='collect'
        const receipt:Receipt={
          id:crypto.randomUUID(),number:'REC-DEMO-'+String(ledger.payments.length+1).padStart(4,'0'),order:single?order.id:null,
          customer:order.customer,invoice:single?order.invoice_number??undefined:undefined,advance:single&&order.status!=='issued',
          issuer:demoLaundry.name,branch:'Sucursal de demostración',paid_at:new Date().toISOString(),
          actor:'Cuenta de demostración',currency:'DOP',amount:cents/100,balance_after:single?(Math.round(order.balance*100)-cents)/100:undefined,
          accumulated:single?(Math.round(order.received*100)+cents)/100:undefined,applied:allocations.reduce((sum,a)=>sum+Math.round(a.amount*100),0)/100,
          status:'confirmed',source:'internal',
          methods:methodRows.map(line=>({name:names[line.method],amount:Number(line.amount),reference_suffix:line.reference.slice(-4)})),
          allocations:single?undefined:allocations,
        }
        ledger.add(receipt,rows)
        attempts.set(payload.key,receipt)
        result=receipt
        break
      }
      default:throw Error('Operación de demostración no disponible.')
    }
    return result as T
  }
}
