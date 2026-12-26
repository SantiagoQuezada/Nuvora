import {WashingMachine} from 'lucide-react'
import {useEffect,useState} from 'react'
import './loading.css'

type Shape='table'|'metrics'|'form'|'profile'|'list'|'chart'|'panel'
function useSlowRequest(){
  const [slow,setSlow]=useState(false)
  useEffect(()=>{
    const timer=setTimeout(()=>setSlow(true),25000)
    return ()=>clearTimeout(timer)
  },[])
  return slow
}
function Retry(){
  return <div role="alert">La conexión tarda demasiado. <button type="button" className="secondary" onClick={()=>location.reload()}>Volver a cargar</button></div>
}
export function Launch({message}:{message:string}){
  const slow=useSlowRequest()
  return <main className="launch"><section>
    <span className="launch-logo"><WashingMachine size={28} color="white"/></span>
    <h1>Nuvora</h1>
    {slow?<Retry/>:<div role="status"><p>{message}</p><div className="launch-track" aria-hidden="true"/></div>}
  </section></main>
}
export function Skeleton({kind='list',children='Cargando módulo…'}:{kind?:Shape;children?:React.ReactNode}){
  const slow=useSlowRequest()
  if(slow)return <Retry/>
  return <div className={'nv-loading nv-'+kind} role="status" aria-busy="true">
    <span className="sr-only">{children}</span>
    {Array.from({length:{table:6,metrics:3,form:4,profile:3,list:4,chart:7,panel:2}[kind]},(_,i)=>
      <i key={i} aria-hidden="true"><b/><b/></i>)}
  </div>
}
