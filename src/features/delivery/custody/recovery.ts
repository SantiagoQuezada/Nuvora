import {useEffect,useState} from 'react'
import {client} from '../../../lib/supabase'
import type {Seat} from './api'

async function keyFor(shop:string,branch:string){
 const actor=(await client().auth.getSession()).data.session?.user.id
 if(!actor)throw Error('Vuelve a iniciar sesión para verificar la operación.')
 return ['custody',actor,shop,branch].join(':')
}

export async function reserve(shop:string,branch:string){
 const key=await keyFor(shop,branch)
 const prior=sessionStorage.getItem(key)
 const nonce=prior??crypto.randomUUID()
 if(!prior)sessionStorage.setItem(key,nonce)
 const release=()=>{if(sessionStorage.getItem(key)===nonce)sessionStorage.removeItem(key)}
 return {nonce,release}
}

export function useRecovery({shop,branch}:Seat){
 const [message,report]=useState('')
 useEffect(()=>{
  const controller=new AbortController()
  const restore=async()=>{
   const key=await keyFor(shop,branch)
   const nonce=sessionStorage.getItem(key)
   if(!nonce||controller.signal.aborted)return
   const {data,error}=await client().rpc('custody_result',{s:shop,b:branch,nonce}).abortSignal(controller.signal)
   if(controller.signal.aborted||sessionStorage.getItem(key)!==nonce)return
   if(error||typeof data!=='string'){
    report('Operación pendiente de verificar. Reintenta únicamente con los datos originales.')
    return
   }
   sessionStorage.removeItem(key)
   report('El servidor confirmó la operación anterior. Consulta el registro en el historial de custodia.')
  }
  void restore().catch(()=>{if(!controller.signal.aborted)report('No pudimos comprobar la operación. Revisa tu sesión y la conexión.')})
  return ()=>controller.abort()
 },[shop,branch])
 return message
}
