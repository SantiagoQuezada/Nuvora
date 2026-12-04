import { defineConfig } from 'vite'
import tailwindcss from '@tailwindcss/vite'
import {createHash} from 'node:crypto'
import {realpathSync} from 'node:fs'

export default defineConfig({plugins:[tailwindcss(),{
  name:'nuvora-local-workspace',
  configureServer(server){
    const key=createHash('sha256').update(realpathSync(server.config.root).toLowerCase()).digest('hex')
    server.middlewares.use('/__nuvora_workspace',(_request,response)=>{
      response.setHeader('Content-Type','text/plain')
      response.end(key)
    })
  }
}]})
