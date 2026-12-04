import {useCallback,useEffect,useState} from 'react'
import {Building2,Plus} from 'lucide-react'
import {ActionForm,field} from '../../components/Actions'
import {client,result} from '../../lib/supabase'
import type {Role} from '../../lib/models'

type Branch={id:string;name:string;active:boolean;is_main:boolean}
export function useBranches(shop:string,role:Role){
  const [branches,setBranches]=useState<Branch[]>()
  const [multiple,setMultiple]=useState(false)
  const [chosen,setChosen]=useState('')
  const [error,setError]=useState('')
  const load=useCallback(async()=>{
    const {data,error}=await client().from('branches').select('id,name,active,is_main').eq('laundry_id',shop).order('is_main',{ascending:false}).order('name').returns<Branch[]>()
    if(error&&error.code!=='PGRST205')throw Error('No se pudieron cargar las sucursales.')
    const multi=data?.length?await result(client().rpc('has_multiple_branches',{shop})):false
    setBranches(data??[]);setMultiple(multi===true);setError('')
  },[shop])
  useEffect(()=>{void load().catch(error=>setError(error.message))},[load])
  const active=branches?.filter(branch=>branch.active)??[]
  const available=role==='owner'?branches??[]:active
  const branchId=available.length===1?available[0].id:
    available.some(branch=>branch.id===chosen)?chosen:role==='owner'?undefined:available[0]?.id
  const consolidated=role==='owner'&&available.length>1&&!branchId
  const canWrite=!!branches&&(!branches.length||active.some(branch=>branch.id===branchId))
  return {branches,available,branchId,consolidated,multiple:multiple||available.length>1,canWrite,setChosen,load,error}
}

export function BranchControls({shop,role,scope}:{shop:string;role:Role;scope:ReturnType<typeof useBranches>}){
  const [adding,setAdding]=useState(false)
  const [people,setPeople]=useState<{id:string;name:string}[]>([])
  const [failure,setFailure]=useState('')
  const showAdd=role==='owner'&&!!scope.branches?.length
  const selected=scope.available.find(branch=>branch.id===scope.branchId)
  async function start(){
    setFailure('')
    if(adding){setAdding(false);return}
    try{
      const rows:{id:string;name:string;role:Role;active:boolean}[]=await result(client().rpc('team_directory',{p_shop:shop}))
      setPeople(rows.filter(person=>person.role==='manager'&&person.active))
      setAdding(true)
    }catch{setFailure('No se pudo cargar la lista de administradores.')}
  }
  return <div className="stack">
    {scope.error&&<p role="alert" className="error">{scope.error}</p>}
    {(scope.available.length>1||showAdd)&&<div className="flex flex-wrap items-end gap-3">
      {scope.available.length>1&&<label>Sucursal<select aria-label="Sucursal" value={scope.branchId??''} onChange={e=>scope.setChosen(e.target.value)}>
        {role==='owner'&&<option value="">Todas las sucursales</option>}
        {scope.available.map(branch=><option key={branch.id} value={branch.id}>{branch.name}{!branch.active&&' · Inactiva'}</option>)}
      </select></label>}
      {showAdd&&<button className="row-action" onClick={()=>void start()}><Plus size={15}/> {adding?'Cerrar formulario':'Agregar sucursal'}</button>}
    </div>}
    {scope.multiple&&<p className="muted flex items-center gap-2"><Building2 size={16}/>{selected?.name??'Todas las sucursales'}</p>}
    {failure&&<p role="alert" className="error">{failure}</p>}
    {adding&&<section className="panel"><h2>Nueva sucursal</h2>
      <ActionForm label="Crear sucursal" onSubmit={async form=>{
        const id=await result(client().rpc('open_branch',{p_shop:shop,p_name:field(form,'name'),p_address:field(form,'address'),
          p_phone:field(form,'phone'),p_hours:field(form,'hours'),p_manager:field(form,'manager')||null}))
        await scope.load()
        scope.setChosen(id)
        setAdding(false)
      }}>
        <label>Nombre<input name="name" minLength={2} maxLength={100} required/></label>
        <label>Dirección<input name="address" maxLength={300}/></label>
        <label>Teléfono<input name="phone" type="tel" maxLength={40}/></label>
        <label>Horario<input name="hours" maxLength={160}/></label>
        <label>Administrador inicial<select name="manager"><option value="">Propietario de la lavandería</option>
          {people.map(person=><option key={person.id} value={person.id}>{person.name}</option>)}
        </select></label>
      </ActionForm></section>}
  </div>
}
