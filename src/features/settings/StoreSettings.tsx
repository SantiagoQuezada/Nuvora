import { useEffect, useState } from 'react'
import { ActionForm, field } from '../../components/Actions'
import type { Laundry } from '../../lib/models'
import { client, result } from '../../lib/supabase'
import {prepareInvoiceLogo} from './invoiceLogo'

const inputs = [
  ['legal_name','Razón social',160,'text'],
  ['tax_id','Identificación fiscal',30,'text'], ['phone','Teléfono',40,'tel'],
  ['email','Correo',254,'email'], ['address','Dirección',300,'text'], ['hours','Horario',160,'text'],
] as const
type Store = Partial<Record<(typeof inputs)[number][0] | 'invoice_logo',string | null>>

export function StoreSettings({ laundry }: { laundry: Laundry }) {
  const [store,setStore] = useState<Store>()
  const [error,setError] = useState('')
  const [saved,setSaved] = useState(false)
  useEffect(() => {
    let active = true
    result(client().from('store_settings').select('legal_name,tax_id,phone,email,address,hours,invoice_logo').eq('laundry_id',laundry.id).maybeSingle<Store>())
      .then(value => { if (active) setStore(value ?? {}) })
      .catch(() => { if (active) setError('No se pudo cargar la configuración.') })
    return () => { active = false }
  },[laundry.id])
  return <section className="panel"><h2>Datos del negocio</h2>
    <p className="muted">{laundry.name} · {laundry.currency}</p>
    {error ? <p role="alert" className="error">{error}</p> : !store ? <p role="status">Cargando…</p> :
      <ActionForm key={JSON.stringify(store)} label="Guardar datos" tone="edit"
        confirm={{title:'Actualizar datos de la lavandería',message:'¿Guardar los cambios de configuración de '+laundry.name+'?',action:'Guardar cambios'}}
        success="Datos de la lavandería actualizados correctamente." onSubmit={async data => {
        const file=data.get('invoice_logo')
        const name=field(data,'legal_name')
        if(name&&name.length<2)throw Error('La razón social necesita al menos dos caracteres.')
        const logo=file instanceof File&&file.size>0?await prepareInvoiceLogo(file)
          :data.has('remove_logo')?null:store.invoice_logo??null
        if(logo && logo!==store.invoice_logo){
          const blob=await (await fetch(logo)).blob()
          const {error}=await client().functions.invoke('invoice-logo',{
            body:blob,headers:{'Content-Type':'image/jpeg','x-logo-shop':laundry.id},
          })
          if(error)throw Error('No fue posible verificar la seguridad del logo.')
        }
        const changes:Store = {...Object.fromEntries(inputs.map(([key]) => [key,field(data,key) || null])),invoice_logo:logo}
        const existing = await result(client().from('store_settings').select('laundry_id').eq('laundry_id',laundry.id).maybeSingle())
        if (existing) await result(client().from('store_settings').update(changes).eq('laundry_id',laundry.id).select('laundry_id').single())
        else await result(client().from('store_settings').insert({ laundry_id: laundry.id,...changes }))
        setStore(changes)
        setSaved(true)
      }}>
        {store.invoice_logo&&<img src={store.invoice_logo} className="invoice-profile-logo" alt="Logo actual de la lavandería"/>}
        <label>Logo de facturas y recibos<input name="invoice_logo" type="file" accept="image/jpeg,image/png,image/webp"/>
          <small>JPG, PNG o WebP, hasta 4 MB. Se aplicará a documentos nuevos.</small>
        </label>
        {store.invoice_logo&&<label><input type="checkbox" name="remove_logo"/> Quitar logo actual</label>}
        {inputs.map(([key,label,max,type]) => <label key={key}>{label}<input name={key} maxLength={max} type={type} defaultValue={store[key] ?? ''} /></label>)}
      </ActionForm>}
    {saved && <p role="status">Cambios guardados.</p>}
  </section>
}
