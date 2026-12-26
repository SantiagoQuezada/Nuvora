import {Skeleton} from '../../components/Loading'
import { useEffect,useState } from 'react'
import { ActionForm, Empty, field } from '../../components/Actions'
import type { DeliveryStatus, Laundry } from '../../lib/models'
import { client, result } from '../../lib/supabase'
import { IssueDeliveryCode } from './IssueDeliveryCode'
import {useDeliveryPage} from './useDeliveryPage'

const labels: Record<DeliveryStatus,string> = { scheduled: 'Programada', in_transit: 'En camino', delivered: 'Realizada', failed: 'Fallida' }

type DeliveryOrder={id:string;branch_id:string;customer_id:string;order_number:string;customer_name:string;phone:string|null}
export function Deliveries({ laundry,branchId,branches,refresh }: {
  laundry: Laundry;branchId?:string;branches?:{id:string;name:string}[];refresh: () => Promise<void>
}) {
  const [filter,setFilter] = useState<DeliveryStatus|''>('')
  const agenda=useDeliveryPage(laundry.id,branchId,filter?[filter]:[],branches)
  const [search,setSearch]=useState('')
  const [orderPage,setOrderPage]=useState(0)
  const [selected,setSelected]=useState<DeliveryOrder>()
  const [orders,setOrders]=useState<{key:string;rows:DeliveryOrder[];error:boolean}>()
  const orderKey=search+':'+orderPage
  useEffect(()=>{
    const controller=new AbortController()
    const timer=window.setTimeout(()=>{
      result(client().rpc('workspace_delivery_order_search',{shop:laundry.id,branch:branchId??null,search:search.slice(0,120),page_start:orderPage*25}).abortSignal(controller.signal)).then(rows=>{if(!controller.signal.aborted)setOrders({key:orderKey,rows:rows as DeliveryOrder[],error:false})}).catch(()=>{if(!controller.signal.aborted)setOrders({key:orderKey,rows:[],error:true})})
    },200)
    return ()=>{window.clearTimeout(timer);controller.abort()}
  },[laundry.id,branchId,orderKey,search,orderPage])
  const eligible=orders?.key===orderKey?orders.rows.slice(0,25):[]
  const activeSelection=selected??eligible[0]
  const choices=activeSelection&&!eligible.some(item=>item.id===activeSelection.id)?[activeSelection,...eligible]:eligible
  const update=async()=>{agenda.reload();await refresh()}
  return <div className="stack">
    <section className="panel"><h2>Programar retiro o entrega</h2>
      <div className="delivery-search"><label>Buscar pedido<input type="search" value={search} placeholder="Orden, cliente, documento o teléfono" onChange={e=>{setSearch(e.target.value);setOrderPage(0);setSelected(undefined)}}/></label>
      {orders?.key!==orderKey?<p role="status" className="muted">Buscando pedidos…</p>:orders.error?<p role="alert">No se pudo consultar los pedidos. Modifica la búsqueda para reintentar.</p>:null}
      {(orderPage>0||(orders?.key===orderKey&&orders.rows.length>25))&&<div className="order-list-pages"><button className="secondary" disabled={!orderPage} onClick={()=>setOrderPage(n=>n-1)}>Anterior</button><span>Página {orderPage+1}</span><button className="secondary" disabled={orders?.key!==orderKey||orders.rows.length<=25} onClick={()=>setOrderPage(n=>n+1)}>Siguiente</button></div>}</div>
      {choices.length ? <ActionForm label="Programar" tone="create" success="Servicio de delivery programado correctamente." onSubmit={async data => {
        const order = choices.find(item => item.id === field(data,'order'))
        if (!order) throw new Error('Selecciona un pedido con cliente.')
        await result(client().from('deliveries').insert({
          laundry_id: laundry.id, order_id: order.id, ...(order.branch_id?{branch_id:order.branch_id}:{}), courier_id: field(data,'courier') || null,
          contact_name: order.customer_name, phone: order.phone, direction: field(data,'direction'), address: field(data,'address'),
          scheduled_at: new Date(field(data,'schedule')).toISOString(),
        }))
        await update()
      }}>
        <label>Pedido<select name="order" value={activeSelection?.id??''} onChange={e=>setSelected(choices.find(item=>item.id===e.target.value))}>{choices.map(item => <option key={item.id} value={item.id}>{item.order_number??'#'+item.id.slice(0,8)} · {item.customer_name}</option>)}</select></label>
        <label>Tipo<select name="direction"><option value="pickup">Retiro</option><option value="dropoff">Entrega</option></select></label>
        <label>Dirección<input name="address" minLength={5} maxLength={300} required /></label>
        <label>Fecha y hora<input name="schedule" type="datetime-local" required /></label>
        <label>ID del repartidor<input name="courier" /></label>
      </ActionForm> : orders?.key===orderKey&&!orders.error&&<Empty>No hay pedidos activos que coincidan con la búsqueda.</Empty>}
    </section>
    <section className="panel"><div className="heading-row"><h2>Agenda de delivery</h2>
      <label>Estado<select value={filter} onChange={event => setFilter(event.target.value as DeliveryStatus|'')}><option value="">Todos</option>
        {Object.entries(labels).map(([key,label]) => <option key={key} value={key}>{label}</option>)}
      </select></label></div>
      {agenda.loading?<Skeleton kind="list">Consultando agenda…</Skeleton>:agenda.error?<p role="alert">{agenda.error} <button className="secondary" onClick={agenda.reload}>Reintentar</button></p>:agenda.rows.length ? <ul className="rows">{agenda.rows.map(item => <li key={item.id}>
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
          await update()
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
      {agenda.total>20&&<footer className="order-list-pages"><button className="secondary" disabled={!agenda.page||agenda.loading} onClick={()=>agenda.setPage(n=>n-1)}>Anterior</button><span>Página {agenda.page+1} de {Math.ceil(agenda.total/20)}</span><button className="secondary" disabled={(agenda.page+1)*20>=agenda.total||agenda.loading} onClick={()=>agenda.setPage(n=>n+1)}>Siguiente</button></footer>}
    </section>
  </div>
}
