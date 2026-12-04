import { useState } from 'react'
import { Search } from 'lucide-react'

export type SearchCustomer = {id:string; name:string; phone:string|null; document_no?:string|null; archived?:boolean}
function normalize(value:string) {
  return value.toLocaleLowerCase('es').normalize('NFD').replace(/\p{M}/gu,'')
}
export function matchesCustomer(customer:SearchCustomer,query:string) {
  const term=normalize(query.trim())
  const compact=term.replace(/[^a-z0-9]/g,'')
  return normalize(customer.name).includes(term) || Boolean(compact && [customer.phone,customer.document_no]
    .some(value=>normalize(value??'').replace(/[^a-z0-9]/g,'').includes(compact)))
}
export function CustomerPicker({ customers, selected, onSelect }: {
  customers:SearchCustomer[]; selected?:SearchCustomer; onSelect:(id:string)=>void
}) {
  const [query,setQuery]=useState('')
  const matches=customers.filter(customer=>!customer.archived && matchesCustomer(customer,query))
  return <div className="space-y-2">
    <label className="relative">Buscar cliente
      <Search size={15} className="absolute bottom-3 left-3 text-slate-500"/>
      <input type="search" className="customer-search w-full pl-9" placeholder="Nombre, cédula, pasaporte o teléfono" value={query} onChange={e=>setQuery(e.target.value)}/>
    </label>
    {selected && <div className="flex flex-wrap items-center justify-between gap-2 rounded-xl bg-blue-50 p-3 text-sm text-blue-950">
      <span><strong>{selected.name}</strong>{selected.phone && ' · '+selected.phone}</span>
      <button type="button" onClick={()=>onSelect('')} className="underline">Cambiar cliente</button>
    </div>}
    {query.trim() && <div className="grid max-h-36 gap-1 overflow-auto">
      {matches.slice(0,20).map(customer=><button type="button" key={customer.id}
        className="rounded-lg border border-slate-200 px-3 py-2 text-left text-sm hover:bg-blue-50 hover:text-blue-950"
        onClick={()=>{onSelect(customer.id);setQuery('')}}>
        <strong>{customer.name}</strong>{customer.phone && ' · '+customer.phone}
      </button>)}
      {!matches.length && <p className="muted">No se encontraron clientes.</p>}
    </div>}
  </div>
}
