import {useLayoutEffect,useRef,useState} from 'react'

type Origin='Clientes'|'Historial'
type VisitRoute={origin:Origin;person:string;scope:string;returnTop:number}
const directory={Clientes:'/app/customers',Historial:'/app/history'}
function readRoute(scope:string):VisitRoute|undefined{
  const entry=window.history.state?.nuvoraVisit
  if(location.pathname!==directory.Historial||entry?.scope!==scope||
    !['Clientes','Historial'].includes(entry.origin)||typeof entry.person!=='string'||
    !/^[a-f0-9]{8}-(?:[a-f0-9]{4}-){3}[a-f0-9]{12}$/i.test(entry.person)||!Number.isFinite(entry.returnTop))return
  return entry as VisitRoute
}

export function useHistoryRoute(scope:string,currentPath:string,navigate:(origin:Origin)=>void){
  const [entry,setEntry]=useState(()=>readRoute(scope))
  const active=currentPath===directory.Historial&&entry?.scope===scope?entry:undefined
  const scroll=useRef<number|undefined>(undefined)
  const previousScope=useRef(scope)
  useLayoutEffect(()=>{
    if(previousScope.current!==scope){
      previousScope.current=scope
      scroll.current=0
      setEntry(undefined)
      window.history.replaceState(null,'',currentPath)
    }else if(!active){
      window.history.replaceState(null,'',currentPath)
    }
    if(scroll.current!==undefined){
      const main=document.querySelector<HTMLElement>('main.workspace-content')
      if(main)main.scrollTop=scroll.current
      scroll.current=undefined
    }
  },[scope,currentPath,active])
  useLayoutEffect(()=>{
    function pop(){
      const path=location.pathname
      if(path!==directory.Clientes&&path!==directory.Historial)return
      const restored=readRoute(scope)
      const destination=path===directory.Clientes?'Clientes':'Historial'
      const source=window.history.state?.nuvoraReturn
      scroll.current=!restored&&source?.scope===scope&&source.origin===destination?source.top:0
      setEntry(restored)
      navigate(destination)
    }
    window.addEventListener('popstate',pop)
    return ()=>window.removeEventListener('popstate',pop)
  },[scope,navigate])
  function open(person:string,origin:Origin){
    const next={origin,person,scope,returnTop:document.querySelector<HTMLElement>('main.workspace-content')?.scrollTop??0}
    window.history.replaceState({nuvoraReturn:{scope,origin,top:next.returnTop}},'',directory[origin])
    window.history.pushState({nuvoraVisit:next},'',directory.Historial)
    scroll.current=0
    setEntry(next)
    navigate('Historial')
  }
  return {active,open,clear:()=>setEntry(undefined),back:()=>window.history.back()}
}
