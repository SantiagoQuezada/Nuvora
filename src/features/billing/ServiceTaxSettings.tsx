import {Skeleton} from '../../components/Loading'
import {Settings2} from 'lucide-react'
import {useEffect,useRef,useState,type FormEvent} from 'react'
import type {BillingApi} from './billingApi'
import {useActionSuccess} from '../../components/ActionFeedback'
import {useConfirmation} from '../../components/useConfirmation'

type Rule={
  id:string;name:string;classification:'taxable'|'exempt'|'not_subject'|null
  included:boolean|null;code:string|null;taxName:string|null;rate:number|null
}

export function ServiceTaxSettings({api,close}:{api:BillingApi;close:()=>void}){
  const dialog=useRef<HTMLDialogElement>(null)
  const [services,setServices]=useState<Rule[]>()
  const [rule,setRule]=useState<Rule>()
  const [rate,setRate]=useState('')
  const [pending,setPending]=useState(false)
  const [error,setError]=useState('')
  const success=useActionSuccess()
  const {ask,confirmation}=useConfirmation()
  const saving=useRef(false)
  const taxable=rule?.classification==='taxable'
  const rateValue=rate.replace(',','.')
  const valid=!!rule?.classification&&(!taxable||(!!rule.taxName?.trim()&&/^[a-zA-Z0-9_-]{1,24}$/.test(rule.code??'')
    &&/^\d{1,3}(\.\d{1,4})?$/.test(rateValue)&&Number(rateValue)<=100))

  function select(service?:Rule){
    setRule(service)
    setRate(service?.rate==null?'':String(service.rate))
  }

  useEffect(()=>{
    dialog.current?.showModal()
    let current=true
    api<Rule[]>('tax_services',{}).then(rows=>{if(current){setServices(rows);select(rows[0])}})
      .catch(e=>{if(current)setError(e.message)})
    return ()=>{current=false}
  },[api])

  async function save(event:FormEvent){
    event.preventDefault()
    if(!valid||!rule||saving.current)return
    saving.current=true
    setPending(true)
    setError('')
    try{
      if(!await ask({title:'Actualizar impuesto',message:'¿Guardar los cambios de impuestos para '+rule.name+'?',action:'Guardar impuesto'}))return
      await api('tax_save',{
        service:rule.id,classification:rule.classification,included:rule.included,
        name:rule.taxName,code:rule.code,rate:rateValue,
      })
      success('Impuesto actualizado correctamente.')
      const updated=await api<Rule[]>('tax_services',{})
      setServices(updated)
      select(updated.find(service=>service.id===rule.id))
    }catch(e){setError(e instanceof Error?e.message:'No se pudo guardar la configuración.')}
    finally{saving.current=false;setPending(false)}
  }

  return <dialog ref={dialog} className="order-editor bill-dialog billing-workflow-dialog" aria-labelledby="tax-title"
    onCancel={e=>{e.preventDefault();if(!saving.current)close()}}>
    <header className="billing-dialog-title"><span className="billing-icon"><Settings2 size={20}/></span><div><h2 id="tax-title">Impuestos por servicio</h2>
    <p>La configuración se aplica a los borradores de todas las sucursales de la lavandería.</p></div></header>
    {!services&&!error&&<Skeleton kind="form">Consultando servicios…</Skeleton>}
    {services?.length===0&&<p>Agrega un servicio para configurar su impuesto.</p>}
    <form onSubmit={save}>
      {rule&&<fieldset className="bill-fields" disabled={pending}>
        <label>Servicio<select value={rule.id} onChange={e=>select(services?.find(service=>service.id===e.target.value))}>
          {services?.map(s=><option key={s.id} value={s.id}>{s.name}</option>)}
        </select></label>
        <label>Tratamiento<select value={rule.classification??''} onChange={e=>setRule({...rule,classification:e.target.value as Rule['classification']})}>
          <option value="" disabled>Selecciona el tratamiento</option>
          <option value="taxable">Gravado</option><option value="exempt">Exento</option><option value="not_subject">No sujeto</option>
        </select></label>
        {taxable&&<>
          <label>Código<input required maxLength={24} value={rule.code??''} onChange={e=>setRule({...rule,code:e.target.value.toUpperCase()})}/></label>
          <label>Nombre del impuesto<input required maxLength={80} value={rule.taxName??''} onChange={e=>setRule({...rule,taxName:e.target.value})}/></label>
          <label>Tasa (%)<input required inputMode="decimal" maxLength={8} value={rate} onChange={e=>setRate(e.target.value)}/></label>
          <label>Precio del catálogo<select value={rule.included?'included':'excluded'} onChange={e=>setRule({...rule,included:e.target.value==='included'})}>
            <option value="excluded">Impuesto adicional</option><option value="included">Impuesto incluido</option>
          </select></label>
        </>}
      </fieldset>}
      {error&&<p className="billing-message is-error" role="alert">{error}</p>}
      <footer><button type="button" disabled={pending} className="secondary" onClick={close}>Cerrar</button>
        <button data-action="edit" className="primary" disabled={!valid||pending}>{pending?'Guardando…':'Guardar impuesto'}</button></footer>
    </form>
    {confirmation}
  </dialog>
}
