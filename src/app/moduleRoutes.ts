import type {Role} from '../lib/models'

export const moduleRoutes={
  '/app/dashboard':'Dashboard','/app/customers':'Clientes','/app/history':'Historial',
  '/app/orders':'Órdenes','/app/delivery':'Delivery','/app/sales':'Ventas','/app/cash':'Caja','/app/billing':'Facturación',
  '/app/reports':'Reportes','/app/expenses':'Gastos','/app/users':'Usuarios','/app/settings':'Configuración',
  '/app/laundries':'Empresa','/app/catalog':'Catálogo',
} as const
type Path=keyof typeof moduleRoutes
export type Module=typeof moduleRoutes[Path]

export function allowedPaths(role:Role){
  return (Object.keys(moduleRoutes) as Path[]).filter(path=>{
    if(role==='courier')return path==='/app/delivery'
    if(path==='/app/laundries')return role==='owner'||role==='manager'
    if(path==='/app/cash')return role==='owner'||role==='manager'||role==='cashier'
    if(path==='/app/catalog')return role==='owner'
    if(role==='cashier'&&path==='/app/delivery')return false
    if(role==='operator')return path==='/app/orders'||path==='/app/customers'||path==='/app/history'
    if(path==='/app/settings')return role==='owner'
    if(path==='/app/users')return role==='owner'||role==='manager'
    if(path==='/app/reports')return role==='owner'||role==='manager'
    if(path==='/app/expenses')return role==='owner'||role==='manager'||role==='cashier'
    return true
  })
}

export function initialModule(role:Role){
  const destination=new URLSearchParams(location.search).get('volver')??location.pathname
  const path=allowedPaths(role).find(p=>p===destination)
  if(path)return moduleRoutes[path]
  return role==='courier'?'Delivery':'Órdenes'
}

export function loginPath(fromDemo:boolean,path?:string){
  const params=new URLSearchParams()
  if(fromDemo)params.set('desde','demo')
  if(path&&path!=='/app/dashboard'&&Object.hasOwn(moduleRoutes,path))params.set('volver',path)
  return params.size?'/?'+params.toString():'/'
}
