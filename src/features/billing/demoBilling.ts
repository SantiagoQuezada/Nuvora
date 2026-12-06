import {BillingError,type BillingApi,type BillingOrder,type CollectionMethod,type Invoice,type Receipt} from './billingApi'
import {billingCents} from './billingAmounts'

export const demoLaundry={id:'demo',name:'Lavandería de demostración',currency:'DOP'}
const demoCustomer={id:'customer-demo',name:'María Pérez · Ejemplo'}
const names:Record<CollectionMethod['method'],string>={cash:'Efectivo',debit:'Débito',credit:'Crédito',transfer:'Transferencia'}

function example(index:number,name:string,total:number,issued:boolean){
  const id='ORD-DEMO-0'+index
  const order:BillingOrder={
    id,customer:demoCustomer.name,customer_id:demoCustomer.id,currency:'DOP',balance:total,received:0,provisional:total,
    revision:0,invoice:null,invoice_total:null,invoice_number:null,status:null,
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
  return {order,invoice,number:index}
}

export function createDemoBilling():BillingApi{
  const examples=[example(1,'Lavado y secado',2000,false),example(2,'Lavado de edredones',5000,true),example(3,'Planchado por lote',7000,true)]
  const receipts:Receipt[]=[]
  const attempts=new Map<unknown,Receipt>()

  return async <T,>(command:string,payload:Record<string,unknown>):Promise<T>=>{
    const search=String(payload.search??'').trim().toLocaleLowerCase('es-DO')
    const matches=(...values:string[])=>values.some(value=>value.toLocaleLowerCase('es-DO').includes(search))
    const selected=examples.find(({order})=>order.id===payload.order)??examples[0]
    const {order,invoice,number}=selected
    let result:unknown
    switch(command){
      case 'sales_metrics': {
        const net=receipts.reduce((sum,r)=>sum+Math.round(r.amount*100),0)/100
        const pending=examples.filter(({order})=>order.balance>0)
        const totals=(issued:boolean)=>pending.filter(({order})=>(order.status==='issued')===issued).reduce((sum,{order})=>sum+Math.round(order.balance*100),0)/100
        result={date:new Date().toISOString().slice(0,10),currencies:[{
          currency:'DOP',net,gross:net,voided:0,refunded:0,pending:pending.length,
          partial:pending.filter(({order})=>order.received>0).length,invoiced:totals(true),provisional:totals(false),
        }]}
        break
      }
      case 'funds':
      case 'credit_notes':
      case 'refund_documents':
        result=[]
        break
      case 'sales_due':
      case 'sales_advance':
      case 'orders':
        result=payload.page?[]:examples.map(e=>e.order).filter(o=>matches(o.id,o.customer,o.invoice_number??'')
          &&(command==='orders'||(o.balance>0&&(o.status==='issued')===(command==='sales_due')))).map(o=>({...o}))
        break
      case 'sales_history':
      case 'history':
        result=payload.page?[]:receipts.filter(r=>matches(r.number,r.customer??'')).map(r=>({
          id:r.id,payment_number:r.number,customer:r.customer,paid_at:r.paid_at,amount:r.amount,
          currency:r.currency,status:'confirmed',methods:r.methods.length,
        }))
        break
      case 'batch_targets':
      case 'receivables':
        result=payload.page?[]:examples.filter(e=>e.order.status==='issued'&&e.order.balance>0)
          .map(({order,invoice})=>({id:invoice.id,order_id:order.id,order_number:order.id,invoice_number:invoice.invoice_number,
            customer_id:demoCustomer.id,customer_name_snapshot:order.customer,balance:order.balance,net_total:invoice.total,
            currency:'DOP',due_at:invoice.due_at??null,overdue_days:0}))
        break
      case 'receipt':
        result=receipts.find(r=>r.id===payload.payment)
        if(!result)throw Error('Recibo de prueba no disponible.')
        break
      case 'invoice':
        result={...invoice}
        break
      case 'correction_access':
      case 'tax_access':
        result=false
        break
      case 'draft':
        order.invoice=invoice.id
        order.invoice_total=invoice.total
        order.status='draft'
        result=invoice.id
        break
      case 'draft_discard':
        if(order.received>0||order.status!=='draft')throw Error('Este borrador no se puede descartar.')
        order.invoice=order.invoice_number=order.status=null
        order.invoice_total=null
        result=true
        break
      case 'draft_review':
        result={subtotal:invoice.total,discount:0,tax:0,total:invoice.total,review:invoice.id,condition:'cash',due:null,advances:order.received,discounts:[],
          lines:invoice.lines.map(l=>({id:l.id,name:l.description_snapshot,discount:0,tax:0,total:l.total}))}
        break
      case 'issue':
        if(payload.review!==invoice.id||!order.invoice)throw Error('Revisa la factura de prueba.')
        invoice.status=order.status='issued'
        invoice.invoice_number=order.invoice_number='FAC-DEMO-000'+number
        invoice.issued_at=new Date().toISOString()
        result=invoice.invoice_number
        break
      case 'collect':
      case 'collect_batch': {
        const previous=attempts.get(payload.key)
        if(previous)return previous as T
        const methodRows=payload.methods as CollectionMethod[]
        const cents=methodRows.reduce((total,line)=>total+billingCents(line.amount),0)
        const targets=command==='collect_batch'?(payload.targets as {invoice:string;amount:string;balance:string}[])
          :[{invoice:invoice.id,amount:(cents/100).toFixed(2),balance:String(payload.balance)}]
        const destinations=targets.map(target=>({...target,sample:examples.find(e=>e.invoice.id===target.invoice),cents:billingCents(target.amount)}))
        if(!destinations.length||!Number.isSafeInteger(cents)||destinations.reduce((total,t)=>total+t.cents,0)!==cents||
          destinations.some(t=>!t.sample||t.cents<=0||t.cents>Math.round(t.sample.order.balance*100)||Number(t.balance)!==t.sample.order.balance)){
          throw new BillingError('El saldo cambió. Actualiza el cobro.','stale_balance')
        }
        const allocations=destinations.flatMap(target=>{
          const sample=target.sample!
          sample.order.received=(Math.round(sample.order.received*100)+target.cents)/100
          sample.order.balance=(Math.round(sample.order.balance*100)-target.cents)/100
          return sample.invoice.invoice_number?[{invoice:sample.invoice.id,number:sample.invoice.invoice_number,
            order:sample.order.id,amount:target.cents/100,balance_after:sample.order.balance}]:[]
        })
        const single=command==='collect'
        const receipt:Receipt={
          id:crypto.randomUUID(),number:'REC-DEMO-'+String(receipts.length+1).padStart(4,'0'),order:single?order.id:null,
          customer:order.customer,invoice:single?order.invoice_number??undefined:undefined,advance:single&&order.status!=='issued',
          issuer:demoLaundry.name,branch:'Sucursal de demostración',paid_at:new Date().toISOString(),
          actor:'Cuenta de demostración',currency:'DOP',amount:cents/100,balance_after:single?order.balance:undefined,
          accumulated:single?order.received:undefined,applied:allocations.reduce((sum,a)=>sum+Math.round(a.amount*100),0)/100,
          methods:methodRows.map(line=>({name:names[line.method],amount:Number(line.amount),reference_suffix:line.reference.slice(-4)})),
          allocations:single?undefined:allocations,
        }
        receipts.unshift(receipt)
        attempts.set(payload.key,receipt)
        result=receipt
        break
      }
      default:throw Error('Operación de demostración no disponible.')
    }
    return result as T
  }
}
