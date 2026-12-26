import type {Order} from '../../lib/models'
import {client} from '../../lib/supabase'
import type {OrderDraft} from './OrderEditor'

function unknownSave():never{
  throw new Error('Sin confirmación. Reintenta sin cambiar los datos. Si la orden ya existe, se recuperará con el mismo identificador.',{cause:'unconfirmed'})
}

// Keep only an opaque request key, never the customer's notes or the order contents.
export async function receive(shop:string,seat:string|undefined,draft:OrderDraft,order?:Order){
  const branch=order?.branch_id??seat
  if(!branch)throw Error('Selecciona una sucursal antes de registrar la orden.')
  const api=client()
  const actor=(await api.auth.getSession()).data.session?.user.id
  if(!actor)throw Error('Vuelve a iniciar sesión.')
  const key=['intake',shop,branch,actor,order?.id??'new'].join(':')
  const previous=sessionStorage.getItem(key)
  const request=previous??draft.requestId
  if(previous&&previous!==draft.requestId){
    const {data,error}=await api.rpc('find_order_request',{shop,branch,request_id:previous})
    if(error)unknownSave()
    if(data){
      sessionStorage.removeItem(key)
      throw new Error('La solicitud anterior ya se guardó. Verifica la lista antes de confirmar una orden diferente.')
    }
  }
  sessionStorage.setItem(key,request)
  const {data,error,status}=await api.rpc('receive_order',{shop,branch,request_id:request,person:draft.customerId,due:draft.due,
    priority:draft.priority,notes:draft.notes,lines:draft.lines,ticket:order?.id??null,expected:order?.revision??null,expected_state:order?.status??null})
  if(error&&(status===0||status>=500||status===408||status===429)){
    const recovered=await api.rpc('find_order_request',{shop,branch,request_id:request})
    if(recovered.error||!recovered.data)unknownSave()
  }else if(!error&&!data)unknownSave()
  if(sessionStorage.getItem(key)===request)sessionStorage.removeItem(key)
  if(error?.code==='P4091')throw new Error('El envío anterior ya fue registrado con otros datos. Revisa la orden en el listado.')
  return data||status===0||status>=500||status===408||status===429?null:error
}
