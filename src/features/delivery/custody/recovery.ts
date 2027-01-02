import {useEffect,useState} from 'react'
import {client} from '../../../lib/supabase'
import type {Seat} from './api'
import {claim,operationKey,pendingKeys} from './pending'

async function keyFor(shop:string,branch:string){
 const actor=(await client().auth.getSession()).data.session?.user.id
 if(!actor)throw Error('Vuelve a iniciar sesión para verificar la operación.')
 return ['custody',actor,shop,branch].join(':')
}

export async function reserve(shop:string,branch:string,op:string,payload:object){
 const scope=await keyFor(shop,branch)
 return claim(sessionStorage,await operationKey(scope,op,payload))
}

export function useRecovery({shop,branch}:Seat){
 const [message,report]=useState('')
 useEffect(()=>{
  const controller=new AbortController()
  const {signal}=controller
  report('')
  const restore=async()=>{
   const scope=await keyFor(shop,branch)
   let confirmed=0,pending=0
   for(const key of pendingKeys(sessionStorage,scope)){
    const nonce=sessionStorage.getItem(key)
    if(signal.aborted||await keyFor(shop,branch)!==scope)return
    if(!nonce)continue
    const {data,error}=await client().rpc('custody_result',{s:shop,b:branch,nonce}).abortSignal(signal)
    if(signal.aborted||sessionStorage.getItem(key)!==nonce)continue
    if(error||typeof data!=='string'){
     pending++
     continue
    }
    sessionStorage.removeItem(key)
    confirmed++
   }
   if(signal.aborted)return
   const saved=confirmed?'El servidor confirmó '+(confirmed===1?'la operación anterior':confirmed+' operaciones anteriores')+'. Consulta el historial de custodia.':''
   const unknown=pending?'Hay operaciones pendientes de verificar. Reintenta únicamente con los datos originales.':''
   report([saved,unknown].filter(Boolean).join(' '))
  }
  void restore().catch(()=>{if(!signal.aborted)report('No pudimos comprobar la operación. Revisa tu sesión y la conexión.')})
  return ()=>controller.abort()
 },[shop,branch])
 return message
}
