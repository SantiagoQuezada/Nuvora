import {useEffect,useRef,useState} from 'react'
import {money} from '../../lib/supabase'
import type {BillingApi,BillingOrder,CollectionMethod,Receipt} from './billingApi'

function cents(value:string){
  if(!/^\d{1,12}(\.\d{1,2})?$/.test(value))return NaN
  const [whole,decimal='']=value.split('.')
  return Number(whole)*100+Number(decimal.padEnd(2,'0'))
}

export function PaymentModal({order,currency,api,close,done}:{order:BillingOrder;currency:string;api:BillingApi;close:()=>void;done:(receipt:Receipt)=>void}){
  const dialog=useRef<HTMLDialogElement>(null)
  const [full,setFull]=useState(true)
  const [lines,setLines]=useState<CollectionMethod[]>([{method:'cash',amount:order.balance.toFixed(2),reference:''}])
  const [busy,setBusy]=useState(false),[locked,lock]=useState(false),[error,setError]=useState('')
  const key=useRef(crypto.randomUUID()),sending=useRef(false)
  const balance=Math.round(order.balance*100),total=lines.reduce((sum,line)=>sum+cents(line.amount),0)
  const valid=lines.every(line=>cents(line.amount)>0&&(line.method!=='transfer'||line.reference.trim()))&&total<=balance&&(!full||total===balance)
  useEffect(()=>{dialog.current?.showModal()},[])
  function update(index:number,patch:Partial<CollectionMethod>){setLines(rows=>rows.map((row,i)=>i===index?{...row,...patch}:row))}
  async function submit(){
    if(!valid||sending.current)return
    sending.current=true;setBusy(true);lock(true);setError('')
    try{const receipt=await api<Receipt>('collect',{order:order.id,invoice:order.status==='issued'?order.invoice:null,balance:order.balance,key:key.current,methods:lines});done(receipt)}
    catch(e){const msg=e instanceof Error?e.message:'No se pudo registrar el pago.';setError(msg)
      if(msg.includes('saldo cambió')||msg.includes('supera el saldo'))lock(false)}
    finally{sending.current=false;setBusy(false)}
  }
  return <dialog ref={dialog} className="order-editor bill-dialog" aria-labelledby="payment-heading" onCancel={e=>{e.preventDefault();if(!locked)close()}}>
    <h2 id="payment-heading">{order.status==='issued'?'Registrar pago':'Registrar anticipo'}</h2><p>{order.customer} · {order.invoice_number??order.id.slice(0,8)}</p>
    <p className="bill-total">Saldo pendiente <strong>{money(order.balance,currency)}</strong></p>
    <fieldset disabled={locked} className="bill-fields"><label>Tipo de cobro<select value={full?'full':'partial'} onChange={e=>{setFull(e.target.value==='full');setLines([{method:'cash',amount:e.target.value==='full'?order.balance.toFixed(2):'',reference:''}])}}><option value="full">Liquidar balance</option><option value="partial">Registrar abono</option></select></label>
    {lines.map((line,i)=><div className="bill-method" key={i}><label>Método {i+1}<select value={line.method} onChange={e=>update(i,{method:e.target.value as CollectionMethod['method'],reference:''})}><option value="cash">Efectivo</option><option value="debit">Débito</option><option value="credit">Crédito</option><option value="transfer">Transferencia</option></select></label>
      <label>Monto<input inputMode="decimal" value={line.amount} onChange={e=>update(i,{amount:e.target.value})}/></label>
      {line.method==='transfer'&&<label>Referencia<input maxLength={60} value={line.reference} onChange={e=>update(i,{reference:e.target.value})}/></label>}
      {lines.length>1&&<button className="secondary" onClick={()=>setLines(rows=>rows.filter((_,j)=>i!==j))}>Quitar método {i+1}</button>}</div>)}
    <button className="secondary" disabled={lines.length>=12} onClick={()=>setLines([...lines,{method:'cash',amount:'',reference:''}])}>Agregar otro método</button></fieldset>
    {Number.isFinite(total)&&<p>Total del cobro <strong>{money(total/100,currency)}</strong> · Saldo posterior {money((balance-total)/100,currency)}</p>}
    {total>balance&&<p role="alert">El importe supera el saldo pendiente.</p>}
    {error&&<p className="error" role="alert">{error}</p>}
    <footer><button disabled={locked} className="secondary" onClick={close}>Cancelar</button><button disabled={!valid||busy} className="primary" onClick={()=>void submit()}>{busy?'Registrando…':locked?'Verificar y reintentar':'Confirmar cobro'}</button></footer>
  </dialog>
}
