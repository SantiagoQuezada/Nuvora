import {useEffect,useRef,useState} from 'react'
import {X} from 'lucide-react'
import {modes,day,type Scope} from './agenda'
import {commerce,useCommerce,type Zone,type Price,type Concept} from './commerce'
import {useConfirmation} from '../../components/useConfirmation'
import {useActionSuccess} from '../../components/ActionFeedback'

function ChooseService({scope,initial}:{scope:Scope;initial?:Price}){
 const [current,pick]=useState(initial&&{id:initial.service_id,name:initial.concept})
 const [q,set]=useState('')
 const [page,go]=useState(0)
 const {data,error,refresh}=useCommerce<Concept[]>(scope,'services',{q},page,!current)
 return <div className="dv-full dv-stack">
 <label>Concepto de Facturación{current?<button type="button" onClick={()=>pick(undefined)}>{current.name} · Cambiar</button>:
 <input type="search" placeholder="Buscar servicio del catálogo" value={q} onChange={e=>{set(e.target.value);go(0)}}/>}</label>
 <input name="service" type="hidden" value={current?.id??''}/>
 {!current&&<div className="dv-choice">
 {error?<button type="button" onClick={refresh}>{error} · Reintentar</button>:!data?<small>Buscando…</small>:<>
 {data.slice(0,20).map(c=><button type="button" key={c.id} onClick={()=>pick(c)}>{c.name} · {c.unit}</button>)}
 {!data.length&&<small>Revisa los servicios activos de la sucursal.</small>}
 {!!page&&<button type="button" onClick={()=>go(page-1)}>Anterior</button>}
 {data.length>20&&<button type="button" onClick={()=>go(page+1)}>Más servicios</button>}
 </>}
 </div>}
 </div>
}
export function PriceDialog({scope,kind,zone:z,rate:r,close,done}:{scope:Scope;kind:'zone'|'rate';zone?:Zone;rate?:Price;close:()=>void;done:()=>void}){
 const item=kind==='zone'?z:r
 const [enabled,toggle]=useState(item?.active??true)
 const [error,warn]=useState('')
 const [busy,lock]=useState(false)
 const ref=useRef<HTMLDialogElement>(null)
 const {ask,confirmation}=useConfirmation()
 const notify=useActionSuccess()
 useEffect(()=>{ref.current?.showModal()},[])
 const title=(item?'Editar ':'Nueva ')+(kind==='zone'?'zona':'tarifa')
 async function save(form:FormData){
  lock(true);warn('')
  try{
   const data:Record<string,string|boolean|number|undefined>={id:item?.id,revision:item?.revision,active:enabled}
   form.forEach((v,k)=>{data[k]=String(v).trim()})
   if(kind==='rate'){
    data.zone=z?.id
    data.authorized=form.has('authorized')
    data.mode=r?.mode??data.mode
    if(!data.service)throw Error('Elige un servicio de catálogo autorizado.')
    if(data.end&&String(data.end)<String(data.start))throw Error('El fin de vigencia debe ser igual o posterior al inicio.')
    if(Number(data.amount)===0&&String(data.reason??'').length<4)throw Error('Explica por qué se autoriza el servicio gratuito.')
   }else{
    if(Boolean(data.km_from)!==Boolean(data.km_to)||Number(data.km_to)<=Number(data.km_from)&&data.km_from)throw Error('Completa ambos límites. El máximo debe superar al mínimo.')
   }
   if(!await ask({title,action:'Guardar',message:enabled?'¿Confirmas esta configuración? Se conservarán los servicios ya programados.':'Se impedirá su uso en nuevas programaciones. ¿Continuar?',danger:!enabled}))return
   await commerce(scope,kind,data);notify('Configuración guardada.');done()
  }catch(e){warn(e instanceof Error?e.message:'No se pudo guardar.')}finally{lock(false)}
 }
 return <dialog ref={ref} aria-labelledby="dv-rate-dialog" className="dv-dialog dv-commerce" onCancel={e=>{e.preventDefault();if(!busy)close()}}>
 <header className="dv-top"><h2 id="dv-rate-dialog">{title}</h2><button type="button" aria-label="Cerrar" onClick={close} disabled={busy}><X size={18}/></button></header>
 <form onSubmit={e=>{e.preventDefault();const form=new FormData(e.currentTarget);if(!busy)void save(form)}}>
 <fieldset disabled={busy} className="dv-fields">
 {kind==='zone'?<>
 <label>Código<input name="code" autoCapitalize="characters" defaultValue={z?.code} maxLength={20} required placeholder="Código único"/></label>
 <label>Nombre de zona<input required name="name" defaultValue={z?.name} minLength={2} maxLength={90}/></label>
 <label className="dv-full">Sectores atendidos<input name="sectors" required minLength={2} maxLength={500} defaultValue={z?.sectors}/></label>
 <label className="dv-full">Descripción<input name="description" maxLength={300} defaultValue={z?.description}/></label>
 <label>Distancia mínima (km)<input type="number" step="0.01" min={0} max={9999.98} name="km_from" defaultValue={z?.km_from??''}/></label>
 <label>Límite superior excluido (km)<input type="number" step="0.01" min={0.01} max={9999.99} name="km_to" defaultValue={z?.km_to??''}/></label>
 <label>Prioridad de la lista<input type="number" name="priority" min={0} max={999} defaultValue={z?.priority??0} required/></label></>:<>
 <strong className="dv-full">{z?.name}</strong>
 <label>Modalidad comercial<select name="mode" defaultValue={r?.mode} disabled={!!r} required>{Object.entries(modes).map(([k,t])=><option value={k} key={k}>{t}</option>)}</select></label>
 <label>Importe (DOP)<input type="number" name="amount" min={0} max={999999999999.99} step="0.01" required defaultValue={r?.amount}/></label>
 <label>Inicio de vigencia<input name="start" type="date" required defaultValue={r?.start_day??day()} lang="es-DO"/></label>
 <label>Hasta inclusive<input name="end" type="date" defaultValue={r?.end_day??''} lang="es-DO"/></label>
 <ChooseService scope={scope} initial={r}/>
 <label className="dv-full">Justificación de gratuidad<input name="reason" maxLength={240} defaultValue={r?.free_reason??''}/></label>
 <label className="dv-full dv-check"><input type="checkbox" name="authorized" required/>Autorizo el importe y las reglas fiscales y comerciales existentes de este servicio, incluidos los descuentos compatibles.</label></>}
 <label className="dv-check"><input type="checkbox" checked={enabled} onChange={e=>toggle(e.target.checked)}/>Activa</label>
 {error&&<p role="alert" className="dv-full">{error}</p>}
 <div className="dv-end dv-full"><button type="button" onClick={close}>Cancelar</button><button className="primary" type="submit">Guardar</button></div>
 </fieldset></form>{confirmation}</dialog>
}
