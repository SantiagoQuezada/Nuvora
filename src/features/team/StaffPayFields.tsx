import {Skeleton} from '../../components/Loading'
import {useEffect,useState} from 'react'
import {client,result} from '../../lib/supabase'

export type PayTerms={kind:'salary'|'commission';value:number}
export function StaffPayFields({shop,member,currency,change,pending}:{shop:string;member?:string;currency:string;change:(value:PayTerms|null)=>void;pending:(busy:boolean)=>void}){
  const [kind,setKind]=useState<PayTerms['kind']|''>('')
  const [amount,setAmount]=useState('')
  const [state,setState]=useState(member?'loading':'ready')
  useEffect(()=>{
    if(!member)return
    let active=true
    pending(true)
    result(client().rpc('staff_pay_terms',{shop,member})).then((rows:PayTerms[]|null)=>{
      if(!active)return
      const pay=rows?.[0]
      setKind(pay?.kind??'');setAmount(pay?String(pay.value):'');setState('ready')
    }).catch(()=>{if(active)setState('error')}).finally(()=>{if(active)pending(false)})
    return ()=>{active=false}
  },[shop,member,pending])
  if(state==='loading')return <Skeleton kind="form">Cargando compensación…</Skeleton>
  if(state!=='ready')return <p className="muted sm:col-span-2" role="status">Compensación no disponible.</p>
  function update(next:PayTerms['kind']|'',value:string){
    setKind(next);setAmount(value)
    change(next?{kind:next,value:Number(value)}:null)
  }
  return <section className="grid gap-2 sm:col-span-2 sm:grid-cols-2" aria-label="Compensación">
    <label>Compensación <small>Opcional</small><select value={kind} onChange={event=>update(event.target.value as PayTerms['kind']|'','')}>
      <option value="">Sin registrar</option><option value="salary">Salario ({currency})</option><option value="commission">Comisión (%)</option>
    </select></label>
    {kind&&<label>{kind==='salary'?'Monto del salario':'Porcentaje de comisión'}<input type="number" value={amount} min=".01"
      max={kind==='salary'?'9999999999.99':'100'} step=".01" required onChange={event=>update(kind,event.target.value)}/></label>}
  </section>
}
