import {useEffect,useRef} from 'react'
import {ActionForm} from '../../components/Actions'
import {client,result} from '../../lib/supabase'

export function BranchAssignments({shop,user,branches,assigned,close,saved}:{
  shop:string;user:{id:string;name:string};branches:{id:string;name:string;active:boolean}[];
  assigned:string[];close:()=>void;saved:()=>void
}){
  const dialog=useRef<HTMLDialogElement>(null)
  useEffect(()=>{dialog.current?.showModal()},[])
  return <dialog className="order-editor" ref={dialog} aria-label="Asignar sucursales" onCancel={event=>{event.preventDefault();close()}}>
    <div className="space-y-4 p-5"><h2>Asignar sucursales</h2><p>{user.name}</p>
    <ActionForm label="Guardar sucursales" tone="edit" success="Sucursales asignadas correctamente."
      confirm={{title:'Actualizar sucursales asignadas',message:'¿Guardar los cambios en las sucursales de este usuario?',action:'Guardar cambios'}} onSubmit={async form=>{
      const seats=form.getAll('branch').map(String)
      if(!seats.length)throw Error('Elige al menos una sucursal activa.')
      await result(client().rpc('assign_staff_branches',{shop,member:user.id,seats}))
      saved()
    }}>
      {branches.filter(branch=>branch.active).map(branch=><label key={branch.id} className="flex items-center gap-2">
        <input style={{width:'auto',minHeight:0}} type="checkbox" name="branch" value={branch.id} defaultChecked={assigned.includes(branch.id)}/>{branch.name}
      </label>)}
      <button type="button" className="secondary" onClick={close}>Cerrar</button>
    </ActionForm></div>
  </dialog>
}
