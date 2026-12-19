import { LayoutDashboard, Users, ClipboardList, CreditCard, BarChart2,
  Receipt, UserCog, Settings, Truck, Building2, Tags, Wallet } from 'lucide-react'

export const pageTitles: Record<string, string> = {
  '/app/dashboard': 'Dashboard',
  '/app/history': 'Historial de clientes',
  '/app/customers': 'Gestión de Clientes',
  '/app/orders': 'Gestión de Órdenes',
  '/app/delivery': 'Servicio de Delivery',
  '/app/sales': 'Registro de Ventas',
  '/app/cash': 'Gestión de Caja',
  '/app/billing': 'Facturación interna',
  '/app/reports': 'Reportes Financieros',
  '/app/expenses': 'Gestión de Gastos',
  '/app/users': 'Usuarios del Sistema',
  '/app/settings': 'Configuración',
  '/app/laundries': 'Empresa',
  '/app/catalog': 'Catálogo',
};

export function navigationItems({allowedPaths,inProcessCount,activeDeliveriesCount,readyOrdersCount}:{allowedPaths?:string[];inProcessCount:number;activeDeliveriesCount:number;readyOrdersCount:number}) {
  return [
    { path: '/app/dashboard', label: 'Dashboard', icon: LayoutDashboard, badge: null },
    { path: '/app/customers', label: 'Clientes', icon: Users, badge: null },
    { path: '/app/history', label: 'Historial', icon: ClipboardList, badge: null },
    { path: '/app/orders', label: 'Órdenes', icon: ClipboardList, badge: inProcessCount > 0 ? inProcessCount : null, badgeColor: '#F59E0B' },
    { path: '/app/delivery', label: 'Delivery', icon: Truck, badge: activeDeliveriesCount > 0 ? activeDeliveriesCount : null, badgeColor: '#2563EB' },
    ...(allowedPaths?[{path:'/app/billing',label:'Facturación',icon:Receipt,badge:null}]:[]),
    { path: '/app/sales', label: 'Ventas', icon: CreditCard, badge: readyOrdersCount > 0 ? readyOrdersCount : null, badgeColor: '#10B981' },
    { path: '/app/cash', label: 'Caja', icon: Wallet, badge: null },
    { path: '/app/reports', label: 'Reportes', icon: BarChart2, badge: null },
    { path: '/app/expenses', label: 'Gastos', icon: Receipt, badge: null },
    { path: '/app/users', label: 'Usuarios', icon: UserCog, badge: null },
    { path: '/app/laundries', label: 'Empresa', icon: Building2, badge: null },
    { path: '/app/settings', label: 'Configuración', icon: Settings, badge: null },
    { path: '/app/catalog', label: 'Catálogo', icon: Tags, badge: null },
  ];
}
