import {Skeleton} from '../../components/Loading'
import {useEffect,useState} from 'react'
import {ArrowLeft,ArrowRight,ClipboardList,Coins} from 'lucide-react'
import {ManagementSelect} from '../../components/ManagementForm'
import {closureMoney} from './cashClosureApi'
import {dateTime,registerCode,shiftCode,type CashBranch} from './cashApi'
import {ReconciliationDetail,outcomes,reconciliationKinds} from './ReconciliationDetail'
import {readReconciliation,type Evidence,type Reconciliation,type ReconciliationFilters} from './cashReconciliationApi'

const labels={gross:'Cobros brutos',advances:'Anticipos incluidos',refunds:'Devoluciones reales',expenses:'Gastos desembolsados',
  recoveries:'Recuperaciones reales',entries:'Entradas manuales',withdrawals:'Retiros manuales',compensations:'Compensaciones'}
const methods:Record<string,string>={cash:'Efectivo',debit:'Débito',credit:'Crédito',transfer:'Transferencia',wallet:'Billetera'}
const size=12
type Criteria=Omit<ReconciliationFilters,'branch'|'offset'>
const initial:Criteria={register:'',currency:'',turn_number:'',from:'',to:'',status:'difference',unassigned:false}

export function CashReconciliation({shop,branch,branches,changeBranch,version}:{shop:string;branch:string;branches:CashBranch[];
  changeBranch:(value:string)=>void;version:number}){
  const [draft,setDraft]=useState<Criteria>(initial),[filters,setFilters]=useState<Criteria>(initial)
  const [view,setView]=useState<'operations'|'balances'>('operations')
  const [page,setPage]=useState(0),[open,setOpen]=useState<Evidence>(),[error,setError]=useState('')
  const [previous,setPrevious]=useState<{key:string;value?:Reconciliation;error?:string}>()
  const requestKey=JSON.stringify([shop,branch,filters,page,version])
  const current=previous?.key===requestKey?previous:undefined
  const result=current?.value
  const options=previous?.value?.registers??[]
  const rows=view==='operations'?result?.rows:result?.balances
  const invalid=!!draft.from&&!!draft.to&&draft.from>draft.to
  useEffect(()=>{
    const controller=new AbortController()
    void readReconciliation(shop,{...filters,branch,offset:page*size},controller.signal).then(value=>{
      if(!controller.signal.aborted)setPrevious({key:requestKey,value})
    }).catch((e:Error)=>{if(!controller.signal.aborted)setPrevious({key:requestKey,error:e.message})})
    return ()=>controller.abort()
  },[shop,branch,filters,page,requestKey])
  function update<K extends keyof Criteria>(field:K,value:Criteria[K]){setDraft(old=>({...old,[field]:value}))}
  function apply(){
    setError('')
    if(invalid||draft.turn_number&&!/^\d{1,12}$/.test(draft.turn_number)){
      setError(invalid?'La fecha final debe ser igual o posterior a la inicial.':'Escribe el número de turno sin el prefijo TUR.');return
    }
    if(Boolean(draft.from)!==Boolean(draft.to)){
      setError('Indica ambas fechas para consultar un período.');return
    }
    setFilters({...draft,unassigned:false});setPage(0);setOpen(undefined)
  }
  function openUnassigned(){
    setDraft(old=>({...old,register:'',turn_number:'',unassigned:true,status:'difference'}))
    setFilters(old=>({...old,register:'',turn_number:'',unassigned:true,status:'difference'}))
    setView('operations');setPage(0);setOpen(undefined)
  }
  function selectStatus(value:Criteria['status']){
    update('status',value);setFilters(old=>({...old,status:value}));setPage(0)
  }

  return <div className="stack cash-reconciliation" aria-label="Conciliación de Caja">
    <section className="panel management-page cash-results">
      <header><ClipboardList size={18} aria-hidden="true"/><h3>Conciliación financiera</h3></header>
      <form className="cash-filters" onSubmit={e=>{e.preventDefault();apply()}}>
        {branches.length>1&&<label>Sucursal<ManagementSelect value={branch} onChange={e=>{
          changeBranch(e.target.value);update('register','');setFilters(old=>({...old,register:''}));setPage(0);setOpen(undefined)
        }}><option value="">Todas las sucursales</option>{branches.map(b=><option key={b.id} value={b.id}>{b.name}</option>)}</ManagementSelect></label>}
        <label>Desde<input type="date" value={draft.from} onChange={e=>update('from',e.target.value)} aria-invalid={invalid}/></label>
        <label>Hasta<input type="date" value={draft.to} onChange={e=>update('to',e.target.value)} aria-invalid={invalid}/></label>
        <label>Caja<ManagementSelect value={draft.register} onChange={e=>update('register',e.target.value)}>
          <option value="">Todas las cajas</option>{options.map(r=><option value={r.id} key={r.id}>{r.name} · {registerCode(r.number)}</option>)}
        </ManagementSelect></label>
        <label>Número de turno<input inputMode="numeric" value={draft.turn_number} maxLength={12} placeholder="Ej. 15"
          onChange={e=>update('turn_number',e.target.value)}/></label>
        <label>Moneda<input value={draft.currency} maxLength={3} inputMode="text" pattern="[A-Z]{3}" placeholder="Ej. DOP"
          onChange={e=>update('currency',e.target.value.toUpperCase())}/></label>
        <button className="primary">Aplicar filtros</button>
        <button className="secondary" type="button" onClick={()=>{setDraft(initial);setFilters(initial);setPage(0);setError('')}}>Limpiar filtros</button>
      </form>
      {error&&<p className="management-alert cash-message" role="alert">{error}</p>}
      {current?.error&&<p className="management-alert cash-message" role="alert">{current.error}</p>}
      {!current&&<Skeleton kind="list">Consultando el libro de Caja…</Skeleton>}
      {result&&<p className="muted cash-reconciliation-period">Período {result.from} a {result.to} · Hora de Santo Domingo</p>}
    </section>
    {result&&<>
      <section className="panel management-page cash-results" aria-label="Ámbito de los resultados">
        <header><h3>{result.scope==='turn'?'Resultado de la caja o turno seleccionado':
          result.scope==='unassigned'?'Discrepancias sin turno asignable':branch?'Resultado de la sucursal':'Resultado de las sucursales autorizadas'}</h3></header>
        {result.administrative&&result.branch_counts&&result.scope!=='branch'&&<p className="cash-message muted">
          Ámbito general de {branch?'la sucursal':'las sucursales autorizadas'} en el mismo período y moneda · {result.branch_counts.matched} conciliados · {result.branch_counts.difference} discrepancias · {result.branch_counts.historical} históricos
        </p>}
        {result.administrative&&!!result.unassigned_differences&&result.scope!=='unassigned'&&<div className="cash-reconciliation-switch">
          <button type="button" className="secondary" onClick={openUnassigned}>Ver discrepancias sin turno asignable ({result.unassigned_differences})</button>
        </div>}
        {result.scope==='unassigned'&&<div className="cash-reconciliation-switch"><button type="button" className="secondary"
          onClick={()=>{setDraft(old=>({...old,unassigned:false}));setFilters(old=>({...old,unassigned:false}));setPage(0)}}>Volver al resultado general</button></div>}
      </section>
      <dl className="cash-metrics">
        {Object.entries(outcomes).map(([key,label])=><div className="panel cash-metric" key={key}>
          <div><dt>{label}</dt><dd>{result.counts[key as keyof typeof outcomes]}</dd></div>
        </div>)}
      </dl>
      {result.scope!=='unassigned'&&<section className="panel management-page cash-results">
        <header><Coins size={18} aria-hidden="true"/><h3>Flujo registrado por moneda</h3></header>
        <div className="cash-reconciliation-content">
          {!result.totals.length&&<p className="muted">Sin movimientos en el período.</p>}
          <div className="cash-reconciliation-cards">
            {result.totals.filter(t=>t.method_code==null).map(total=><article className="cash-card" key={total.currency}>
              <h4>{total.currency}</h4><dl className="cash-reconciliation-values">
                {Object.entries(labels).filter(([field])=>result.administrative||!['expenses','recoveries'].includes(field)).map(([field,label])=>
                  <div key={field}><dt>{label}</dt><dd>{closureMoney(total[field as keyof typeof labels],total.currency)}</dd></div>)}</dl>
              <details><summary>Desglose por medio de pago</summary>{result.totals.filter(t=>t.currency===total.currency&&t.method_code!=null).map(row=><div key={row.method_code}>
                <h4>{methods[row.method_code!]??row.method_code} · {row.physical_cash?'Efectivo físico':'Electrónico'}</h4>
                <dl className="cash-reconciliation-values">{Object.entries(labels).filter(([field])=>!!row[field as keyof typeof labels]).map(([field,label])=>
                  <div key={field}><dt>{label}</dt><dd>{closureMoney(row[field as keyof typeof labels],row.currency)}</dd></div>)}</dl>
              </div>)}</details>
            </article>)}
          </div>
          <p className="muted">Los anticipos ya están incluidos en los cobros brutos. Su aplicación a una factura no genera otro ingreso.</p>
          {result.administrative&&<div className="cash-reconciliation-cards">
            <article className="cash-card"><h4>Ajustes administrativos</h4>{result.adjustments.length?result.adjustments.map(a=>
              <dl className="cash-reconciliation-values" key={a.currency}><div><dt>Anulaciones de cobros</dt><dd>{closureMoney(a.voids,a.currency)}</dd></div>
                <div><dt>Correcciones de gastos</dt><dd>{closureMoney(a.expense_corrections,a.currency)}</dd></div></dl>):<p className="muted">Sin ajustes conciliados.</p>}</article>
            {!filters.register&&!filters.turn_number&&<article className="cash-card"><h4>Obligaciones pendientes del período</h4>
              {result.obligations.length?result.obligations.map(a=><p key={a.kind+a.currency}>{a.kind==='receivable'?'Por cobrar':'Gastos aprobados por pagar'} · {closureMoney(a.balance,a.currency)} · {a.documents} {a.documents===1?'documento':'documentos'}</p>):
                <p className="muted">Sin saldos pendientes.</p>}</article>}
          </div>}
        </div>
      </section>}
      <section className="panel management-page cash-results cash-close-history-panel">
        <header><h3>{view==='operations'?'Operaciones en el libro':'Efectivo esperado por turno'}</h3></header>
        {result.scope!=='unassigned'&&<div className="cash-reconciliation-switch">
          <button type="button" className="order-pill" aria-pressed={view==='operations'} onClick={()=>{setView('operations');setPage(0)}}>Operaciones</button>
          <button type="button" className="order-pill" aria-pressed={view==='balances'} onClick={()=>{setView('balances');setPage(0)}}>Efectivo por turno</button>
        </div>}
        {view==='operations'&&result.scope!=='unassigned'&&<div className="cash-filters"><label>Estado<ManagementSelect value={filters.status} onChange={e=>selectStatus(e.target.value as Criteria['status'])}>
          <option value="difference">Discrepancias</option><option value="historical">Históricos sin verificar</option>
          <option value="matched">Conciliados</option><option value="all">Todas las operaciones</option>
        </ManagementSelect></label></div>}
        {!rows?.length&&<p className="cash-message muted">No hay resultados para estos filtros.</p>}
        <div className="cash-shift-list">{view==='operations'?result.rows.slice(0,size).map(row=><article className="cash-card cash-close-history" key={row.kind+row.id}>
          <div><strong>{row.document??reconciliationKinds[row.kind]??row.kind}</strong>
            <p className="muted">{reconciliationKinds[row.kind]??row.kind} · {row.branch}{row.status==='difference'&&row.shift_id==null?' · Sin turno asignable':''} · {dateTime.format(new Date(row.occurred_at))}</p></div>
          <span className="cash-state" data-state={row.status==='difference'?'supervision':row.status==='matched'?'available':undefined}>{outcomes[row.status]}</span>
          <button className="secondary" onClick={()=>setOpen(row)}>Ver detalle</button></article>):
          result.balances.slice(0,size).map(row=><article className="cash-card cash-close-history" key={row.id}>
            <div><strong>{shiftCode(row.number)} · {row.register_name}</strong><p className="muted">{row.branch_name}{row.closure_number!=null?' · Cierre confirmado':''}</p></div>
            <strong>{closureMoney(row.expected,row.currency)}</strong>
            <button className="secondary" onClick={()=>{setDraft(old=>({...old,turn_number:String(row.number)}));setFilters(old=>({...old,
              turn_number:String(row.number),status:'all'}));setView('operations');setPage(0)}}>Ver operaciones</button></article>)}</div>
        {(page>0||(rows?.length??0)>size)&&<nav className="cash-pages" aria-label="Páginas de conciliación">
          <button className="secondary" disabled={!page} onClick={()=>setPage(page-1)}><ArrowLeft size={15}/> Anterior</button>
          <span>Página {page+1}</span><button className="secondary" disabled={(rows?.length??0)<=size} onClick={()=>setPage(page+1)}>Siguiente <ArrowRight size={15}/></button>
        </nav>}
      </section>
      {open&&<ReconciliationDetail shop={shop} row={open} administrative={result.administrative} close={()=>setOpen(undefined)}/>}
    </>}
  </div>
}
