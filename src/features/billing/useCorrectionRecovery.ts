import {useEffect,useState} from 'react'
import {client} from '../../lib/supabase'

export type PendingCorrection={key:string;fingerprint:string;branch:string;payment:string;currency:string;command:'refund_item'|'void_payment'}

function readPending(scope:string):PendingCorrection|undefined{
  try{
    const value=JSON.parse(localStorage.getItem(scope)??'null')
    if(value&&typeof value.key==='string'&&typeof value.fingerprint==='string'&&
      (value.command==='refund_item'||value.command==='void_payment'))return value
  }catch{/* An unavailable browser store cannot provide recovery. */}
}

export function useCorrectionRecovery(shop:string,demo:boolean){
  const [scope,setScope]=useState('')
  const [attempt,setAttempt]=useState<PendingCorrection>()
  useEffect(()=>{
    if(demo)return
    let active=true
    void client().auth.getSession().then(({data})=>{
      if(!active||!data.session)return
      const next='nuvora:cash-correction:'+data.session.user.id+':'+shop
      setScope(next)
      setAttempt(readPending(next))
    }).catch(()=>{})
    return ()=>{active=false}
  },[shop,demo])

  useEffect(()=>{
    if(!scope)return
    function sync(event:StorageEvent){if(event.key===scope)setAttempt(readPending(scope))}
    window.addEventListener('storage',sync)
    return ()=>window.removeEventListener('storage',sync)
  },[scope])

  return {attempt,record(next:PendingCorrection){
    if(demo)return
    if(!scope)throw Error('No se pudo verificar tu sesión para proteger la corrección.')
    const current=readPending(scope)
    if(current&&(current.key!==next.key||current.fingerprint!==next.fingerprint))throw Error('Resuelve primero la corrección pendiente.')
    try{
      localStorage.setItem(scope,JSON.stringify(next))
      setAttempt(next)
    }catch{throw Error('El navegador no pudo guardar la recuperación de la corrección.')}
  },resolved(key:string){
    if(!scope||readPending(scope)?.key!==key)return
    try{localStorage.removeItem(scope);setAttempt(undefined)}catch{/* The server still retains the outcome. */}
  }}
}
