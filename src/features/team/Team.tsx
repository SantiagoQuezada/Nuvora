import {StaffActivityDialog} from './StaffActivity'
import type {StaffWorkProfile} from './StaffWorkFields'
import {BranchAssignments} from '../branches/BranchAssignments'
import {useEffect,useState} from 'react'
import {client,result} from '../../lib/supabase'
import {Users,type AppUser,type UserInput} from './Users'
import type {Laundry,Role} from '../../lib/models'
type Row={id:string;name:string;email:string;role:Role;active:boolean;last_login:string|null}
type Identity={id:string;first_name:string;last_name:string;document_type:'cedula'|'passport';document_no:string;birth_date:string}
export function Team({laundry,dark=false,refreshProfile,branchId,branches,manager,canCreate}:{laundry:Laundry;branchId?:string;branches?:{id:string;name:string;active:boolean}[];manager:boolean;canCreate:boolean;dark?:boolean;refreshProfile:()=>void}){
 const [viewing,setViewing]=useState<AppUser|null>(null)
 const [assigning,setAssigning]=useState<AppUser|null>(null)
 const [users,setUsers]=useState<AppUser[]>([])
 const [status,setStatus]=useState('Cargando usuarios…')
 async function load(){
   const [rows,details]:[Row[],Identity[]]=await Promise.all([result(client().rpc('team_directory',{p_shop:laundry.id})),result(client().rpc('staff_profiles',{p_shop:laundry.id}))])
   const {data:workRows,error:workError}=await client().rpc('staff_work_directory',{shop:laundry.id})
   if(workError&&workError.code!=='PGRST202')throw Error('No se pudo cargar el expediente laboral.')
   const workProfiles=new Map<string,StaffWorkProfile>(Array.isArray(workRows)?workRows.map(row=>[row.id,row.work]):[])
   const assignments=branches?.length?(await result(client().from('membership_branches').select('user_id,branch_id').eq('laundry_id',laundry.id).returns<{user_id:string;branch_id:string}[]>())??[]):[]
   const profiles=new Map(details.map(item=>[item.id,item]))
   setUsers(rows.filter(row=>!branchId||row.role==='owner'||assignments.some(item=>item.user_id===row.id&&item.branch_id===branchId)).map(row=>({id:row.id,name:row.name,email:row.email,work:workProfiles.get(row.id),branchIds:assignments.filter(a=>a.user_id===row.id).map(a=>a.branch_id),branches:branches&&branches.length>1?branches.filter(b=>assignments.some(a=>a.user_id===row.id&&a.branch_id===b.id)).map(b=>b.name):undefined,owner:row.role==='owner',first:profiles.get(row.id)?.first_name,last:profiles.get(row.id)?.last_name,kind:profiles.get(row.id)?.document_type,document:profiles.get(row.id)?.document_no,birth:profiles.get(row.id)?.birth_date,
     role:row.role==='courier'?'Repartidor':row.role==='operator'?'Empleado':row.role==='cashier'?'Cajero / Recepción':'Administrador',
     status:row.active?'Activo':'Inactivo',initials:row.name.trim().split(/\s+/).slice(0,2).map(part=>part[0]).join('').toUpperCase(),
     lastLogin:row.last_login?new Date(row.last_login).toLocaleString('es'):'Sin registro'})))
   setStatus('')
 }
 useEffect(()=>{load().catch(()=>setStatus('No se pudo cargar el directorio de usuarios.'))},[laundry.id])
 async function save(form:UserInput,editing:AppUser|null){
   const role=editing?.owner?'owner':form.role==='Administrador'?'manager':form.role==='Repartidor'?'courier':form.role==='Cajero / Recepción'?'cashier':'operator'
   const active=form.status==='Activo'
   const {first,last,kind,document,birth,work}=form
   const details={first,last,kind,document,birth,work}
   if(editing){
     await result(client().rpc('edit_staff_profile',{p_shop:laundry.id,p_member:editing.id,p_details:details,p_active:active,p_role:role}))
     if(editing.owner)refreshProfile()
   }else{
     const {data,error}=await client().functions.invoke('create-staff',{body:{shop:laundry.id,...(branchId?{branches:[branchId]}:{}),email:form.email,role,active,...details}})
     if(error||!data?.password){
       const response=error?.context instanceof Response?await error.context.json().catch(()=>null):null
       throw Error(response?.error??'No se pudo confirmar el alta. Revisa el directorio antes de reintentar.')
     }
     await load().catch(()=>setStatus('Usuario creado. Vuelve a abrir Usuarios para actualizar el directorio.'))
     return String(data.password)
   }
   await load()
 }
 async function recover(user:AppUser){
   const {data,error}=await client().functions.invoke('create-staff',{body:{action:'send-recovery',shop:laundry.id,member:user.id}})
   if(error||!data?.sent){
     const response=error?.context instanceof Response?await error.context.json().catch(()=>null):null
     throw Error(response?.error??'No se pudo confirmar el envío del enlace.')
   }
 }
 return <>{status && <p role="status">{status}</p>}<Users users={users} save={save} darkMode={dark} manager={manager} canCreate={canCreate} assign={!manager&&(branches?.length??0)>1?setAssigning:undefined} recover={recover} activity={setViewing}/>{viewing&&<StaffActivityDialog shop={laundry.id} member={viewing.id} branch={branchId} name={viewing.name} close={()=>setViewing(null)}/> }{assigning&&branches&&<BranchAssignments shop={laundry.id} user={assigning} branches={branches} assigned={assigning.branchIds??[]} close={()=>setAssigning(null)} saved={()=>{setAssigning(null);void load().catch(()=>setStatus('No se pudo actualizar el directorio.'))}}/>}</>
}
