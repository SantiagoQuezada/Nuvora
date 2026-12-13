import {useEffect,useRef,useState} from 'react'
import {ArrowDownLeft,ArrowLeft,ArrowRight,ArrowUpRight,RotateCcw,Search,Wallet,X} from 'lucide-react'
import {FieldError,ManagementForm,ManagementSelect} from '../../components/ManagementForm'
import {useActionSuccess} from '../../components/ActionFeedback'
import {client,money} from '../../lib/supabase'
import type {Role} from '../../lib/models'
import type {CashTurn,TurnOptions} from '../billing/PaymentTurn'
import {dateTime,shiftCode} from './cashApi'

const labels={collection:'Cobro',advance:'Anticipo',refund:'Devolución',manual_in:'Entrada manual',
  manual_out:'Retiro manual',compensation:'Compensación',void:'Corrección de cobro'} as const
type Kind=keyof typeof labels
type Row={id:string;number:number;shift_id:string;turn_number:number;branch_id:string;register:string;branch:string;
  kind:Kind;direction:number;amount:number;currency:string;method_code:string;physical_cash:boolean;reason:string;
  reference:string|null;recorded_by_name:string;authorized_by_name?:string;occurred_at:string;payment_number:string|null;receipt_number:string|null;historical_origin:boolean;
  compensates:number|null;compensated:boolean;can_compensate:boolean}
type Summary={id:string;currency:string;opening_fund:number;expected:number;gross:number;net:number;entries:number;
  withdrawals:number;refunded:number;adjustments:number;methods:{method:string;incoming:number|null;outgoing:number|null}[]}
type Feed=TurnOptions&{total:number;rows:Row[];summary:Summary|null;history_turns:Pick<CashTurn,'id'|'number'|'register'>[];methods:{code:string;name:string}[]}
type Edit={kind:'manual_in'|'manual_out';turn:CashTurn}|{kind:'compensation';turn:CashTurn;row:Row}
const empty={shift:'',register:'',kind:'',method:'',from:'',to:''}
const size=12
type PendingMovement={key:string;fingerprint:string;shift:string;kind:Edit['kind'];compensates?:string}
function cachedPending(key:string):PendingMovement|undefined{
  try{return JSON.parse(sessionStorage.getItem(key)??'null')??undefined}catch{return undefined}
}
async function movementFingerprint(data:object){
  const digest=await crypto.subtle.digest('SHA-256',new TextEncoder().encode(JSON.stringify(data)))
  return Array.from(new Uint8Array(digest),value=>value.toString(16).padStart(2,'0')).join('')
}

export function CashMovements({shop,actor,branch,role}:{shop:string;actor:string;branch?:string;role:Role}){
  const [filters,setFilters]=useState(empty)
  const [page,setPage]=useState(0)
  const [version,setVersion]=useState(0)
  const [loaded,setLoaded]=useState<{key:string;feed?:Feed;error?:string}>()
  const [editor,setEditor]=useState<Edit>()
  const success=useActionSuccess()
  const recoveryKey='nuvora.cash.movement:'+shop+':'+actor
  const [pendingMovement,setPendingMovement]=useState(()=>cachedPending(recoveryKey))
  const [checking,setChecking]=useState(false)
  const [recoveryMessage,setRecoveryMessage]=useState('')
  const checkingLock=useRef(false)
  const key=JSON.stringify([shop,branch,filters,page,version])
  const current=loaded?.key===key?loaded:undefined
  const feed=current?.feed
  const invalidDates=filters.from&&filters.to&&filters.from>filters.to
  const canManage=role==='owner'||role==='manager'
  const turn=feed?.turns.find(row=>row.id===filters.shift)??(feed?.turns.length===1?feed.turns[0]:undefined)

  useEffect(()=>{
    if(invalidDates)return
    let current=true
    const timer=setTimeout(()=>{
      void client().rpc('cash_movements_read',{shop,branch_key:branch??null,
        filters:{...filters,shift:filters.shift||null,from:filters.from||null,to:filters.to||null,offset:page*size}})
        .then(({data,error})=>{
          if(!current)return
          if(error)setLoaded({key,error:error.code==='P0001'?error.message:'No se pudieron cargar los movimientos.'})
          else setLoaded({key,feed:data as Feed})
        })
    },150)
    return ()=>{current=false;clearTimeout(timer)}
  },[shop,branch,filters,page,key,invalidDates])
  function filter(field:keyof typeof empty,value:string){setPage(0);setFilters(old=>({...old,[field]:value}))}
  const methodName=(code:string)=>feed?.methods?.find(row=>row.code===code)?.name??code
  function remember(next?:PendingMovement){
    setPendingMovement(next)
    try{
      if(next)sessionStorage.setItem(recoveryKey,JSON.stringify(next))
      else sessionStorage.removeItem(recoveryKey)
    }catch{/* The pending operation remains available in this component. */}
  }
  async function recover(retry:boolean){
    if(!pendingMovement||checkingLock.current)return
    checkingLock.current=true
    setChecking(true)
    setRecoveryMessage('')
    try{
      const lookup=await client().rpc('cash_movements_read',{shop,branch_key:null,filters:{request:pendingMovement.key}})
      if(lookup.error)throw Error('No se pudo comprobar el movimiento pendiente.')
      if(lookup.data?.status==='confirmed'){
        remember();setVersion(n=>n+1);success('Movimiento confirmado.');return
      }
      if(retry){
        const data=await client().rpc('cash_movements_read',{shop,branch_key:null,
          filters:pendingMovement.compensates?{movement:pendingMovement.compensates}:{}})
        if(data.error)throw Error('No se pudo comprobar el turno original.')
        const target=(data.data as Feed).turns.find(row=>row.id===pendingMovement.shift)
        if(target&&pendingMovement.kind!=='compensation'){setEditor({kind:pendingMovement.kind,turn:target});return}
        const original=(data.data as Feed).rows.find(row=>row.id===pendingMovement.compensates)
        if(target&&original){setEditor({kind:'compensation',turn:target,row:original});return}
      }
      setRecoveryMessage('El resultado sigue sin confirmar. Verifica el movimiento o reintenta en el turno original.')
    }catch(error){setRecoveryMessage(error instanceof Error?error.message:'El resultado sigue sin confirmar.')}
    finally{checkingLock.current=false;setChecking(false)}
  }
  function compensate(row:Row){
    const target=feed?.turns.find(turn=>turn.id===row.shift_id)
    if(target)setEditor({kind:'compensation',turn:target,row})
  }

  return <section className="panel management-page cash-results" aria-label="Movimientos de caja">
    <header><span className="management-icon"><Wallet size={20}/></span><div><h3>Movimientos de caja</h3>
      {turn&&<p className="muted">{turn.register} · {shiftCode(turn.number)} · {turn.branch}</p>}</div></header>
    <div className="cash-filters">
      <label>Turno<ManagementSelect value={filters.shift} onChange={event=>filter('shift',event.target.value)}>
        <option value="">Todos los turnos</option>
        {feed?.history_turns?.map(item=><option key={item.id} value={item.id}>{shiftCode(item.number)} · {item.register}</option>)}
      </ManagementSelect></label>
      <label className="cash-search">Caja<span><Search size={15}/><input type="search" maxLength={100} value={filters.register}
        placeholder="Nombre de caja" onChange={event=>filter('register',event.target.value)}/></span></label>
      <label>Tipo<ManagementSelect value={filters.kind} onChange={event=>filter('kind',event.target.value)}>
        <option value="">Todos</option>{Object.entries(labels).map(([id,name])=><option key={id} value={id}>{name}</option>)}
      </ManagementSelect></label>
      <label>Método<ManagementSelect value={filters.method} onChange={event=>filter('method',event.target.value)}>
        <option value="">Todos</option>{feed?.methods?.map(item=><option key={item.code} value={item.code}>{item.name}</option>)}
      </ManagementSelect></label>
      <label>Desde<input type="date" value={filters.from} onChange={event=>filter('from',event.target.value)}/></label>
      <label>Hasta<input type="date" value={filters.to} onChange={event=>filter('to',event.target.value)}/></label>
    </div>
    {pendingMovement&&<div className="cash-movement-actions" role="status">
      <strong>Movimiento pendiente de confirmar</strong>
      <button className="secondary" disabled={checking} onClick={()=>void recover(false)}>Verificar movimiento</button>
      <button className="secondary" disabled={checking} onClick={()=>void recover(true)}>Reintentar movimiento</button>
      {recoveryMessage&&<p className="muted">{recoveryMessage}</p>}
    </div>}
    {feed?.summary&&<MovementSummary data={feed.summary} methodName={methodName}/>}
    {canManage&&feed?.enabled&&<div className="cash-movement-actions">
      <button className="primary" data-action="create" disabled={!turn||!!pendingMovement} onClick={()=>turn&&setEditor({kind:'manual_in',turn})}><ArrowDownLeft size={16}/> Entrada de efectivo</button>
      <button className="secondary" data-action="delete" disabled={!turn||!!pendingMovement} onClick={()=>turn&&setEditor({kind:'manual_out',turn})}><ArrowUpRight size={16}/> Retiro de efectivo</button>
      {!turn&&<small className="muted">Selecciona un turno activo para registrar movimientos manuales.</small>}
    </div>}
    {invalidDates&&<p className="management-alert cash-message" role="alert">La fecha final debe ser igual o posterior a la inicial.</p>}
    {!invalidDates&&!current&&<p className="cash-message muted" role="status">Consultando movimientos…</p>}
    {current?.error&&<p className="cash-message management-alert" role="alert">{current.error} <button className="secondary" onClick={()=>setVersion(n=>n+1)}>Reintentar</button></p>}
    {feed&&!feed.enabled&&<p className="cash-message muted">El libro de Caja todavía no está habilitado para esta lavandería.</p>}
    {feed?.enabled&&!feed.rows.length&&<p className="cash-message muted">No hay movimientos que coincidan con estos filtros.</p>}
    {!!feed?.rows.length&&<div className="cash-shift-list">
      {feed.rows.map(row=><article key={row.id} className="cash-card">
        <header><div><small className="cash-code">MOV-{row.number}</small><h4>{labels[row.kind]} · {row.register}</h4>
          <p className="muted">{row.branch} · {shiftCode(row.turn_number)} · {dateTime.format(new Date(row.occurred_at))}</p></div>
          <strong>{row.direction===1?'+':'−'} {money(row.amount,row.currency)}</strong></header>
        <p className="muted">{methodName(row.method_code)} · {row.physical_cash?'Efectivo físico':'Medio electrónico u otro'}</p>
        {row.compensated&&<span className="cash-state cash-movement-badge">Compensado</span>}
        <details className="cash-meta"><summary>Detalle y origen</summary>
          <p>{row.reason}</p><p>Registró · {row.recorded_by_name}</p>{row.authorized_by_name&&<p>Autorizó · {row.authorized_by_name}</p>}{row.reference&&<p>Referencia · {row.reference}</p>}
          {row.payment_number&&<p>Cobro original · {row.payment_number}</p>}
          {row.receipt_number&&<p>Recibo de devolución · {row.receipt_number}</p>}
          {row.historical_origin&&<p>Cobro original anterior a la integración de Caja.</p>}
          {row.compensates&&<p>Compensa · MOV-{row.compensates}</p>}
        </details>
        {row.can_compensate&&<footer><button className="secondary" disabled={!!pendingMovement} onClick={()=>compensate(row)}><RotateCcw size={14}/> Compensar</button></footer>}
      </article>)}
    </div>}
    {feed&&feed.total>size&&<footer className="cash-pages"><button className="secondary" aria-label="Página anterior" disabled={!page}
      onClick={()=>setPage(page-1)}><ArrowLeft size={16}/></button><span>Página {page+1} de {Math.ceil(feed.total/size)}</span>
      <button className="secondary" aria-label="Página siguiente" disabled={(page+1)*size>=feed.total} onClick={()=>setPage(page+1)}><ArrowRight size={16}/></button></footer>}
    {editor&&<MovementEditor shop={shop} edit={editor} recovery={pendingMovement} remember={remember} close={()=>setEditor(undefined)} saved={()=>{
      remember();setEditor(undefined);setVersion(n=>n+1);success('Movimiento confirmado.')
    }}/>}
  </section>
}

function MovementSummary({data,methodName}:{data:Summary;methodName:(code:string)=>string}){
  const values=[['Fondo inicial',data.opening_fund],['Cobros brutos',data.gross],['Cobros netos',data.net],
    ['Entradas adicionales',data.entries],['Retiros manuales',data.withdrawals],['Devoluciones',data.refunded],['Compensaciones de efectivo',data.adjustments]] as const
  return <div className="cash-movement-summary">
    <div className="cash-card"><h4>Efectivo esperado</h4><strong>{money(data.expected,data.currency)}</strong><small className="muted">Saldo calculado del turno</small>
      <dl>{values.map(([label,value])=><div key={label}><dt>{label}</dt><dd>{money(value,data.currency)}</dd></div>)}</dl></div>
    <div className="cash-card"><h4>Movimientos por método</h4>
      {data.methods.length?<dl>{data.methods.map(item=><div key={item.method}><dt>{methodName(item.method)}</dt>
        <dd>{money(item.incoming??0,data.currency)} recibidos · {money(item.outgoing??0,data.currency)} salidas</dd></div>)}</dl>:
        <p className="muted">Aún no hay movimientos en el turno.</p>}</div>
  </div>
}

function billingMoneySignature(amount:string){
  const [whole,decimal='']=amount.split('.')
  return String(BigInt(whole))+'.'+decimal.padEnd(2,'0')
}

function MovementEditor({shop,edit,recovery,remember,close,saved}:{shop:string;edit:Edit;recovery?:PendingMovement;remember:(draft?:PendingMovement)=>void;close:()=>void;saved:()=>void}){
  const dialog=useRef<HTMLDialogElement>(null)
  const request=useRef<PendingMovement|undefined>(recovery)
  const pending=useRef(false)
  const [amount,setAmount]=useState('')
  const outbound=edit.kind==='manual_out'||edit.kind==='compensation'&&edit.row.direction===1
  const amountText=edit.kind==='compensation'?String(edit.row.amount):amount.trim().replace(',','.')
  const read=(form:FormData,name:string)=>String(form.get(name)??'').trim()
  useEffect(()=>{dialog.current?.showModal()},[])
  function dismiss(){if(!pending.current)close()}
  async function save(values:FormData){
    const payload={kind:edit.kind,amount:amountText,reason:read(values,'reason'),reference:read(values,'reference'),
      compensates:edit.kind==='compensation'?edit.row.id:null}
    pending.current=true
    try{
      const fingerprint=await movementFingerprint({shift:edit.turn.id,...payload,
        amount:billingMoneySignature(amountText)})
      if(request.current&&request.current.fingerprint!==fingerprint)throw Error('Vuelve a ingresar los datos originales del movimiento pendiente.')
      request.current??={key:crypto.randomUUID(),fingerprint,shift:edit.turn.id,kind:edit.kind,compensates:payload.compensates??undefined}
      remember(request.current)
      const {error}=await client().rpc('cash_manual_movement',{shop,branch_key:edit.turn.branch_id,shift_key:edit.turn.id,payload:{...payload,key:request.current.key}})
      if(error){
        if(error.code==='P0001'||error.code==='NV005'||error.code==='42501'){
          if(!recovery){request.current=undefined;remember()}
          throw Error(error.code==='42501'?'Tu cuenta ya no tiene permiso para este turno.':error.message)
        }
        throw Error('El resultado sigue sin confirmar. Reintenta este movimiento con los mismos datos.')
      }
      saved()
    }finally{pending.current=false}
  }
  return <dialog ref={dialog} className="order-editor management-dialog cash-editor" aria-label={labels[edit.kind]}
    onCancel={event=>{event.preventDefault();dismiss()}}>
    <header className="management-heading"><span className="management-icon"><Wallet size={19}/></span>
      <div><h2>{labels[edit.kind]}</h2><p>{edit.turn.register} · {shiftCode(edit.turn.number)}</p></div>
      <button type="button" aria-label="Cerrar" onClick={dismiss}><X size={18}/></button></header>
    <ManagementForm validate={data=>{
      const errors:Record<string,string>={}
      if(edit.kind!=='compensation'&&(!/^\d{1,12}(\.\d{1,2})?$/.test(amountText)||Number(amountText)<=0))errors.amount='Indica un importe positivo de hasta dos decimales.'
      if(read(data,'reason').length<3||read(data,'reason').length>500)errors.reason='Escribe un motivo de 3 a 500 caracteres.'
      return errors
    }} save={save} confirm={{title:'Confirmar movimiento',message:
      (outbound?'Salida de ':'Entrada de ')+money(Number(amountText)||0,edit.turn.currency)+' en '+edit.turn.register+' · '+shiftCode(edit.turn.number)+'.',
      action:'Confirmar movimiento',tone:outbound?'delete':'advance'}}>
      {errors=><>
        {recovery&&<p className="muted">Vuelve a ingresar los datos originales para reintentar esta solicitud.</p>}
        {edit.kind==='compensation'?<p>Compensa MOV-{edit.row.number} · {money(edit.row.amount,edit.row.currency)}</p>:
          <label>Importe · {edit.turn.currency}<input name="amount" inputMode="decimal" maxLength={15} value={amount}
            aria-invalid={!!errors.amount} onChange={e=>setAmount(e.target.value)}/><FieldError id="cash-movement-amount" message={errors.amount}/></label>}
        <label>Motivo<textarea name="reason" maxLength={500} aria-invalid={!!errors.reason}/><FieldError id="cash-movement-reason" message={errors.reason}/></label>
        <label>Referencia opcional<input name="reference" maxLength={120}/></label>
        <footer className="cash-form-footer"><button type="button" className="secondary" onClick={dismiss}>Cancelar</button>
          <button className="primary" data-action={outbound?'delete':'advance'}>Revisar movimiento</button></footer>
      </>}
    </ManagementForm>
  </dialog>
}
