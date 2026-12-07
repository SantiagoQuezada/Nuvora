import {UserRound} from 'lucide-react'
import {field} from '../../components/Actions'
import {FieldError,ManagementForm} from '../../components/ManagementForm'
import {client} from '../../lib/supabase'

const validName=/^[\p{L}\p{M}]+(?:[ .’'-][\p{L}\p{M}]+)*$/u

export function AccountName({firstName,lastName}:{firstName:string;lastName:string}){
  return <section className="panel management-page" aria-labelledby="personal-title">
    <header className="management-heading"><span className="management-icon"><UserRound size={20}/></span><div><h1 id="personal-title">Datos de cuenta</h1><p>Tu nombre se muestra en el menú y en el perfil.</p></div></header>
    <ManagementForm confirm={{title:'Actualizar nombre',message:'¿Guardar los cambios de tu nombre y apellidos?',action:'Guardar cambios'}} validate={data=>{
      const errors:Record<string,string>={}
      if(!validName.test(field(data,'firstName'))||field(data,'firstName').length>80)errors.firstName='Escribe tu nombre. Puedes usar letras, espacios, guiones y apóstrofos.'
      if(!validName.test(field(data,'lastName'))||field(data,'lastName').length>80)errors.lastName='Escribe tus apellidos. Puedes usar letras, espacios, guiones y apóstrofos.'
      if(!errors.lastName&&[field(data,'firstName'),field(data,'lastName')].join(' ').length>100)errors.lastName='El nombre completo debe tener hasta 100 caracteres.'
      return errors
    }} save={async data=>{
      const first_name=field(data,'firstName'),last_name=field(data,'lastName')
      const {error}=await client().auth.updateUser({data:{first_name,last_name,personal_display_name:first_name+' '+last_name}})
      if(error)throw Error('No se pudo guardar tu nombre. Vuelve a intentarlo.')
    }} success="Tu nombre se actualizó correctamente.">{errors=><>
      <label>Nombre *<input name="firstName" autoComplete="given-name" defaultValue={firstName} maxLength={80} required aria-invalid={!!errors.firstName} aria-describedby={errors.firstName?'first-name-error':undefined}/><FieldError id="first-name-error" message={errors.firstName}/></label>
      <label>Apellidos *<input name="lastName" autoComplete="family-name" defaultValue={lastName} maxLength={80} required aria-invalid={!!errors.lastName} aria-describedby={errors.lastName?'last-name-error':undefined}/><FieldError id="last-name-error" message={errors.lastName}/></label>
      <div className="management-actions"><button type="submit" data-action="edit" className="primary">Guardar cambios</button></div>
    </>}</ManagementForm>
  </section>
}
