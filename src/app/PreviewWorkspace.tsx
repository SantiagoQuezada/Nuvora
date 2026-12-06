import {SalesDesk} from '../features/sales/SalesDesk'
import {BillingPage} from '../features/billing/BillingPage'
import {createDemoBilling,demoLaundry} from '../features/billing/demoBilling'
import {signOut} from '../features/auth/signOut'
import {ExpenseBoard} from '../features/expenses/ExpenseBoard'
import {sampleExpenses} from '../features/expenses/sampleExpenses'
import { useCallback, useState } from 'react'
import { Directory, type Customer } from '../features/customers/Directory'
import { OrderHistoryCard } from '../features/customers/OrderHistoryCard'
import { sampleContacts } from '../features/customers/sampleContacts'
import { exampleOrders } from '../features/customers/sampleOrders'
import {Users} from '../features/team/Users'
import {BranchPreview} from '../features/team/BranchPreview'
import { UsersLayout } from '../features/team/UsersLayout'
import { CustomerHistory } from '../features/customers/CustomerHistory'
import { OrdersPage } from '../features/orders/OrdersPage'
import { sampleServices,sampleOrderRows } from '../features/orders/sampleCatalog'
import type { Visit } from '../features/customers/Directory'
import type { Order } from '../lib/models'
import { sampleUsers } from '../features/team/sampleUsers'

const previewPaths: Record<string,string> = {
  '/app/history':'/vista-historial', '/app/users':'/vista-usuarios', '/app/customers':'/vista-clientes', '/app/orders':'/vista-ordenes',
  '/app/billing':'/vista-facturacion', '/app/dashboard':'/vista-dashboard', '/app/delivery':'/vista-delivery', '/app/sales':'/vista-ventas',
  '/app/reports':'/vista-reportes', '/app/expenses':'/vista-gastos', '/app/settings':'/vista-configuracion',
}
export function PreviewWorkspace() {
  const [path,setPath] = useState(Object.keys(previewPaths).find(key=>previewPaths[key]===location.pathname) ?? '/app/customers')
  const [billingDemo]=useState(()=>createDemoBilling())
  const [customers,setCustomers] = useState<Customer[]>(sampleContacts)
  const [users,setUsers] = useState(sampleUsers)
  const [expenses,setExpenses]=useState(sampleExpenses)
  const [dark,setDark] = useState(false)
  const [pickedCustomer,setPickedCustomer] = useState<string>()
  const [orders,setOrders] = useState(sampleOrderRows)
  const [paymentMethods,setPaymentMethods] = useState<Record<string,string>>({'ORD-0001':'cash','ORD-0007':'transfer'})
  const history = useCallback(async(customer:Customer,page:number)=>{
    const statuses={received:'Recibido',washing:'En proceso',ready:'Listo',completed:'Entregado',cancelled:'Cancelado'}
    const current:Visit[]=orders.filter(order=>order.customer_id===customer.id).map(order=>({
      id:order.id,date:order.created_at,total:order.total,quantity:order.quantity,
      service:order.order_items?.[0]?.service_name??'Servicio',unitPrice:order.order_items?.[0]?.unit_price??0,
      items:order.order_items?.map(item=>({name:item.service_name,article:item.article,quantity:item.quantity,unit:item.unit,unitPrice:item.unit_price})),
      status:statuses[order.status],priority:order.priority,notes:order.notes,paidAt:order.paid_at,
      paymentMethod:paymentMethods[order.id]??null,dueAt:order.due_at,movements:[],
    }))
    return [...current,...exampleOrders(customer)].sort((a,b)=>b.date.localeCompare(a.date)).slice(page*20,page*20+21)
  },[orders,paymentMethods])
  const contactsWithOrders=customers.map(customer=>{
    const matching=orders.filter(order=>order.customer_id===customer.id)
    return {...customer,totalOrders:customer.totalOrders+matching.length,totalSpent:customer.totalSpent+
      matching.reduce((total,order)=>total+(order.paid_at?order.total:0),0)}
  })
  function navigate(next:string) {
    if(!previewPaths[next])return
    window.history.replaceState(null,'',previewPaths[next])
    setPath(next)
  }
  const DemoUsers=import.meta.env.DEV?BranchPreview:Users
  const fullName=users[0].name
  const initials=users[0].initials
  const profile=<section className="account-card"><div className="account-identity"><span>{initials}</span><div><strong>{fullName}</strong><small>Administrador</small></div></div>
    <p className="account-email">{sampleUsers[0].email}</p>
    </section>
  return <UsersLayout path={path} allowedPaths={Object.keys(previewPaths)} brand="Nuvora · Demo" displayName={fullName} initials={initials} profile={profile}
    darkMode={dark} toggleDarkMode={()=>setDark(!dark)} inProcessCount={9} activeDeliveriesCount={7} readyOrdersCount={3}
    navigate={navigate} logout={()=>signOut(true,path)}>
    <div hidden={path!=='/app/customers'}>
      <Directory customers={contactsWithOrders} openHistory={id=>{setPickedCustomer(id);navigate("/app/history")}} currency="PEN" darkMode={dark} canArchive history={history}
        archive={async customer=>setCustomers(rows=>rows.filter(row=>row.id!==customer.id))}
        save={async(form,editing)=>setCustomers(rows=>editing
          ? rows.map(row=>row.id===editing.id?{...row,...form}:row)
          : [...rows,{...form,id:crypto.randomUUID(),createdAt:new Date().toISOString().slice(0,10),totalOrders:0,totalSpent:0,lastOrder:null}])}/>
    </div>
    <div hidden={path!=='/app/users'}>
      <DemoUsers users={users} darkMode={dark} save={async(form,editing,id?:string)=>{
        const initials=form.name.trim().split(/\s+/).slice(0,2).map(part=>part[0]).join('').toUpperCase()
        if(users.some(u=>u.id!==editing?.id&&(u.email.toLowerCase()===form.email.toLowerCase()||(u.kind===form.kind&&u.document===form.document))))throw Error('Ya existe un usuario con ese correo o documento.')
        const user={...form,id:id??editing?.id??crypto.randomUUID(),name:form.name,email:form.email,role:form.role,status:form.status,lastLogin:editing?.lastLogin??'Sin registro',initials}
        setUsers(rows=>editing?rows.map(row=>row.id===editing.id?user:row):[...rows,user])
        if(!editing)return 'Nv!7'+Array.from(crypto.getRandomValues(new Uint8Array(16)),b=>b.toString(16).padStart(2,'0')).join('')
      }}/>
    </div>
    {path==='/app/history' && <CustomerHistory customers={contactsWithOrders} currency="PEN" initialId={pickedCustomer} loadOrders={history}/>}
    <div hidden={path!=='/app/orders'}>
      <OrdersPage currency="PEN" customers={customers} services={sampleServices} orders={orders}
        save={async(draft,editing)=>{
          const items=draft.lines.map((line,index)=>{
            const service=sampleServices.find(item=>item.id===line.service_id)!
            return {service_id:service.id,position:index+1,service_name:service.name,article:line.article,unit:service.unit,quantity:line.quantity,unit_price:service.price}
          })
          setOrders(current=>{
            const order:Order={id:editing?.id??'ORD-'+String(current.length+1).padStart(4,'0'),customer_id:draft.customerId,service_id:draft.lines[0].service_id,
              quantity:items[0].quantity, total:items.reduce((sum,item)=>sum+Math.round(item.quantity*Math.round(item.unit_price*100)),0)/100,
              priority:draft.priority,notes:draft.notes,status:editing?.status??'received',created_at:editing?.created_at??new Date().toISOString(),due_at:draft.due,paid_at:null,order_items:items}
            return editing?current.map(o=>o.id===editing.id?order:o):[order,...current]
          })
        }}
        advance={async(order,status)=>setOrders(current=>current.map(item=>item.id===order.id?{...item,status}:item))}
        />
    </div>
    {path==='/app/billing'&&<BillingPage laundry={demoLaundry} branch="demo" apiOverride={billingDemo}/>}
    {path==='/app/sales'&&<SalesDesk brand="Nuvora · Demo" currency="PEN" orders={orders.map(o=>({...o,payment_method:paymentMethods[o.id]}))} services={sampleServices} customers={customers} pay={async(order,method)=>{
      if(order.paid_at)throw Error('Orden cobrada')
      const receipt={...order,paid_at:new Date().toISOString(),payment_method:method}
      setOrders(current=>current.map(o=>o.id===order.id?receipt:o))
      setPaymentMethods(current=>({...current,[order.id]:method}))
      return receipt
    }}/>}
    {(path==='/app/delivery') && <section className="panel space-y-3">
      <h2>Pedidos de ejemplo</h2>
      {customers.slice(0,4).flatMap(customer=>exampleOrders(customer).filter(order=>path!=='/app/delivery'||order.movements.length).slice(0,1))
        .map(visit=><OrderHistoryCard key={visit.id} visit={visit} currency="PEN"/>)}
    </section>}
    {path==='/app/dashboard' && <section className="panel"><h2>Resumen de prueba</h2><p>{customers.length} clientes · {users.length} usuarios</p></section>}
    {path==='/app/expenses'&&<ExpenseBoard expenses={expenses} currency="PEN" darkMode={dark} revenue={orders.reduce((s,o)=>s+(o.paid_at?o.total:0),0)} addExpense={async data=>setExpenses(current=>[{...data,id:crypto.randomUUID()},...current])} remove={async id=>setExpenses(current=>current.filter(e=>e.id!==id))}/>}
    {['/app/reports','/app/settings'].includes(path) && <section className="panel">
      <p>Este módulo se usa desde la sesión de Nuvora.</p><a href="/">Iniciar sesión</a>
    </section>}
  </UsersLayout>
}
