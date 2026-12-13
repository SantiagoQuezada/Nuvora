import {useRef,useState} from 'react'
import {ArchiveRestore,Trash2} from 'lucide-react'
import {useConfirmation} from '../../components/useConfirmation'
import {useActionSuccess} from '../../components/ActionFeedback'
import {client} from '../../lib/supabase'

type BranchSummary={id:string;name:string;active:boolean}
type Usage={history:boolean;assigned:boolean;pending:boolean;cash_open?:boolean}
type Action='delete'|'archive'|'restore'

const changes:Record<Action,{title:string;label:string;success:string}> = {
  delete:{title:'Eliminar sucursal',label:'Eliminar definitivamente',success:'Sucursal eliminada correctamente.'},
  archive:{title:'Archivar sucursal',label:'Archivar sucursal',success:'Sucursal archivada. Su historial sigue disponible.'},
  restore:{title:'Reactivar sucursal',label:'Reactivar sucursal',success:'Sucursal reactivada.'},
}

export function BranchRetirement({shop,branch,onChanged}:{
  shop:string;branch:BranchSummary;onChanged:(message:string,action:Action)=>Promise<void>
}){
  const {ask,confirmation}=useConfirmation()
  const success=useActionSuccess()
  const pending=useRef(false)
  const [busy,setBusy]=useState(false)
  const [error,setError]=useState('')

  async function request(action:'inspect'|Action){
    const {data,error}=await client().rpc('manage_branch_retirement',{p_shop:shop,p_branch:branch.id,p_action:action})
    if(error?.code==='42501')throw Error('Solo el propietario puede eliminar, archivar o reactivar sucursales.')
    if(error?.code==='PGRST202')throw Error('La administración de bajas todavía no está habilitada en la base de datos.')
    if(error?.code==='P0001')throw Error(error.message)
    if(error)throw Error('No se pudo comprobar el cambio. Actualiza la lista de sucursales antes de reintentar.')
    return data
  }

  async function change(){
    if(pending.current)return
    pending.current=true
    setBusy(true)
    setError('')
    try{
      let action:Action='restore'
      let detail='Volverá a estar disponible para operar y para el personal asignado.'
      if(branch.active){
        const usage=await request('inspect') as Usage
        if(usage.cash_open)throw Error('Finaliza los turnos de caja abiertos antes de archivar la sucursal.')
        if(usage.pending)throw Error('Completa las órdenes y entregas pendientes antes de retirar esta sucursal.')
        if(usage.history||usage.assigned){
          action='archive'
          detail=usage.history
            ?'Tiene historial de actividad. Al archivarla conservarás sus registros y se detendrá el registro de nuevas operaciones.'
            :'Tiene personal asignado. Al archivarla se suspende el acceso a esta sucursal. Para eliminarla definitivamente, primero reasigna al personal.'
        }else{
          action='delete'
          detail='No tiene actividad ni personal asignado. La eliminación es definitiva.'
        }
      }
      const copy=changes[action]
      if(await ask({title:copy.title,message:branch.name+'. '+detail,action:copy.label,danger:action!=='restore'})){
        await request(action)
        success(copy.success)
        await onChanged(copy.success,action)
      }
    }catch(e){
      setError(e instanceof Error?e.message:'No se pudo actualizar la sucursal.')
    }finally{
      pending.current=false
      setBusy(false)
    }
  }

  return <>
    <button type="button" data-action={branch.active?'delete':'advance'} className="secondary" disabled={busy} onClick={()=>void change()}>
      {branch.active?<Trash2 size={16}/>:<ArchiveRestore size={16}/>} {busy?'Comprobando…':branch.active?'Eliminar sucursal':'Reactivar sucursal'}
    </button>
    {error&&<p className="management-alert branch-retirement-error" role="alert">{error}</p>}
    {confirmation}
  </>
}
