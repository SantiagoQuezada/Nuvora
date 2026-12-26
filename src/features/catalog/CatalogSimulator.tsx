import {Skeleton} from '../../components/Loading'
import {useCallback,useEffect,useRef,useState,type FormEvent} from 'react'
import {AlertCircle,Calculator,Plus,Search,X} from 'lucide-react'
import {ManagementSelect} from '../../components/ManagementForm'
import type {Laundry} from '../../lib/models'
import {money} from '../../lib/formatting'
import {CustomerPicker} from '../customers/CustomerPicker'
import {searchWorkspaceCustomers} from '../customers/customerSearchApi'
import type {CatalogService} from './catalogApi'
import {findSimulationServices,loadSimulationOptions,priceSourceLabels,simulate,type Simulation} from './catalogIntegrationApi'

const maxLines=30

type Line={service:CatalogService;quantity:string;key:number}
type Loaded=Awaited<ReturnType<typeof loadSimulationOptions>>
type Result=Exclude<Simulation,{unavailable:unknown}>
const states={applied:'Aplicado',pending:'Autorización pendiente',ineligible:'No elegible',incompatible:'Incompatible',no_balance:'Sin saldo elegible'}

export function CatalogSimulator({laundry}:{laundry:Laundry}){
  const [options,setOptions]=useState<Loaded>()
  const [optionsError,setOptionsError]=useState('')
  const [attempt,setAttempt]=useState(0)
  const [branch,setBranch]=useState('')
  const [customer,setCustomer]=useState('')
  const searchCustomers=useCallback((search:string,signal:AbortSignal)=>searchWorkspaceCustomers(laundry.id,search,signal),[laundry.id])
  const [lines,setLines]=useState<Line[]>([])
  const [search,setSearch]=useState('')
  const [services,setServices]=useState<CatalogService[]>([])
  const [serviceStatus,setServiceStatus]=useState('')
  const [discounts,setDiscounts]=useState<string[]>([])
  const [eligible,setEligible]=useState<Result['eligible']>([])
  const [coupons,setCoupons]=useState('')
  const [result,setResult]=useState<Simulation>()
  const [error,setError]=useState('')
  const [running,setRunning]=useState(false)
  const lock=useRef(false)
  const nextLine=useRef(0)
  useEffect(()=>{
    let active=true
    void loadSimulationOptions(laundry.id).then(value=>{if(active){setOptions(value);setOptionsError('');if(value.branches.length===1)setBranch(value.branches[0].id)}})
      .catch(()=>{if(active)setOptionsError('No se pudieron cargar las sucursales y los clientes.')})
    return ()=>{active=false}
  },[laundry.id,attempt])
  useEffect(()=>{
    if(!search.trim())return
    let active=true
    const task=setTimeout(()=>void findSimulationServices(laundry.id,search).then(({data,count})=>{
      if(active){setServices(data);setServiceStatus(count>data.length?'Afina la búsqueda para ver más servicios.':data.length?'':'No se encontraron servicios.')}
    }).catch(()=>{if(active)setServiceStatus('No se pudieron buscar los servicios. Cambia el término para reintentar.')}),190)
    return ()=>{active=false;clearTimeout(task)}
  },[laundry.id,search])

  function invalidate(contextChanged=false){
    setResult(undefined)
    setError('')
    if(contextChanged){setEligible([]);setDiscounts([])}
  }
  async function submit(event:FormEvent<HTMLFormElement>){
    event.preventDefault()
    if(lock.current)return
    setResult(undefined)
    setError('')
    if(!branch||!customer||!lines.length){setError('Selecciona una sucursal, un cliente y al menos un servicio.');return}
    if(lines.length>maxLines){setError('La simulación admite hasta '+maxLines+' líneas.');return}
    const invalid=lines.find(line=>{
      const precision=line.service.quantity_precision??0
      return !/^\d+(?:[.,]\d+)?$/.test(line.quantity)||Number(line.quantity.replace(',','.'))<0.01
        ||Number(line.quantity.replace(',','.'))>9999||(line.quantity.split(/[.,]/)[1]?.length??0)>precision
    })
    if(invalid){
      setError('Revisa la cantidad de '+invalid.service.name+' según su unidad de medida.')
      document.getElementById('simulation-line-'+invalid.key)?.focus()
      return
    }
    const codes=[...new Set(coupons.split(/[\s,]+/).filter(Boolean).map(code=>code.toUpperCase()))]
    if(codes.length>25||codes.some(code=>!/^[A-Z0-9][A-Z0-9_-]{2,31}$/.test(code))){setError('Revisa los códigos de cupón. Puedes usar hasta 25.');return}
    lock.current=true
    setRunning(true)
    try{
      const estimate=await simulate(laundry.id,branch,customer,lines.map(({service,quantity})=>({service_id:service.id,quantity:Number(quantity.replace(',','.'))})),discounts,codes)
      setResult(estimate)
      if('eligible' in estimate)setEligible(estimate.eligible)
    }catch(reason){setError(reason instanceof Error?reason.message:'No se pudo calcular la estimación.')}
    finally{lock.current=false;setRunning(false)}
  }

  return <section className="catalog-insight stack" aria-label="Simulador comercial">
    <section className="panel management-page catalog-results catalog-simulation">
      <header><span className="management-icon"><Calculator size={20}/></span><div>
        <h3>Simulador comercial</h3><p className="muted">Estima el precio y los beneficios. Las condiciones se vuelven a validar al realizar la operación.</p>
      </div></header>
      {optionsError&&<p className="management-alert" role="alert">{optionsError} <button className="secondary" onClick={()=>setAttempt(n=>n+1)}>Reintentar</button></p>}
      {!options&&!optionsError&&<Skeleton kind="panel">Cargando sucursales y clientes…</Skeleton>}
      {options&&<form className="management-form catalog-insight-content" onSubmit={submit}>
        {error&&<p role="alert" className="management-alert"><AlertCircle size={17}/>{error}</p>}
        <fieldset className="management-fields" disabled={running}>
          <div className="catalog-insight-grid catalog-simulation-fields">
            <label>Sucursal<ManagementSelect required value={branch} onChange={event=>{setBranch(event.target.value);invalidate(true)}}>
              <option value="">Selecciona una sucursal</option>
              {options.branches.map(row=><option key={row.id} value={row.id}>{row.name}</option>)}
            </ManagementSelect></label>
            <CustomerPicker customers={[]} searchCustomers={searchCustomers}
              onSelect={id=>{setCustomer(id);invalidate(true)}}/>
          </div>
          <section className="catalog-simulation-fields">
            <h4>Servicios y cantidades</h4>
            {lines.length>=maxLines&&<p className="muted" role="status">Alcanzaste el límite de {maxLines} líneas.</p>}
            <label className="catalog-search">Buscar un servicio<span><Search size={16}/><input type="search" maxLength={100} value={search}
              placeholder="Nombre o código" onChange={event=>{setSearch(event.target.value);setServices([]);setServiceStatus('Buscando servicios…')}}/></span></label>
            {search.trim()&&<div className="catalog-service-matches">
              {services.map(service=><button key={service.id} type="button" className="secondary catalog-inline-action" disabled={lines.length>=maxLines}
                onClick={()=>{setLines(value=>[...value,{service,quantity:'1',key:++nextLine.current}]);setSearch('');invalidate(true)}}>
                <Plus size={15}/>{service.name}<small className="muted">{service.unit}</small>
              </button>)}
              {serviceStatus&&<p className="muted" role="status">{serviceStatus}</p>}
            </div>}
            {lines.length?<ol className="catalog-insight-list catalog-simulation-lines">{lines.map(line=><li key={line.key}>
              <div><strong>{line.service.name}</strong><small className="muted">{line.service.code} · {line.service.unit}</small></div>
              <label>Cantidad <input id={'simulation-line-'+line.key} type="text" inputMode={line.service.quantity_precision?'decimal':'numeric'} value={line.quantity}
                aria-label={'Cantidad de '+line.service.name} maxLength={8} onChange={event=>{
                  setLines(value=>value.map(item=>item.key===line.key?{...item,quantity:event.target.value}:item));invalidate(true)
                }}/></label>
              <button className="secondary catalog-inline-action" data-action="delete" type="button" aria-label={'Quitar '+line.service.name}
                onClick={()=>{setLines(value=>value.filter(item=>item.key!==line.key));invalidate(true)}}><X size={15}/></button>
            </li>)}</ol>:<p className="muted">Agrega los servicios que quieras cotizar.</p>}
          </section>
          <div className="catalog-insight-grid catalog-simulation-fields">
            <section>
              <h4>Descuentos elegibles</h4>
              {eligible.length?<div className="catalog-choices">{eligible.map(row=><label key={row.id}>
                <input type="checkbox" checked={discounts.includes(row.id)} disabled={!discounts.includes(row.id)&&discounts.length>=25}
                  onChange={event=>{setDiscounts(value=>event.target.checked?[...value,row.id]:value.filter(id=>id!==row.id));invalidate()}}/>
                <span>{row.name}{row.needs_approval&&<small className="muted">Requiere autorización</small>}</span>
              </label>)}</div>:<p className="muted">Calcula una estimación para consultar los descuentos disponibles.</p>}
            </section>
            <label>Códigos de cupón<input value={coupons} maxLength={825} autoComplete="off" spellCheck={false} placeholder="Ej. BIENVENIDA"
              onChange={event=>{setCoupons(event.target.value);invalidate()}}/><small className="muted">Separa varios códigos con comas o espacios.</small></label>
          </div>
          <div className="catalog-context-bar">
            <p className="muted">La simulación no reserva usos ni concede autorizaciones.</p>
            <button className="primary catalog-inline-action" type="submit"><Calculator size={16}/>{running?'Calculando…':'Calcular estimación'}</button>
          </div>
        </fieldset>
      </form>}
    </section>
    {running&&<p className="panel catalog-empty" role="status">Calculando precios y condiciones comerciales…</p>}
    {result&&('unavailable' in result?<section className="panel management-page" role="alert">
      <h3>Servicios no disponibles</h3><ul>{result.unavailable.map((row,index)=><li key={index}>{row.name} · {row.reason}</li>)}</ul>
    </section>:<SimulationResult result={result}/>)}
  </section>
}

function SimulationResult({result}:{result:Result}){
  const {totals,currency}=result
  const pending=result.benefits.some(benefit=>benefit.state==='pending')
  const excluded=result.benefits.some(benefit=>benefit.state==='incompatible'||benefit.state==='ineligible')
    ||result.notices.some(notice=>notice.selection_excluded)
  const format=(value:number)=>money(value,currency)
  return <section className="panel management-page catalog-results catalog-simulation" aria-label="Resultado de la simulación" aria-live="polite">
    <header><span className="management-icon"><Calculator size={19}/></span><div><h3>Estimación comercial</h3>
      <p className="muted">{result.customer} · {result.branch}</p></div></header>
    {(pending||excluded)&&<div className="catalog-insight-content" role="status">
      {pending&&<span className="catalog-status" data-validity="future">Con autorizaciones pendientes</span>}
      {excluded&&<span className="catalog-status" data-validity="future">Con selecciones excluidas</span>}
      <p className="muted">El total estimado excluye los beneficios pendientes y las selecciones no aplicadas que se indican abajo.</p>
    </div>}
    <dl className="catalog-insight-summary catalog-estimate-totals">
      <div><dt>Subtotal</dt><dd>{format(totals.subtotal)}</dd></div>
      <div><dt>Descuentos</dt><dd>{format(totals.discount)}</dd></div>
      <div><dt>Impuestos</dt><dd>{format(totals.tax)}</dd></div>
      <div><dt>Total estimado</dt><dd>{format(totals.total)}</dd></div>
    </dl>
    <div className="catalog-table"><table>
      <thead><tr>{['Servicio','Tarifa efectiva','Importe','Descuento','Impuesto','Total'].map(label=><th scope="col" key={label}>{label}</th>)}</tr></thead>
      <tbody>{result.lines.map(line=><tr key={line.position}>
        <td data-label="Servicio"><strong>{line.name}</strong><small className="muted">{line.quantity} {line.unit}</small></td>
        <td data-label="Tarifa efectiva">{format(line.unit_price)}<small className="muted">{priceSourceLabels[line.source]}{line.list_code&&' · '+line.list_code}</small>
          {line.source!=='base'&&<small className="muted">Precio base {format(line.base_price)}</small>}</td>
        <td data-label="Importe">{format(line.gross)}</td><td data-label="Descuento">{format(line.discount)}</td>
        <td data-label="Impuesto">{format(line.tax)}{line.tax_name&&<small className="muted">{line.tax_name} · {line.tax_rate}% · {line.included?'Incluido':'Adicional'}</small>}</td>
        <td data-label="Total" className="catalog-price">{format(line.total)}</td>
      </tr>)}</tbody>
    </table></div>
    <div className="catalog-insight-content">
      <h4>Beneficios y restricciones</h4>
      {!result.benefits.length&&!result.notices.length&&<p className="muted">No se aplicaron beneficios a estos servicios.</p>}
      <ul className="catalog-insight-list">
        {result.benefits.map(benefit=><li key={benefit.code}>
          <div><strong>{benefit.promotion??benefit.name}</strong><small className="muted">{benefit.coupon?'Cupón '+benefit.coupon:benefit.promotion?'Promoción automática':'Descuento configurado'} · Versión {benefit.revision}</small>
            {benefit.reason&&<small className="muted">{benefit.reason}</small>}
            {['pending','incompatible','ineligible'].includes(benefit.state)&&<small>No incluido en el total estimado</small>}
            {benefit.allocations.some(line=>line.amount>0)&&<details><summary>Distribución por servicio</summary>
              {benefit.allocations.filter(line=>line.amount>0).map(line=><small key={line.position}>{result.lines.find(item=>item.position===line.position)?.name} · {format(line.amount)}</small>)}
            </details>}
          </div>
          <div><span className="catalog-status" data-active={benefit.state==='applied'}>{states[benefit.state]}</span>
            {benefit.amount>0&&<small>{format(benefit.amount)}</small>}</div>
        </li>)}
        {result.notices.map((notice,index)=><li key={index}><div><strong>{notice.name}</strong><small className="muted">{notice.reason}</small>{notice.selection_excluded&&<small>No incluido en el total estimado</small>}</div></li>)}
      </ul>
    </div>
  </section>
}
