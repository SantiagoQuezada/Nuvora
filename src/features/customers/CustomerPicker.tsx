import { useEffect,useState } from 'react'
import { Search } from 'lucide-react'

export type SearchCustomer = {id:string; name:string; phone:string|null; document_no?:string|null; archived?:boolean}
export type SearchCustomers=(query:string,signal:AbortSignal)=>Promise<SearchCustomer[]>
function normalize(value:string) {
  return value.toLocaleLowerCase('es').normalize('NFD').replace(/\p{M}/gu,'')
}
export function matchesCustomer(customer:SearchCustomer,query:string) {
  const term=normalize(query.trim())
  const compact=term.replace(/[^a-z0-9]/g,'')
  return normalize(customer.name).includes(term) || Boolean(compact && [customer.phone,customer.document_no]
    .some(value=>normalize(value??'').replace(/[^a-z0-9]/g,'').includes(compact)))
}
export function CustomerPicker({ customers, selected, onSelect, searchCustomers,clearLabel='Cambiar cliente' }: {
  customers:SearchCustomer[]; selected?:SearchCustomer; onSelect:(id:string,customer?:SearchCustomer)=>void;searchCustomers?:SearchCustomers;clearLabel?:string
}) {
  const [query,setQuery]=useState('')
  const [remote,setRemote]=useState<{query:string;rows:SearchCustomer[];error?:boolean}>()
  const [remoteSelected,setRemoteSelected]=useState<SearchCustomer>()
  const chosen=remoteSelected??selected
  const term=query.trim()
  useEffect(()=>{
    if(!searchCustomers||!term)return
    const controller=new AbortController()
    const timer=window.setTimeout(()=>{searchCustomers(term,controller.signal).then(rows=>{if(!controller.signal.aborted)setRemote({query:term,rows})}).catch(()=>{if(!controller.signal.aborted)setRemote({query:term,rows:[],error:true})})},250)
    return ()=>{window.clearTimeout(timer);controller.abort()}
  },[term,searchCustomers])
  const matches=searchCustomers?(remote?.query===term?remote.rows:[]):customers.filter(customer=>!customer.archived && matchesCustomer(customer,query))
  const loading=!!searchCustomers&&!!term&&remote?.query!==term
  return <div className="space-y-2">
    <label className="relative">Buscar cliente
      <Search size={15} className="absolute bottom-3 left-3 text-slate-500"/>
      <input type="search" className="customer-search w-full pl-9" placeholder="Nombre, cédula, pasaporte o teléfono" value={query} onChange={e=>{if(e.target.value.trim()!==term)setRemote(undefined);setQuery(e.target.value)}}/>
    </label>
    {chosen && <div className="flex flex-wrap items-center justify-between gap-2 rounded-xl bg-blue-50 p-3 text-sm text-blue-950">
      <span><strong>{chosen.name}</strong>{chosen.phone && ' · '+chosen.phone}</span>
      <button type="button" onClick={()=>{setRemoteSelected(undefined);onSelect('')}} className="underline">{clearLabel}</button>
    </div>}
    {query.trim() && <div className="grid max-h-36 gap-1 overflow-auto">
      {matches.slice(0,20).map(customer=><button type="button" key={customer.id}
        className="rounded-lg border border-slate-200 px-3 py-2 text-left text-sm hover:bg-blue-50 hover:text-blue-950"
        onClick={()=>{if(searchCustomers)setRemoteSelected(customer);onSelect(customer.id,customer);setRemote(undefined);setQuery('')}}>
        <strong>{customer.name}</strong>{customer.phone && ' · '+customer.phone}
      </button>)}
      {loading?<p role="status" className="muted">Buscando clientes…</p>:remote?.query===term&&remote.error?<p role="alert">No se pudo buscar. Comprueba la conexión y modifica la búsqueda.</p>:!matches.length&&<p className="muted">No se encontraron clientes.</p>}
    </div>}
  </div>
}
