import {ActionForm} from '../../components/Actions'
import {client} from '../../lib/supabase'
import {signOut} from './signOut'
import {minimumPasswordLength,maximumPasswordBytes,passwordError} from '../../../supabase/functions/_shared/passwordPolicy'

export function InitialPassword(){
  return <main className="gate"><section className="panel">
    <h1>Cambia tu contraseña inicial</h1>
    <p className="muted">Elige una contraseña nueva de al menos 12 caracteres para entrar a Nuvora.</p>
    <ActionForm label="Guardar contraseña" tone="edit" success="Contraseña actualizada correctamente."
      confirm={{title:'Actualizar contraseña',message:'¿Guardar la nueva contraseña de tu cuenta?',action:'Guardar contraseña'}} onSubmit={async form=>{
      const password=String(form.get('password')??'')
      const validation=passwordError(password)
      if(validation)throw Error(validation)
      if(password!==form.get('confirmation'))throw Error('Las contraseñas no coinciden.')
      const {data,error}=await client().functions.invoke('create-staff',{body:{action:'change-initial-password',password}})
      if(error||!data?.changed){
        const response=error?.context instanceof Response?await error.context.json().catch(()=>null):null
        if(error?.context?.status===409){await signOut();return}
        throw Error(response?.error??'No se pudo confirmar el cambio.')
      }
      await signOut()
    }}>
      <label>Nueva contraseña<input type="password" name="password" autoComplete="new-password" minLength={minimumPasswordLength} maxLength={maximumPasswordBytes} required/></label>
      <label>Repetir contraseña<input type="password" name="confirmation" autoComplete="new-password" minLength={minimumPasswordLength} maxLength={maximumPasswordBytes} required/></label>
    </ActionForm>
    <ActionForm label="Cerrar sesión" onSubmit={()=>signOut()}>{null}</ActionForm>
  </section></main>
}
