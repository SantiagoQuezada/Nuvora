import {useState} from 'react'
import {createPortal} from 'react-dom'
import {billingApi,type Invoice,type Receipt} from '../billing/billingApi'
import {DocumentDialog,InvoiceDocument,PaymentReceipt} from '../billing/BillingDocuments'
import {OrderHistoryCard} from './OrderHistoryCard'
import type {TimelineVisit,Activity} from './timelineApi'

export function DocumentLink({shop,visit,event}:{shop:string;visit:TimelineVisit;event:Activity}){
  const [doc,setDoc]=useState<Invoice|Receipt>()
  const [busy,setBusy]=useState(false)
  const [error,setError]=useState(false)
  async function open(){
    setBusy(true)
    setError(false)
    try{
      const api=billingApi(shop,visit.branch)
      setDoc(event.kind==='invoice'?await api<Invoice>('invoice',{invoice:event.id,order:visit.id}):await api<Receipt>('receipt',{payment:event.id}))
    }catch{setError(true)}finally{setBusy(false)}
  }
  return <><button className="secondary" disabled={busy} onClick={()=>void open()}>{busy?'Abriendo…':error?'Reintentar':event.kind==='invoice'?'Ver factura':'Ver recibo'}</button>
    {error&&<span role="alert">Documento no disponible. Comprueba el acceso a la sucursal.</span>}
    {doc&&<DocumentDialog title={'Documento '+(event.label??'')} close={()=>setDoc(undefined)}>
      {'lines' in doc?<InvoiceDocument invoice={doc}/>:<PaymentReceipt receipt={doc}/>}
    </DocumentDialog>}</>
}
export function HistoryPapers({name,paper,visits}:{name:string;paper:string;visits:TimelineVisit[]}){
  return createPortal(<div className="print-receipts" data-roll={paper==='80 mm'}>
    <style>{paper==='80 mm'?'@page{size:80mm 297mm;margin:4mm}':'@page{size:A4;margin:12mm}'}</style>
    {visits.map(v=><section key={v.id}><h2>{name}</h2><OrderHistoryCard visit={v} currency={v.financial?.currency??'DOP'}/></section>)}
  </div>,document.body)
}
