import {createHash} from 'node:crypto'
import {spawn} from 'node:child_process'
import {realpathSync} from 'node:fs'
import {readFile,writeFile,mkdir} from 'node:fs/promises'
import {fileURLToPath} from 'node:url'
import {createServer} from 'vite'

const root=realpathSync(fileURLToPath(new URL('../',import.meta.url)))
const key=createHash('sha256').update(root.toLowerCase()).digest('hex')
const [, , , route='/']=process.argv
const routes=['/','/vista-usuarios','/vista-clientes','/vista-historial','/vista-ordenes','/vista-gastos','/vista-ventas']
if(!routes.includes(route))throw Error('Ruta de Nuvora desconocida.')
const cache=new URL('../node_modules/.cache/nuvora/',import.meta.url)
const portFile=new URL('port',cache)
const last=Number(await readFile(portFile,'utf8').catch(()=>0))
const ports=Array.from({length:25},(_,i)=>5173+i)
if(ports.includes(last))ports.unshift(...ports.splice(ports.indexOf(last),1))
for(const port of ports){
  const base='http://127.0.0.1:'+port
  try{
    const response=await fetch(base+'/__nuvora_workspace',{signal:AbortSignal.timeout(350),redirect:'error'})
    if(response.ok&&await response.text()===key){
      console.log('Nuvora ya está abierta en '+base+route)
      spawn('explorer.exe',[base+route],{detached:true,stdio:'ignore'}).unref()
      process.exit(0)
    }
  }catch{/* El puerto puede estar libre o pertenecer a otra aplicación. */}
}
const server=await createServer({root,server:{host:'127.0.0.1',port:ports[0],open:route}})
await server.listen()
const port=server.httpServer.address().port
await mkdir(cache,{recursive:true})
await writeFile(portFile,String(port))
server.printUrls()

