import {useState,type FormEvent} from 'react'
import {Building2,Plus} from 'lucide-react'
import {Users,type AppUser,type UserInput} from './Users'
import {useActionSuccess} from '../../components/ActionFeedback'

type Branch={name:string;admin:string}
export function BranchPreview({users,darkMode,save}:{users:AppUser[];darkMode:boolean;save:(form:UserInput,editing:AppUser|null,id:string)=>Promise<string|void>}){
  const success=useActionSuccess()
  const [branches,setBranches]=useState<Branch[]>([{name:'Local principal',admin:users[0].id}])
  const [assignments,setAssignments]=useState<Record<string,string>>({})
  const [branch,setBranch]=useState('Local principal')
  const [view,setView]=useState('owner')
  const [adding,setAdding]=useState(false)
  const [error,setError]=useState('')
  const current=view==='owner'?branch:view
  const team=users.filter(u=>(assignments[u.id]??'Local principal')===current)
  const admin=users.find(u=>u.id===branches.find(b=>b.name===current)?.admin)
  function add(event:FormEvent<HTMLFormElement>){
    event.preventDefault()
    const data=new FormData(event.currentTarget),name=String(data.get('branch')).trim(),id=String(data.get('admin'))
    if(!name||branches.some(b=>b.name.toLowerCase()===name.toLowerCase())){setError('Escribe un nombre de sucursal único.');return}
    if(!users.some(u=>u.id===id&&u.status==='Activo'))return
    setBranches([...branches,{name,admin:id}]);setAssignments({...assignments,[id]:name});setBranch(name);setAdding(false);setError('')
    success('Sucursal creada correctamente.')
  }
  return <div className="stack"><section className="panel space-y-3">
    <div className="flex flex-wrap items-center justify-between gap-3"><div className="flex items-center gap-3"><Building2 size={22} className="text-blue-600"/><div><h2 className="text-base font-semibold">NuvoraLav</h2><p className="text-xs text-slate-500">{current} · {view==='owner'?'Administrador general':admin?.name+' · Gerencia de sucursal'}</p></div></div>
    {view==='owner'&&<button data-action="create" className="row-action" onClick={()=>{setAdding(!adding);setError('')}}><Plus size={15}/> Agregar sucursal</button>}</div>
    {branches.length>1&&<div className="flex flex-wrap gap-3"><label>Probar vista<select value={view} onChange={e=>{setView(e.target.value);setAdding(false)}}><option value="owner">Administrador general</option>{branches.map(b=><option key={b.name} value={b.name}>Administración · {b.name}</option>)}</select></label>
    {view==='owner'&&<label>Sucursal del equipo<select value={branch} onChange={e=>setBranch(e.target.value)}>{branches.map(b=><option key={b.name}>{b.name}</option>)}</select></label>}</div>}
    {adding&&<form className="grid gap-3 sm:grid-cols-2" onSubmit={add}><label>Nombre de la sucursal<input name="branch" required maxLength={80} placeholder="Ej. Santiago"/></label><label>Asignar administrador<select name="admin" required defaultValue=""><option value="" disabled>Seleccionar empleado activo</option>{users.filter(u=>u.status==='Activo'&&!branches.some(b=>b.admin===u.id)).map(u=><option value={u.id} key={u.id}>{u.name}</option>)}</select></label>
    <p className="text-xs text-slate-500">El empleado seleccionado pasará al equipo de la nueva sucursal como administrador.</p><button data-action="create" className="primary">Crear sucursal</button>{error&&<p role="alert">{error}</p>}</form>}
    </section><Users key={current+view} demo darkMode={darkMode} users={team.map(u=>branches.some(b=>b.admin===u.id)?{...u,role:'Administrador',owner:true}:u)} save={async(form,editing)=>{
      if(editing&&!team.some(u=>u.id===editing.id))throw Error('Selecciona un usuario de esta sucursal.')
      const id=editing?.id??crypto.randomUUID()
      const credential=await save(form,editing??null,id)
      setAssignments(prev=>({...prev,[id]:current}))
      return credential
    }}/></div>
}
