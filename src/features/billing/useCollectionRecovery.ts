import {useEffect,useState} from 'react'
import {client} from '../../lib/supabase'
import {BillingError} from './billingApi'

export type CollectionTracker={record:(key:string)=>void;resolved:(key:string)=>void}
const validKey=(key:string|null):key is string=>!!key&&/^[0-9a-f-]{36}$/.test(key)

export function useCollectionRecovery(shop:string,branch:string,demo:boolean){
  const [scope,setScope]=useState('')
  const [attempt,setAttempt]=useState<string>()
  useEffect(()=>{
    if(demo)return
    let active=true
    void client().auth.getSession().then(({data})=>{
      if(!active||!data.session)return
      const storage='nuvora:attempt:'+data.session.user.id+':'+shop+':'+branch
      setScope(storage)
      try{
        const existing=localStorage.getItem(storage)
        if(validKey(existing))setAttempt(existing)
      }catch{ /* The next submission checks that recovery can be saved. */ }
    }).catch(()=>{})
    return ()=>{active=false}
  },[shop,branch,demo])

  useEffect(()=>{
    if(!scope)return
    function sync(event:StorageEvent){
      if(event.key===scope)setAttempt(validKey(event.newValue)?event.newValue:undefined)
    }
    window.addEventListener('storage',sync)
    return ()=>window.removeEventListener('storage',sync)
  },[scope])

  const tracker:CollectionTracker|undefined=demo?undefined:{
    record(key){
      if(!scope)throw new BillingError('No se pudo verificar tu sesión para proteger el cobro.','validation')
      try{
        const current=localStorage.getItem(scope)
        if(validKey(current)&&current!==key)throw new BillingError('Resuelve primero el cobro pendiente de esta sucursal.','conflict')
        localStorage.setItem(scope,key)
        setAttempt(key)
      }catch(e){
        if(e instanceof BillingError)throw e
        throw new BillingError('El navegador no pudo guardar la recuperación del cobro.','validation')
      }
    },
    resolved(key){
      try{
        if(localStorage.getItem(scope)===key){localStorage.removeItem(scope);setAttempt(undefined)}
      }catch{ /* The receipt remains in the server ledger. */ }
    },
  }
  return {attempt,tracker}
}
