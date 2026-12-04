import { ActionForm, Empty, field } from '../../components/Actions'
import type { Laundry, Service } from '../../lib/models'
import { client, money, result } from '../../lib/supabase'

export function Services({ laundry, services, manage, refresh }: { laundry: Laundry; services: Service[]; manage: boolean; refresh: () => Promise<void> }) {
  return <div className="stack">
    {manage && <section className="panel"><h2>Nuevo servicio</h2>
      <ActionForm label="Añadir servicio" onSubmit={async data => {
        await result(client().from('services').insert({ laundry_id: laundry.id, name: field(data,'name'), category:field(data,'category'), unit: field(data,'unit'), price: Number(field(data,'price')) }))
        await refresh()
      }}>
        <label>Nombre<input name="name" minLength={2} maxLength={100} required /></label>
        <label>Categoría<select name="category">{["Básico","Especializado","Hogar","Tratamientos","Extras"].map(category=><option key={category}>{category}</option>)}</select></label>
        <label>Unidad<select name="unit"><option value="pieza">Pieza</option><option value="kg">Kilogramo</option><option value="par">Par</option><option value="carga">Carga</option></select></label>
        <label>Precio<input name="price" type="number" min="0" max="9999999999.99" step=".01" required /></label>
      </ActionForm>
    </section>}
    <section className="panel"><h2>Catálogo</h2>
      {services.length ? <ul className="rows">{services.map(service => <li key={service.id}>
        <strong>{service.name}</strong><span>{money(service.price,laundry.currency)} / {service.unit}{!service.active && ' · Inactivo'}</span>
        {manage && <ActionForm label={service.active ? 'Desactivar' : 'Activar'} onSubmit={async () => {
          await result(client().from('services').update({ active: !service.active }).eq('laundry_id',laundry.id).eq('id',service.id).select('id').single())
          await refresh()
        }}>{null}</ActionForm>}
      </li>)}</ul> : <Empty>El catálogo está vacío.</Empty>}
    </section>
  </div>
}
