import { createClient } from 'npm:@supabase/supabase-js@2.98.0'
import { readBytes, responseHeaders } from '../_shared/requests.ts'
import { passwordError, recentPasswordAuthentication } from '../_shared/passwordPolicy.ts'

Deno.serve(async request=>{
  const {headers,allowed:originAllowed}=responseHeaders(request,Deno.env.get('NUVORA_ALLOWED_ORIGINS')??'','POST, OPTIONS')
  const reply=(status:number,data:object)=>Response.json(data,{status,headers})
  if(!originAllowed)return reply(403,{error:'Origen no autorizado.'})
  if(request.method==='OPTIONS')return new Response(null,{status:204,headers})
  if(request.method!=='POST')return reply(405,{error:'Método no permitido.'})
  const token=request.headers.get('authorization')?.match(/^Bearer (\S+)$/i)?.[1]
  if(!token)return reply(401,{error:'Inicia sesión.'})
  const admin=createClient(Deno.env.get('SUPABASE_URL')!,Deno.env.get('SUPABASE_SERVICE_ROLE_KEY')!,{auth:{persistSession:false,autoRefreshToken:false}})
  const {data:{user},error:authError}=await admin.auth.getUser(token)
  if(authError||!user)return reply(401,{error:'La sesión ha caducado.'})
  const claims=JSON.parse(atob(token.split('.')[1].replaceAll('-','+').replaceAll('_','/')))
  if(!request.headers.get('content-type')?.toLowerCase().startsWith('application/json'))return reply(415,{error:'Envía una solicitud JSON.'})
  const bodyBytes=await readBytes(request,16384).catch(()=>null)
  if(!bodyBytes)return reply(413,{error:'Solicitud demasiado grande.'})
  let body
  try{body=JSON.parse(new TextDecoder('utf-8',{fatal:true}).decode(bodyBytes))}catch{return reply(400,{error:'Solicitud inválida.'})}
  if(!body||typeof body!=='object'||Array.isArray(body))return reply(400,{error:'Solicitud inválida.'})
  const caller=createClient(Deno.env.get('SUPABASE_URL')!,Deno.env.get('SUPABASE_ANON_KEY')!,{
    auth:{persistSession:false,autoRefreshToken:false},global:{headers:{Authorization:'Bearer '+token}}
  })
  const action=body.action
  if(action!==undefined&&!['create','change-initial-password','send-recovery'].includes(action))return reply(400,{error:'Acción inválida.'})
  const bucket=action==='change-initial-password'?'staff-initial-password':action==='send-recovery'?'staff-recovery':'staff-provision'
  const {data:withinLimit,error:limitError}=await caller.rpc('consume_edge_limit',{p_action:bucket})
  if(limitError)return reply(503,{error:'No se pudo comprobar el límite de solicitudes.'})
  if(withinLimit!==true)return reply(429,{error:'Espera antes de volver a intentarlo.'})
  if(body.action==='change-initial-password'){
    if(user.app_metadata.nuvora_password_change!==true)return reply(409,{error:'La contraseña inicial ya fue cambiada.'})
    if(!recentPasswordAuthentication(claims.amr))return reply(401,{error:'Vuelve a iniciar sesión para cambiar tu contraseña inicial.'})
    const password=typeof body.password==='string'?body.password:''
    const validation=passwordError(password)
    if(validation)return reply(400,{error:validation})
    const {data:allowed,error}=await admin.rpc('check_initial_password',{p_user:user.id,p_password:password})
    if(error)return reply(500,{error:'No se pudo verificar la contraseña. Inténtalo de nuevo.'})
    if(allowed!==true)return reply(400,{error:'Elige una contraseña distinta de la inicial.'})
    const {error:changeError}=await admin.auth.admin.updateUserById(user.id,{password,app_metadata:{nuvora_password_change:false}})
    if(changeError)return reply(400,{error:'No se pudo cambiar la contraseña. Elige otra e inténtalo de nuevo.'})
    await admin.auth.admin.signOut(token,'global')
    return reply(200,{changed:true})
  }
  if(user.app_metadata.nuvora_password_change===true||claims.app_metadata?.nuvora_password_change===true)return reply(403,{error:'Cambia primero tu contraseña inicial.'})
  const {data:mfaVerified,error:mfaError}=await caller.rpc('admin_mfa_verified')
  if(mfaError)return reply(503,{error:'No se pudo comprobar la seguridad de la sesión.'})
  if(mfaVerified!==true)return reply(403,{error:'Confirma tu identidad con el autenticador antes de continuar.'})
  if(body.action==='send-recovery'){
    const uuid=/^[a-f\d]{8}-(?:[a-f\d]{4}-){3}[a-f\d]{12}$/i
    if(typeof body.shop!=='string'||!uuid.test(body.shop)||typeof body.member!=='string'||!uuid.test(body.member))return reply(400,{error:'Solicitud inválida.'})
    const {data:allowed,error}=await caller.rpc('begin_staff_recovery',{shop:body.shop,member:body.member})
    if(error||allowed!==true)return reply(403,{error:'No puedes restablecer esta cuenta.'})
    const {data:{user:employee},error:lookupError}=await admin.auth.admin.getUserById(body.member)
    if(lookupError||!employee?.email)return reply(404,{error:'La cuenta no tiene un correo de acceso disponible.'})
    const sender=createClient(Deno.env.get('SUPABASE_URL')!,Deno.env.get('SUPABASE_ANON_KEY')!,{auth:{persistSession:false,autoRefreshToken:false}})
    const redirectTo=Deno.env.get('NUVORA_RECOVERY_URL')||'http://127.0.0.1:4183/recuperar'
    const {error:mailError}=await sender.auth.resetPasswordForEmail(employee.email,{redirectTo})
    if(mailError?.status===429)return reply(429,{error:'Se alcanzó el límite de envíos. Espera antes de volver a solicitar el enlace.'})
    if(mailError)return reply(502,{error:'No se pudo enviar el enlace. Comprueba la configuración de correo.'})
    return reply(200,{sent:true})
  }
  const clean=(key:string)=>typeof body[key]==='string'?body[key].trim():''
  const shop=clean('shop'),first=clean('first'),last=clean('last'),email=clean('email').toLowerCase(),kind=clean('kind'),document=clean('document').toUpperCase(),birth=clean('birth'),role=clean('role')
  const birthTime=new Date(birth+'T00:00:00Z')
  if(!/^[a-f\d]{8}-(?:[a-f\d]{4}-){3}[a-f\d]{12}$/i.test(shop)||!first||!last||(first+' '+last).length>80||
    !/^\S+@[^\s@]+\.[^\s@]+$/.test(email)||email.length>254||!['cedula','passport'].includes(kind)||!/^[A-Z0-9]{5,24}$/.test(document)||
    !/^\d{4}-\d\d-\d\d$/.test(birth)||!Number.isFinite(+birthTime)||birthTime.toISOString().slice(0,10)!==birth||birth<'1900-01-01'||+birthTime>Date.now()||
    !['manager','cashier','operator','courier'].includes(role)||typeof body.active!=='boolean')return reply(400,{error:'Comprueba los datos personales y el rol.'})
  const branches=body.branches
  if(branches!==undefined&&(!Array.isArray(branches)||!branches.length||branches.length>50||
    branches.some(id=>typeof id!=='string'||!/^[a-f\d]{8}-(?:[a-f\d]{4}-){3}[a-f\d]{12}$/i.test(id))))return reply(400,{error:'Selecciona sucursales válidas.'})
  const work=body.work
  if(!work||typeof work!=='object'||Array.isArray(work))return reply(400,{error:'Completa el expediente del usuario.'})
  if(kind==='cedula'&&!/^\d{11}$/.test(document))return reply(400,{error:'La cédula dominicana debe tener 11 dígitos.'})
  if(kind==='passport'&&(typeof work.nationality!=='string'||work.nationality.trim().length<2))
    return reply(400,{error:'Indica la nacionalidad del titular del pasaporte.'})
  if([work.phone,work.emergency_phone].some(phone=>phone&&!(typeof phone==='string'&&/^(809|829|849)\d{7}$/.test(phone))))
    return reply(400,{error:'Comprueba el formato de los teléfonos dominicanos.'})
  const {data:id,error}=await admin.rpc('stage_staff',{p_shop:shop,p_actor:user.id,p_email:email,p_details:{first,last,kind,document,birth,branches,work},p_role:role,p_active:body.active})
  if(error||!id)return reply(403,{error:'Tu rol no permite crear este usuario en las sucursales seleccionadas.'})
  const bytes=crypto.getRandomValues(new Uint8Array(20))
  const password='Nv!7'+btoa(String.fromCharCode(...bytes)).replaceAll('/','_').replaceAll('+','-').replaceAll('=','')
  try{
    const {data:created,error:creationError}=await admin.auth.admin.createUser({email,password,email_confirm:true,app_metadata:{nuvora_intake:id,nuvora_password_change:true},user_metadata:{first_name:first,last_name:last,display_name:first+' '+last}})
    if(creationError)return reply(409,{error:'No se pudo crear la cuenta. Comprueba si el correo o el documento ya está registrado.'})
    return reply(201,{password,userId:created.user.id})
  }finally{await admin.rpc('discard_staff_intake',{p_id:id})}
})

