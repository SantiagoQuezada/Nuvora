import {Skeleton} from '../../components/Loading'
import {useEffect,useRef,useState} from 'react'
import {ArrowLeft,ArrowRight,Banknote,Building2,ClipboardList,CircleCheck,Clock3,ClipboardCheck,FileLock2,History,LayoutGrid,Pencil,Plus,Power,RefreshCw,Search,UsersRound,Wallet} from 'lucide-react'
import {ManagementSelect} from '../../components/ManagementForm'
import {useConfirmation} from '../../components/useConfirmation'
import {useActionSuccess} from '../../components/ActionFeedback'
import type {Laundry,Role} from '../../lib/models'
import {money} from '../../lib/formatting'
import {CashMovements} from './CashMovements'
import {CashClosures} from './CashClosures'
import {CashReconciliation} from './CashReconciliation'
import type {ClosureSection} from './cashClosureApi'
import {CashEditor,type CashEdit} from './CashEditor'
import {blankCashFilters,cashAction,dateTime,pageSize,readCash,readOpening,readOpeningRegister,readPendingOpening,storePendingOpening,registerCode,shiftCode,type CashBranch,type CashData,type CashFilters,type CashSection,type OpeningReceipt,type PendingOpening,type Register,type Shift} from './cashApi'
import './cash.css'

const sections=[{id:'summary',label:'Resumen',icon:LayoutGrid},{id:'registers',label:'Cajas',icon:Wallet},
  {id:'shifts',label:'Turnos',icon:Clock3},{id:'movements',label:'Movimientos',icon:Banknote},
  {id:'counts',label:'Arqueos',icon:ClipboardCheck},{id:'closures',label:'Cierres',icon:FileLock2},{id:'history',label:'Historial',icon:History},{id:'reconciliation',label:'Conciliación',icon:ClipboardList}] as const
const states={open:'Turno abierto',available:'Disponible',inactive:'Inactiva',finished:'Finalizado provisionalmente'}
const editSuccess={save:'Caja guardada correctamente.',assign:'Responsables actualizados.',open:'Turno abierto correctamente.',finish:'Turno finalizado provisionalmente.'}
type CashTab=CashSection|'movements'|'reconciliation'|ClosureSection
type CashRole=Extract<Role,'owner'|'manager'|'cashier'>

export function CashPage({laundry,actor,role,branches,selectedBranch}:{laundry:Laundry;actor:string;role:CashRole;branches:CashBranch[];selectedBranch?:string}){
  const [section,setSection]=useState<CashTab>('summary')
  const [branch,setBranch]=useState(selectedBranch??'')
  const [filters,setFilters]=useState<CashFilters>(blankCashFilters)
  const [page,setPage]=useState(0)
  const [version,setVersion]=useState(0)
  const [loaded,setLoaded]=useState<{key:string;data?:CashData;error?:string}>()
  const [editor,setEditor]=useState<CashEdit>()
  const [actionError,setActionError]=useState('')
  const [busy,setBusy]=useState(false)
  const busyLock=useRef(false)
  const requestTime=useRef(0)
  const recoveryLock=useRef(false)
  const [pending,setPending]=useState(()=>readPendingOpening(laundry.id,actor))
  const [recovering,setRecovering]=useState(false)
  const [recoveryMessage,setRecoveryMessage]=useState('')
  const [retryable,setRetryable]=useState<boolean>()
  const {ask,confirmation}=useConfirmation()
  const success=useActionSuccess()
  const shop=laundry.id
  const invalidRange=!!filters.from&&!!filters.to&&filters.from>filters.to
  const queryKey=JSON.stringify([shop,branch,section,filters,page,version])
  const current=loaded?.key===queryKey?loaded:undefined
  const data=current?.data
  const displaysRegisters=section==='summary'||section==='registers'

  useEffect(()=>{
    if(invalidRange||section==='movements'||section==='counts'||section==='closures'||section==='reconciliation')return
    let active=true
    const timer=setTimeout(()=>{
      requestTime.current=Date.now()
      void readCash(shop,branch||undefined,section,filters,page).then(result=>{
        if(!active)return
        if(page>0&&page*pageSize>=result.total)setPage(Math.max(0,Math.ceil(result.total/pageSize)-1))
        else setLoaded({key:queryKey,data:result})
      }).catch((error:Error)=>{if(active)setLoaded({key:queryKey,error:error.message})})
    },150)
    return ()=>{active=false;clearTimeout(timer)}
  },[shop,branch,section,filters,page,queryKey,invalidRange])

  useEffect(()=>{
    function refreshOnFocus(){
      if(document.visibilityState==='visible'&&current&&Date.now()-requestTime.current>=15000){
        requestTime.current=Date.now()
        setVersion(value=>value+1)
      }
    }
    window.addEventListener('focus',refreshOnFocus)
    document.addEventListener('visibilitychange',refreshOnFocus)
    return ()=>{
      window.removeEventListener('focus',refreshOnFocus)
      document.removeEventListener('visibilitychange',refreshOnFocus)
    }
  },[current])

  function updatePending(value?:PendingOpening){
    storePendingOpening(shop,actor,value)
    setPending(value)
    setRecoveryMessage('')
    setRetryable(undefined)
  }
  function openingConfirmed(receipt:OpeningReceipt){
    updatePending()
    refresh()
    const number=receipt.number===undefined?'':shiftCode(receipt.number)
    success(receipt.status==='finished'
      ?'Apertura confirmada. El turno'+(number?' '+number:'')+' ya fue finalizado.'
      :'Apertura confirmada.'+(number?' Turno '+number+'.':''))
  }
  async function recover(retry:boolean){
    if(!pending||recoveryLock.current)return
    recoveryLock.current=true
    setRecovering(true)
    setRecoveryMessage('')
    try{
      const receipt=await readOpening(shop,pending)
      if(receipt.status!=='unknown'){openingConfirmed(receipt);return}
      const canRetry=receipt.retryable&&!!pending.fingerprint
      setRetryable(canRetry)
      if(retry&&canRetry){
        const register=await readOpeningRegister(shop,pending.id)
        if(register){setEditor({kind:'open',register,pending});return}
        setRetryable(false)
      }else if(canRetry){
        setRecoveryMessage('La apertura sigue sin confirmar. Puedes volver a verificar o reintentar la misma solicitud.')
        return
      }
      setRecoveryMessage('La apertura sigue sin confirmar. Esta solicitud no puede reintentarse ahora. Puedes verificar de nuevo o dejar de esperar.')
    }catch(error){setRecoveryMessage(error instanceof Error?error.message:'No se pudo verificar la apertura.')}
    finally{recoveryLock.current=false;setRecovering(false)}
  }

  async function stopWaiting(){
    if(!pending||recoveryLock.current)return
    recoveryLock.current=true
    setRecovering(true)
    try{
      if(!await ask({title:'Dejar de esperar la apertura',
        message:'El resultado seguirá sin confirmar. Si la solicitud llegó al servidor, el turno seguirá registrado. Cualquier apertura nueva usará otro identificador.',
        action:'Dejar de esperar',tone:'advance'}))return
      updatePending()
      refresh()
      success('Puedes abrir otra caja autorizada. El resultado de la solicitud anterior sigue sin confirmar.')
    }finally{recoveryLock.current=false;setRecovering(false)}
  }

  function navigate(next:CashTab){
    setSection(next);setFilters(blankCashFilters);setPage(0);setActionError('')
  }
  function setFilter<K extends keyof CashFilters>(key:K,value:CashFilters[K]){
    setFilters(old=>({...old,[key]:value}));setPage(0)
  }
  function refresh(){setVersion(previous=>previous+1)}
  async function toggle(register:Register){
    if(busyLock.current)return
    busyLock.current=true;setBusy(true);setActionError('')
    const label=register.active?'Desactivar':'Activar'
    try{
      if(!await ask({title:label+' caja',message:'¿'+label+' «'+register.name+'»?',action:label,danger:register.active}))return
      await cashAction(shop,'toggle',register.id,{active:!register.active,revision:register.revision})
      refresh();success('Estado de caja actualizado.')
    }catch(error){setActionError(error instanceof Error?error.message:'No se pudo cambiar el estado de la caja.')}
    finally{busyLock.current=false;setBusy(false)}
  }
  function openShift(register:Register){
    navigate('shifts')
    setFilters({...blankCashFilters,register:registerCode(register.number)})
  }

  return <section className="cash-page stack" aria-label="Caja">
    <header className="panel management-page cash-heading">
      <div><span className="management-icon"><Wallet size={22}/></span><div><h2>Caja</h2><p className="muted">Administra las cajas y los turnos de trabajo de tu lavandería.</p></div></div>
      <div className="cash-header-actions">
      <button type="button" className="secondary" onClick={refresh} disabled={!current&&!invalidRange&&section!=='movements'&&section!=='counts'&&section!=='closures'&&section!=='reconciliation'}><RefreshCw size={16}/> Actualizar</button>
      {role==='owner'&&<button className="primary" data-action="create" disabled={!branches.some(b=>b.active)||busy||loaded?.data?.currency_supported===false} onClick={()=>setEditor({kind:'save'})}><Plus size={17}/> Nueva caja</button>}
      </div>
    </header>
    <nav className="panel cash-tabs" aria-label="Secciones de caja">{sections.map(({id,label,icon:Icon})=>
      <button type="button" className="order-pill" aria-pressed={section===id} key={id} onClick={()=>navigate(id)}><Icon size={16}/>{label}</button>)}</nav>
    {loaded?.data?.currency_supported===false&&role==='owner'&&<p className="management-alert cash-message" role="status">
      Caja no admite nuevas cajas en {laundry.currency}. Los turnos de esa moneda que siguen abiertos requieren un cierre supervisado.
    </p>}
    {pending&&<section className="panel cash-recovery" aria-label="Apertura pendiente de verificar">
      <div><strong>Apertura pendiente de verificar</strong><p className="muted" role="status">{recoveryMessage||(pending.fingerprint?'Consulta el resultado antes de iniciar otra apertura.':'Puedes verificar esta solicitud anterior o dejar de esperar.')}</p></div>
      <button type="button" className="secondary" disabled={recovering} onClick={()=>void recover(false)}>Verificar apertura</button>
      <button type="button" className="secondary" disabled={recovering||!pending.fingerprint||retryable===false} onClick={()=>void recover(true)}>Reintentar apertura</button>
      <button type="button" className="secondary" disabled={recovering} onClick={()=>void stopWaiting()}>Dejar de esperar</button>
    </section>}
    {section==='reconciliation'?<CashReconciliation key={shop+':'+branch} shop={shop} branch={branch} branches={branches}
      changeBranch={setBranch} version={version}/>:section==='counts'||section==='closures'?<CashClosures key={section+':'+branch} shop={shop} actor={actor} branch={branch} branches={branches}
      chooseBranch={setBranch} section={section} version={version} refresh={refresh}/>:section==='movements'?<>
      {branches.length>1&&<div className="panel management-page cash-filters"><label>Sucursal
        <ManagementSelect value={branch} onChange={event=>setBranch(event.target.value)}>
          <option value="">Todas las sucursales</option>{branches.map(row=><option key={row.id} value={row.id}>{row.name}</option>)}
        </ManagementSelect></label></div>}
      <CashMovements key={(branch||'all')+':'+version} shop={shop} actor={actor} branch={branch||undefined} role={role}/>
    </>:<>
    {data?.metrics&&<dl className="cash-metrics">
      <Metric icon={LayoutGrid} label="Cajas registradas" value={data.metrics.registered}/>
      <Metric icon={Power} label="Cajas activas" hint="Estado administrativo" value={data.metrics.active}/>
      <Metric icon={CircleCheck} label="Cajas disponibles" hint="Sucursales activas" value={data.metrics.available}/>
      <Metric icon={Clock3} label="Turnos abiertos" value={data.metrics.opened}/>
      <Metric icon={Banknote} label="Fondos iniciales" value={data.metrics.funds.map(row=>money(row.amount,row.currency)).join(' · ')||money(0,laundry.currency)} hint="Fondos de turnos abiertos"/>
    </dl>}
    <section className="panel management-page cash-results">
      <header><h3>{section==='summary'?'Estado de las cajas':sections.find(row=>row.id===section)?.label}</h3>
        {data&&<small className="muted">{data.total} {data.total===1?'registro':'registros'}</small>}</header>
      <div className="cash-filters">
        {branches.length>1&&<label>Sucursal<ManagementSelect value={branch} onChange={e=>{setBranch(e.target.value);setPage(0)}}>
          <option value="">Todas las sucursales</option>{branches.map(row=><option key={row.id} value={row.id}>{row.name}</option>)}
        </ManagementSelect></label>}
        <label className="cash-search">Buscar<span><Search size={16}/><input type="search" value={filters.search} maxLength={100}
          placeholder={displaysRegisters?'Nombre o código de caja':'Número de turno o responsable'} onChange={e=>setFilter('search',e.target.value)}/></span></label>
        {section!=='shifts'&&<label>Estado<ManagementSelect value={filters.state} onChange={e=>setFilter('state',e.target.value)}>
          <option value="">Todos los estados</option><option value="open">{states.open}</option>
          {displaysRegisters?<><option value="available">{states.available}</option><option value="inactive">{states.inactive}</option></>:
            <option value="finished">{states.finished}</option>}
        </ManagementSelect></label>}
        {!displaysRegisters&&<>
          <label>Caja<input type="search" value={filters.register} maxLength={100} placeholder="Nombre o código" onChange={e=>setFilter('register',e.target.value)}/></label>
          <label>Responsable<input type="search" value={filters.responsible} maxLength={100} placeholder="Nombre" onChange={e=>setFilter('responsible',e.target.value)}/></label>
        </>}
        {section==='history'&&<>
          <label>Apertura desde<input type="date" value={filters.from} onChange={e=>setFilter('from',e.target.value)}/></label>
          <label>Apertura hasta<input type="date" value={filters.to} onChange={e=>setFilter('to',e.target.value)}/></label>
        </>}
        {Object.values(filters).some(Boolean)&&<button type="button" className="secondary" onClick={()=>{setFilters(blankCashFilters);setPage(0)}}>Limpiar filtros</button>}
      </div>
      {invalidRange&&<p className="management-alert cash-message" role="alert">La fecha final debe ser igual o posterior a la inicial.</p>}
      {current?.error&&<p className="management-alert cash-message" role="alert">{current.error} <button className="secondary" onClick={refresh}>Reintentar</button></p>}
      {actionError&&<p className="management-alert cash-message" role="alert">{actionError}</p>}
      {!invalidRange&&!current&&<Skeleton kind="metrics">Consultando cajas y turnos…</Skeleton>}
      {data?.total===0&&<p className="cash-message muted">{displaysRegisters?'No hay cajas para mostrar con estos filtros.':section==='shifts'?'No hay turnos abiertos para mostrar.':'No hay turnos que coincidan con estos filtros.'}</p>}
      {displaysRegisters&&!!data?.registers.length&&<div className="cash-card-grid">{data.registers.map(register=>
        <article className="cash-card" key={register.id}>
          <header><div><small className="cash-code">{registerCode(register.number)}</small><h4>{register.name}</h4></div>
            <span className="cash-state" data-state={register.closing?'supervision':register.state}>{register.closing?'Cierre pendiente':states[register.state]}</span></header>
          <p className="muted cash-inline"><Building2 size={14}/> {register.branch_name} · {register.currency}</p>
          {register.description&&<p className="muted">{register.description}</p>}
          {section==='registers'&&<details className="cash-meta"><summary>Información de la caja</summary>
            <p>Creada · {dateTime.format(new Date(register.created_at))}</p><p>Actualizada · {dateTime.format(new Date(register.updated_at))}</p></details>}
          <footer>
            {register.open_shift&&<button className="secondary" onClick={()=>openShift(register)}><Clock3 size={15}/> Ver turno</button>}
            {register.currency_supported===false&&<p className="muted">Moneda histórica · apertura no disponible</p>}
            {register.state==='available'&&register.currency_supported!==false&&role!=='manager'&&<button className="primary" data-action="advance" disabled={!!pending} onClick={()=>setEditor({kind:'open',register})}><Plus size={15}/> Abrir turno</button>}
            {role==='owner'&&section==='registers'&&<>
              <button className="secondary" data-action="edit" onClick={()=>setEditor({kind:'save',register})}><Pencil size={14}/> Editar</button>
              <button className="secondary" onClick={()=>setEditor({kind:'assign',register})}><UsersRound size={15}/> Responsables</button>
              <button className="secondary" data-action={register.active?'delete':'advance'} disabled={busy||!!register.open_shift||!register.active&&!register.branch_active}
                title={register.open_shift?'Finaliza el turno abierto para desactivar la caja':undefined} onClick={()=>void toggle(register)}><Power size={14}/> {register.active?'Desactivar':'Activar'}</button>
            </>}
          </footer>
        </article>)}</div>}
      {!displaysRegisters&&!!data?.shifts.length&&<div className="cash-shift-list">{data.shifts.map(shift=><ShiftRow shift={shift} key={shift.id}
        finish={()=>setEditor({kind:'finish',shift})}/>)}</div>}
      {!!data&&data.total>pageSize&&<footer className="cash-pages">
        <button className="secondary" disabled={page===0} aria-label="Página anterior" onClick={()=>setPage(page-1)}><ArrowLeft size={16}/></button>
        <span>Página {page+1} de {Math.ceil(data.total/pageSize)}</span>
        <button className="secondary" disabled={(page+1)*pageSize>=data.total} aria-label="Página siguiente" onClick={()=>setPage(page+1)}><ArrowRight size={16}/></button>
      </footer>}
    </section>
    </>}
    {editor&&<CashEditor shop={shop} actor={actor} currency={laundry.currency} role={role} branches={branches} selectedBranch={branch} edit={editor}
      onPending={updatePending} close={()=>setEditor(undefined)} saved={receipt=>{
        setEditor(undefined)
        if(receipt)openingConfirmed(receipt)
        else{refresh();success(editSuccess[editor.kind])}
      }}/>}
    {confirmation}
  </section>
}
function Metric({icon:Icon,label,value,hint}:{icon:typeof Wallet;label:string;value:number|string;hint?:string}){
  return <div className="panel cash-metric"><span className="management-icon" aria-hidden="true"><Icon size={17}/></span><div>
    <dt>{label}</dt><dd>{value}{hint&&<small className="muted">{hint}</small>}</dd></div></div>
}
function ShiftRow({shift,finish}:{shift:Shift;finish:()=>void}){
  return <article className="cash-card cash-shift">
    <header><div><small className="cash-code">{shiftCode(shift.number)}</small><h4>{shift.register_name} · {shift.responsible_name}</h4>
      <p className="muted">{shift.branch_name} · {dateTime.format(new Date(shift.opened_at))}</p></div>
      <span className="cash-state" data-state={shift.closing?'supervision':shift.status}>{shift.definitive?'Cierre definitivo':shift.closing?'Cierre pendiente':states[shift.status]}</span></header>
    {shift.needs_supervision&&<span className="cash-state" data-state="supervision">Requiere supervisión</span>}
    <strong>{money(shift.opening_fund,shift.currency)} <small className="muted">Fondo inicial</small></strong>
    <details className="cash-meta"><summary>Detalle del turno</summary><p>Responsable · {shift.responsible_name}</p>
      <p>Apertura registrada por · {shift.opened_by_name}</p>
      {shift.legacy_names&&<p className="muted">Registro anterior. Se muestran los nombres actuales de la caja y la sucursal.</p>}
      {shift.notes&&<p>Observaciones · {shift.notes}</p>}
      {shift.finished_at&&<p>Finalización provisional · {dateTime.format(new Date(shift.finished_at))} · {shift.finished_by_name}</p>}
      {shift.finish_reason&&<p>Motivo · {shift.finish_reason}</p>}
    </details>
    {shift.can_finish&&<footer><button className="secondary" data-action="advance" onClick={finish}>Finalizar provisionalmente</button></footer>}
  </article>
}
