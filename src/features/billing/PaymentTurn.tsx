import {useEffect,useState} from 'react'
import {Wallet} from 'lucide-react'
import {ManagementSelect} from '../../components/ManagementForm'
import {shiftCode} from '../cash/cashApi'
import type {BillingApi} from './billingApi'

export type CashTurn={id:string;number:number;register:string;branch:string;branch_id:string;currency:string;expected:number}
export type TurnOptions={enabled:boolean;turns:CashTurn[];methods?:{code:string;name:string;requires_reference:boolean}[]}
export function usePaymentTurn(api:BillingApi,currency:string,required=true){
  const [choice,setChoice]=useState('')
  const [options,setOptions]=useState<TurnOptions>()
  const [error,setError]=useState('')
  const [version,setVersion]=useState(0)
  useEffect(()=>{
    if(!required)return
    let current=true
    void api<TurnOptions>('cash_turns',{currency}).then(data=>{
      if(current)setOptions(data?.enabled?data:{enabled:false,turns:[]})
    }).catch(error=>{if(current)setError(error.message)})
    return ()=>{current=false}
  },[api,currency,required,version])
  const turn=options?.turns.length===1?options.turns[0]:options?.turns.find(row=>row.id===choice)
  return {options,error,choice,turn,setChoice,ready:!required||!!options&&(!options.enabled||!!turn),
    reload:()=>{setOptions(undefined);setError('');setVersion(value=>value+1)}}
}
export function PaymentTurn({state,disabled=false}:{state:ReturnType<typeof usePaymentTurn>;disabled?:boolean}){
  if(state.options&&!state.options.enabled)return null
  return <div className="billing-hint stack">
    <strong><Wallet size={15} aria-hidden="true"/> Caja del movimiento</strong>
    {state.error?<span role="alert">{state.error}</span>:!state.options?<span role="status">Consultando turnos…</span>:
      !state.options.turns.length?<span role="alert">Abre un turno autorizado en Caja antes de recibir o devolver dinero.</span>:
        state.options.turns.length===1?<span>{state.turn?.register} · {shiftCode(state.turn!.number)}</span>:
          <label>Turno de caja<ManagementSelect value={state.choice} disabled={disabled} onChange={event=>state.setChoice(event.target.value)}>
            <option value="">Selecciona una caja</option>
            {state.options.turns.map(turn=><option key={turn.id} value={turn.id}>{turn.register} · {shiftCode(turn.number)}</option>)}
          </ManagementSelect></label>}
    {(state.error||state.options?.turns.length===0)&&<button type="button" className="secondary" disabled={disabled} onClick={state.reload}>Actualizar turnos</button>}
  </div>
}
