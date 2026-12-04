import {useEffect,useRef} from 'react'
import {ClipboardList,X} from 'lucide-react'
import type {Order} from '../../lib/models'
import {money} from '../../lib/supabase'
export function OrderActions({order,currency,onClose,cancel,edit}:{order:Order;currency:string;onClose:()=>void;edit?:()=>void;cancel?:()=>void}){
  const dialog=useRef<HTMLDialogElement>(null)
  useEffect(()=>{dialog.current?.showModal()},[])
  return <dialog ref={dialog} className="order-editor payment-dialog" aria-label="Detalle de la orden" onCancel={e=>{e.preventDefault();onClose()}}>
    <header><h2><ClipboardList size={16}/> Detalle de la orden</h2><button aria-label="Cerrar" onClick={onClose}><X size={18}/></button></header>
    <div className="payment-body"><strong>{order.id.startsWith('ORD-')?order.id:'#'+order.id.slice(0,8)}</strong>
      {order.order_items?.map(item=><p key={item.position}>{item.article&&item.article+' · '}{item.service_name} × {item.quantity} {item.unit}</p>)}
      <p>Total · {money(order.total,currency)}</p><p>{order.paid_at?'Pagado':'Pendiente de pago'}</p>
      {order.notes&&<p>{order.notes}</p>}{edit&&<button className="primary" onClick={edit}>Editar orden</button>}{cancel&&<button className="cancel-order" onClick={cancel}>Cancelar orden</button>}</div>
  </dialog>
}
