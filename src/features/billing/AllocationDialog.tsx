import {Skeleton} from '../../components/Loading'
import {useEffect,useRef,useState,type FormEvent} from 'react'
import {Layers3} from 'lucide-react'
import {money} from '../../lib/formatting'
import type {BillingApi} from './billingApi'
import {billingCents} from './billingAmounts'

export type AvailableFund={
  id:string;customer_id:string;customer:string;payment_number:string;paid_at:string
  amount:number;currency:string;refunded:number;available:number;reserved:boolean
}
export type AllocationContext={
  customerId:string;customer:string;currency:string;fund?:AvailableFund
}
export type BatchSelection=AllocationContext&{
  total:number
  targets:{invoice:string;balance:string;amount:string;number:string}[]
}
type Target={id:string;invoice_number:string;due_at:string|null;balance:number;net_total:number;order_number:string}
type Selected={target:Target;amount:string}

export function AllocationDialog({context,api,close,continueToPayment,applied}:{
  context:AllocationContext;api:BillingApi;close:()=>void
  continueToPayment:(selection:BatchSelection)=>void;applied:()=>void
}){
  const dialog=useRef<HTMLDialogElement>(null)
  const sending=useRef(false)
  const key=useRef(crypto.randomUUID())
  const [page,setPage]=useState(0)
  const [rows,setRows]=useState<Target[]>([])
  const [selected,setSelected]=useState<Record<string,Selected>>({})
  const [loading,setLoading]=useState(true)
  const [busy,setBusy]=useState(false)
  const [retry,setRetry]=useState(false)
  const [error,setError]=useState('')
  const entries=Object.values(selected)
  const centsTotal=entries.reduce((total,row)=>total+billingCents(row.amount),0)
  const valid=entries.length>0&&entries.length<=25&&centsTotal<=99999999999999
    &&entries.every(({amount,target})=>billingCents(amount)>0&&billingCents(amount)<=Math.round(target.balance*100))
    &&(!context.fund||centsTotal<=Math.round(context.fund.available*100))
  const fmt=(value:number)=>money(value,context.currency)

  useEffect(()=>{dialog.current?.showModal()},[])
  useEffect(()=>{
    let current=true
    setLoading(true)
    setError('')
    api<Target[]>('batch_targets',{customer:context.customerId,currency:context.currency,page})
      .then(data=>{if(current)setRows(data)})
      .catch(e=>{if(current)setError(e.message)})
      .finally(()=>{if(current)setLoading(false)})
    return ()=>{current=false}
  },[api,context,page])

  function toggle(target:Target){
    setSelected(previous=>{
      const next={...previous}
      if(next[target.id])delete next[target.id]
      else next[target.id]={target,amount:target.balance.toFixed(2)}
      return next
    })
  }

  async function submit(event:FormEvent){
    event.preventDefault()
    if(!valid||sending.current)return
    const selection={
      ...context,total:centsTotal/100,
      targets:entries.map(({target,amount})=>({invoice:target.id,balance:target.balance.toFixed(2),
        amount:(billingCents(amount)/100).toFixed(2),number:target.invoice_number})),
    }
    if(!context.fund){continueToPayment(selection);return}
    sending.current=true
    setBusy(true)
    setError('')
    try{
      await api('apply_funds',{key:key.current,customer:selection.customerId,currency:selection.currency,targets:selection.targets,
        payment:context.fund.id,available:context.fund.available.toFixed(2)})
      applied()
    }catch(e){
      const kind=e&&typeof e==='object'&&'kind' in e?e.kind:'unknown'
      setRetry(kind==='unknown')
      if(kind!=='unknown')key.current=crypto.randomUUID()
      setError(e instanceof Error?e.message:'No se pudo aplicar el saldo a favor.')
    }finally{
      sending.current=false
      setBusy(false)
    }
  }
  return <dialog ref={dialog} className="order-editor bill-dialog billing-workflow-dialog" aria-labelledby="batch-title"
    onCancel={e=>{e.preventDefault();if(!busy)close()}}>
    <header className="billing-dialog-title"><span className="billing-icon"><Layers3 size={20}/></span><div>
      <h2 id="batch-title">{context.fund?'Aplicar saldo a favor':'Seleccionar facturas para cobrar'}</h2>
      <p>{context.customer} · {context.currency}{context.fund&&' · '+context.fund.payment_number}</p>
    </div></header>
    <form onSubmit={submit}>
      {context.fund&&<p className="bill-total">Fondos disponibles <strong>{fmt(context.fund.available)}</strong></p>}
      {loading&&<Skeleton kind="form">Consultando facturas pendientes…</Skeleton>}
      {!loading&&!rows.length&&!error&&<p>Este cliente no tiene facturas pendientes en esta sucursal y moneda.</p>}
      {!loading&&<fieldset className="bill-fields" disabled={busy||retry}>
        <legend>Facturas por vencimiento</legend>
        {rows.slice(0,25).map(row=>{
          const chosen=selected[row.id]
          const invalid=!!chosen&&!(billingCents(chosen.amount)>0&&billingCents(chosen.amount)<=Math.round(row.balance*100))
          return <div key={row.id} className="billing-allocation-row">
            <label className="billing-allocation-choice">
              <input type="checkbox" checked={!!chosen} disabled={!chosen&&entries.length>=25} onChange={()=>toggle(row)}/>
              <span><strong>{row.invoice_number}</strong><small>{row.order_number} · {row.due_at?'Vence '+row.due_at:'Sin vencimiento'}</small></span>
            </label>
            <span>Saldo <strong>{fmt(row.balance)}</strong></span>
            {chosen&&<label>Aplicar {row.invoice_number}<input inputMode="decimal" maxLength={15} aria-invalid={invalid}
              value={chosen.amount} onChange={e=>setSelected(data=>({...data,[row.id]:{...chosen,amount:e.target.value}}))}/>
              {invalid&&<small className="billing-field-error">Usa un importe positivo de hasta {fmt(row.balance)}.</small>}</label>}
          </div>
        })}
        {(page>0||rows.length>25)&&<div className="bill-actions">
          <button type="button" className="secondary" disabled={!page} onClick={()=>setPage(page-1)}>Anterior</button>
          <span>Página {page+1}</span>
          <button type="button" className="secondary" disabled={rows.length<=25} onClick={()=>setPage(page+1)}>Siguiente</button>
        </div>}
      </fieldset>}
      <p className="bill-total" aria-live="polite">{entries.length} seleccionadas · Total <strong>{fmt(Number.isFinite(centsTotal)?centsTotal/100:0)}</strong></p>
      {context.fund&&centsTotal>Math.round(context.fund.available*100)&&<p className="billing-message is-error" role="alert">El total supera los fondos de origen.</p>}
      {error&&<p className="billing-message is-error" role="alert">{error}</p>}
      <footer><button type="button" className="secondary" disabled={busy} onClick={close}>Cerrar</button>
        <button className="primary" disabled={!valid||busy||loading}>
          {busy?'Registrando…':retry?'Verificar aplicación':context.fund?'Confirmar aplicación':'Continuar al cobro'}
        </button></footer>
    </form>
  </dialog>
}
