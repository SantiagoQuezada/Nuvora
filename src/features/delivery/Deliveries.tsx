import { useState } from 'react'
import { ActionForm, Empty, field } from '../../components/Actions'
import type { Customer, Delivery, DeliveryStatus, Laundry, Order } from '../../lib/models'
import { client, result } from '../../lib/supabase'
import { IssueDeliveryCode } from './IssueDeliveryCode'

const labels: Record<DeliveryStatus,string> = { scheduled: 'Programada', in_transit: 'En camino', delivered: 'Realizada', failed: 'Fallida' }

export function Deliveries({ laundry, deliveries, orders, customers, refresh }: {
  laundry: Laundry; deliveries: Delivery[]; orders: Order[]; customers: Customer[]; refresh: () => Promise<void>
}) {
  const [filter,setFilter] = useState('')
  const eligible = orders.filter(item => item.status !== 'cancelled')
  const visible = deliveries.filter(item => !filter || item.status === filter)
  return <div className="stack">
    <section className="panel"><h2>Programar retiro o entrega</h2>
      {eligible.length ? <ActionForm label="Programar" tone="create" success="Servicio de delivery programado correctamente." onSubmit={async data => {
        const order = eligible.find(item => item.id === field(data,'order'))
        const customer = customers.find(item => item.id === order?.customer_id)
        if (!order || !customer) throw new Error('Selecciona un pedido con cliente.')
        await result(client().from('deliveries').insert({
          laundry_id: laundry.id, order_id: order.id, ...(order.branch_id?{branch_id:order.branch_id}:{}), courier_id: field(data,'courier') || null,
          contact_name: customer.name, phone: customer.phone, direction: field(data,'direction'), address: field(data,'address'),
          scheduled_at: new Date(field(data,'schedule')).toISOString(),
        }))
        await refresh()
      }}>
        <label>Pedido<select name="order">{eligible.map(item => <option key={item.id} value={item.id}>#{item.id.slice(0,8)} · {customers.find(customer => customer.id === item.customer_id)?.name}</option>)}</select></label>
        <label>Tipo<select name="direction"><option value="pickup">Retiro</option><option value="dropoff">Entrega</option></select></label>
        <label>Dirección<input name="address" minLength={5} maxLength={300} required /></label>
        <label>Fecha y hora<input name="schedule" type="datetime-local" required /></label>
        <label>ID del repartidor<input name="courier" /></label>
      </ActionForm> : <Empty>Primero registra un pedido activo.</Empty>}
    </section>
    <section className="panel"><div className="heading-row"><h2>Agenda de delivery</h2>
      <label>Estado<select value={filter} onChange={event => setFilter(event.target.value)}><option value="">Todos</option>
        {Object.entries(labels).map(([key,label]) => <option key={key} value={key}>{label}</option>)}
      </select></label></div>
      {visible.length ? <ul className="rows">{visible.map(item => <li key={item.id}>
        <div><strong>{item.direction === 'pickup' ? 'Retiro' : 'Entrega'} · {item.contact_name}</strong>
          <p>{item.address}</p>{item.branchName&&<p className="muted">{item.branchName}</p>}<p className="muted">{new Date(item.scheduled_at).toLocaleString('es')} · {labels[item.status]}{item.phone && ' · ' + item.phone}</p>
          <p className="muted">{item.courier_id ? 'Repartidor asignado' : 'Sin repartidor'}</p>
        </div>
        {item.courier_id && (item.status === 'scheduled' || item.status === 'in_transit') &&
          <IssueDeliveryCode key={item.courier_id} laundryId={laundry.id} deliveryId={item.id} />}
        {item.status !== 'delivered' && <ActionForm label="Actualizar" tone="edit" success="Servicio de delivery actualizado correctamente."
          confirm={{title:'Actualizar delivery',message:'¿Guardar los cambios de este servicio de delivery?',action:'Guardar cambios'}} onSubmit={async data => {
          const status = field(data,'status')
          const courierId = field(data,'courier')
          const schedule = field(data,'schedule')
          await result(client().from('deliveries').update({
            status, ...(courierId ? { courier_id: courierId } : {}),
            ...(schedule ? { scheduled_at: new Date(schedule).toISOString() } : {}),
          }).eq('laundry_id',laundry.id).eq('id',item.id).eq('status',item.status).select('id').single())
          await refresh()
        }}>
          <label>Estado<select name="status">
            <option value={item.status}>{labels[item.status]}</option>
            {item.status === 'scheduled' && <option value="in_transit">En camino</option>}
            {item.status === 'in_transit' && <option value="failed">Fallida</option>}
            {item.status === 'failed' && <option value="scheduled">Programada</option>}
          </select></label>
          <label>Nuevo repartidor<input name="courier" maxLength={36} /></label><label>Nueva fecha<input name="schedule" type="datetime-local" /></label>
        </ActionForm>}
      </li>)}</ul> : <Empty>Todavía no hay retiros ni entregas.</Empty>}
    </section>
  </div>
}
