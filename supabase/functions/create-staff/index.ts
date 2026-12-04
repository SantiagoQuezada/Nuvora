import { createClient } from 'npm:@supabase/supabase-js@2.98.0'

const headers={'Access-Control-Allow-Origin':'*','Access-Control-Allow-Headers':'authorization, apikey, content-type, x-client-info','Access-Control-Allow-Methods':'POST, OPTIONS','Cache-Control':'no-store'}
const reply=(status:number,data:object)=>Response.json(data,{status,headers})
Deno.serve(async request=>{
  if(request.method==='OPTIONS')return new Response(null,{status:204,headers})
  if(request.method!=='POST')return reply(405,{error:'Método no permitido.'})
  const token=request.headers.get('authorization')?.match(/^Bearer (\S+)$/i)?.[1]
  if(!token)return reply(401,{error:'Inicia sesión.'})
  const admin=createClient(Deno.env.get('SUPABASE_URL')!,Deno.env.get('SUPABASE_SERVICE_ROLE_KEY')!,{auth:{persistSession:false,autoRefreshToken:false}})
  const {data:{user},error:authError}=await admin.auth.getUser(token)
  if(authError||!user)return reply(401,{error:'La sesión ha caducado.'})
  const body=await request.json().catch(()=>null)
  if(!body||typeof body!=='object')return reply(400,{error:'Solicitud inválida.'})
  const clean=(key:string)=>typeof body[key]==='string'?body[key].trim():''
  const shop=clean('shop'),first=clean('first'),last=clean('last'),email=clean('email').toLowerCase(),kind=clean('kind'),document=clean('document').toUpperCase(),birth=clean('birth'),role=clean('role')
  const birthTime=new Date(birth+'T00:00:00Z')
  if(!/^[a-f\d]{8}-(?:[a-f\d]{4}-){3}[a-f\d]{12}$/i.test(shop)||!first||!last||(first+' '+last).length>80||
    !/^\S+@[^\s@]+\.[^\s@]+$/.test(email)||email.length>254||!['cedula','passport'].includes(kind)||!/^[A-Z0-9]{5,24}$/.test(document)||
    !/^\d{4}-\d\d-\d\d$/.test(birth)||!Number.isFinite(+birthTime)||birthTime.toISOString().slice(0,10)!==birth||birth<'1900-01-01'||+birthTime>Date.now()||
    !['manager','operator','courier'].includes(role)||typeof body.active!=='boolean')return reply(400,{error:'Comprueba los datos personales y el rol.'})
  const {data:id,error}=await admin.rpc('stage_staff',{p_shop:shop,p_actor:user.id,p_email:email,p_details:{first,last,kind,document,birth},p_role:role,p_active:body.active})
  if(error||!id)return reply(403,{error:'Solo el propietario puede crear usuarios.'})
  const bytes=crypto.getRandomValues(new Uint8Array(20))
  const password='Nv!7'+btoa(String.fromCharCode(...bytes)).replaceAll('/','_').replaceAll('+','-').replaceAll('=','')
  try{
    const {error:creationError}=await admin.auth.admin.createUser({email,password,email_confirm:true,app_metadata:{nuvora_intake:id},user_metadata:{first_name:first,last_name:last,display_name:first+' '+last}})
    if(creationError)return reply(409,{error:'No se pudo crear la cuenta. Comprueba si el correo o el documento ya está registrado.'})
    return reply(201,{password})
  }finally{await admin.rpc('discard_staff_intake',{p_id:id})}
})

