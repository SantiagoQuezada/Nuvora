import React, { useState } from 'react';

import { motion, AnimatePresence } from 'motion/react';
import {
  UserRound, LayoutDashboard, Users, ClipboardList, CreditCard, BarChart2,
  Receipt, UserCog, Settings, LogOut, Bell, Moon, Sun,
  WashingMachine, ChevronRight, Menu, X, Truck, Building2, Tags, Wallet
} from 'lucide-react';


const pageTitles: Record<string, string> = {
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
  '/app/laundries': 'Lavanderías',
  '/app/catalog': 'Catálogo',
};

export function UsersLayout({path="/app/users",allowedPaths,children,navigate,darkMode,toggleDarkMode,logout,inProcessCount,activeDeliveriesCount,readyOrdersCount,displayName,initials,brand,profile,photo,laundryControls,roleLabel="Administrador"}:{
path?:string;allowedPaths?:string[];children:React.ReactNode;navigate:(path:string)=>void;darkMode:boolean;toggleDarkMode:()=>void;logout:()=>void;inProcessCount:number;activeDeliveriesCount:number;readyOrdersCount:number;displayName:string;initials:string;brand:string;laundryControls?:React.ReactNode;roleLabel?:string;photo?:string;profile?:React.ReactNode
}) {
 const location={pathname:path};
 const [showProfile,setShowProfile]=useState(false);
  const [showNotifications, setShowNotifications] = useState(false);
  const [sidebarOpen, setSidebarOpen] = useState(false);

  const navItems = [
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
    { path: '/app/laundries', label: 'Lavanderías', icon: Building2, badge: null },
    { path: '/app/settings', label: 'Configuración', icon: Settings, badge: null },
    { path: '/app/catalog', label: 'Catálogo', icon: Tags, badge: null },
  ];

  const [closing,setClosing]=useState(false)
  const [logoutError,setLogoutError]=useState('')
  async function handleLogout(){
    if(closing)return
    setClosing(true);setLogoutError('')
    try{await logout()}
    catch{setLogoutError('No se pudo cerrar la sesión. Vuelve a intentarlo.');setClosing(false)}
  }
  const currentTitle = pageTitles[location.pathname] || 'Dashboard';
  const totalNotifications = inProcessCount + activeDeliveriesCount;

  const notifications = [
    ...(readyOrdersCount > 0 ? [{ id: 'r1', text: `${readyOrdersCount} orden(es) lista(s) para entrega`, time: 'Ahora', dot: '#10B981' }] : []),
    ...(inProcessCount > 0 ? [{ id: 'p1', text: `${inProcessCount} orden(es) en proceso activo`, time: 'En curso', dot: '#F59E0B' }] : []),
    ...(activeDeliveriesCount > 0 ? [{ id: 'd1', text: `${activeDeliveriesCount} delivery(s) activo(s)`, time: 'En ruta', dot: '#2563EB' }] : []),
    { id: 'n1', text: 'Sistema actualizado correctamente', time: 'Hace 2h', dot: '#8B5CF6' },
  ];

  return (
    <div data-theme={darkMode?"dark":"light"} className="reference-users flex h-screen overflow-hidden" style={{ background: darkMode ? '#0F172A' : '#F1F5F9' }}>
      {/* Mobile overlay */}
      <AnimatePresence>
        {sidebarOpen && (
          <motion.div
            initial={{ opacity: 0 }} animate={{ opacity: 1 }} exit={{ opacity: 0 }}
            className="fixed inset-0 z-20 bg-black/60 lg:hidden backdrop-blur-sm"
            onClick={() => setSidebarOpen(false)}
          />
        )}
      </AnimatePresence>

      {/* Sidebar */}
      <aside
        className={`fixed lg:relative z-30 h-full flex flex-col transition-transform duration-300 ease-out ${sidebarOpen ? 'translate-x-0' : '-translate-x-full lg:translate-x-0'}`}
        style={{ width: '260px', background: '#0A0F1E', flexShrink: 0, borderRight: '1px solid rgba(255,255,255,0.05)' }}
      >
        {/* Logo */}
        <div className="flex items-center gap-3 px-5 py-5" style={{ borderBottom: '1px solid rgba(255,255,255,0.06)' }}>
          <motion.div whileHover={{ rotate: 10 }}
            className="flex items-center justify-center w-9 h-9 rounded-xl"
            style={{ background: 'linear-gradient(135deg, #2563EB, #1D4ED8)', boxShadow: '0 4px 12px rgba(37,99,235,0.4)' }}>
            <WashingMachine size={18} color="white" />
          </motion.div>
          <div>
            <div className="text-white text-sm font-bold tracking-wide">{brand}</div>
            <div style={{ color: '#475569', fontSize: '10px', letterSpacing: '0.05em' }}>Sistema de Gestión</div>
          </div>
          <button className="ml-auto lg:hidden" style={{ color: '#64748B' }} onClick={() => setSidebarOpen(false)}>
            <X size={17} />
          </button>
        </div>

        {/* Live status bar */}
        <div className="px-4 py-2.5" style={{ borderBottom: '1px solid rgba(255,255,255,0.04)', background: 'rgba(255,255,255,0.02)' }}>
          <div className="flex items-center gap-3">
            <div className="flex items-center gap-1.5">
              <motion.div animate={{ opacity: [1, 0.3, 1] }} transition={{ duration: 1.5, repeat: Infinity }}
                className="w-1.5 h-1.5 rounded-full" style={{ background: '#10B981' }} />
              <span style={{ color: '#64748B', fontSize: '10px' }}>En proceso:</span>
              <span className="text-xs font-bold" style={{ color: '#F59E0B' }}>{inProcessCount}</span>
            </div>
            <div className="flex items-center gap-1.5">
              <span style={{ color: '#64748B', fontSize: '10px' }}>Delivery:</span>
              <span className="text-xs font-bold" style={{ color: '#2563EB' }}>{activeDeliveriesCount}</span>
            </div>
            <div className="flex items-center gap-1.5">
              <span style={{ color: '#64748B', fontSize: '10px' }}>Listos:</span>
              <span className="text-xs font-bold" style={{ color: '#10B981' }}>{readyOrdersCount}</span>
            </div>
          </div>
        </div>

        {/* Navigation */}
        <nav className="flex-1 px-3 py-3 overflow-y-auto space-y-0.5">
          {navItems.filter(item=>allowedPaths?allowedPaths.includes(item.path):item.path!=='/app/laundries'&&item.path!=='/app/catalog').map(({ path, label, icon: Icon, badge, badgeColor }) => {
            const isActive = location.pathname === path;
            return (
              <motion.button
                key={path}
                onClick={() => { navigate(path); setSidebarOpen(false); }}
                whileHover={{ x: isActive ? 0 : 3 }}
                whileTap={{ scale: 0.98 }}
                className="w-full flex items-center gap-3 px-3 py-2.5 rounded-xl text-sm transition-all duration-200 relative group"
                style={{
                  background: isActive ? 'rgba(37,99,235,0.15)' : 'transparent',
                  borderLeft: isActive ? '2px solid #2563EB' : '2px solid transparent',
                  color: isActive ? '#60A5FA' : '#64748B',
                }}
                onMouseEnter={e => { if (!isActive) e.currentTarget.style.background = 'rgba(255,255,255,0.04)'; }}
                onMouseLeave={e => { if (!isActive) e.currentTarget.style.background = 'transparent'; }}
              >
                <Icon size={16} style={{ color: isActive ? '#2563EB' : '#475569', flexShrink: 0 }} />
                <span className="font-medium flex-1 text-left" style={{ fontSize: '13px' }}>{label}</span>
                {badge !== null && (
                  <motion.span
                    initial={{ scale: 0 }} animate={{ scale: 1 }}
                    className="flex items-center justify-center min-w-[18px] h-[18px] px-1 rounded-full text-white"
                    style={{ background: badgeColor || '#2563EB', fontSize: '10px', fontWeight: 700 }}>
                    {badge}
                  </motion.span>
                )}
                {isActive && <ChevronRight size={12} style={{ color: '#2563EB' }} />}
              </motion.button>
            );
          })}
        </nav>

        {laundryControls&&<details className="laundry-switch"><summary>Cambiar lavandería</summary><div>{laundryControls}</div></details>}
        {/* User footer */}
        <div className="px-3 pb-4 pt-2" style={{ borderTop: '1px solid rgba(255,255,255,0.05)' }}>
          <div role="button" tabIndex={0} onKeyDown={e=>{if(e.key==="Enter")setShowProfile(!showProfile)}} onClick={()=>setShowProfile(!showProfile)} className="flex items-center gap-3 px-3 py-2.5 rounded-xl mb-1 cursor-pointer" style={{ background: 'rgba(255,255,255,0.03)' }}>
            <div className="w-8 h-8 rounded-lg flex items-center justify-center text-xs font-bold text-white flex-shrink-0"
              style={{ background: 'linear-gradient(135deg, #2563EB, #7C3AED)' }}>
              {photo?<img src={photo} alt="" referrerPolicy="no-referrer" className="size-full rounded-[inherit] object-cover"/>:<UserRound aria-hidden="true" size={18} strokeWidth={1.8}/>}
            </div>
            <div className="flex-1 min-w-0">
              <div className="text-white text-xs font-semibold truncate">{displayName}</div>
              <div className="flex items-center gap-1">
                <div className="w-1.5 h-1.5 rounded-full" style={{ background: '#10B981' }} />
                <span style={{ color: '#475569', fontSize: '10px' }}>{roleLabel}</span>
              </div>
            </div>
          </div>
          <motion.button whileHover={{ x: 2 }} whileTap={{ scale: 0.97 }}
            onClick={handleLogout} disabled={closing}
            className="w-full flex items-center gap-3 px-3 py-2 rounded-xl text-xs transition-colors duration-200 font-medium"
            style={{ color: '#EF4444' }}
            onMouseEnter={e => { e.currentTarget.style.background = 'rgba(239,68,68,0.08)'; }}
            onMouseLeave={e => { e.currentTarget.style.background = 'transparent'; }}>
            <LogOut size={14} />
            {closing?'Cerrando sesión…':'Cerrar sesión'}
          </motion.button>
          {logoutError&&<p className="px-3 text-xs text-red-300" role="alert">{logoutError}</p>}
        </div>
      </aside>

      {/* Main content */}
      <div className="flex-1 flex flex-col overflow-hidden min-w-0">
        {/* Topbar */}
        <header
          className="flex items-center gap-4 px-4 lg:px-6 h-16 flex-shrink-0"
          style={{
            background: darkMode ? '#111827' : 'white',
            borderBottom: darkMode ? '1px solid rgba(255,255,255,0.05)' : '1px solid #E2E8F0',
            boxShadow: darkMode ? 'none' : '0 1px 8px rgba(0,0,0,0.06)',
          }}
        >
          <button className="lg:hidden p-2 rounded-xl transition-colors duration-200"
            style={{ color: darkMode ? '#64748B' : '#94A3B8' }}
            onMouseEnter={e => { e.currentTarget.style.background = darkMode ? 'rgba(255,255,255,0.06)' : '#F1F5F9'; }}
            onMouseLeave={e => { e.currentTarget.style.background = 'transparent'; }}
            onClick={() => setSidebarOpen(true)} aria-label="Abrir menú" aria-expanded={sidebarOpen}>
            <Menu size={18} />
          </button>

          {/* In-process live counter */}
          <div className="hidden sm:flex items-center gap-3">
            <div>
              <h1 className="text-sm font-semibold" style={{ color: darkMode ? '#F1F5F9' : '#1E293B' }}>{currentTitle}</h1>
            </div>
            {inProcessCount > 0 && (
              <motion.div initial={{ opacity: 0, scale: 0.8 }} animate={{ opacity: 1, scale: 1 }}
                className="flex items-center gap-1.5 px-2.5 py-1 rounded-full"
                style={{ background: darkMode ? 'rgba(245,158,11,0.12)' : '#FFFBEB', border: '1px solid rgba(245,158,11,0.25)' }}>
                <motion.div animate={{ opacity: [1, 0.2, 1] }} transition={{ duration: 1.2, repeat: Infinity }}
                  className="w-1.5 h-1.5 rounded-full" style={{ background: '#F59E0B' }} />
                <span className="text-xs font-semibold" style={{ color: '#F59E0B' }}>{inProcessCount} en proceso</span>
              </motion.div>
            )}
            {activeDeliveriesCount > 0 && (
              <motion.div initial={{ opacity: 0, scale: 0.8 }} animate={{ opacity: 1, scale: 1 }}
                className="flex items-center gap-1.5 px-2.5 py-1 rounded-full"
                style={{ background: darkMode ? 'rgba(37,99,235,0.12)' : '#EFF6FF', border: '1px solid rgba(37,99,235,0.2)' }}>
                <Truck size={11} style={{ color: '#2563EB' }} />
                <span className="text-xs font-semibold" style={{ color: '#2563EB' }}>{activeDeliveriesCount} en ruta</span>
              </motion.div>
            )}
          </div>

          <div className="flex items-center gap-2 ml-auto">
            {/* Dark mode */}
            <motion.button whileHover={{ scale: 1.05 }} whileTap={{ scale: 0.95 }}
              onClick={toggleDarkMode} aria-label={darkMode?'Activar tema claro':'Activar tema oscuro'}
              className="w-9 h-9 rounded-xl flex items-center justify-center transition-colors duration-200"
              style={{ background: darkMode ? 'rgba(255,255,255,0.06)' : '#F1F5F9', color: darkMode ? '#F59E0B' : '#64748B' }}>
              {darkMode ? <Sun size={15} /> : <Moon size={15} />}
            </motion.button>

            {/* Notifications */}
            <div className="relative">
              <motion.button whileHover={{ scale: 1.05 }} whileTap={{ scale: 0.95 }}
                onClick={() => setShowNotifications(v => !v)}
                className="w-9 h-9 rounded-xl flex items-center justify-center transition-colors duration-200 relative"
                style={{ background: darkMode ? 'rgba(255,255,255,0.06)' : '#F1F5F9', color: darkMode ? '#94A3B8' : '#64748B' }}>
                <Bell size={15} />
                {totalNotifications > 0 && (
                  <motion.span
                    initial={{ scale: 0 }} animate={{ scale: 1 }}
                    className="absolute -top-0.5 -right-0.5 w-4 h-4 rounded-full flex items-center justify-center text-white"
                    style={{ background: '#EF4444', fontSize: '9px', fontWeight: 700 }}>
                    {totalNotifications}
                  </motion.span>
                )}
              </motion.button>

              <AnimatePresence>
                {showNotifications && (
                  <motion.div
                    initial={{ opacity: 0, y: -8, scale: 0.96 }}
                    animate={{ opacity: 1, y: 0, scale: 1 }}
                    exit={{ opacity: 0, y: -8, scale: 0.96 }}
                    transition={{ duration: 0.15 }}
                    className="absolute right-0 top-11 z-50 w-72 rounded-2xl overflow-hidden"
                    style={{
                      background: darkMode ? '#1E293B' : 'white',
                      border: darkMode ? '1px solid rgba(255,255,255,0.08)' : '1px solid #E2E8F0',
                      boxShadow: '0 20px 48px rgba(0,0,0,0.2)',
                    }}>
                    <div className="px-4 py-3 flex items-center justify-between" style={{ borderBottom: darkMode ? '1px solid rgba(255,255,255,0.06)' : '1px solid #F1F5F9' }}>
                      <span className="text-sm font-semibold" style={{ color: darkMode ? '#F1F5F9' : '#1E293B' }}>Notificaciones</span>
                      {totalNotifications > 0 && (
                        <span className="text-xs px-2 py-0.5 rounded-full text-white" style={{ background: '#EF4444' }}>{totalNotifications}</span>
                      )}
                    </div>
                    {notifications.map(n => (
                      <div key={n.id} className="px-4 py-3 flex gap-3 items-start transition-colors duration-150 cursor-pointer"
                        style={{ borderBottom: darkMode ? '1px solid rgba(255,255,255,0.04)' : '1px solid #F8FAFC' }}
                        onMouseEnter={e => { e.currentTarget.style.background = darkMode ? 'rgba(255,255,255,0.03)' : '#F8FAFC'; }}
                        onMouseLeave={e => { e.currentTarget.style.background = 'transparent'; }}>
                        <div className="w-2 h-2 rounded-full mt-1.5 flex-shrink-0" style={{ background: n.dot }} />
                        <div className="flex-1">
                          <div className="text-xs" style={{ color: darkMode ? '#CBD5E1' : '#374151' }}>{n.text}</div>
                          <div className="text-xs mt-0.5" style={{ color: '#94A3B8' }}>{n.time}</div>
                        </div>
                      </div>
                    ))}
                    <div className="px-4 py-2.5 text-center">
                      <button className="text-xs font-medium" style={{ color: '#2563EB' }} onClick={()=>{setShowNotifications(false);navigate("/app/orders")}}>Ver todas</button>
                    </div>
                  </motion.div>
                )}
              </AnimatePresence>
            </div>

            {showProfile && <div className="account-popover absolute right-4 top-16 z-50 rounded-xl bg-white shadow-lg">{profile ?? <div className="account-card"><strong>{displayName}</strong><small>{roleLabel}</small></div>}</div>}
            {/* Avatar */}
            <button aria-label="Mi perfil" aria-expanded={showProfile} onClick={()=>setShowProfile(!showProfile)} className="header-person">
              <span className="header-person-name">{displayName}</span>
              <span className="header-person-icon">
              {photo?<img src={photo} alt="" referrerPolicy="no-referrer" className="size-full rounded-[inherit] object-cover"/>:<UserRound aria-hidden="true" size={18} strokeWidth={1.8}/>}
              </span>
            </button>
          </div>
        </header>

        {/* Page content */}
        <main className="flex-1 overflow-y-auto p-4 lg:p-6">
          <div className="space-y-4">{children}</div>
        </main>
      </div>
    </div>
  );
}
