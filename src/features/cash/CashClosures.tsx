import {Skeleton} from '../../components/Loading'
import {useEffect,useState} from 'react'
import {ArrowLeft,ArrowRight,ClipboardCheck,FileLock2} from 'lucide-react'
import {ManagementSelect} from '../../components/ManagementForm'
import {useConfirmation} from '../../components/useConfirmation'
import {useActionSuccess} from '../../components/ActionFeedback'
import {CashRejectedError,dateTime,shiftCode,type CashBranch} from './cashApi'
import {cashRequestFingerprint,resolveCashRequest} from './cashRequest'
import {blankClosureFilters,clearClosingJournal,closingJournalKey,closureMoney,closureNumber,closurePageSize,countNumber,pendingFinancialOperations,
  readClosingJournal,readClosures,sendClosure,storeClosingJournal,type ClosureFilters,type ClosureOperation,type ClosureSection,type HistoryRow} from './cashClosureApi'
import {CashClosureForm,CountTotals,countResult} from './CashClosureForm'
import {CashClosureDocument} from './CashClosureDocument'

const recoveryLabel={confirmed:'Solicitud confirmada. El historial está actualizado.',rejected:'Solicitud descartada o rechazada.',unknown:'El resultado sigue pendiente. Reintenta con los mismos datos o descarta el envío.'}
const succeeded={control:'Arqueo de control confirmado.',request:'Cierre solicitado. El turno está bloqueado para movimientos.',
  final:'Arqueo final confirmado.',cancel:'Solicitud cancelada. El turno vuelve a estar operativo.',confirm:'Turno cerrado definitivamente.',review:'Diferencia de arqueo aprobada.'}

export function CashClosures({shop,actor,branch,branches,chooseBranch,section,version,refresh}:{
  shop:string;actor:string;branch:string;branches:CashBranch[];chooseBranch:(value:string)=>void;
  section:ClosureSection;version:number;refresh:()=>void
}){
  const storage=closingJournalKey(shop,actor)
  const [pending,setPending]=useState(()=>readClosingJournal(storage))
  const [filters,setFilters]=useState<ClosureFilters>(blankClosureFilters)
  const [page,setPage]=useState(0)
  const [selected,select]=useState('')
  const [history,setHistory]=useState<HistoryRow>()
  const [detailError,setDetailError]=useState('')
  const [recovery,setRecovery]=useState('')
  const [checking,setChecking]=useState(false)
  const [loaded,setLoaded]=useState<{key:string;data?:Awaited<ReturnType<typeof readClosures>>;error?:string}>()
  const [external,setExternal]=useState(()=>pendingFinancialOperations(shop,actor,branch))
  const notify=useActionSuccess()
  const {ask,confirmation}=useConfirmation()
  const key=JSON.stringify([shop,branch,section,filters,page,version])
  const current=loaded?.key===key?loaded:undefined
  const data=current?.data
  const invalid=!!filters.from&&!!filters.to&&filters.from>filters.to
  const turn=data?.turns.find(item=>item.id===selected)??data?.turns[0]

  useEffect(()=>{
    if(invalid)return
    let active=true
    const timer=setTimeout(()=>{
      void readClosures(shop,branch,section,filters,page).then(result=>{
        if(!active)return
        if(!result.rows.length&&page>0)setPage(page-1)
        else setLoaded({key,data:result})
      }).catch((error:Error)=>{if(active)setLoaded({key,error:error.message})})
    },150)
    return ()=>{active=false;clearTimeout(timer)}
  },[shop,branch,section,filters,page,invalid,key])

  useEffect(()=>{
    const sync=()=>{setPending(readClosingJournal(storage));setExternal(pendingFinancialOperations(shop,actor,branch))}
    sync()
    window.addEventListener('storage',sync)
    window.addEventListener('focus',sync)
    return ()=>{window.removeEventListener('storage',sync);window.removeEventListener('focus',sync)}
  },[storage,shop,actor,branch])

  function filter(field:keyof ClosureFilters,value:string){
    setFilters(old=>({...old,[field]:value}));setPage(0)
  }

  async function submit(operation:ClosureOperation,body:object,historyTurn?:string){
    const target=historyTurn??turn?.id
    if(!target)return
    const payload={...body,close:historyTurn?null:turn?.close}
    const fingerprint=await cashRequestFingerprint({turn:target,operation,payload})
    const existing=readClosingJournal(storage)
    if(existing&&existing.fingerprint!==fingerprint)throw Error('Verifica o descarta la solicitud pendiente antes de cambiar sus datos.')
    const attempt=existing??{key:crypto.randomUUID(),fingerprint}
    storeClosingJournal(storage,attempt)
    setPending(attempt);setRecovery('')
    try{
      await sendClosure(shop,target,operation,{...payload,key:attempt.key})
      clearClosingJournal(storage,attempt.key);setPending(undefined);refresh()
      notify(succeeded[operation])
    }catch(error){
      if(error instanceof CashRejectedError){
        clearClosingJournal(storage,attempt.key);setPending(undefined)
      }
      throw error
    }
  }

  async function verify(stop=false){
    if(!pending||checking)return
    if(stop&&!await ask({title:'Descartar envío pendiente',message:'Se verificará primero el resultado. Si la operación todavía no empezó, la solicitud se rechazará en el servidor.',action:'Descartar envío',danger:true}))return
    setChecking(true);setRecovery('')
    try{
      const result=await resolveCashRequest(shop,'closure',pending.key,stop)
      if(result.status!=='unknown'){clearClosingJournal(storage,pending.key);setPending(undefined);refresh()}
      setRecovery(recoveryLabel[result.status])
    }catch(error){setRecovery((error as Error).message)}
    finally{setChecking(false)}
  }

  async function openDetails(row:HistoryRow){
    setDetailError('')
    try{
      const result=await readClosures(shop,branch,section,blankClosureFilters,0,row.id)
      if(!result.rows[0])throw Error('Este documento ya no está disponible para tu cuenta.')
      setHistory(result.rows[0])
    }catch(error){setDetailError((error as Error).message)}
  }

  const Icon=section==='counts'?ClipboardCheck:FileLock2
  return <>
    {(pending||recovery)&&<section className="panel cash-recovery" aria-label="Recuperación de arqueos y cierres">
      <div><strong>{pending?'Solicitud de Caja pendiente':'Verificación de Caja'}</strong>
        <p role="status" className="muted">{recovery||'Consulta el resultado guardado antes de iniciar otra operación.'}</p></div>
      {pending&&<><button className="secondary" disabled={checking} onClick={()=>void verify()}>Verificar solicitud</button>
        <button className="secondary" disabled={checking} onClick={()=>void verify(true)}>Descartar envío</button></>}
    </section>}
    {!!external.length&&<div className="management-alert cash-close-notice" role="status">
      Solicitudes guardadas en este navegador: {external.join(', ')}. Consulta su resultado en el módulo correspondiente.
    </div>}
    <section className="panel management-page cash-results cash-close-workspace" aria-label={section==='counts'?'Arqueos':'Cierres'}>
      <header><Icon size={19} aria-hidden="true"/><h3>{section==='counts'?'Arqueo de control':'Cierre de turno'}</h3></header>
      <div className="cash-filters">
        {branches.length>1&&<label>Sucursal<ManagementSelect value={branch} onChange={event=>{chooseBranch(event.target.value);select('');setPage(0)}}>
          <option value="">Todas las sucursales</option>{branches.map(item=><option value={item.id} key={item.id}>{item.name}</option>)}
        </ManagementSelect></label>}
        <label>Caja y turno<ManagementSelect value={turn?.id??''} disabled={!data?.turns.length} onChange={event=>select(event.target.value)}>
          {!data?.turns.length&&<option value="">Sin turnos disponibles</option>}
          {data?.turns.map(item=><option key={item.id} value={item.id}>{item.register} · {shiftCode(item.number)} · {item.branch}</option>)}
        </ManagementSelect></label>
      </div>
      {turn&&<div className="cash-close-body">
        <div className="cash-close-turn"><div><strong>{turn.register} · {shiftCode(turn.number)}</strong>
          <p className="muted">{turn.branch} · {turn.responsible} · {turn.currency}</p></div>
          <span className="cash-state" data-state={turn.close?'supervision':'open'}>{turn.close?'Cierre pendiente':'Turno operativo'}</span>
        </div>
        {section==='closures'&&!turn.close&&<p className="muted">El aviso de recuperación solo revisa este navegador. Verifica cualquier envío pendiente desde el dispositivo donde se inició.</p>}
        <CashClosureForm key={section+turn.id+(turn.close??'')+(turn.count?'counted':'')} turn={turn} section={section}
          supervisor={!!data?.supervisor} submit={submit}/>
      </div>}
      {data&&!turn&&<p className="muted cash-message">Actualmente no hay turnos abiertos en la selección.</p>}
    </section>
    <section className="panel management-page cash-results cash-close-history-panel" aria-label="Historial de Caja">
      <header><Icon size={18} aria-hidden="true"/><h3>{section==='counts'?'Historial de arqueos':'Cierres definitivos'}</h3></header>
      <div className="cash-filters">
        <label>Desde<input aria-invalid={invalid} type="date" value={filters.from} max={filters.to||undefined} onChange={e=>filter('from',e.target.value)}/></label>
        <label>Hasta<input aria-invalid={invalid} type="date" value={filters.to} min={filters.from||undefined} onChange={e=>filter('to',e.target.value)}/></label>
        <label>Caja<input value={filters.register} maxLength={80} placeholder="Nombre de la caja" onChange={e=>filter('register',e.target.value)}/></label>
        <label>Responsable<input value={filters.responsible} maxLength={150} placeholder="Nombre del responsable" onChange={e=>filter('responsible',e.target.value)}/></label>
        <label>Resultado<ManagementSelect value={filters.result} onChange={e=>filter('result',e.target.value)}>
          <option value="">Todos</option><option value="balanced">Cuadrado</option><option value="surplus">Sobrante</option><option value="shortage">Faltante</option>
        </ManagementSelect></label>
        <button className="secondary" onClick={()=>{setFilters(blankClosureFilters);setPage(0)}}>Limpiar filtros</button>
      </div>
      {invalid&&<p role="alert" className="management-alert cash-message">La fecha final debe ser igual o posterior a la inicial.</p>}
      {(current?.error||detailError)&&<p role="alert" className="management-alert cash-message">{current?.error||detailError}</p>}
      {!invalid&&!current&&<Skeleton kind="list">Consultando Caja…</Skeleton>}
      {data?.rows.length===0&&<p className="muted cash-message">No hay registros para los filtros seleccionados.</p>}
      {!!data?.rows.length&&<div className="cash-shift-list">{data.rows.slice(0,closurePageSize).map(row=>
        <article key={row.id} className="cash-card cash-close-history">
          <div><strong>{section==='counts'?countNumber(row.detail.number):closureNumber(row.detail.number)}</strong>
            <p className="muted">{row.register} · {shiftCode(row.shift_number)} · {row.branch}</p>
            <p className="muted">{row.responsible_name} · {dateTime.format(new Date(row.occurred_at))}</p></div>
          <span className="cash-close-result" data-result={Math.sign(row.difference)}>{countResult(row.difference)} · {closureMoney(row.difference,row.currency)}</span>
          <button className="secondary" onClick={()=>void openDetails(row)}>{section==='counts'?'Ver arqueo':'Ver comprobante'}</button>
        </article>)}</div>}
      {(page>0||(data?.rows.length??0)>closurePageSize)&&<nav className="cash-pages" aria-label="Páginas de historial">
        <button className="secondary" disabled={!page} onClick={()=>setPage(page-1)}><ArrowLeft size={15}/> Anterior</button>
        <span>Página {page+1}</span><button className="secondary" disabled={(data?.rows.length??0)<=closurePageSize} onClick={()=>setPage(page+1)}>Siguiente <ArrowRight size={15}/></button>
      </nav>}
    </section>
    {history?.detail.snapshot?<CashClosureDocument row={history} close={()=>setHistory(undefined)}/>:history&&
      <CashClosureDocument row={history} close={()=>setHistory(undefined)} review={data?.supervisor&&history.difference!==0&&
        !history.detail.request_id&&!history.detail.review&&history.detail.shift_id?async reason=>{
          await submit('review',{count:history.id,reason},history.detail.shift_id)
          await openDetails(history)
        }:undefined}>
        <CountTotals expected={history.detail.expected??0} counted={history.detail.counted??0} difference={history.difference} currency={history.currency}/>
      </CashClosureDocument>}
    {confirmation}
  </>
}
