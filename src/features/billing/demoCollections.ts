import type {CorrectionDocument} from './BillingDocuments'
import type {BillingOrder,Invoice,Receipt} from './billingApi'
import {BillingError} from './billingApi'
import {billingCents} from './billingAmounts'

export type DemoInvoice={order:BillingOrder;invoice:Invoice}
export type DemoAllocation={invoice:string;cents:number}
type DemoPayment={receipt:Receipt;allocations:DemoAllocation[];returned:Map<number,number>}
const cents=(amount:number)=>Math.round(amount*100)
const invalid=(message:string)=>new BillingError(message,'validation')
const total=(rows:DemoAllocation[])=>rows.reduce((sum,row)=>sum+row.cents,0)

export function createDemoCollections(examples:DemoInvoice[],customer:string){
  const payments:DemoPayment[]=[]
  const documents:CorrectionDocument[]=[]
  const attempts=new Map<unknown,string|boolean>()
  const applications=new Set<unknown>()
  const credits=new Map<string,number>()

  const refunded=(payment:DemoPayment)=>Array.from(payment.returned.values()).reduce((sum,value)=>sum+value,0)
  const available=(payment:DemoPayment)=>cents(payment.receipt.amount)-refunded(payment)-total(payment.allocations)
  const confirmed=()=>payments.filter(payment=>payment.receipt.status==='confirmed')
  function refresh(){
    for(const {order,invoice} of examples){
      const billed=order.status==='issued'
      const charged=billed?cents(invoice.total)-invoice.lines.reduce((sum,line)=>sum+(credits.get(line.id)??0),0):cents(order.provisional)
      const applied=confirmed().flatMap(payment=>payment.allocations).filter(row=>row.invoice===invoice.id)
      order.received=total(applied)/100
      order.balance=(charged-total(applied))/100
    }
  }
  function add(receipt:Receipt,allocations:DemoAllocation[]){
    payments.unshift({receipt,allocations,returned:new Map()})
    refresh()
  }
  function distribute(rows:DemoAllocation[],payload:Record<string,unknown>){
    const payment=confirmed().find(item=>item.receipt.id===payload.payment)
    if(!payment||remaining(payment).reserved||available(payment)!==billingCents(String(payload.available))||total(rows)>available(payment)){
      throw new BillingError('El saldo disponible cambió. Actualiza las facturas.','stale_balance')
    }
    payment.allocations.push(...rows)
    refresh()
    applications.add(payload.key)
    return true
  }
  function corrections(command:string,payload:Record<string,unknown>,invoice:Invoice){
    if(attempts.has(payload.key))return attempts.get(payload.key)
    const credit=command==='credit_batch'||command==='credit_options'
    const payment=payments.find(item=>item.receipt.id===payload.payment)
    const reason=String(payload.reason??'').trim()
    const validateReason=()=>{if(reason.length<3||reason.length>500)throw invalid('Escribe un motivo de 3 a 500 caracteres.')}
    const issue=(details:Pick<CorrectionDocument,'kind'|'original'|'total'|'lines'|'method'|'reference_suffix'>)=>{
      const count=documents.filter(document=>document.kind===details.kind).length+1
      const id=crypto.randomUUID()
      documents.unshift({...details,id,number:(details.kind==='credit'?'NC':'DEV')+'-DEMO-'+String(count).padStart(4,'0'),
        customer,issuer:invoice.issuer_snapshot?.name,branch_name:invoice.issuer_snapshot?.branch,
        issued_at:new Date().toISOString(),currency:invoice.currency,reason})
      attempts.set(payload.key,id)
      refresh()
      return id
    }
    if(credit){
      if(invoice.status!=='issued')throw invalid('Factura de prueba no disponible.')
      const choices=invoice.lines.map(line=>({id:line.id,name:line.description_snapshot,available:cents(line.total)-(credits.get(line.id)??0)}))
        .filter(choice=>choice.available>0)
      if(command==='credit_options')return {choices:choices.map(choice=>({...choice,available:choice.available/100}))}
      validateReason()
      const entries=(payload.lines as {line:string;amount:string}[]).map(entry=>({choice:choices.find(item=>item.id===entry.line),value:billingCents(entry.amount)}))
      if(!entries.length||new Set(entries.map(entry=>entry.choice?.id)).size!==entries.length||
        entries.some(entry=>!entry.choice||!(entry.value>0&&entry.value<=entry.choice.available))){
        throw invalid('Revisa los importes de la nota de crédito.')
      }
      for(const {choice,value} of entries)credits.set(choice!.id,(credits.get(choice!.id)??0)+value)
      const applied=confirmed().flatMap(item=>item.allocations).filter(row=>row.invoice===invoice.id)
      const net=cents(invoice.total)-invoice.lines.reduce((sum,line)=>sum+(credits.get(line.id)??0),0)
      let release=Math.max(0,total(applied)-net)
      for(const allocation of applied){
        const released=Math.min(allocation.cents,release)
        allocation.cents-=released
        release-=released
      }
      const lines=entries.map(({choice,value})=>({name:choice!.name,amount:value/100,tax:0}))
      return issue({kind:'credit',original:invoice.invoice_number!,total:lines.reduce((sum,line)=>sum+cents(line.amount),0)/100,lines})
    }
    if(payment?.receipt.status!=='confirmed')throw invalid('Cobro de prueba no disponible para corregir.')
    const reserved=payment.receipt.advance&&examples.some(example=>example.order.id===payment.receipt.order&&example.order.status!=='issued')
    const refundable=cents(payment.receipt.amount)-refunded(payment)-(reserved?0:total(payment.allocations))
    const choices=payment.receipt.methods.map((method,index)=>({id:String(index),name:method.name,
      available:Math.min(refundable,cents(method.amount)-(payment.returned.get(index)??0))/100})).filter(choice=>choice.available>0)
    if(command==='payment_options')return {choices,canVoid:refunded(payment)===0}
    validateReason()
    if(command==='void_payment'){
      if(refunded(payment)>0)throw invalid('El cobro ya tiene una devolución.')
      payment.receipt={...payment.receipt,status:'voided',void_reason:reason,voided_at:new Date().toISOString()}
      refresh()
      attempts.set(payload.key,true)
      return true
    }
    const reference=String(payload.reference??'').trim()
    const choice=choices.find(item=>item.id===payload.line)
    const value=billingCents(String(payload.amount))
    if(!choice||!(value>0&&value<=cents(choice.available))||!reference||reference.length>60)throw invalid('Revisa el importe y la referencia.')
    const index=Number(choice.id)
    payment.returned.set(index,(payment.returned.get(index)??0)+value)
    if(reserved)payment.allocations[0].cents-=value
    return issue({kind:'refund',original:payment.receipt.number,method:choice.name,reference_suffix:reference.slice(-4),total:value/100})
  }
  function remaining(payment:DemoPayment){
    const reserved=payment.receipt.advance&&examples.some(example=>example.order.id===payment.receipt.order&&example.order.status!=='issued')
    return {reserved:!!reserved,available:(reserved?total(payment.allocations):available(payment))/100}
  }
  return {payments,documents,refundTotal:refunded,add,refresh,distribute,corrections,remaining,applications}
}
