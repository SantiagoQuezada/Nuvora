import {billingApi,billingOverview,type BillingOverview} from '../features/billing/billingApi'
import {BillingReport} from '../features/billing/BillingReport'
import {BillingPage,type InvoiceLink,type SalesLink} from '../features/billing/BillingPage'
import {ServiceTaxSettings} from '../features/billing/ServiceTaxSettings'
import {BranchControls,useBranches} from '../features/branches/BranchScope'
import {roles} from '../lib/models'
import { useCallback, useEffect, useMemo, useState } from 'react'
import { Customers } from '../features/customers/Customers'
import {CatalogPage} from '../features/catalog/CatalogPage'
import {CashPage} from '../features/cash/CashPage'
import { Orders } from '../features/orders/Orders'
import {signOut} from '../features/auth/signOut'
import { Deliveries } from '../features/delivery/Deliveries'
import { SalesPanel } from '../features/sales/SalesPanel'
import { PaymentRegister } from '../features/sales/PaymentRegister'
import { CourierWorkspace } from '../features/delivery/CourierWorkspace'
import { Expenses } from '../features/expenses/Expenses'
import { StoreSettings } from '../features/settings/StoreSettings'
import { UsersLayout } from '../features/team/UsersLayout'
import { Team } from '../features/team/Team'
import type { Customer, Delivery, Laundry, Order, Role, Service } from '../lib/models'
import { client, result } from '../lib/supabase'
import { allowedPaths, initialModule, moduleRoutes, type Module } from './moduleRoutes'

export function Workspace({ laundry, actor, role, profile, displayName,refreshProfile,laundryControls,photo,laundriesPage }: { laundry: Laundry; actor:string; role: Role; profile: React.ReactNode; displayName:string;refreshProfile:()=>void;laundryControls:React.ReactNode;photo?:string;laundriesPage?:React.ReactNode }) {
  const scope=useBranches(laundry.id,role)
  const {branchId,consolidated}=scope
  const courier = role === 'courier'
  const manager = role === 'owner' || role === 'manager'
  const [billingRevision,refreshBilling]=useState(0)
  const [billing,setBilling]=useState<{scope:string;data?:BillingOverview}>()
  const billingScope=laundry.id+':'+(branchId??'all')
  const overview=billing?.scope===billingScope?billing.data:undefined
  const billingError=billing?.scope===billingScope&&!billing.data
  useEffect(()=>{
    if(!manager&&role!=='cashier')return
    let active=true
    billingOverview(laundry.id,branchId).then(data=>{
      if(active)setBilling({scope:billingScope,data})
    }).catch(()=>{if(active)setBilling({scope:billingScope})})
    return ()=>{active=false}
  },[laundry.id,branchId,billingScope,manager,role,billingRevision])
  const [salesOrder,setSalesOrder]=useState<(SalesLink&{branch:string})>()
  const [taxBranch,setTaxBranch]=useState<string>()
  const taxApi=useMemo(()=>branchId&&role==='owner'?billingApi(laundry.id,branchId):undefined,[laundry.id,branchId,role])
  const [salesHistory,setSalesHistory]=useState<{reference:string;branch:string}>()
  const [invoiceLink,setInvoiceLink]=useState<InvoiceLink&{branch:string}>()
  const [tab, setTab] = useState<Module>(()=>initialModule(role))
  const accountModule=tab==='Lavanderías'
  const visiblePaths=allowedPaths(role)
  const currentPath=visiblePaths.find(path=>moduleRoutes[path]===tab)??visiblePaths[0]
  useEffect(()=>{
    window.history.replaceState(null,'',currentPath)
  },[currentPath])
  const [dark, setDark] = useState(false)
  const [historyCustomer,setHistoryCustomer] = useState<string>()
  useEffect(()=>{
    setSalesOrder(undefined)
    setSalesHistory(undefined)
    setInvoiceLink(undefined)
    setHistoryCustomer(undefined)
    setTaxBranch(undefined)
  },[billingScope])
  const [loaded, setData] = useState<{ customers: Customer[]; services: Service[]; orders: Order[]; deliveries: Delivery[] }>()
  const [error, setError] = useState('')
  const refresh = useCallback(async () => {
    const supabase = client()
    async function loadCustomers() {
      const rows: Customer[] = []
      for (let start=0;;start+=250) {
        const batch = await result(supabase.from('customers').select('*').eq('laundry_id',laundry.id)
          .order('id').range(start,start+249).returns<Customer[]>())
        rows.push(...(batch??[]))
        if ((batch?.length??0)<250) return rows.sort((left,right)=>left.name.localeCompare(right.name,'es'))
      }
    }
    async function loadOrders(){
      const rows:Order[]=[]
      let legacy=false
      for(let start=0;;start+=250){
        const page=(columns:string)=>supabase.from('orders').select(columns).eq('laundry_id',laundry.id)
          .order('created_at',{ascending:false}).order('id').range(start,start+249).returns<(Order & {items_total?:number|null})[]>()
        let response=await page(legacy?'*':'*,order_items(*)')
        if(!legacy&&response.error?.code==='PGRST200'){
          legacy=true
          response=await page('*')
        }
        if(response.error)throw response.error
        if(legacy&&response.data.some(o=>o.items_total!=null))throw Error('No se pudo cargar el detalle de la orden.')
        rows.push(...response.data)
        if(response.data.length<250)return rows
      }
    }
    async function loadServices(){
      const rows:Service[]=[]
      for(let offset=0;;offset+=250){
        const page=await result(supabase.from('services').select('*,catalog_category:catalog_categories(sort_order)').eq('laundry_id',laundry.id)
          .order('name').order('id').range(offset,offset+249).returns<Service[]>())
        rows.push(...(page??[]))
        if((page?.length??0)<250)return rows
      }
    }
    async function delivery(){
      const rows:Delivery[]=[]
      for(let offset=0;;offset+=250){
        const page=await result(supabase.from('deliveries').select('*').eq('laundry_id',laundry.id)
          .order('scheduled_at',{ascending:false}).order('id').range(offset,offset+249).returns<Delivery[]>())
        rows.push(...(page??[]))
        if((page?.length??0)<250)return rows
      }
    }
    try {
      const [deliveries, customers, services, orders] = await Promise.all([
        delivery(),
        courier ? [] : loadCustomers(),
        courier ? [] : loadServices(),
        courier ? [] : loadOrders(),
      ])
      setData({ customers: customers ?? [], services: services ?? [], orders: orders ?? [], deliveries: deliveries ?? [] })
      setError('')
    } catch {
      setError('No se pudieron cargar los datos.')
    }
  },[courier,laundry.id])
  useEffect(() => { void refresh() },[refresh])
  const showBranch=(item:{branch_id?:string})=>scope.multiple?scope.branches?.find(b=>b.id===item.branch_id)?.name:undefined
  const visibleInBranch=(item:{branch_id?:string})=>!branchId||item.branch_id===branchId
  const data=loaded&&{...loaded,
    orders:loaded.orders.filter(visibleInBranch).map(order=>({...order,branchName:showBranch(order)})),
    deliveries:loaded.deliveries.filter(visibleInBranch).map(delivery=>({...delivery,branchName:showBranch(delivery)})),
  }
  const financialStatus=billingError?<p role="alert">No se pudo consultar el registro de facturación.</p>:<p role="status">Consultando facturación…</p>
  const report=overview?.enabled?<BillingReport key={billingScope+':'+billingRevision} laundry={laundry} branch={branchId} branchName={scope.branches?.find(branch=>branch.id===branchId)?.name}/>:overview?<SalesPanel key={branchId??'todas'} branchId={branchId} laundry={laundry}/>:financialStatus
  if (courier) return <main className="courier-workspace">
    <BranchControls shop={laundry.id} role={role} scope={scope}/>
    {error && <p role="alert" className="error">{error} <button className="secondary" onClick={refresh}>Reintentar</button></p>}
    {!data && !error && <p role="status">Cargando entregas…</p>}
    {data && <CourierWorkspace laundry={laundry} deliveries={data.deliveries} refresh={refresh} />}
  </main>
  return <UsersLayout path={currentPath} displayName={displayName} initials={displayName.trim().split(/\s+/).slice(0,2).map(part=>part[0]).join('').toUpperCase()} brand="Nuvora" roleLabel={scope.multiple&&role==='manager'?'Admin de sucursal':roles[role]} darkMode={dark} toggleDarkMode={()=>setDark(!dark)} allowedPaths={visiblePaths} navigate={path=>{const target=visiblePaths.find(p=>p===path);if(target){setSalesOrder(undefined);setSalesHistory(undefined);setInvoiceLink(undefined);setHistoryCustomer(undefined);setTab(moduleRoutes[target])}}} logout={()=>signOut(false,currentPath)} profile={profile} photo={photo} laundryControls={laundryControls}
      inProcessCount={data?.orders.filter(o=>o.status==='washing').length??0} readyOrdersCount={data?.orders.filter(o=>o.status==='ready').length??0} activeDeliveriesCount={data?.deliveries.filter(d=>d.status==='in_transit').length??0}>
      {accountModule?<>{laundriesPage}<BranchControls shop={laundry.id} role={role} scope={scope} manageRetirement/></>:tab!=='Catálogo'&&tab!=='Caja'&&<BranchControls shop={laundry.id} role={role} scope={scope}/>}
      {tab==='Caja'&&(role==='owner'||role==='manager'||role==='cashier')&&<CashPage key={laundry.id} actor={actor} laundry={laundry} role={role} branches={scope.available} selectedBranch={branchId}/>}
      {tab==='Catálogo'&&role==='owner'&&<CatalogPage laundry={laundry} onChange={refresh}/>}
      {consolidated&&['Órdenes','Gastos','Usuarios'].includes(tab)&&<p className="muted">Selecciona una sucursal para registrar datos nuevos.</p>}
      {tab==='Clientes'&&<Customers laundry={laundry} darkMode={dark} canArchive={manager} refresh={refresh} openHistory={id=>{setHistoryCustomer(id);setTab('Historial')}}/>}
      {tab==='Historial' && <Customers key={branchId??'todas'} laundry={laundry} darkMode={dark} canArchive={manager} refresh={refresh} showHistory branches={scope.multiple?scope.branches:undefined} branchId={branchId} customerId={historyCustomer}
        openReceivable={branchId&&overview?.enabled&&(manager||role==='cashier')?id=>{setSalesHistory(undefined);setSalesOrder({id,advance:false,branch:branchId});setTab('Ventas')}:undefined}/>}
      {manager && scope.branches && tab==='Usuarios' && <Team key={branchId??'todas'} branchId={branchId} branches={scope.branches} canCreate={scope.canWrite} manager={role==='manager'} laundry={laundry} dark={dark} refreshProfile={refreshProfile}/>}
      <div hidden={accountModule||tab==='Usuarios'||tab==='Clientes'||tab==='Historial'||tab==='Catálogo'||tab==='Caja'}>
      {error && <p role="alert" className="error">{error} <button className="secondary" onClick={refresh}>Reintentar</button></p>}
      {!data && !error && <p role="status">Cargando datos…</p>}
      {data && <>
        {tab === 'Dashboard' && <div className="stack"><section className="panel"><h2>Actividad de los pedidos recientes</h2><div className="stats dashboard-stats">
          <div><span>En operación</span><strong>{data.orders.filter(item => item.status === 'received' || item.status === 'washing').length}</strong></div>
          <div><span>Listos</span><strong>{data.orders.filter(item => item.status === 'ready').length}</strong></div>
          <div><span>Delivery en camino</span><strong>{data.deliveries.filter(item => item.status === 'in_transit').length}</strong></div>
          <div><span>Cobros registrados · Histórico</span><strong>{overview?.enabled?(overview.rows??[]).reduce((sum,row)=>sum+row.payments,0):overview?data.orders.filter(item => item.paid_at).length:'—'}</strong></div>
        </div></section>{manager && report}</div>}
        {tab === 'Órdenes' && <Orders key={branchId??'todas'} billingRevision={billingRevision}
          openInvoice={branchId&&overview?.enabled&&(manager||role==='cashier')?(order,invoice,draft)=>{setInvoiceLink({order,invoice,draft,branch:branchId});setTab('Facturación')}:undefined}
          openPayments={branchId&&overview?.enabled&&(manager||role==='cashier')?reference=>{setSalesHistory({reference,branch:branchId});setSalesOrder(undefined);setTab('Ventas')}:undefined}
          openCollection={branchId&&overview?.enabled&&(manager||role==='cashier')?(id,advance)=>{setSalesHistory(undefined);setSalesOrder({id,advance,branch:branchId});setTab('Ventas')}:undefined}
          canCreate={scope.canWrite&&role!=='operator'} branchId={branchId} laundry={laundry} {...data} refresh={refresh} />}

        {tab === 'Delivery' && <Deliveries laundry={laundry} {...data} refresh={refresh} />}
        {tab === 'Facturación' && (branchId?<BillingPage key={'billing:'+branchId} laundry={laundry} branch={branchId} initialInvoice={invoiceLink?.branch===branchId?invoiceLink:undefined} onSales={link=>{setSalesHistory(undefined);setSalesOrder(link&&{...link,branch:branchId});setTab('Ventas')}} onMovement={()=>refreshBilling(n=>n+1)}/>:<p className="panel">Selecciona una sucursal para consultar facturación.</p>)}
        {tab === 'Ventas' && (overview?.enabled?(branchId?<BillingPage key={'sales:'+branchId} laundry={laundry} branch={branchId} sales initialOrder={salesOrder?.branch===branchId?salesOrder:undefined} initialHistory={salesHistory?.branch===branchId?salesHistory.reference:undefined} onMovement={()=>refreshBilling(n=>n+1)}/>:<p className="panel">Selecciona una sucursal para registrar o consultar cobros.</p>):overview?<PaymentRegister laundry={laundry} {...data} refresh={refresh} />:financialStatus)}
        {tab === 'Reportes' && report}
        {tab === 'Gastos' && !overview && financialStatus}
        {tab === 'Gastos' && overview && <Expenses billing={overview} branches={scope.multiple?scope.branches:undefined} key={branchId??'todas'} branchId={branchId} canCreate={scope.canWrite} laundry={laundry} darkMode={dark} />}

        {tab === 'Configuración' && <StoreSettings laundry={laundry} />}
        {tab === 'Configuración' && role==='owner' && overview?.enabled && <section className="panel stack">
          <div><h2>Facturación e impuestos</h2><p className="muted">{taxApi?'Configura las reglas de impuestos por servicio.':'Selecciona una sucursal para gestionar sus reglas de impuestos.'}</p></div>
          <div><button className="secondary" disabled={!taxApi} onClick={()=>setTaxBranch(branchId)}>Gestionar impuestos</button></div>
          {taxApi&&taxBranch===branchId&&<ServiceTaxSettings key={branchId} api={taxApi} close={()=>setTaxBranch(undefined)}/>}
        </section>}
      </>}
      </div>
    </UsersLayout>
}
