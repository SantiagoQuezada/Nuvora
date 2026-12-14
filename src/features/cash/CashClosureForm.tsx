import {ClipboardCheck,FileLock2,RotateCcw} from 'lucide-react'
import {FieldError,ManagementForm} from '../../components/ManagementForm'
import {closureMoney} from './cashClosureApi'
import type {ClosingTurn,ClosureOperation,ClosureSection} from './cashClosureApi'

const note=(data:FormData,name:string)=>String(data.get(name)??'').trim()
export const countResult=(difference:number)=>difference===0?'Cuadrado':difference>0?'Sobrante':'Faltante'

export function CountTotals({expected,counted,difference,currency}:{expected:number;counted:number;difference:number;currency:string}){
  return <dl className="cash-close-totals">
    <div><dt>Efectivo esperado</dt><dd>{closureMoney(expected,currency)}</dd></div>
    <div><dt>Efectivo contado</dt><dd>{closureMoney(counted,currency)}</dd></div>
    <div><dt>Diferencia</dt><dd className="cash-close-result" data-result={Math.sign(difference)}>{countResult(difference)} · {closureMoney(difference,currency)}</dd></div>
  </dl>
}

export function CashClosureForm({turn,section,supervisor,submit}:{turn:ClosingTurn;section:ClosureSection;supervisor:boolean;
  submit:(op:ClosureOperation,payload:object)=>Promise<void>
}){
  const legacy=!turn.denominations
  if(legacy&&(section==='counts'||!supervisor))return <p className="management-alert" role="status">
    Un supervisor puede cerrar este turno anterior en {turn.currency} desde Cierres registrando el total físico contado.
  </p>
  if(section==='counts'&&turn.close)return <p className="muted">Completa el arqueo final desde Cierres.</p>
  if(section==='closures'&&!turn.close)return <ManagementForm validate={()=>({})}
    confirm={{title:'Solicitar cierre',message:'La caja dejará de recibir movimientos en este turno hasta cancelar o confirmar el cierre.',action:'Solicitar cierre',tone:'advance'}}
    save={()=>submit('request',{})}>{()=><div className="cash-close-actions">
      <p className="muted">{legacy?'Solicita el cierre y registra el efectivo contado en la moneda original del turno.':
        'Solicita el cierre para fijar el efectivo esperado y comenzar el arqueo final.'}</p>
      <button className="primary" data-action="advance"><FileLock2 size={16}/> Solicitar cierre</button>
    </div>}</ManagementForm>

  const denominationKeys=[...(turn.denominations??[])].reverse().map(String)
  const final=section==='closures'
  return <>
    {turn.count?<section className="cash-close-review" aria-label="Revisión del conteo">
      <h4>Conteo final de {turn.count.actor}</h4>
      <CountTotals {...turn.count} currency={turn.currency}/>
      {turn.count.notes&&<p><strong>Observaciones</strong> {turn.count.notes}</p>}
      {turn.can_cancel&&<p className="muted">Si el conteo es incorrecto, cancela la solicitud, inicia un nuevo cierre y cuenta de nuevo. El arqueo anterior quedará en el historial.</p>}
      {turn.count.justification&&<p><strong>Justificación del conteo</strong> {turn.count.justification}</p>}
      {supervisor?<ManagementForm validate={(data):Record<string,string>=>{
        const reason=note(data,'reason')
        return turn.count!.difference!==0&&reason.length<3?{reason:'Escribe una justificación y la resolución administrativa de la diferencia.'}:{}
      }} confirm={{title:'Confirmar cierre definitivo',message:'Se guardará el comprobante con el conteo y el saldo del turno. El turno no podrá reabrirse.',action:'Cerrar definitivamente',tone:'advance'}}
        save={data=>submit('confirm',{reason:note(data,'reason')})}>{errors=><>
        <label>Resolución administrativa {turn.count!.difference!==0?'*':'(opcional)'}
          <textarea name="reason" maxLength={500} placeholder="Explica la diferencia y la decisión tomada." aria-invalid={!!errors.reason} aria-describedby={errors.reason?'cash-close-reason-error':undefined}/>
          <FieldError id="cash-close-reason-error" message={errors.reason}/></label>
        <div className="cash-close-actions"><button className="primary" data-action="advance"><FileLock2 size={16}/> Cerrar definitivamente</button></div>
      </>}</ManagementForm>:<p className="muted">La administración debe revisar el conteo y autorizar el cierre.</p>}
    </section>:<ManagementForm validate={(data):Record<string,string>=>{
      if(legacy){
        const errors:Record<string,string>={}
        if(!/^\d{1,14}(\.\d{1,2})?$/.test(note(data,'legacy_total').replace(',','.')))errors.legacy_total='Introduce un total de hasta dos decimales.'
        if(note(data,'reason').length<3)errors.reason='Justifica el conteo supervisado.'
        return errors
      }
      const invalid=denominationKeys.find(key=>!/^\d{1,9}$/.test(note(data,'cash-'+key)||'0'))
      return invalid?{['cash-'+invalid]:'Introduce una cantidad entera entre 0 y 999 999 999.'}:{}
    }} confirm={{title:final?'Confirmar arqueo final':'Confirmar arqueo de control',
      message:'El conteo se guardará con el saldo calculado en Caja. Verifica las cantidades antes de confirmar.',action:'Confirmar conteo',tone:'create'}}
      save={data=>submit(final?'final':'control',{...(legacy?{legacy_total:note(data,'legacy_total').replace(',','.')}:
        {counts:Object.fromEntries(denominationKeys.map(key=>[key,Number(note(data,'cash-'+key)||'0')]))}),
        notes:note(data,'notes'),reason:note(data,'reason')})}>{errors=><>
      <p className="muted">{legacy?'Cuenta el efectivo físicamente e indica el total en la moneda original del turno. Verás la diferencia al confirmar.':
        'Indica la cantidad de piezas de cada denominación. Verás el resultado después de confirmar.'}</p>
      {legacy?<label>Total físico contado · {turn.currency}<input name="legacy_total" inputMode="decimal" maxLength={17}
        aria-invalid={!!errors.legacy_total} aria-describedby={errors.legacy_total?'cash-legacy-total-error':undefined}/>
        <FieldError id="cash-legacy-total-error" message={errors.legacy_total}/></label>:<div className="cash-denominations">{denominationKeys.map(key=><label key={key}>{closureMoney(Number(key),turn.currency)}
        <input name={'cash-'+key} inputMode="numeric" maxLength={9} placeholder="0" aria-invalid={!!errors['cash-'+key]}
          aria-describedby={errors['cash-'+key]?'cash-denomination-'+key:undefined}/>
        <FieldError id={'cash-denomination-'+key} message={errors['cash-'+key]}/></label>)}</div>}
      <div className="cash-form-grid"><label>Observaciones<textarea name="notes" maxLength={500}/></label>
        <label>Justificación del conteo {legacy&&'*'}<textarea name="reason" maxLength={500} aria-invalid={!!errors.reason}
          aria-describedby={errors.reason?'cash-legacy-reason-error':undefined}/>
          <FieldError id="cash-legacy-reason-error" message={errors.reason}/></label></div>
      <div className="cash-close-actions"><button className="primary" data-action="create"><ClipboardCheck size={16}/> Confirmar conteo</button></div>
    </>}</ManagementForm>}
    {final&&turn.can_cancel&&<details className="cash-close-cancel">
      <summary><RotateCcw size={15}/> Cancelar solicitud de cierre</summary>
      <ManagementForm validate={(data):Record<string,string>=>note(data,'cancel_reason').length<3?{cancel_reason:'Indica un motivo de al menos 3 caracteres.'}:{}}
        confirm={{title:'Cancelar cierre pendiente',message:'El turno volverá a recibir movimientos. El arqueo anterior quedará en el historial. Inicia otro cierre para registrar un conteo nuevo.',action:'Cancelar solicitud',danger:true}}
        save={data=>submit('cancel',{reason:note(data,'cancel_reason')})}>{errors=><>
        <label>Motivo de cancelación<textarea name="cancel_reason" maxLength={500} aria-invalid={!!errors.cancel_reason}
          aria-describedby={errors.cancel_reason?'cash-close-cancel-error':undefined}/><FieldError id="cash-close-cancel-error" message={errors.cancel_reason}/></label>
        <div className="cash-close-actions"><button className="primary" data-action="delete">Cancelar solicitud</button></div>
      </>}</ManagementForm>
    </details>}
  </>
}
