import {useState} from 'react'
import {client} from '../../../lib/supabase'
import {OrderEditor} from '../../orders/OrderEditor'
import type {OrderQuote} from '../../../lib/models'
import {RouteFields,route} from '../Schedule'
import type {Ticket} from '../Search'
import type {Row,Seat} from './api'

export function Convert({row,scope,cancel,submit}:{row:Row;scope:Seat;cancel:()=>void;submit:(body:object)=>Promise<void>}){
 const [delivery,plan]=useState<object>()
 const [notice,explain]=useState('')
 if(!row.customer)return <p role='alert'>Falta la referencia del cliente. Actualiza la lista.</p>
 if(row.mode==='both'&&!delivery)return <form className="dv-stack" onSubmit={e=>{
  e.preventDefault()
  try{
   const leg=route(new FormData(e.currentTarget),'dropoff')
   if(!leg.courier)throw Error('Elige el repartidor de la entrega.')
   plan(leg)
  }catch(e){explain(e instanceof Error?e.message:'Revisa el horario')}
 }}>
   <p>Revisa los datos de la entrega antes de crear la orden. Se conserva la tarifa pactada y la fecha debe respetar su vigencia.</p>
   <RouteFields ticket={{name:row.contact,address:row.address,contact_phone:''} as Ticket} scope={scope} prefix="dropoff" title="Entrega después del procesamiento"/>
   {notice&&<p role="alert">{notice}</p>}
   <button className="primary">Continuar a recepción de prendas</button>
  </form>
 return <OrderEditor customers={[]} services={[]} currency="DOP" close={cancel}
  source={{id:row.customer,name:row.person,note:['Transporte '+row.tag,'Bultos verificados: '+row.counted,row.instructions].filter(Boolean).join(' · ').slice(0,590)}}
  discardDraftOnSave quote={async customer=>{
    const {data,error}=await client().rpc('quote_catalog_order',{shop:scope.shop,branch:scope.branch,customer})
    if(error)throw Error('Consulta de precios no disponible. Volver a intentar.')
    return data as OrderQuote[]
  }} save={async draft=>{
    if(draft.customerId!==row.customer)throw Error('La solicitud pertenece a otro cliente.')
    await submit({leg:row.id,revision:row.revision,visit_revision:row.route_version,customer:row.customer,
     due:draft.due,priority:draft.priority,notes:draft.notes,lines:draft.lines,return_leg:delivery})
  }}/>
}
