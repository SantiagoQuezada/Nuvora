import {useCallback,useEffect,useRef,useState} from 'react'
import {client} from '../../lib/supabase'
import type {Scope} from './agenda'
import type {Stop} from './useDeliveryPage'

const messages={
 confirmed:'Confirmación exitosa. El recorrido quedó registrado.',
 incorrect:'Código incorrecto. Verifica los ocho dígitos con el cliente.',
 expired:'El código venció. Solicita uno nuevo a la sucursal.',
 limit:'Alcanzaste cinco intentos. Solicita un nuevo código cuando termine la vigencia.',
 missing:'No hay código vigente. Solicítalo a la sucursal.',
 changed:'Cambió la asignación o el estado. Revisa la agenda.',
 unconfirmed:'El servidor no confirmó la solicitud. Revisa la agenda y vuelve a introducir el código.'
}
type Pending={shop:string;branch:string;leg:string;expected:number;token:string}
async function submit(p:Pending,passcode?:string,packages?:number){
 const {data,error}=await client().rpc('confirm_packages',{...p,passcode:passcode??null,packages:packages??null})
 if(error?.code==='42501')throw Error('La asignación o tus permisos ya no están vigentes.',{cause:'denied'})
 if(error||!Object.hasOwn(messages,data))throw Error('Respuesta pendiente. Recupera el resultado antes de volver a enviar.')
 return data as keyof typeof messages
}
export function useProof({shop,branch}:Scope,reload:()=>void){
 const [notice,say]=useState('')
 const [waiting,wait]=useState(false)
 const lock=useRef(false)
 const resolve=useCallback(async(item?:Stop,code?:string,packages?:number)=>{
  if(lock.current)return
  lock.current=true
  try{
   const actor=(await client().auth.getSession()).data.session?.user.id
   if(!actor)throw Error('Inicia sesión para comprobar el recorrido.')
   const prefix=['courier-proof',actor,shop,branch??''].join(':')+(branch?':':'')
   const keys=Object.keys(sessionStorage).filter(key=>key.startsWith(prefix))
   if(item){
    const own=['courier-proof',actor,shop,item.branch_id,item.id,item.revision].join(':')
    if(keys.includes(own)){
      wait(true);say('Consulta la confirmación pendiente del mismo trayecto antes de enviar otro código.')
      return
    }
    keys.length=0
    keys.push(own)
   }
   const notices=[]
   for(const key of keys){
    const [,,,seat,leg,revision]=key.split(':')
    const pending=sessionStorage.getItem(key)
    const token=pending??crypto.randomUUID()
    if(!pending)sessionStorage.setItem(key,token)
    try{
     const result=await submit({shop,branch:seat,leg,expected:Number(revision),token},pending?undefined:code,packages)
     if(sessionStorage.getItem(key)===token)sessionStorage.removeItem(key)
     notices.push(messages[result])
    }catch(e){
     if(e instanceof Error&&e.cause==='denied')sessionStorage.removeItem(key)
     throw e
    }
   }
   wait(Object.keys(sessionStorage).some(key=>key.startsWith(prefix)))
   if(notices.length){say(notices.join(' '));reload()}
  }catch(e){
   wait(!(e instanceof Error&&e.cause==='denied'))
   say(e instanceof Error?e.message:'No se pudo recuperar la respuesta.')
   reload()
  }finally{lock.current=false}
 },[shop,branch,reload])
 useEffect(()=>{
  const check=()=>{if(navigator.onLine)void resolve()}
  check()
  window.addEventListener('online',check)
  return ()=>window.removeEventListener('online',check)
 },[resolve])
 return {notice,waiting,resolve,clear:()=>say('')}
}
