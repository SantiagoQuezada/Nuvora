import {Skeleton} from '../../components/Loading'
import { useEffect,useState } from 'react'
import { ActionForm, Empty, field } from '../../components/Actions'
import type { Laundry } from '../../lib/models'
import { client, result } from '../../lib/supabase'
import {useCommand,slot,useReceipts} from './agenda'
import {useDeliveryPage} from './useDeliveryPage'

export function CourierWorkspace({ laundry,branchId,refresh }: {
  laundry: Laundry;branchId?:string;refresh: () => Promise<void>
}) {
  const [history, setHistory] = useState(false)
  const request=useCommand()
 const receipt=useReceipts({shop:laundry.id,branch:branchId})
  const agenda=useDeliveryPage(laundry.id,branchId,history?['delivered','failed']:['scheduled','in_transit'])
  const [activeCount,setActiveCount]=useState<number>()
  useEffect(()=>{if(!history&&!agenda.loading&&!agenda.error)setActiveCount(agenda.total)},[history,agenda.loading,agenda.error,agenda.total])
  const update=async()=>{agenda.reload();await refresh()}
  return <div className="stack">
    {receipt&&<p role="status">{receipt}</p>}
    <div className="heading-row"><div><h1>Mis entregas</h1><p className="muted">{laundry.name}</p></div>
      <button className="secondary" onClick={update}>Actualizar</button>
    </div>
    <div className="quick-tabs" aria-label="Estado de la agenda">
      <button aria-pressed={!history} onClick={() => setHistory(false)}>Activas ({activeCount??'—'})</button>
      <button aria-pressed={history} onClick={() => setHistory(true)}>Historial</button>
    </div>
    {agenda.loading?<Skeleton kind="list">Consultando entregas…</Skeleton>:agenda.error?<p role="alert">{agenda.error} <button className="secondary" onClick={agenda.reload}>Reintentar</button></p>:agenda.rows.length===0&&<Empty>{history ? 'No hay movimientos finalizados.' : 'No tienes movimientos asignados.'}</Empty>}
    {agenda.rows.map(item => {
      const phone = item.phone?.replace(/[^+0-9]/g,'')
      return <section className="panel courier-card" key={item.id}>
        <div className="heading-row"><span className="status-pill">{item.direction === 'pickup' ? 'Retiro' : 'Entrega'}</span>
          <span className="muted">{slot(item)}</span>
        </div>
        {history ? <p>{item.status === 'delivered' ? 'Realizada' : 'No realizada'}</p> : <>
          <h2>{item.contact_name}</h2>
          <p>{item.address}{item.landmark && <small> · {item.landmark}</small>}{item.instructions && <small> · {item.instructions}</small>}</p>
          {phone && /^\+?\d{5,20}$/.test(phone) && <a className="secondary contact" href={'tel:' + phone}>Llamar al contacto</a>}
          {item.status === 'scheduled' && item.can_start===false ? <p>En espera de preparación de la orden.</p> : item.status === 'scheduled' ? <ActionForm label="Iniciar recorrido" tone="advance" success="Recorrido iniciado correctamente."
            confirm={{title:'Iniciar recorrido',message:'¿Confirmas que ya estás en camino para este servicio?',action:'Iniciar recorrido',tone:'advance'}} onSubmit={async data => {
            await request({shop:laundry.id,branch:item.branch_id},'start',{id:item.id,status:item.status,revision:item.revision,reason:field(data,'reason')})
            await update()
          }}>{null}</ActionForm> : <>
            <ActionForm label="Confirmar con código" tone="advance" success="Servicio de delivery completado correctamente."
              confirm={{title:'Completar servicio',message:'¿Confirmas que realizaste este servicio y deseas validar el código?',action:'Validar código',tone:'advance'}} onSubmit={async data => {
              const ok = await result(client().rpc('complete_delivery',{
                p_laundry: laundry.id, p_delivery: item.id, p_code: field(data,'code'),
              }))
              if (!ok) throw new Error('El código es incorrecto, expiró o alcanzó el límite de intentos.')
              await update()
            }}>
              <label>Código del cliente<input name="code" inputMode="numeric" autoComplete="off" pattern="[0-9]{8}" maxLength={8} required /></label>
            </ActionForm>
            <details><summary>No pude completar el movimiento</summary>
              <ActionForm label="Registrar intento fallido" tone="edit" success="Intento fallido registrado correctamente."
                confirm={{title:'Registrar intento fallido',message:'¿Confirmas que no se pudo completar este servicio?',action:'Registrar intento'}} onSubmit={async data => {
                await request({shop:laundry.id,branch:item.branch_id},'fail',{id:item.id,status:item.status,revision:item.revision,reason:field(data,'reason')})
                await update()
              }}><label>Motivo<input name="reason" required minLength={4} maxLength={300}/></label></ActionForm>
            </details>
          </>}
        </>}
      </section>
    })}
    {agenda.total>20&&<footer className="order-list-pages"><button className="secondary" disabled={!agenda.page||agenda.loading} onClick={()=>agenda.setPage(n=>n-1)}>Anterior</button><span>Página {agenda.page+1} de {Math.ceil(agenda.total/20)}</span><button className="secondary" disabled={(agenda.page+1)*20>=agenda.total||agenda.loading} onClick={()=>agenda.setPage(n=>n+1)}>Siguiente</button></footer>}
  </div>
}
