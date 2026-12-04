import { useEffect, useState } from 'react'
import { ActionForm, field } from '../../components/Actions'
import type { Laundry } from '../../lib/models'
import { client, result } from '../../lib/supabase'

const inputs = [
  ['tax_id','Identificación fiscal',30,'text'], ['phone','Teléfono',40,'tel'],
  ['email','Correo',254,'email'], ['address','Dirección',300,'text'], ['hours','Horario',160,'text'],
] as const
type Store = Partial<Record<(typeof inputs)[number][0],string | null>>

export function StoreSettings({ laundry }: { laundry: Laundry }) {
  const [store,setStore] = useState<Store>()
  const [error,setError] = useState('')
  const [saved,setSaved] = useState(false)
  useEffect(() => {
    let active = true
    result(client().from('store_settings').select('tax_id,phone,email,address,hours').eq('laundry_id',laundry.id).maybeSingle<Store>())
      .then(value => { if (active) setStore(value ?? {}) })
      .catch(() => { if (active) setError('No se pudo cargar la configuración.') })
    return () => { active = false }
  },[laundry.id])
  return <section className="panel"><h2>Datos del negocio</h2>
    <p className="muted">{laundry.name} · {laundry.currency}</p>
    {error ? <p role="alert" className="error">{error}</p> : !store ? <p role="status">Cargando…</p> :
      <ActionForm key={JSON.stringify(store)} label="Guardar datos" onSubmit={async data => {
        const changes = Object.fromEntries(inputs.map(([key]) => [key,field(data,key) || null]))
        const existing = await result(client().from('store_settings').select('laundry_id').eq('laundry_id',laundry.id).maybeSingle())
        if (existing) await result(client().from('store_settings').update(changes).eq('laundry_id',laundry.id).select('laundry_id').single())
        else await result(client().from('store_settings').insert({ laundry_id: laundry.id,...changes }))
        setStore(changes)
        setSaved(true)
      }}>
        {inputs.map(([key,label,max,type]) => <label key={key}>{label}<input name={key} maxLength={max} type={type} defaultValue={store[key] ?? ''} /></label>)}
      </ActionForm>}
    {saved && <p role="status">Cambios guardados.</p>}
  </section>
}
