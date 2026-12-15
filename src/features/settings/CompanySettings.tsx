import {useEffect,useState} from 'react'
import {Building2,ShieldCheck} from 'lucide-react'
import {field} from '../../components/Actions'
import {FieldError,ManagementForm,ManagementSelect} from '../../components/ManagementForm'
import type {Laundry,Role} from '../../lib/models'
import {enrollTotp,readAdministration,renameCompany,updateHandoff,verifiedTotp,verifyTotp,type CompanyAdministration} from './companyApi'
import './company.css'

const expires=new Intl.DateTimeFormat('es-DO',{timeZone:'America/Santo_Domingo',dateStyle:'medium',timeStyle:'short'})
type Factor=Awaited<ReturnType<typeof verifiedTotp>>[number]

export function CompanySettings({company,role,refresh}:{company:Laundry;role:Role;refresh:()=>void}){
  const [administration,setAdministration]=useState<CompanyAdministration>()
  const [version,setVersion]=useState(0)
  const [loadError,setLoadError]=useState('')
  const reload=()=>setVersion(n=>n+1)
  useEffect(()=>{
    let active=true
    readAdministration(company.id).then(data=>{if(active){setAdministration(data);setLoadError('')}})
      .catch((error:Error)=>{if(active)setLoadError(error.message)})
    return ()=>{active=false}
  },[company.id,role,version])
  const owner=role==='owner'

  return <section className="panel management-page company-settings" aria-labelledby="company-title">
    <header className="management-heading">
      <span className="management-icon"><Building2 size={20}/></span><div><h1 id="company-title">Empresa</h1><p>{company.name}</p></div>
    </header>
    <div className="company-section">
      <h2>Datos generales</h2>
      <dl className="company-facts"><div><dt>Moneda</dt><dd>{company.currency}</dd></div>
        <div><dt>Zona horaria</dt><dd>America/Santo_Domingo</dd></div></dl>
      {owner&&<ManagementForm key={company.name} success="Datos de empresa actualizados."
        validate={data=>{const length=field(data,'name').length;const errors:Record<string,string>={}
          if(length<2||length>100)errors.name='Escribe un nombre de 2 a 100 caracteres.'
          return errors}}
        save={async data=>{await renameCompany(company.id,field(data,'name'));refresh()}}>{errors=><>
        <label>Nombre de la empresa<input name="name" defaultValue={company.name} maxLength={100} aria-invalid={!!errors.name}
          aria-describedby={errors.name?'company-name-error':undefined}/><FieldError id="company-name-error" message={errors.name}/></label>
        <div className="management-actions"><button className="primary" data-action="edit">Guardar nombre</button></div>
      </>}</ManagementForm>}
    </div>
    {loadError?<p className="management-alert" role="alert">{loadError} <button className="secondary" onClick={reload}>Reintentar</button></p>:
      !administration?<p className="muted" role="status">Consultando la administración general…</p>:
      (owner||administration.pending)&&<CompanyHandoff key={administration.pending?.id??'empty'} shop={company.id} owner={owner}
        administration={administration} refresh={()=>{reload();refresh()}}/>}
  </section>
}

function CompanyHandoff({shop,owner,administration,refresh}:{shop:string;owner:boolean;administration:CompanyAdministration;refresh:()=>void}){
  const [factors,setFactors]=useState<Factor[]>()
  const [setup,setSetup]=useState<Awaited<ReturnType<typeof enrollTotp>>>()
  const [error,setError]=useState('')
  const [busy,setBusy]=useState(false)
  const [editing,setEditing]=useState(false)
  const pending=administration.pending
  const action=pending?(owner?'cancel':'accept'):'offer'
  const title={offer:'Proponer transferencia',accept:'Aceptar administración general',cancel:'Cancelar transferencia'}[action]
  useEffect(()=>{
    if(!editing)return
    let subscribed=true
    verifiedTotp().then(data=>{if(subscribed)setFactors(data)}).catch((failure:Error)=>{if(subscribed)setError(failure.message)})
    return ()=>{subscribed=false}
  },[editing])

  async function startSetup(){
    if(busy)return
    setBusy(true);setError('')
    try{setSetup(await enrollTotp())}
    catch(failure){setError((failure as Error).message)}
    finally{setBusy(false)}
  }

  return <section className="company-section" aria-labelledby="company-admin">
    <h2 id="company-admin"><ShieldCheck size={18} aria-hidden="true"/> Administración general</h2>
    {pending&&<p>{pending.outgoing} propuso transferir la administración a {pending.incoming}. Vence el {expires.format(new Date(pending.expires_at))}.</p>}
    {pending&&<p className="muted">{pending.reason}</p>}
    {!pending&&!administration.candidates.length&&<p className="muted">La transferencia requiere un gerente activo con correo confirmado y una sucursal asignada.</p>}
    {(pending||administration.candidates.length>0)&&!editing&&<button className="secondary" onClick={()=>setEditing(true)}>{title}</button>}
    {editing&&<>
      <p className="muted">Ambas cuentas deben confirmar su identidad. Al aceptar, la cuenta anterior queda desactivada y se conserva su historial.</p>
      {error&&<p className="management-alert" role="alert">{error} <button className="secondary" onClick={()=>{
        setError('');void verifiedTotp().then(setFactors).catch((failure:Error)=>setError(failure.message))
      }}>Reintentar</button></p>}
      {!factors&&!error&&<p className="muted" role="status">Consultando el autenticador…</p>}
      {factors?.length===0&&!setup&&<button className="secondary" disabled={busy} onClick={()=>void startSetup()}>Configurar autenticador</button>}
      {setup&&<div className="company-enrollment">
        <img src={setup.image} width={144} height={144} alt="Código QR para añadir Nuvora a tu autenticador"/>
        <p>Escanea el código con tu autenticador o introduce esta clave de configuración.</p><code>{setup.secret}</code>
      </div>}
      {(setup||!!factors?.length)&&<ManagementForm validate={data=>{
        const errors:Record<string,string>={}
        if(action==='offer'&&!field(data,'candidate'))errors.candidate='Selecciona un gerente.'
        if(action==='offer'&&field(data,'reason').length<5)errors.reason='Escribe un motivo de al menos 5 caracteres.'
        if(!/^\d{6}$/.test(field(data,'code')))errors.code='Introduce el código de seis dígitos.'
        return errors
      }} confirm={{title,message:action==='accept'?'Obtendrás acceso empresarial. El administrador anterior perderá su acceso a la empresa.':
        action==='cancel'?'La propuesta dejará de estar disponible para el gerente.':'El gerente deberá aceptar con su propio autenticador.',action:title}}
        save={async data=>{
          const factor=setup?.id??field(data,'factor')
          await verifyTotp(factor,field(data,'code'))
          if(setup){setSetup(undefined);setFactors(await verifiedTotp())}
          await updateHandoff(shop,action,pending?.id??field(data,'candidate'),action==='offer'?field(data,'reason'):undefined)
          setEditing(false);refresh()
        }}>{errors=><>
        {action==='offer'&&<>
          <label>Gerente<ManagementSelect name="candidate" aria-invalid={!!errors.candidate} aria-describedby="company-candidate-error">
            <option value="">Selecciona un gerente</option>{administration.candidates.map(candidate=><option key={candidate.id} value={candidate.id}>{candidate.name}</option>)}
          </ManagementSelect><FieldError id="company-candidate-error" message={errors.candidate}/></label>
          <label>Motivo<textarea name="reason" maxLength={300} aria-invalid={!!errors.reason} aria-describedby="company-reason-error"/>
            <FieldError id="company-reason-error" message={errors.reason}/></label>
        </>}
        {!setup&&<label>Autenticador<ManagementSelect name="factor">{factors?.map((factor,index)=><option key={factor.id} value={factor.id}>
          {factor.friendly_name||'Autenticador '+(index+1)}</option>)}</ManagementSelect></label>}
        <label>Código de autenticación<input name="code" inputMode="numeric" autoComplete="one-time-code" maxLength={6}
          aria-invalid={!!errors.code} aria-describedby="company-code-error"/><FieldError id="company-code-error" message={errors.code}/></label>
        <div className="management-actions"><button type="button" className="secondary"
          onClick={()=>{setEditing(false);setSetup(undefined);setError('')}}>Volver</button><button className="primary">{title}</button></div>
      </>}</ManagementForm>}
    </>}
  </section>
}