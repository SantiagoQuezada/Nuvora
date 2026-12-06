import type {BillingApi,BillingOrder,CollectionMethod,Invoice,Receipt} from './billingApi'

export const demoLaundry={id:'demo',name:'Lavandería de demostración',currency:'DOP'}

export function createDemoBilling():BillingApi{
  const order:BillingOrder={
    id:'ORD-DEMO-01',customer:'María Pérez · Ejemplo',balance:2000,received:0,provisional:2000,
    revision:0,invoice:null,invoice_total:null,invoice_number:null,status:null,
  }
  const invoice:Invoice={
    id:'FAC-DEMO-01',invoice_number:null,status:'draft',customer_name_snapshot:order.customer,
    issuer_snapshot:{name:demoLaundry.name,branch:'Sucursal de demostración'},currency:'DOP',payment_condition:'cash',
    subtotal:2000,discount_total:0,tax_total:0,total:2000,issued_at:null,
    lines:[{id:'L-01',description_snapshot:'Lavado y secado',quantity:4,unit_snapshot:'kg',unit_price:500,total:2000}],
  }
  const receipts:Receipt[]=[]
  const attempts=new Map<unknown,Receipt>()
  const names:Record<CollectionMethod['method'],string>={cash:'Efectivo',debit:'Débito',credit:'Crédito',transfer:'Transferencia'}

  return async <T,>(command:string,payload:Record<string,unknown>):Promise<T>=>{
    const search=String(payload.search??'').trim().toLocaleLowerCase('es-DO')
    const matches=(...values:string[])=>values.some(value=>value.toLocaleLowerCase('es-DO').includes(search))
    let result:unknown
    switch(command){
      case 'orders':
        result=payload.page||!matches(order.id,order.customer,order.invoice_number??'')?[]:[{...order}]
        break
      case 'history':
        result=payload.page?[]:receipts.filter(r=>matches(r.number,r.customer??'')).map(r=>({
          id:r.id,payment_number:r.number,customer:r.customer,paid_at:r.paid_at,amount:r.amount,
          currency:r.currency,status:'confirmed',methods:r.methods.length,
        }))
        break
      case 'receivables':
        result=payload.page||order.status!=='issued'||!order.balance||!matches(order.customer,order.invoice_number??'')?[]:[{
          id:invoice.id,order_id:order.id,invoice_number:invoice.invoice_number,customer_name_snapshot:order.customer,
          balance:order.balance,currency:'DOP',due_at:null,overdue_days:0,
        }]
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
        result={subtotal:2000,discount:0,tax:0,total:2000,review:invoice.id,condition:invoice.payment_condition??'cash',due:null,advances:order.received,discounts:[],
          lines:[{id:'L-01',name:'Lavado y secado',discount:0,tax:0,total:2000}]}
        break
      case 'issue':
        if(payload.review!==invoice.id||!order.invoice)throw Error('Revisa la factura de prueba.')
        invoice.status=order.status='issued'
        invoice.invoice_number=order.invoice_number='FAC-DEMO-0001'
        invoice.issued_at=new Date().toISOString()
        result=invoice.invoice_number
        break
      case 'collect': {
        const previous=attempts.get(payload.key)
        if(previous)return previous as T
        const methods=(payload.methods as CollectionMethod[]).map(line=>({
          name:names[line.method],amount:Number(line.amount),reference_suffix:line.reference.slice(-4),
        }))
        const cents=methods.reduce((total,line)=>total+Math.round(line.amount*100),0)
        if(payload.balance!==order.balance||cents<=0||cents>Math.round(order.balance*100)){
          throw Error('El saldo cambió. Actualiza el cobro.')
        }
        order.received=(Math.round(order.received*100)+cents)/100
        order.balance=(Math.round(order.balance*100)-cents)/100
        const receipt:Receipt={
          id:crypto.randomUUID(),number:'REC-DEMO-'+String(receipts.length+1).padStart(4,'0'),order:order.id,
          customer:order.customer,invoice:order.invoice_number??undefined,advance:order.status!=='issued',
          issuer:demoLaundry.name,branch:'Sucursal de demostración',paid_at:new Date().toISOString(),
          actor:'Cuenta de demostración',currency:'DOP',amount:cents/100,balance_after:order.balance,
          accumulated:order.received,applied:order.status==='issued'?cents/100:0,methods,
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
