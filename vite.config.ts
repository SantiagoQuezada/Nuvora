import { defineConfig } from 'vite'
import tailwindcss from '@tailwindcss/vite'
import {createHash} from 'node:crypto'
import {realpathSync} from 'node:fs'
import {execFileSync} from 'node:child_process'

function buildVersion(){
  if(/^[a-f0-9]{7,40}$/i.test(process.env.NUVORA_BUILD_SHA??''))return process.env.NUVORA_BUILD_SHA
  try{return execFileSync('git',['rev-parse','HEAD'],{encoding:'utf8',stdio:['ignore','pipe','ignore']}).trim()}
  catch{return 'local'}
}

export default defineConfig({plugins:[tailwindcss(),{
  name:'nuvora-local-workspace',
  transformIndexHtml(){return [
    {tag:'meta',attrs:{name:'nuvora-build',content:buildVersion()},injectTo:'head'},
    {tag:'meta',attrs:{name:'nuvora-contract',content:'billing-workspace/1'},injectTo:'head'},
  ]},
  configureServer(server){
    const key=createHash('sha256').update(realpathSync(server.config.root).toLowerCase()).digest('hex')
    server.middlewares.use('/__nuvora_workspace',(_request,response)=>{
      response.setHeader('Content-Type','text/plain')
      response.end(key)
    })
  }
}]})
