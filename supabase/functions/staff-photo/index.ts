import {createClient} from 'npm:@supabase/supabase-js@2.98.0'
import {readBytes,responseHeaders} from '../_shared/requests.ts'
import {configuredFileScan} from '../_shared/fileScan.ts'

const limit=2*1024*1024
const uuid=/^[a-f\d]{8}(?:-[a-f\d]{4}){3}-[a-f\d]{12}$/

Deno.serve(async request=>{
  const {headers,allowed:originAllowed}=responseHeaders(request,Deno.env.get('NUVORA_ALLOWED_ORIGINS')??'',
    'POST, DELETE, OPTIONS',', x-photo-shop, x-photo-member')
  const reply=(status:number,error?:string)=>Response.json(error?{error}:{saved:true},{status,headers})
  if(!originAllowed)return reply(403,'Origen no autorizado.')
  if(request.method==='OPTIONS')return new Response(null,{status:204,headers})
  if(!['POST','DELETE'].includes(request.method))return reply(405,'Método no permitido.')
  const token=request.headers.get('authorization')?.match(/^Bearer (\S+)$/i)?.[1]
  if(!token)return reply(401,'Inicia sesión.')
  const shop=request.headers.get('x-photo-shop')??'',member=request.headers.get('x-photo-member')??''
  if(!uuid.test(shop)||!uuid.test(member))return reply(400,'Usuario o lavandería inválidos.')
  const auth={persistSession:false,autoRefreshToken:false}
  const url=Deno.env.get('SUPABASE_URL')!
  const caller=createClient(url,Deno.env.get('SUPABASE_ANON_KEY')!,{auth,global:{headers:{Authorization:'Bearer '+token}}})
  const {data:allowed,error}=await caller.rpc('may_manage_staff_photo',{shop,member})
  if(error||allowed!==true)return reply(403,'No puedes modificar la foto de este usuario.')
  const {data:withinLimit,error:limitError}=await caller.rpc('consume_edge_limit',{p_action:'staff-photo'})
  if(limitError)return reply(503,'No se pudo comprobar el límite de solicitudes.')
  if(withinLimit!==true)return reply(429,'Espera antes de volver a intentarlo.')
  const storage=createClient(url,Deno.env.get('SUPABASE_SERVICE_ROLE_KEY')!,{auth}).storage.from('staff-photos')
  const path=shop+'/'+member+'.webp'
  if(request.method==='DELETE'){
    const {error}=await storage.remove([path])
    return error?reply(502,'No se pudo quitar la foto.'):reply(200)
  }
  if(request.headers.get('content-type')!=='image/webp'||!request.body)return reply(415,'La foto debe estar en formato WebP.')
  const bytes=await readBytes(request,limit).catch(()=>null)
  if(!bytes)return reply(413,'El tamaño máximo es 2 MB.')
  const size=bytes.length
  const kind=(offset:number,length:number)=>String.fromCharCode(...bytes.subarray(offset,offset+length))
  const view=new DataView(bytes.buffer)
  if(size<31||kind(0,4)!=='RIFF'||kind(8,4)!=='WEBP'||view.getUint32(4,true)!==size-8)
    return reply(415,'El archivo no es una imagen WebP válida.')
  let frame=12
  for(const metadata of ['VP8X','ICCP']){
    if(frame+8<=size&&kind(frame,4)===metadata){
      const length=view.getUint32(frame+4,true)
      frame+=8+length+(length%2)
    }
  }
  if(frame+19>size||kind(frame,4)!=='VP8 ')return reply(415,'La imagen debe pasar por el recorte de Nuvora.')
  const frameSize=view.getUint32(frame+4,true),data=frame+8
  const width=view.getUint16(data+6,true)&0x3fff,height=view.getUint16(data+8,true)&0x3fff
  if(frameSize<11||data+frameSize+(frameSize%2)!==size||(bytes[data]&1)!==0||
    bytes[data+3]!==0x9d||bytes[data+4]!==0x01||bytes[data+5]!==0x2a||width!==384||height!==384)
    return reply(415,'El recorte debe ser de 384 × 384 píxeles.')
  const verdict=await configuredFileScan(bytes.subarray(0,size),'image/webp')
  if(verdict!=='clean')return reply(verdict==='unavailable'?503:415,'La foto no superó la inspección de seguridad.')
  const {data:stillAllowed,error:permissionError}=await caller.rpc('may_manage_staff_photo',{shop,member})
  if(permissionError||stillAllowed!==true)return reply(403,'La autorización para modificar la foto cambió.')
  const {error:uploadError}=await storage.upload(path,bytes.subarray(0,size),{upsert:true,contentType:'image/webp',cacheControl:'0'})
  return uploadError?reply(502,'No se pudo guardar la foto.'):reply(200)
})
