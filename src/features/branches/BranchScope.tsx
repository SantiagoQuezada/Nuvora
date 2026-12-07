import {useCallback,useEffect,useState} from 'react'
import {Building2,Plus,Layers3} from 'lucide-react'
import {ManagementSelect} from '../../components/ManagementForm'
import {client,result} from '../../lib/supabase'
import type {Role} from '../../lib/models'
import {BranchEditor} from './BranchEditor'
import {BranchRetirement} from './BranchRetirement'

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

export function BranchControls({shop,role,scope,manageRetirement=false}:{shop:string;role:Role;scope:ReturnType<typeof useBranches>;manageRetirement?:boolean}){
  const [adding,setAdding]=useState(false)
  const [opening,setOpening]=useState(false)
  const [people,setPeople]=useState<{id:string;name:string}[]>([])
  const [failure,setFailure]=useState('')
  const [notice,setNotice]=useState('')
  const showAdd=role==='owner'&&!!scope.branches?.length
  const selected=scope.available.find(branch=>branch.id===scope.branchId)
  async function start(){
    setFailure('');setNotice('');setOpening(true)
    try{
      const rows:{id:string;name:string;role:Role;active:boolean}[]=await result(client().rpc('team_directory',{p_shop:shop}))
      setPeople(rows.filter(person=>person.role==='manager'&&person.active))
      setAdding(true)
    }catch{setFailure('No se pudo cargar la lista de administradores.')}
    finally{setOpening(false)}
  }
  if(!scope.error&&!showAdd&&!scope.multiple)return null
  return <div className="stack">
    {scope.error&&<p role="alert" className="management-alert">{scope.error}</p>}
    {(scope.multiple||showAdd)&&<section className="branch-toolbar" aria-label="Sucursal activa">
      <div className="branch-context"><span className="management-icon">{scope.consolidated?<Layers3 size={20}/>:<Building2 size={20}/>}</span>
        <div><small>{scope.multiple?'Sucursal de trabajo':'Lavandería'}</small><strong>{scope.multiple?(selected?.name??'Todas las sucursales'):(selected?.name??'Sucursal principal')}</strong></div>
      </div>
      <div className="branch-actions">
      {scope.available.length>1&&<ManagementSelect aria-label="Sucursal" value={scope.branchId??''} onChange={e=>scope.setChosen(e.target.value)}>
        {role==='owner'&&<option value="">Todas las sucursales</option>}
        {scope.available.map(branch=><option key={branch.id} value={branch.id}>{branch.name}{!branch.active&&' · Archivada'}</option>)}
      </ManagementSelect>}
      {manageRetirement&&showAdd&&selected&&!selected.is_main&&<BranchRetirement key={selected.id} shop={shop} branch={selected} onChanged={async(message,action)=>{
        setFailure('')
        setNotice(message)
        try{
          await scope.load()
          if(action!=='restore')scope.setChosen('')
        }catch{
          setFailure('Actualiza la página para ver el nuevo estado de la sucursal.')
        }
      }}/>}
      {showAdd&&<button data-action="create" className="secondary branch-add" disabled={opening} onClick={()=>void start()}><Plus size={16}/> {opening?'Cargando…':'Agregar sucursal'}</button>}
      </div>
    </section>}
    {failure&&<p role="alert" className="management-alert">{failure}</p>}
    {notice&&<p role="status" className="management-success">{notice}</p>}
    {adding&&<BranchEditor shop={shop} names={scope.branches?.map(branch=>branch.name)??[]} people={people} close={()=>setAdding(false)} created={id=>{
      setAdding(false);setNotice('Sucursal registrada correctamente.')
      void scope.load().then(()=>scope.setChosen(id)).catch(()=>setFailure('La sucursal se registró. Actualiza la página para ver el selector.'))
    }}/>}
  </div>
}
