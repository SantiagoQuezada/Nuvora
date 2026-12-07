export type StaffWorkProfile={
  nationality?:string|null
  phone?:string|null
  started_on?:string|null
  address?:string|null
  emergency_name?:string|null
  emergency_phone?:string|null
  shift?:string|null
  notes?:string|null
}

export function StaffWorkFields({work,nationality}:{work?:StaffWorkProfile;nationality:boolean}){
  return <>
    {nationality&&<label>Nacionalidad *<input name="nationality" defaultValue={work?.nationality??''} required minLength={2} maxLength={60}/></label>}
    <h3 className="font-semibold sm:col-span-2">Contacto</h3>
    <label>Teléfono / WhatsApp <small>Recomendado</small><input type="tel" name="phone" maxLength={20} defaultValue={work?.phone??''} placeholder="809 555 0100"/></label>
    <label>Dirección <small>Opcional</small><input name="address" maxLength={300} defaultValue={work?.address??''}/></label>
    <label>Contacto de emergencia <small>Opcional</small><input name="emergency_name" maxLength={120} defaultValue={work?.emergency_name??''}/></label>
    <label>Teléfono de emergencia <small>Opcional</small><input type="tel" name="emergency_phone" maxLength={20} defaultValue={work?.emergency_phone??''}/></label>
    <h3 className="font-semibold sm:col-span-2">Datos laborales</h3>
    <label>Fecha de ingreso <small>Recomendado</small><input type="date" name="started_on" min="1900-01-01" defaultValue={work?.started_on??''}/></label>
    <label>Turno <small>Opcional</small><select name="shift" defaultValue={work?.shift??''}><option value="">Sin asignar</option><option value="morning">Mañana</option><option value="afternoon">Tarde</option><option value="night">Noche</option></select></label>
    <h3 className="font-semibold sm:col-span-2">Notas</h3>
    <label className="sm:col-span-2">Notas internas <small>Opcional</small><textarea name="notes" rows={3} maxLength={600} defaultValue={work?.notes??''}/></label>
  </>
}
