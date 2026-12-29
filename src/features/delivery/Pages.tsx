import {ChevronLeft,ChevronRight} from 'lucide-react'
export function Pages({page,set,more}:{page:number;set:(n:number)=>void;more:boolean}){
 if(!page&&!more)return null
 return <div className="dv-wrap"><button disabled={!page} onClick={()=>set(page-1)}><ChevronLeft size={14}/>Anterior</button><small>Página {page+1}</small><button disabled={!more} onClick={()=>set(page+1)}>Siguiente<ChevronRight size={14}/></button></div>
}
