import {Skeleton} from '../../components/Loading'
import {useEffect,useRef,useState} from 'react'
import {Activity,X} from 'lucide-react'
import {client,result} from '../../lib/supabase'

const labels:Record<string,string>={
  invoice_drafted:'Preparó un borrador',invoice_draft_discarded:'Descartó un borrador',draft_discount_changed:'Cambió un descuento',
  draft_terms_changed:'Cambió las condiciones de una factura',invoice_issued:'Emitió una factura',
  payment_confirmed:'Registró un cobro',payment_funds_applied:'Aplicó fondos disponibles',payment_voided:'Anuló un cobro',
  payment_refunded:'Registró una devolución',credit_issued:'Emitió una nota de crédito',service_tax_changed:'Configuró un impuesto',
  order_created:'Creó una orden',order_edited:'Corrigió una orden',order_status:'Actualizó una orden',
  order_cancelled:'Canceló una orden',payment_recorded:'Registró un cobro',
  cash_register_created:'Creó una caja',cash_register_changed:'Editó una caja',cash_register_enabled:'Activó una caja',
  cash_register_disabled:'Desactivó una caja',cash_staff_changed:'Actualizó responsables de caja',
  cash_shift_opened:'Abrió un turno de caja',cash_shift_finished:'Finalizó provisionalmente un turno de caja',
  delivery_scheduled:'Programó un retiro o entrega',delivery_updated:'Actualizó un retiro o entrega',
  delivery_completed:'Completó un retiro o entrega',expense_created:'Registró un gasto',expense_removed:'Eliminó un gasto',
  branch_created:'Creó una sucursal',branch_edited:'Editó una sucursal',branch_enabled:'Activó una sucursal',
  branch_disabled:'Archivó una sucursal',branch_deleted:'Eliminó una sucursal',staff_created:'Alta de usuario',staff_edited:'Edición de usuario',
  staff_enabled:'Activación de usuario',staff_disabled:'Desactivación de usuario',access_granted:'Acceso concedido',
  access_removed:'Acceso retirado',recovery_requested:'Recuperación solicitada',initial_password_changed:'Cambio de contraseña inicial',
}
type Event={id:number;action:string;occurred_at:string;branches:{name:string}|null}
type Totals={orders_handled:number;deliveries_completed:number;payments_recorded:number}
type Props={shop:string;member:string;branch?:string;compact?:boolean}

export function StaffActivity({shop,member,branch,compact=false}:Props){
  const [activity,setActivity]=useState<{events:Event[];totals?:Totals}>()
  const [error,setError]=useState('')
  useEffect(()=>{
    let current=true
    setActivity(undefined);setError('')
    const query=client().from('audit_log').select('id,action,occurred_at,branches(name)').eq('laundry_id',shop)
      .or('actor_id.eq.'+member+',and(entity_id.eq.'+member+',action.in.(staff_created,staff_edited,staff_enabled,staff_disabled,access_granted,access_removed,recovery_requested))')
    const recent=result((branch?query.eq('branch_id',branch):query).order('occurred_at',{ascending:false})
      .order('id',{ascending:false}).limit(compact?5:20).returns<Event[]>())
    const totals=compact?Promise.resolve(undefined):result(client().rpc('staff_financial_activity_totals',{shop,member,branch:branch??null})).then((rows:Totals[]|null)=>rows?.[0])
    Promise.all([recent,totals]).then(([events,totals])=>{
      if(current)setActivity({events:events??[],totals})
    }).catch(()=>{if(current)setError('Actividad reciente no disponible.')})
    return ()=>{current=false}
  },[shop,member,branch,compact])
  return <section className="space-y-3" aria-label="Actividad reciente">
    <h3 className="flex items-center gap-2 font-semibold"><Activity size={16}/> Actividad reciente</h3>
    {error?<p role="status">{error}</p>:!activity?<Skeleton kind="profile">Cargando actividad…</Skeleton>:<>
      {activity.totals&&<dl className="grid grid-cols-2 gap-3"><div><dt>Órdenes atendidas</dt><dd className="font-semibold">{activity.totals.orders_handled}</dd></div><div><dt>Retiros y entregas realizados</dt><dd className="font-semibold">{activity.totals.deliveries_completed}</dd></div><div><dt>Cobros registrados</dt><dd className="font-semibold">{activity.totals.payments_recorded}</dd></div></dl>}
      {!!activity.events.length?<ul className="rows">{activity.events.map(event=><li key={event.id}>
        <div><strong>{labels[event.action]??'Actividad registrada'}</strong>{event.branches&&<p className="muted">{event.branches.name}</p>}</div>
        <time dateTime={event.occurred_at} className="muted">{new Date(event.occurred_at).toLocaleString('es-DO')}</time>
      </li>)}</ul>:<p className="muted">Todavía no hay actividad registrada.</p>}
    </>}
  </section>
}

export function StaffActivityDialog({name,close,...props}:Props&{name:string;close:()=>void}){
  const dialog=useRef<HTMLDialogElement>(null)
  useEffect(()=>{dialog.current?.showModal()},[])
  return <dialog className="order-editor" ref={dialog} aria-label={'Actividad de '+name} onCancel={event=>{event.preventDefault();close()}}>
    <header className="flex items-center justify-between"><h2>{name}</h2><button aria-label="Cerrar" onClick={close}><X size={17}/></button></header>
    <div className="p-5"><StaffActivity {...props}/></div>
  </dialog>
}
