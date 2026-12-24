import {useConfirmation} from '../../components/useConfirmation'
import {useActionSuccess} from '../../components/ActionFeedback'
import React, { useState } from 'react';
import { motion,useReducedMotion } from 'motion/react';
import { IdCard, Search, Plus, Edit2, Eye, Trash2, User, Phone, Mail, MapPin, Users } from 'lucide-react';
import {localDay, money} from '../../lib/formatting'
import { OrderHistoryCard } from './OrderHistoryCard'
import { Modal, InputField } from './DirectoryFields'
import {directoryPageKey,type Contact,type Customer,type Visit,type RemoteDirectory} from './customerTypes'
import {matchesCustomer} from './CustomerPicker'
type Props={remote?:RemoteDirectory;openHistory?:(id:string)=>void;customers:Customer[];currency:string;darkMode:boolean;canArchive:boolean;save:(form:Contact,editing:Customer|null)=>Promise<void>;archive:(c:Customer)=>Promise<void>;history:(c:Customer,page:number)=>Promise<Visit[]>}

const emptyForm = { name: '', phone: '', email: '', address: '',document_no:'',document_type:'cedula' as Contact['document_type'],district:'' };

export function Directory({customers,currency,darkMode,canArchive,save,archive,history,openHistory,remote}:Props) {
  const {ask,confirmation}=useConfirmation();
  const reducedMotion=useReducedMotion()
  const success=useActionSuccess()
  const [error,setError]=useState('');
  const [message,setMessage]=useState('');
  const [busy,setBusy]=useState(false);
  const [page,setPage]=useState(0);
  const [visits,setVisits]=useState<Visit[]>([]);
  const [historyState,setHistoryState]=useState('');
  const [search, setSearch] = useState('');
  const [directoryPage,setDirectoryPage]=useState(0)
  const request=remote?.request
  React.useEffect(()=>{request?.(search,directoryPage)},[request,search,directoryPage])
  const [showModal, setShowModal] = useState(false);
  const [showHistory, setShowHistory] = useState<Customer | null>(null);
  const [editing, setEditing] = useState<Customer | null>(null);
  const [form, setForm] = useState(emptyForm);
  const [searchFocused, setSearchFocused] = useState(false);

  React.useEffect(()=>{
    if(!showHistory)return;
    let active=true;setVisits([]);setHistoryState('Cargando órdenes…');
    history(showHistory,page).then(rows=>{if(active){setVisits(rows);setHistoryState('')}})
      .catch(()=>{if(active)setHistoryState('No se pudo cargar el historial.')});
    return ()=>{active=false}
  },[showHistory,page,history]);
  const pending=!!remote&&(remote.loading||remote.key!==directoryPageKey(search,directoryPage))
  const filtered = remote?(pending||remote.error?[]:customers):customers.filter(c=>matchesCustomer(c,search)||c.email.toLowerCase().includes(search.toLowerCase()))
  const count=remote?.total??filtered.length
  const stats=remote?remote.stats:{customers:customers.length,active:customers.filter(c=>c.lastOrder && localDay(new Date(c.lastOrder)).slice(0,7)===localDay(new Date()).slice(0,7)).length,orders:customers.reduce((s,c)=>s+c.totalOrders,0),spent:customers.reduce((s,c)=>s+c.totalSpent,0)}
  React.useEffect(()=>{if(remote&&!pending&&!remote.error&&directoryPage>Math.max(0,Math.ceil(count/25)-1))setDirectoryPage(Math.max(0,Math.ceil(count/25)-1))},[pending,remote?.error,directoryPage,count])

  const openAdd = () => { setError(''); setEditing(null); setForm(emptyForm); setShowModal(true); };
  const openEdit = (c: Customer) => { setError(''); setEditing(c); setForm({ name: c.name, phone: c.phone, email: c.email, address: c.address, district:c.district,document_no:c.document_no, document_type:c.document_type??"cedula" }); setShowModal(true); };

  async function handleSubmit(e:React.FormEvent){
    e.preventDefault();
    if(busy)return;
    const data={name:form.name.trim(),phone:form.phone.trim(),email:form.email.trim(),address:form.address.trim(),district:form.district.trim(),document_type:form.document_type??'cedula',document_no:form.document_no.replace(/[ -]/g,'').toUpperCase()};
    if(data.name.length<2 || data.name.length>120){setError('El nombre debe tener entre 2 y 120 caracteres.');return}
    if(data.phone && (!/^[+0-9 ().-]+$/.test(data.phone) || !/^\d{7,15}$/.test(data.phone.replace(/\D/g,'')))){setError('Introduce un teléfono con 7 a 15 dígitos.');return}
    if(data.email && (!/^[^\s@]+@[^\s@]+\.[^\s@]+$/.test(data.email)||data.email.length>254)){setError('Comprueba el correo electrónico.');return}
    if(data.document_no && !/^[A-Z0-9]{5,24}$/.test(data.document_no)){setError('El documento debe tener entre 5 y 24 letras o dígitos.');return}
    if(data.address.length>300 || data.district.length>100){setError('La dirección admite 300 caracteres y el sector admite 100.');return}
    if(data.document_no && customers.some(c=>c.id!==editing?.id && c.document_no===data.document_no && (c.document_type??"cedula")===data.document_type)){setError('Ya hay un cliente con ese documento.');return}
    if(editing && !await ask({title:'Editar cliente',message:'¿Guardar los cambios en la ficha de '+editing.name+'?',action:'Guardar cambios'}))return;
    setBusy(true);setError('');
    try{await save(data,editing);setShowModal(false);success(editing?'Cliente actualizado correctamente.':'Cliente creado correctamente.')}
    catch{setError('No se pudo guardar. Comprueba los datos y si el documento está registrado.')}
    finally{setBusy(false)}
  }
  async function remove(c:Customer){
    if(!await ask({title:'Retirar cliente',message:'¿Retirar a '+c.name+' del directorio? Se conservarán todas sus órdenes.',action:'Retirar cliente',danger:true}))return;
    setBusy(true);
    try{await archive(c);success('Cliente retirado correctamente. Se conservó su historial.')}
    catch{setMessage('No se pudo retirar el cliente. Actualiza el directorio y verifica tus permisos.')}
    finally{setBusy(false)}
  }
  const card = darkMode ? '#1E293B' : 'white';
  const border = darkMode ? 'rgba(255,255,255,0.06)' : '#E2E8F0';
  const textPrimary = darkMode ? '#F1F5F9' : '#1E293B';
  const textMuted = darkMode ? '#B6C6DB' : '#526682';

  return (
    <div className="space-y-5">
      {confirmation}
      {message && <p role="status">{message}</p>}
      <motion.div initial={reducedMotion?false:{opacity:0,y:-10}} animate={{ opacity: 1, y: 0 }} className="flex flex-col sm:flex-row gap-3 items-start sm:items-center justify-between">
        <div className="flex items-center gap-3 flex-1 max-w-md">
          <div className="relative flex-1">
            <Search size={15} className="absolute left-3 top-1/2 -translate-y-1/2" style={{ color: searchFocused ? '#2563EB' : '#94A3B8' }} />
            <input
              value={search}
              onChange={e => {setSearch(e.target.value);setDirectoryPage(0)}}
              aria-label="Buscar clientes"
              onFocus={() => setSearchFocused(true)}
              onBlur={() => setSearchFocused(false)}
              placeholder="Buscar por nombre, teléfono, correo o documento…"
              className="w-full pl-9 pr-4 py-2.5 rounded-xl text-sm outline-none transition-all duration-200"
              style={{
                background: card,
                border: searchFocused ? '1px solid #2563EB' : `1px solid ${border}`,
                boxShadow: searchFocused ? '0 0 0 3px rgba(37,99,235,0.12)' : darkMode ? '0 4px 16px rgba(0,0,0,0.2)' : '0 1px 4px rgba(0,0,0,0.06)',
                color: textPrimary,
              }}
            />
          </div>
        </div>
        <motion.button
          data-action="create"
          whileHover={{ scale: 1.02 }}
          whileTap={{ scale: 0.97 }}
          onClick={openAdd}
          className="flex items-center gap-2 px-4 py-2.5 rounded-xl text-sm font-medium text-white"
        >
          <Plus size={16} /> Nuevo Cliente
        </motion.button>
      </motion.div>

      {/* Stats */}
      <div className="grid grid-cols-2 lg:grid-cols-4 gap-3">
        {[
          { label: 'Total clientes', value: stats?.customers??'—', color: 'var(--nuvora-blue)' },
          { label: 'Activos este mes', value: stats?.active??'—', color: 'var(--nuvora-green)' },
          { label: 'Órdenes totales', value: stats?.orders??'—', color: 'var(--nuvora-amber)' },
          { label: 'Ingresos generados', value: stats?money(stats.spent,currency):'—', color: 'var(--nuvora-purple)' },
        ].map((stat, i) => (
          <motion.div
            key={stat.label}
            initial={reducedMotion?false:{opacity:0,y:12}} animate={{ opacity: 1, y: 0 }} transition={{ delay: i * 0.06 }}
            className="rounded-xl p-4"
            style={{ background: card, border: `1px solid ${border}`, boxShadow: darkMode ? '0 4px 16px rgba(0,0,0,0.2)' : '0 1px 4px rgba(0,0,0,0.06)' }}
          >
            <div className="text-lg font-bold" style={{ color: stat.color }}>{stat.value}</div>
            <div className="text-xs" style={{ color: textMuted }}>{stat.label}</div>
          </motion.div>
        ))}
      </div>

      {/* Table */}
      <motion.div
        initial={reducedMotion?false:{opacity:0,y:16}} animate={{ opacity: 1, y: 0 }} transition={{ delay: 0.2 }}
        className="rounded-2xl overflow-hidden"
        style={{ background: card, border: `1px solid ${border}`, boxShadow: darkMode ? '0 4px 16px rgba(0,0,0,0.2)' : '0 1px 4px rgba(0,0,0,0.06)' }}
      >
        <div className="px-6 py-4" style={{ borderBottom: `1px solid ${border}` }}>
          <div className="flex items-center gap-2">
            <Users size={16} style={{ color: '#2563EB' }} />
            <h3 className="text-sm font-semibold" style={{ color: textPrimary }}>
              Directorio de Clientes <span className="font-normal text-xs ml-1" style={{ color: textMuted }}>({count} registros)</span>
            </h3>
          </div>
        </div>
        {pending&&<p className="module-loading" role="status">Consultando clientes…</p>}
        {!pending&&remote?.error&&<p role="alert" className="error p-4">{remote.error} <button className="secondary" onClick={remote.retry}>Reintentar</button></p>}
        <div className="overflow-x-auto" tabIndex={0} role="region" aria-label="Directorio de clientes">
          <table className="w-full text-sm customer-directory-table">
            <thead>
              <tr style={{ borderBottom: `1px solid ${border}`, background: darkMode ? 'rgba(255,255,255,0.02)' : '#FAFAFA' }}>
                {['Cliente', 'Teléfono', 'Correo', 'Dirección', 'Órdenes', 'Total gastado', 'Acciones'].map(h => (
                  <th scope="col" key={h} className="text-left px-5 py-3 text-xs font-medium" style={{ color: textMuted }}>{h}</th>
                ))}
              </tr>
            </thead>
            <tbody>
                {filtered.map(c => (
                  <tr
                    key={c.id}
                    style={{ borderBottom: `1px solid ${border}` }}
                    onMouseEnter={e => { e.currentTarget.style.background = darkMode ? 'rgba(255,255,255,0.02)' : '#F8FAFC'; }}
                    onMouseLeave={e => { e.currentTarget.style.background = 'transparent'; }}
                    className="transition-colors duration-150"
                  >
                    <td className="px-5 py-3.5">
                      <div className="flex items-center gap-2.5">
                        <div className="w-8 h-8 rounded-full flex items-center justify-center text-xs font-semibold text-white flex-shrink-0"
                          style={{ background: `hsl(${(c.name.charCodeAt(0) * 137) % 360}, 60%, 50%)` }}>
                          {c.name.charAt(0)}
                        </div>
                        <div>
                          <div className="text-xs font-medium" style={{ color: textPrimary }}>{c.name}</div>
                          <div className="text-xs" style={{ color: textMuted }}>Desde {c.createdAt}</div>
                        </div>
                      </div>
                    </td>
                    <td className="px-5 py-3.5 text-xs" style={{ color: textPrimary }}>{c.phone}</td>
                    <td className="px-5 py-3.5 text-xs" style={{ color: textMuted }}>{c.email}</td>
                    <td className="px-5 py-3.5 text-xs max-w-[220px] break-words" style={{ color: textMuted }}>{c.address}</td>
                    <td className="px-5 py-3.5">
                      <span className="text-xs font-semibold px-2 py-1 rounded-lg" style={{ background: '#EFF6FF', color: '#2563EB' }}>{c.totalOrders}</span>
                    </td>
                    <td className="px-5 py-3.5 text-xs font-semibold" style={{ color: textPrimary }}>{money(c.totalSpent,currency)}</td>
                    <td className="px-5 py-3.5">
                      <div className="flex items-center gap-1">
                        <motion.button whileHover={{ scale: 1.1 }} whileTap={{ scale: 0.9 }}
                          data-action="view" aria-label={"Historial de "+c.name} onClick={() => {if(openHistory)openHistory(c.id);else {setPage(0);setShowHistory(c)}}}
                          className="h-7 rounded-lg flex items-center gap-1 px-2 text-xs font-medium transition-colors duration-150"
                          title="Ver historial">
                          <Eye size={13} />
                          <span>Historial</span>
                        </motion.button>
                        <motion.button whileHover={{ scale: 1.1 }} whileTap={{ scale: 0.9 }}
                          data-action="edit" aria-label={"Editar a "+c.name} onClick={() => openEdit(c)}
                          className="w-7 h-7 rounded-lg flex items-center justify-center transition-colors duration-150"
                          title="Editar">
                          <Edit2 size={13} />
                        </motion.button>
                        <motion.button whileHover={{ scale: 1.1 }} whileTap={{ scale: 0.9 }}
                          data-action="delete" aria-label={"Eliminar a "+c.name} disabled={busy || !canArchive} onClick={() => remove(c)}
                          className="w-7 h-7 rounded-lg flex items-center justify-center transition-colors duration-150"
                          title="Eliminar">
                          <Trash2 size={13} />
                        </motion.button>
                      </div>
                    </td>
                  </tr>
                ))}
            </tbody>
          </table>
          {remote&&count>25&&<footer className="order-list-pages"><button className="secondary" disabled={directoryPage===0||pending} onClick={()=>setDirectoryPage(p=>p-1)}>Anterior</button><span>Página {directoryPage+1} de {Math.ceil(count/25)}</span><button className="secondary" disabled={(directoryPage+1)*25>=count||pending} onClick={()=>setDirectoryPage(p=>p+1)}>Siguiente</button></footer>}
          {filtered.length === 0 && !pending && !remote?.error && (
            <div className="py-16 text-center">
              <Users size={32} style={{ color: textMuted, margin: '0 auto 12px' }} />
              <p className="text-sm" style={{ color: textMuted }}>No se encontraron clientes</p>
            </div>
          )}
        </div>
      </motion.div>

      {/* Add/Edit Modal */}
      <Modal open={showModal} busy={busy} onClose={() => setShowModal(false)} title={editing ? 'Editar Cliente' : 'Nuevo Cliente'} darkMode={darkMode}>
        <form onSubmit={handleSubmit} className="space-y-3">
          <InputField label="Nombre completo" value={form.name} onChange={(v: string) => setForm(f => ({ ...f, name: v }))} placeholder="Ej: María García López" icon={User} darkMode={darkMode} />
          <InputField label="Teléfono" value={form.phone} onChange={(v: string) => setForm(f => ({ ...f, phone: v }))} placeholder="Ej: 987-654-321" icon={Phone} darkMode={darkMode} />
          <InputField label="Correo electrónico" value={form.email} onChange={(v: string) => setForm(f => ({ ...f, email: v }))} type="email" placeholder="correo@email.com" icon={Mail} darkMode={darkMode} />
          <InputField label="Dirección" value={form.address} onChange={(v: string) => setForm(f => ({ ...f, address: v }))} placeholder="Av. Principal 123, Distrito" icon={MapPin} darkMode={darkMode} />
          <InputField label="Tipo de documento" value={form.document_type} onChange={(value:string)=>setForm(f=>({...f,document_type:value==='passport'?'passport':'cedula'}))} options={ [['cedula','Cédula'],['passport','Pasaporte']] } icon={IdCard} darkMode={darkMode}/>
          <InputField label={form.document_type==='passport'?'Número de pasaporte':'Número de cédula'} value={form.document_no} onChange={(v:string)=>setForm(f=>({...f,document_no:v}))} icon={User} darkMode={darkMode}/>
          <InputField label="Sector o distrito" value={form.district} onChange={(v:string)=>setForm(f=>({...f,district:v}))} icon={MapPin} darkMode={darkMode}/>
          {error && <p role="alert" className="error">{error}</p>}
          <div className="flex gap-2 pt-2">
            <button type="button" disabled={busy} onClick={() => setShowModal(false)}
              className="flex-1 py-2.5 rounded-xl text-sm font-medium transition-colors duration-200"
              style={{ background: darkMode ? 'rgba(255,255,255,0.06)' : '#F1F5F9', color: darkMode ? '#94A3B8' : '#64748B' }}>
              Cancelar
            </button>
            <motion.button disabled={busy} type="submit" whileHover={{ scale: 1.02 }} whileTap={{ scale: 0.97 }}
              className="flex-1 py-2.5 rounded-xl text-sm font-medium text-white"
              data-action={editing?'edit':'create'}>
              {editing ? 'Guardar cambios' : 'Crear cliente'}
            </motion.button>
          </div>
        </form>
      </Modal>

      {/* History Modal */}
      <Modal open={!!showHistory} onClose={() => setShowHistory(null)} title={`Historial — ${showHistory?.name}`} darkMode={darkMode}>
        {showHistory && (
          <div className="space-y-3">
            <div className="grid grid-cols-2 gap-3">
              {[
                { label: 'Total órdenes', value: showHistory.totalOrders, color: '#2563EB' },
                { label: 'Total gastado', value: money(showHistory.totalSpent,currency), color: '#10B981' },
              ].map(item => (
                <div key={item.label} className="rounded-xl p-3 text-center" style={{ background: darkMode ? 'rgba(255,255,255,0.04)' : '#F8FAFC' }}>
                  <div className="text-lg font-bold" style={{ color: item.color }}>{item.value}</div>
                  
            <div className="text-xs" style={{ color: darkMode ? '#64748B' : '#94A3B8' }}>{item.label}</div>
                </div>
              ))}
            </div>
            <div className="rounded-xl p-3" style={{ background: darkMode ? 'rgba(255,255,255,0.04)' : '#F8FAFC' }}>
              <div className="text-xs font-medium mb-2" style={{ color: darkMode ? '#94A3B8' : '#64748B' }}>Información de contacto</div>
              <div className="space-y-1.5">
                <div className="flex items-center gap-2 text-xs" style={{ color: darkMode ? '#CBD5E1' : '#374151' }}><Phone size={12} style={{ color: '#2563EB' }} /> {showHistory.phone}</div>
                <div className="flex items-center gap-2 text-xs" style={{ color: darkMode ? '#CBD5E1' : '#374151' }}><Mail size={12} style={{ color: '#2563EB' }} /> {showHistory.email}</div>
                <div className="flex items-center gap-2 text-xs" style={{ color: darkMode ? '#CBD5E1' : '#374151' }}><MapPin size={12} style={{ color: '#2563EB' }} /> {showHistory.address}</div>
              </div>
            </div>
            <div className="text-xs" style={{color:textMuted}}>{showHistory.document_type==="passport"?"Pasaporte":"Cédula"}: {showHistory.document_no || 'Sin registrar'} · Sector: {showHistory.district || 'Sin registrar'}</div>
            <section><h3 className="text-sm font-semibold">Órdenes del cliente</h3>
              {historyState || (!visits.length && <p>No hay órdenes en esta página.</p>)}
              <div className="mt-2 space-y-3">{visits.slice(0,20).map(visit=><OrderHistoryCard key={visit.id} visit={visit} currency={currency}/>)}</div>
              <div className="flex justify-between"><button disabled={!page} onClick={()=>setPage(page-1)}>Anterior</button><button disabled={!!historyState || visits.length<21} onClick={()=>setPage(page+1)}>Siguiente</button></div>
            </section>
<div className="text-xs" style={{ color: darkMode ? '#64748B' : '#94A3B8' }}>Cliente desde: {showHistory.createdAt}</div>
          </div>
        )}
      </Modal>
    </div>
  );
}
