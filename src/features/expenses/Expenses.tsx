import {Skeleton} from '../../components/Loading'
import {useEffect,useRef,useState} from 'react'
import {CalendarClock,ChartNoAxesCombined,ClipboardList,History,Plus,Search,Tag,Wallet} from 'lucide-react'
import {useActionSuccess} from '../../components/ActionFeedback'
import {ManagementSelect} from '../../components/ManagementForm'
import {useConfirmation} from '../../components/useConfirmation'
import {money} from '../../lib/formatting'
import type {Laundry,Role} from '../../lib/models'
import {cashRequestFingerprint,resolveCashRequest} from '../cash/cashRequest'
import {ExpenseFilters,periodDates,ServerExpenseCharts,type Period} from './ExpenseAnalysis'
import {ExpenseDecision,ExpenseDetails,ExpenseEditor,ExpenseMoneyDialog,moneyLabels} from './ExpenseDialogs'
import {ExpenseCategories,ExpenseRecurrences} from './ExpenseSetup'
import {ExpenseError,expenseCommand,expenseDay,expenseNumber,expenseRead,expenseStates,type Category,type ExpenseDetail,
  type ExpenseRow,type ExpensesPage,type ExpenseSummary,type MoneyOperation} from './expenseApi'
import './expenses.css'

const tabs=[['summary','Resumen',ChartNoAxesCombined],['list','Registro',ClipboardList],['categories','Categorías',Tag],
  ['recurrences','Recurrentes',CalendarClock],['history','Historial',History]] as const
type Tab=typeof tabs[number][0]
type DialogKind='detail'|'edit'|'reject'|'review_historical'|MoneyOperation
type RequestOperation=MoneyOperation|'create'
type Pending={key:string;fingerprint:string;id?:string;branch:string;operation:RequestOperation}

function readPending(storage:string):Pending|undefined{
  try{
    const value=JSON.parse(localStorage.getItem(storage)??'null')
    return value&&typeof value.key==='string'&&typeof value.fingerprint==='string'&&
      (value.operation==='create'||Object.hasOwn(moneyLabels,value.operation))?value:undefined
  }catch{return undefined}
}

export function Expenses({laundry,actor,role,branchId,branches}:{laundry:Laundry;actor:string;role:Role;branchId?:string;branches:{id:string;name:string}[]}){
  const shop=laundry.id, manager=role==='owner'||role==='manager'
  const [tab,setTab]=useState<Tab>('summary'),[period,setPeriod]=useState<Period>(()=>({
    mode:'all',day:expenseDay(),month:expenseDay().slice(0,7),year:expenseDay().slice(0,4),from:expenseDay(),to:expenseDay(),
  }))
  const [category,setCategory]=useState(''),[status,setStatus]=useState(''),[search,setSearch]=useState(''),[page,setPage]=useState(0)
  const [categories,setCategories]=useState<Category[]>([]),[version,setVersion]=useState(0)
  const [data,setData]=useState<{key:string;value?:ExpenseSummary|ExpensesPage;error?:string}>()
  const [popup,setPopup]=useState<{kind:DialogKind;id:string;branch:string}>(),[newExpense,setNewExpense]=useState<string>()
  const [detail,setDetail]=useState<ExpenseDetail>(),[detailError,setDetailError]=useState('')
  const [error,setError]=useState(''),[notice,setNotice]=useState(''),[busy,setBusy]=useState(false)
  const locked=useRef(false)
  const {ask,confirmation}=useConfirmation(),success=useActionSuccess()
  const storage='nuvora.expense.request:'+shop+':'+actor
  const [pending,setPending]=useState(()=>readPending(storage))
  const dates=periodDates(period)
  const query=JSON.stringify([tab,category,status,search,page,version,dates])
  const current=data?.key===query?data:undefined
  const branchName=branches.find(b=>b.id===branchId)?.name
  function change(){setVersion(n=>n+1)}
  useEffect(()=>{
    function sync(event:StorageEvent){if(event.key===storage)setPending(readPending(storage))}
    window.addEventListener('storage',sync)
    return ()=>window.removeEventListener('storage',sync)
  },[storage])
  useEffect(()=>{
    let active=true
    void expenseRead<Category[]>(shop,undefined,'categories').then(rows=>{if(active)setCategories(rows)})
      .catch(e=>{if(active)setError(e.message)})
    return ()=>{active=false}
  },[shop,version])
  useEffect(()=>{
    if(!['summary','list','history'].includes(tab)||!dates)return
    let active=true
    const timer=setTimeout(()=>{
      void expenseRead<ExpenseSummary|ExpensesPage>(shop,branchId,tab,{...dates,category:category||null,state:status||null,search,offset:page*25})
        .then(value=>{if(active)setData({key:query,value})}).catch(e=>{if(active)setData({key:query,error:e.message})})
    },180)
    return ()=>{active=false;clearTimeout(timer)}
  // The serialized query contains all filter fields and the refresh version.
  // eslint-disable-next-line react-hooks/exhaustive-deps
  },[shop,branchId,query])
  useEffect(()=>{
    if(!popup)return
    let active=true
    const {id,branch}=popup
    void expenseRead<ExpenseDetail>(shop,branch,'detail',{id}).then(result=>{if(active){setDetail(result);setDetailError('')}})
      .catch(e=>{if(active)setDetailError(e.message)})
    return ()=>{active=false}
  },[shop,popup,version])

  function open(kind:DialogKind,row:Pick<ExpenseRow,'id'|'branch_id'>){
    setDetailError('')
    setPopup({kind,id:row.id,branch:row.branch_id})
  }
  function clear(key:string){
    try{if(readPending(storage)?.key===key)localStorage.removeItem(storage)}catch{/* The server holds the receipt. */}
    setPending(current=>current?.key===key?undefined:current)
  }
  async function confirm(command:()=>Promise<unknown>,title:string,message:string){
    if(locked.current)return
    locked.current=true
    setBusy(true);setError('');setNotice('')
    try{
      if(!await ask({title,message,action:'Confirmar'}))return
      await command()
      change()
      success('Cambios guardados.')
    }catch(e){setError((e as Error).message)}finally{locked.current=false;setBusy(false)}
  }
  async function submitRequest(operation:RequestOperation,branch:string,body:Record<string,unknown>){
    const previous=readPending(storage)
    const id=typeof body.id==='string'?body.id:undefined
    const fingerprint=await cashRequestFingerprint({operation,branch,...body})
    if(previous&&(previous.id!==id||previous.operation!==operation||previous.fingerprint!==fingerprint)){
      throw Error('Verifica primero la solicitud pendiente. Para reintentar, conserva sus datos originales.')
    }
    const attempt=previous??{key:crypto.randomUUID(),fingerprint,id,branch,operation}
    try{localStorage.setItem(storage,JSON.stringify(attempt))}catch{throw Error('El navegador no pudo guardar la recuperación de la solicitud.')}
    setPending(attempt)
    try{
      const result=await expenseCommand(shop,branch,operation,{...body,key:attempt.key})
      clear(attempt.key)
      return result
    }catch(e){
      if(!previous&&e instanceof ExpenseError&&!e.unknown)clear(attempt.key)
      throw e
    }
  }
  async function saveMoney(operation:MoneyOperation,row:ExpenseDetail,body:Record<string,unknown>){
    await submitRequest(operation,row.branch_id,body)
    setPopup(undefined);change();success('Operación registrada correctamente.')
  }
  async function recover(action:'check'|'retry'|'stop'){
    if(!pending||locked.current)return
    locked.current=true
    setBusy(true);setError('');setNotice('')
    try{
      if(action==='stop'&&!await ask({title:'Dejar de esperar',message:'Si la operación está confirmada se conservará. Si sigue pendiente, la solicitud se cerrará para impedir un envío tardío.',action:'Consultar y cerrar'}))return
      const outcome=await resolveCashRequest(shop,'expense',pending.key,action==='stop')
      if(outcome.status==='confirmed'){clear(pending.key);change();success('Operación confirmada.');return}
      if(outcome.status==='rejected'){clear(pending.key);setNotice('Solicitud cerrada sin registrar la operación.');return}
      if(action==='retry'){
        if(pending.operation==='create')setNewExpense(pending.branch)
        else if(pending.id)open(pending.operation,{id:pending.id,branch_id:pending.branch})
        return
      }
      setNotice('La solicitud todavía está sin confirmar. Puedes verificarla o cerrar el intento.')
    }catch(e){setError((e as Error).message)}finally{locked.current=false;setBusy(false)}
  }
  const rows=(tab==='list'||tab==='history')?current?.value as ExpensesPage|undefined:undefined
  const summary=tab==='summary'?current?.value as ExpenseSummary|undefined:undefined
  const shownDetail=detail?.id===popup?.id?detail:undefined
  const blocked=busy||!!pending

  return <section className="expense-page stack" aria-label="Gestión de gastos">
    <header className="panel management-page expense-heading">
      <span className="management-icon"><Wallet size={22}/></span><div><h2>Gastos</h2><p>{branchName??'Sucursales autorizadas'}</p></div>
      <button className="primary" data-action="create" disabled={!branchId||blocked} onClick={()=>setNewExpense(branchId)}><Plus size={17}/> Nuevo gasto</button>
    </header>
    <nav className="panel management-page expense-tabs" aria-label="Secciones de gastos">
      {tabs.filter(([id])=>manager||id!=='recurrences'&&id!=='categories').map(([id,label,Icon])=>
        <button type="button" key={id} aria-pressed={tab===id} onClick={()=>{setTab(id);setPage(0)}}><Icon size={16}/>{label}</button>)}
    </nav>
    {pending&&<section className="panel management-page expense-recovery" aria-label="Solicitud pendiente">
      <div><strong>Operación de gasto pendiente de verificar</strong><p className="muted">{pending.operation==='create'?'Registro de borrador':moneyLabels[pending.operation]}</p></div>
      <div className="expense-actions">
        <button className="secondary" disabled={busy} onClick={()=>void recover('check')}>Verificar solicitud</button>
        {(manager||pending.operation==='create')&&<button className="secondary" disabled={busy} onClick={()=>void recover('retry')}>Reintentar con los mismos datos</button>}
        <button className="secondary" disabled={busy} onClick={()=>void recover('stop')}>Dejar de esperar</button>
      </div>
    </section>}
    {notice&&<p role="status" className="expense-note">{notice}</p>}
    {error&&<p role="alert" className="management-alert">{error}</p>}
    {tab==='categories'&&<ExpenseCategories shop={shop} categories={categories} owner={role==='owner'} changed={change} confirm={confirm}/>}
    {tab==='recurrences'&&<ExpenseRecurrences shop={shop} branch={branchId} categories={categories} currency={laundry.currency} version={version} changed={change} confirm={confirm}/>}
    {['summary','list','history'].includes(tab)&&<>
      <section className="panel management-page expense-panel expense-filter-panel" aria-label="Filtros de gastos">
        <div className="expense-filters">
          <label>Buscar<span className="expense-search"><Search size={16}/><input value={search} type="search" maxLength={120}
            placeholder="Concepto, proveedor o número" onChange={event=>{setSearch(event.target.value);setPage(0)}}/></span></label>
          <label>Categoría<ManagementSelect value={category} onChange={event=>{setCategory(event.target.value);setPage(0)}}>
            <option value="">Todas</option>{categories.map(c=><option key={c.id} value={c.id}>{c.name}</option>)}
          </ManagementSelect></label>
          <label>Estado<ManagementSelect value={status} onChange={event=>{setStatus(event.target.value);setPage(0)}}>
            <option value="">Todos</option>{Object.entries(expenseStates).map(([id,label])=><option key={id} value={id}>{label}</option>)}
            <option value="overdue">Vencido</option>
          </ManagementSelect></label>
        </div>
        <ExpenseFilters period={period} change={next=>{setPeriod(next);setPage(0)}}/>
      </section>
      {dates&&!current&&<Skeleton kind="list">Consultando gastos…</Skeleton>}
      {current?.error&&<p role="alert" className="management-alert">{current.error} <button className="secondary" onClick={change}>Reintentar</button></p>}
      {summary&&<div className="expense-summary">
        {!summary.totals.length&&<p className="panel management-page">Sin gastos para los filtros seleccionados.</p>}
        {summary.totals.map(t=><section key={t.currency} aria-label={'Indicadores de gastos en '+t.currency}>
          <div className="expense-metrics">
            {[
              ['Desembolsado',money(t.paid,t.currency),'Por fecha de pago'],
              ['Por pagar',money(t.unpaid,t.currency),'Pendientes y aprobados'],
              ['Por aprobar',t.pending,'Solicitudes pendientes'],
              ['Aprobados',t.approved,'Listos para pagar'],
              ['Vencidos',t.overdue,'Pendientes o aprobados'],
              ['Registrados',t.registered,'Por fecha del gasto'],
              ['Históricos sin verificar',money(t.historical,t.currency),t.historical_count+' registros'],
              ['Dinero recuperado',money(t.recovered,t.currency),'Por fecha de recuperación'],
            ].map(([label,value,hint])=><article className="panel management-page expense-metric" key={label}>
              <small>{label}</small><strong>{value}</strong><span>{hint}</span>
            </article>)}
          </div>
          <ServerExpenseCharts currency={t.currency} categories={summary.categories} trend={summary.trend}/>
        </section>)}
      </div>}
      {rows&&<section className="panel management-page expense-panel">
        <header className="expense-section-title"><ClipboardList size={20}/><h3>{tab==='history'?'Historial de gastos':'Registro de gastos'}</h3><small>{rows.total} registros</small></header>
        {!rows.rows.length&&<p className="muted">Sin gastos para los filtros seleccionados.</p>}
        <div className="expense-ledger">{rows.rows.map(row=><article className="expense-item" key={row.id}>
          <div><small>{expenseNumber(row.number)} · {row.spent_on}</small><h4>{row.concept}</h4><p>{row.category} · {row.branch}</p></div>
          <div><strong>{money(row.amount,row.currency)}</strong><span className="expense-status" data-state={row.state}>{expenseStates[row.state]}</span></div>
          <div className="expense-actions">
            <button className="secondary" data-action="view" onClick={()=>open('detail',row)}>Ver detalle</button>
            {(row.state==='draft'||row.state==='approved'&&manager)&&<button data-action="edit" className="secondary" onClick={()=>open('edit',row)}>Editar</button>}
            {['draft','rejected'].includes(row.state)&&<button className="secondary" data-action="advance" onClick={()=>void confirm(
              ()=>expenseCommand(shop,row.branch_id,'submit',{id:row.id,revision:row.revision}),'Enviar a aprobación',row.concept)}>Enviar a aprobación</button>}
            {row.state==='rejected'&&<button className="secondary" data-action="edit" onClick={()=>void confirm(
              ()=>expenseCommand(shop,row.branch_id,'revise',{id:row.id,revision:row.revision}),'Volver a borrador',row.concept)}>Volver a borrador</button>}
            {manager&&row.state==='pending'&&<>
              <button className="secondary" data-action="advance" onClick={()=>void confirm(
                ()=>expenseCommand(shop,row.branch_id,'approve',{id:row.id,revision:row.revision}),'Aprobar gasto',row.concept)}>Aprobar</button>
              <button className="secondary" data-action="delete" onClick={()=>open('reject',row)}>Rechazar</button>
            </>}
            {manager&&row.state==='historical'&&<button className="secondary" data-action="edit" onClick={()=>open('review_historical',row)}>Revisar histórico</button>}
            {manager&&row.state==='approved'&&<button className="primary" data-action="payment" disabled={blocked} onClick={()=>open('pay',row)}>Pagar</button>}
            {role==='owner'&&row.state==='paid'&&<>
              <button className="secondary" data-action="advance" disabled={blocked} onClick={()=>open('recover',row)}>Recuperar dinero</button>
              <button className="secondary" data-action="edit" disabled={blocked} onClick={()=>open('correct',row)}>Corregir desembolso</button>
            </>}
            {role==='owner'&&!['voided','paid'].includes(row.state)&&<button className="secondary" data-action="delete" disabled={blocked} onClick={()=>open('void',row)}>Anular</button>}
          </div>
        </article>)}</div>
        {(page>0||rows.total>25)&&<footer className="expense-pages">
          <button className="secondary" disabled={!page} onClick={()=>setPage(page-1)}>Anterior</button>
          <span>Página {page+1} de {Math.ceil(rows.total/25)||1}</span>
          <button className="secondary" disabled={(page+1)*25>=rows.total} onClick={()=>setPage(page+1)}>Siguiente</button>
        </footer>}
      </section>}
    </>}
    {newExpense&&<ExpenseEditor categories={categories} currency={laundry.currency} close={()=>setNewExpense(undefined)}
      write={payload=>submitRequest('create',newExpense,payload)}
      save={id=>{setNewExpense(undefined);setTab('list');change();success('Borrador registrado.',()=>open('detail',{id,branch_id:newExpense}));}}/>}
    {popup&&!shownDetail&&<p role={detailError?'alert':'status'} className="expense-note">
      {detailError||'Consultando detalle…'} <button className="secondary" onClick={()=>setPopup(undefined)}>Cerrar</button>
    </p>}
    {popup&&shownDetail&&popup.kind==='detail'&&<ExpenseDetails shop={shop} expense={shownDetail} close={()=>setPopup(undefined)} changed={change}/>}
    {popup&&shownDetail&&popup.kind==='edit'&&<ExpenseEditor expense={shownDetail} categories={categories}
      write={payload=>expenseCommand(shop,popup.branch,'edit',payload)}
      currency={shownDetail.currency} close={()=>setPopup(undefined)} save={id=>{change();open('detail',{id,branch_id:popup.branch});success('Gasto actualizado.')}}/>}
    {popup&&shownDetail&&(popup.kind==='reject'||popup.kind==='review_historical')&&<ExpenseDecision row={shownDetail} operation={popup.kind}
      close={()=>setPopup(undefined)} save={async payload=>{await expenseCommand(shop,popup.branch,popup.kind,{...payload,id:popup.id,revision:shownDetail.revision});
        change();setPopup(undefined);success('Revisión registrada.')}}/>}
    {popup&&shownDetail&&(popup.kind==='pay'||popup.kind==='void'||popup.kind==='recover'||popup.kind==='correct')&&
      <ExpenseMoneyDialog shop={shop} expense={shownDetail} operation={popup.kind} close={()=>setPopup(undefined)}
        save={payload=>saveMoney(popup.kind as MoneyOperation,shownDetail,payload)}/>}
    {confirmation}
  </section>
}
