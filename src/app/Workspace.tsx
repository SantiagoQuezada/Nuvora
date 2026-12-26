import {useHistoryRoute} from '../features/customers/useHistoryRoute'
import {Skeleton} from '../components/Loading'
import {billingApi,billingOverview,type BillingOverview} from '../features/billing/billingApi'
import type {InvoiceLink,SalesLink} from '../features/billing/BillingPage'
import {BranchControls,useBranches} from '../features/branches/BranchScope'
import {roles} from '../lib/models'
import { lazy, Suspense, useCallback, useEffect, useMemo, useRef, useState } from 'react'
import {signOut} from '../features/auth/signOut'
import { WorkspaceLayout } from './WorkspaceLayout'
import type { Laundry, Role } from '../lib/models'
import { loadLegacySalesData,loadWorkspaceCounts,emptyWorkspaceData,type WorkspaceCounts,type WorkspaceData } from './workspaceApi'
import {loadOrderFinance} from '../features/orders/orderFinance'
import { allowedPaths, initialModule, moduleRoutes, type Module } from './moduleRoutes'

const Customers=lazy(()=>import('../features/customers/Customers').then(m=>({default:m.Customers})))
const CatalogPage=lazy(()=>import('../features/catalog/CatalogPage').then(m=>({default:m.CatalogPage})))
const CashPage=lazy(()=>import('../features/cash/CashPage').then(m=>({default:m.CashPage})))
const Orders=lazy(()=>import('../features/orders/Orders').then(m=>({default:m.Orders})))
const Deliveries=lazy(()=>import('../features/delivery/Deliveries').then(m=>({default:m.Deliveries})))
const SalesPanel=lazy(()=>import('../features/sales/SalesPanel').then(m=>({default:m.SalesPanel})))
const PaymentRegister=lazy(()=>import('../features/sales/PaymentRegister').then(m=>({default:m.PaymentRegister})))
const CourierWorkspace=lazy(()=>import('../features/delivery/CourierWorkspace').then(m=>({default:m.CourierWorkspace})))
const Expenses=lazy(()=>import('../features/expenses/Expenses').then(m=>({default:m.Expenses})))
const StoreSettings=lazy(()=>import('../features/settings/StoreSettings').then(m=>({default:m.StoreSettings})))
const Team=lazy(()=>import('../features/team/Team').then(m=>({default:m.Team})))
const BillingPage=lazy(()=>import('../features/billing/BillingPage').then(m=>({default:m.BillingPage})))
const BillingReport=lazy(()=>import('../features/billing/BillingReport').then(m=>({default:m.BillingReport})))
const ServiceTaxSettings=lazy(()=>import('../features/billing/ServiceTaxSettings').then(m=>({default:m.ServiceTaxSettings})))
const loadingModule=<Skeleton kind="panel">Cargando módulo…</Skeleton>

export function Workspace({ laundry, actor, role, profile, displayName,refreshProfile,photo,companyPage }: { laundry: Laundry; actor:string; role: Role; profile: React.ReactNode; displayName:string;refreshProfile:()=>void;photo?:string;companyPage?:React.ReactNode }) {
  const scope=useBranches(laundry.id,role)
  const {branchId,consolidated}=scope
  const courier = role === 'courier'
  const manager = role === 'owner' || role === 'manager'
  const [tab, setTab] = useState<Module>(()=>initialModule(role))
  const [billingRevision,refreshBilling]=useState(0)
  const [billing,setBilling]=useState<{scope:string;data?:BillingOverview}>()
  const billingScope=laundry.id+':'+(branchId??'all')
  const billingMode=tab==='Dashboard'?'totals':['Historial','Ventas','Reportes','Configuración'].includes(tab)?'enabled':undefined
  const billingKey=billingScope+':'+billingMode
  const overview=billing?.scope===billingKey?billing.data:undefined
  const billingError=billing?.scope===billingKey&&!billing.data
  useEffect(()=>{
    if(!scope.branches||!billingMode||(!manager&&role!=='cashier'))return
    let active=true
    const controller=new AbortController()
    const request=billingMode==='totals'?billingOverview(laundry.id,branchId):loadOrderFinance(laundry.id,branchId,[],controller.signal).then(data=>({enabled:data.kind==='ledger'}))
    request.then(data=>{
      if(active)setBilling({scope:billingKey,data})
    }).catch(()=>{if(active)setBilling({scope:billingKey})})
    return ()=>{active=false;controller.abort()}
  },[laundry.id,branchId,billingKey,billingMode,manager,role,billingRevision,scope.branches])
  const [salesOrder,setSalesOrder]=useState<(SalesLink&{branch:string})>()
  const [taxBranch,setTaxBranch]=useState<string>()
  const taxApi=useMemo(()=>branchId&&role==='owner'?billingApi(laundry.id,branchId):undefined,[laundry.id,branchId,role])
  const [salesHistory,setSalesHistory]=useState<{reference:string;branch:string}>()
  const [invoiceLink,setInvoiceLink]=useState<InvoiceLink&{branch:string}>()
  const accountModule=tab==='Empresa'
  const visiblePaths=allowedPaths(role)
  const currentPath=visiblePaths.find(path=>moduleRoutes[path]===tab)??visiblePaths[0]
  const historyScope=JSON.stringify([laundry.id,actor,branchId,role,scope.branches?.map(b=>b.id).sort()??[]])
  const historyRoute=useHistoryRoute(historyScope,currentPath,setTab)
  const historyCustomer=historyRoute.active?.person
  const fromClients=historyRoute.active?.origin==='Clientes'
  const [dark, setDark] = useState(false)
  useEffect(()=>{
    setSalesOrder(undefined)
    setSalesHistory(undefined)
    setInvoiceLink(undefined)
    setTaxBranch(undefined)
  },[billingScope])
  const kind=tab==='Ventas'&&overview&&!overview.enabled?'legacySales':undefined
  const dataKey=billingScope+':'+kind
  const [loaded, setData] = useState<{key:string;value?:WorkspaceData;error?:string}>()
  const [counts,setCounts]=useState<{key:string;value:WorkspaceCounts}>()
  const countRequest=useRef<AbortController>(null)
  const dataRequest=useRef<AbortController>(null)
  const refreshCounts=useCallback(async()=>{
    if(!scope.branches||courier)return
    countRequest.current?.abort()
    const controller=new AbortController();countRequest.current=controller
    try{const value=await loadWorkspaceCounts(laundry.id,branchId,controller.signal);if(!controller.signal.aborted)setCounts({key:billingScope,value})}
    catch{if(!controller.signal.aborted)setCounts(undefined)}
  },[laundry.id,branchId,billingScope,scope.branches,courier])
  const refresh = useCallback(async () => {
    void refreshCounts()
    if(!scope.branches||!kind)return
    dataRequest.current?.abort()
    const controller=new AbortController();dataRequest.current=controller
    try {
      const value=await loadLegacySalesData(laundry.id,branchId,controller.signal)
      if(!controller.signal.aborted)setData({key:dataKey,value})
    } catch {
      if(!controller.signal.aborted)setData({key:dataKey,error:'No se pudieron cargar los datos.'})
    }
  },[refreshCounts,scope.branches,kind,laundry.id,branchId,dataKey])
  useEffect(() => { void refresh();return ()=>{dataRequest.current?.abort();countRequest.current?.abort()} },[refresh])
  const scopedCounts=counts?.key===billingScope?counts.value:undefined
  const currentData=kind?(loaded?.key===dataKey?loaded.value:undefined):emptyWorkspaceData
  const error=kind&&loaded?.key===dataKey?loaded.error:undefined
  const data=useMemo(()=>{
    if(!currentData)return undefined
    const names=new Map(scope.multiple?scope.branches?.map(b=>[b.id,b.name]):[])
    return {...currentData,orders:currentData.orders.map(order=>({...order,branchName:names.get(order.branch_id??'')}))}
  },[currentData,scope.multiple,scope.branches])
  const financialStatus=billingError?<p role="alert">No se pudo consultar el registro de facturación.</p>:<Skeleton kind="panel">Consultando facturación…</Skeleton>
  const report=overview?.enabled?<BillingReport key={billingScope+':'+billingRevision} laundry={laundry} branch={branchId} branchName={scope.branches?.find(branch=>branch.id===branchId)?.name}/>:overview?<SalesPanel key={branchId??'todas'} branchId={branchId} laundry={laundry}/>:financialStatus
  if (courier) return <main className="courier-workspace">
    <BranchControls shop={laundry.id} role={role} scope={scope}/>
    {error && <p role="alert" className="error">{error} <button className="secondary" onClick={refresh}>Reintentar</button></p>}
    {!scope.branches && <Skeleton kind="panel">Consultando sucursales…</Skeleton>}
    {scope.branches && <Suspense fallback={loadingModule}><CourierWorkspace key={branchId??'todas'} laundry={laundry} branchId={branchId} refresh={refresh} /></Suspense>}
  </main>
  return <WorkspaceLayout path={currentPath} displayName={displayName} initials={displayName.trim().split(/\s+/).slice(0,2).map(part=>part[0]).join('').toUpperCase()} brand="Nuvora" roleLabel={roles[role]} darkMode={dark} toggleDarkMode={()=>setDark(!dark)} allowedPaths={visiblePaths} navigate={path=>{const target=visiblePaths.find(p=>p===path);if(target){setSalesOrder(undefined);setSalesHistory(undefined);setInvoiceLink(undefined);historyRoute.clear();setTab(moduleRoutes[target])}}} logout={()=>signOut(false,currentPath)} profile={profile} photo={photo}
      inProcessCount={scopedCounts?.washing??0} readyOrdersCount={scopedCounts?.ready??0} activeDeliveriesCount={scopedCounts?.inTransit??0}>
      <Suspense fallback={loadingModule}>
      {!scope.branches&&!scope.error?<Skeleton kind="form">Consultando sucursales…</Skeleton>:!scope.branches?<p className="panel" role={scope.error?'alert':'status'}>{scope.error||'Consultando sucursales…'}{scope.error&&<button className="secondary" onClick={()=>void scope.load().catch(()=>undefined)}>Reintentar</button>}</p>:<>
      {accountModule?<>{companyPage}<BranchControls shop={laundry.id} role={role} scope={scope} manageRetirement/></>:tab!=='Catálogo'&&tab!=='Caja'&&<BranchControls shop={laundry.id} role={role} scope={scope}/>}
      {tab==='Caja'&&(role==='owner'||role==='manager'||role==='cashier')&&<CashPage key={laundry.id} actor={actor} laundry={laundry} role={role} branches={scope.available} selectedBranch={branchId}/>}
      {tab==='Catálogo'&&role==='owner'&&<CatalogPage laundry={laundry} onChange={refresh}/>}
      {consolidated&&['Órdenes','Gastos','Usuarios'].includes(tab)&&<p className="muted">Selecciona una sucursal para registrar datos nuevos.</p>}
      {(tab==='Clientes'||fromClients)&&<div hidden={fromClients}><Customers canWrite={role!=='operator'} key={historyScope} laundry={laundry} branchId={branchId} darkMode={dark} canArchive={manager} refresh={refresh} openHistory={id=>historyRoute.open(id,'Clientes')}/></div>}
      {tab==='Historial' && <Customers canWrite={role!=='operator'} key={'history:'+historyScope} laundry={laundry} darkMode={dark} canArchive={manager} refresh={refresh} showHistory branches={scope.multiple?scope.branches:undefined} branchId={branchId} customerId={historyCustomer} historyOrigin={historyRoute.active?.origin} returnDirectory={historyRoute.back} openHistory={id=>historyRoute.open(id,'Historial')}
        openReceivable={branchId&&overview?.enabled&&(manager||role==='cashier')?id=>{setSalesHistory(undefined);setSalesOrder({id,advance:false,branch:branchId});setTab('Ventas')}:undefined}/>}
      {manager && scope.branches && tab==='Usuarios' && <Team key={branchId??'todas'} branchId={branchId} branches={scope.branches} canCreate={scope.canWrite} manager={role==='manager'} laundry={laundry} dark={dark} refreshProfile={refreshProfile}/>}
      <div hidden={accountModule||tab==='Usuarios'||tab==='Clientes'||tab==='Historial'||tab==='Catálogo'||tab==='Caja'}>
      {error && <p role="alert" className="error">{error} <button className="secondary" onClick={refresh}>Reintentar</button></p>}
      {!data && !error && <Skeleton kind="metrics">Cargando datos…</Skeleton>}
      {data && <>
        {tab === 'Dashboard' && <div className="stack"><section className="panel"><h2>Actividad de los pedidos recientes</h2><div className="stats dashboard-stats">
          <div><span>En operación</span><strong>{scopedCounts?scopedCounts.received+scopedCounts.washing:'—'}</strong></div>
          <div><span>Listos</span><strong>{scopedCounts?.ready??'—'}</strong></div>
          <div><span>Delivery en camino</span><strong>{scopedCounts?.inTransit??'—'}</strong></div>
          <div><span>Cobros registrados · Histórico</span><strong>{overview?.enabled?(overview.rows??[]).reduce((sum,row)=>sum+row.payments,0):overview?scopedCounts?.paid??'—':'—'}</strong></div>
        </div></section>{manager && report}</div>}
        {tab === 'Órdenes' && scope.branches && <Orders key={branchId??'todas'} billingRevision={billingRevision}
          openInvoice={branchId&&(manager||role==='cashier')?(order,invoice,draft)=>{setInvoiceLink({order,invoice,draft,branch:branchId});setTab('Facturación')}:undefined}
          openPayments={branchId&&(manager||role==='cashier')?reference=>{setSalesHistory({reference,branch:branchId});setSalesOrder(undefined);setTab('Ventas')}:undefined}
          openCollection={branchId&&(manager||role==='cashier')?(id,advance)=>{setSalesHistory(undefined);setSalesOrder({id,advance,branch:branchId});setTab('Ventas')}:undefined}
          canCreate={scope.canWrite&&role!=='operator'} branchId={branchId} laundry={laundry} branches={scope.multiple?scope.branches:undefined} refresh={refresh} />}

        {tab === 'Delivery' && <Deliveries key={branchId??'todas'} laundry={laundry} branchId={branchId} branches={scope.multiple?scope.branches:undefined} refresh={refresh} />}
        {tab === 'Facturación' && (branchId?<BillingPage key={'billing:'+branchId} laundry={laundry} branch={branchId} initialInvoice={invoiceLink?.branch===branchId?invoiceLink:undefined} onSales={link=>{setSalesHistory(undefined);setSalesOrder(link&&{...link,branch:branchId});setTab('Ventas')}} onMovement={()=>refreshBilling(n=>n+1)}/>:<p className="panel">Selecciona una sucursal para consultar facturación.</p>)}
        {tab === 'Ventas' && (overview?.enabled?(branchId?<BillingPage key={'sales:'+branchId} laundry={laundry} branch={branchId} sales initialOrder={salesOrder?.branch===branchId?salesOrder:undefined} initialHistory={salesHistory?.branch===branchId?salesHistory.reference:undefined} onMovement={()=>refreshBilling(n=>n+1)}/>:<p className="panel">Selecciona una sucursal para registrar o consultar cobros.</p>):overview?<PaymentRegister laundry={laundry} {...data} refresh={refresh} />:financialStatus)}
        {tab === 'Reportes' && report}
        {tab === 'Gastos' && <Expenses key={laundry.id+':'+(branchId??'todas')} laundry={laundry} actor={actor} role={role} branchId={branchId} branches={scope.available} />}

        {tab === 'Configuración' && <StoreSettings laundry={laundry} />}
        {tab === 'Configuración' && role==='owner' && overview?.enabled && <section className="panel stack">
          <div><h2>Facturación e impuestos</h2><p className="muted">{taxApi?'Configura las reglas de impuestos por servicio.':'Selecciona una sucursal para gestionar sus reglas de impuestos.'}</p></div>
          <div><button className="secondary workspace-secondary" disabled={!taxApi} onClick={()=>setTaxBranch(branchId)}>Gestionar impuestos</button></div>
          {taxApi&&taxBranch===branchId&&<ServiceTaxSettings key={branchId} api={taxApi} close={()=>setTaxBranch(undefined)}/>}
        </section>}
      </>}
      </div>
      </>}
      </Suspense>
    </WorkspaceLayout>
}
