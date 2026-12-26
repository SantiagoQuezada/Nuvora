import {Skeleton} from '../../components/Loading'
import {useEffect,useState} from 'react'
import {ShieldCheck} from 'lucide-react'
import {field} from '../../components/Actions'
import {FieldError,ManagementForm,ManagementSelect} from '../../components/ManagementForm'
import {useActionSuccess} from '../../components/ActionFeedback'
import {assuranceLevel,discardPendingTotp,enrollTotp,totpFactors,verifyTotp} from './mfaApi'

type Factor=Awaited<ReturnType<typeof totpFactors>>[number]

export function AccountSecurity({onVerified}:{onVerified?:()=>void}){
  const [factors,setFactors]=useState<Factor[]>()
  const [setup,setSetup]=useState<Awaited<ReturnType<typeof enrollTotp>>>()
  const [verifiedSession,setVerifiedSession]=useState(false)
  const [error,setError]=useState('')
  const [busy,setBusy]=useState(false)
  const [version,setVersion]=useState(0)
  const notify=useActionSuccess()

  useEffect(()=>{
    let active=true
    Promise.all([totpFactors(),assuranceLevel()]).then(([items,level])=>{
      if(active){setFactors(items);setVerifiedSession(level.currentLevel==='aal2');setError('')}
    }).catch((failure:Error)=>{if(active)setError(failure.message)})
    return ()=>{active=false}
  },[version])

  const verified=factors?.filter(factor=>factor.status==='verified')??[]
  const pending=factors?.filter(factor=>factor.status==='unverified')??[]

  async function startSetup(){
    if(busy)return
    setBusy(true);setError('')
    try{setSetup(await enrollTotp())}
    catch(failure){setError((failure as Error).message)}
    finally{setBusy(false)}
  }

  async function cancelPending(ids:string[]){
    if(busy)return
    setBusy(true);setError('')
    try{for(const id of ids)await discardPendingTotp(id);setSetup(undefined);setVersion(n=>n+1)}
    catch(failure){setError((failure as Error).message);setVersion(n=>n+1)}
    finally{setBusy(false)}
  }

  return <section className="company-section" aria-labelledby="account-security-title">
    <h2 id="account-security-title"><ShieldCheck size={18} aria-hidden="true"/> Seguridad de la cuenta</h2>
    <p className="muted">Protege tu cuenta con un autenticador de códigos de seis dígitos.</p>
    {error&&<p className="management-alert" role="alert">{error} <button className="secondary" onClick={()=>setVersion(n=>n+1)}>Reintentar</button></p>}
    {!factors&&!error&&<Skeleton kind="list">Consultando el autenticador…</Skeleton>}
    {verified.length>0&&<p role="status">Autenticador configurado. {verifiedSession?'Sesión verificada con doble factor.':'Verifica un código para confirmar esta sesión.'}</p>}
    {factors&&verified.length===0&&!setup&&pending.length===0&&<button className="secondary" disabled={busy} onClick={()=>void startSetup()}>Configurar autenticador</button>}
    {factors&&verified.length===0&&!setup&&pending.length>0&&<>
      <p className="muted">Hay una configuración sin verificar. Puedes cancelarla e iniciar una nueva.</p>
      <button className="secondary" disabled={busy} onClick={()=>void cancelPending(pending.map(factor=>factor.id))}>Cancelar configuración pendiente</button>
    </>}
    {setup&&<div className="company-enrollment">
      <img src={setup.image} width={144} height={144} alt="Código QR para añadir Nuvora a tu autenticador"/>
      <p>Escanea el código con tu autenticador o introduce esta clave de configuración.</p><code>{setup.secret}</code>
      <button className="secondary" disabled={busy} onClick={()=>void cancelPending([setup.id])}>Cancelar configuración</button>
    </div>}
    {(setup||verified.length>0)&&<ManagementForm key={setup?.id??'verified'} validate={(data):Record<string,string>=>/^\d{6}$/.test(field(data,'code'))?{}:{code:'Introduce el código de seis dígitos.'}}
      save={async data=>{
        setBusy(true)
        try{
          await verifyTotp(setup?.id??field(data,'factor'),field(data,'code'))
          setSetup(undefined);setFactors(undefined);setVerifiedSession(true);setVersion(n=>n+1);onVerified?.()
          notify('Autenticador verificado correctamente.')
        }finally{setBusy(false)}
      }}>{errors=><>
        {!setup&&<label>Autenticador<ManagementSelect name="factor">{verified.map((factor,index)=><option key={factor.id} value={factor.id}>{factor.friendly_name||'Autenticador '+(index+1)}</option>)}</ManagementSelect></label>}
        <label>Código de autenticación<input name="code" inputMode="numeric" autoComplete="one-time-code" maxLength={6} aria-invalid={!!errors.code} aria-describedby="account-code-error"/><FieldError id="account-code-error" message={errors.code}/></label>
        <div className="management-actions"><button className="primary" disabled={busy}>Verificar autenticador</button></div>
      </>}</ManagementForm>}
  </section>
}
