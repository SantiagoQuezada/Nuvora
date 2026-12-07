import React, { useRef,useState } from 'react';
import { motion, AnimatePresence } from 'motion/react';
import { Plus, X, Trash2, Receipt, TrendingUp, TrendingDown, DollarSign, Tag, FileText } from 'lucide-react';
import {useConfirmation} from '../../components/useConfirmation'
import {useActionSuccess} from '../../components/ActionFeedback'
import {ExpenseFilters,ExpenseCharts,inPeriod,type Period} from './ExpenseAnalysis'
import {localDay,money} from '../../lib/supabase'
export type Expense={id:string;category:string;description:string;amount:number;date:string;notes?:string|null;branchName?:string}
export type ExpenseInput=Omit<Expense,'id'>

const categories = ['Servicios', 'Suministros', 'Mantenimiento', 'Personal', 'Transporte', 'Otros'];
const categoryColors: Record<string, string> = {
  'Servicios': '#2563EB',
  'Suministros': '#10B981',
  'Mantenimiento': '#F59E0B',
  'Personal': '#8B5CF6',
  'Otros': '#EF4444', 'Transporte':'#06B6D4',
};

const emptyForm = { category: 'Servicios', description: '', amount: '', date: '', notes: '' };

function AddExpenseModal({ open, onClose, onAdd, darkMode,currency }: {
  open: boolean; onClose: () => void; onAdd: (e: ExpenseInput) => Promise<void>; currency:string; darkMode: boolean;
}) {
  const [form, setForm] = useState({...emptyForm,date:localDay(new Date())});
  const [focused, setFocused] = useState('');

  const [busy,setBusy]=useState(false);
  const [error,setError]=useState('');
  const handleSubmit = async (e: React.FormEvent) => {
    e.preventDefault();
    if(busy)return;
    if(form.description.trim().length<3){setError('Escribe una descripción de al menos tres caracteres.');return}
    setBusy(true);setError('');
    try{await onAdd({...form,description:form.description.trim(),amount:Number(form.amount)});onClose()}catch{setError('No se pudo registrar el gasto. Revisa la conexión y vuelve a intentarlo.')}finally{setBusy(false)}
  };

  const card = darkMode ? '#1E293B' : 'white';
  const border = darkMode ? 'rgba(255,255,255,0.08)' : '#E2E8F0';
  const textPrimary = darkMode ? '#F1F5F9' : '#1E293B';
  const textMuted = darkMode ? '#64748B' : '#94A3B8';
  const inputBg = darkMode ? 'rgba(255,255,255,0.05)' : '#F8FAFC';
  const getInputStyle = (f: string) => ({
    background: inputBg,
    border: focused === f ? '1px solid #2563EB' : `1px solid ${border}`,
    color: textPrimary,
    boxShadow: focused === f ? '0 0 0 3px rgba(37,99,235,0.12)' : 'none',
  });

  if (!open) return null;
  return (
    <AnimatePresence>
      <motion.div initial={{ opacity: 0 }} animate={{ opacity: 1 }} exit={{ opacity: 0 }}
        className="fixed inset-0 z-50 flex items-center justify-center p-4"
        style={{ background: 'rgba(0,0,0,0.5)', backdropFilter: 'blur(4px)' }}
        onClick={()=>{if(!busy)onClose()}}>
        <motion.div initial={{ opacity: 0, scale: 0.95, y: 16 }} animate={{ opacity: 1, scale: 1, y: 0 }}
          exit={{ opacity: 0, scale: 0.95, y: 16 }} transition={{ duration: 0.2 }}
          onClick={e => e.stopPropagation()}
          className="w-full max-w-md rounded-2xl max-h-[92dvh] overflow-y-auto"
          style={{ background: card, border: `1px solid ${border}`, boxShadow: '0 24px 64px rgba(0,0,0,0.25)' }}>
          <div className="flex items-center justify-between px-6 py-4" style={{ borderBottom: `1px solid ${border}` }}>
            <h2 className="text-sm font-semibold" style={{ color: textPrimary }}>Registrar gasto</h2>
            <button onClick={()=>{if(!busy)onClose()}} className="w-7 h-7 rounded-lg flex items-center justify-center" style={{ color: '#64748B' }}><X size={15} /></button>
          </div>
          <form onSubmit={handleSubmit} className="px-6 py-4 space-y-3">
            <div>
              <label className="block text-xs font-medium mb-1.5" style={{ color: textMuted }}>Categoría</label>
              <div className="grid grid-cols-3 gap-1.5">
                {categories.map(cat => (
                  <motion.button key={cat} type="button" whileTap={{ scale: 0.96 }}
                    onClick={() => setForm(f => ({ ...f, category: cat }))}
                    className="py-2 rounded-xl text-xs font-medium transition-all duration-150"
                    style={{
                      background: form.category === cat ? `${categoryColors[cat]}18` : (darkMode ? 'rgba(255,255,255,0.04)' : '#F8FAFC'),
                      border: form.category === cat ? `1px solid ${categoryColors[cat]}50` : `1px solid ${border}`,
                      color: form.category === cat ? categoryColors[cat] : textMuted,
                    }}>
                    {cat==='Personal'?'Personal · sueldos':cat}
                  </motion.button>
                ))}
              </div>
            </div>
            <div>
              <label className="block text-xs font-medium mb-1.5" style={{ color: textMuted }}>Descripción</label>
              <div className="relative">
                <FileText size={14} className="absolute left-3 top-1/2 -translate-y-1/2" style={{ color: focused === 'desc' ? '#2563EB' : '#94A3B8' }} />
                <input aria-label="Descripción" maxLength={180} type="text" value={form.description} onChange={e => setForm(f => ({ ...f, description: e.target.value }))}
                  onFocus={() => setFocused('desc')} onBlur={() => setFocused('')}
                  placeholder="Ej: Factura de agua - Marzo"
                  className="w-full pl-9 pr-3 py-2.5 rounded-xl text-sm outline-none transition-all duration-200"
                  style={getInputStyle('desc')} required />
              </div>
            </div>
            <div className="grid grid-cols-2 gap-3">
              <div>
                <label className="block text-xs font-medium mb-1.5" style={{ color: textMuted }}>Monto ({currency})</label>
                <div className="relative">
                  <DollarSign size={14} className="absolute left-3 top-1/2 -translate-y-1/2" style={{ color: focused === 'amount' ? '#2563EB' : '#94A3B8' }} />
                  <input aria-label="Monto" type="number" step="0.01" min="0.01" max="9999999999.99" value={form.amount} onChange={e => setForm(f => ({ ...f, amount: e.target.value }))}
                    onFocus={() => setFocused('amount')} onBlur={() => setFocused('')}
                    placeholder="0.00" className="w-full pl-9 pr-3 py-2.5 rounded-xl text-sm outline-none transition-all duration-200"
                    style={getInputStyle('amount')} required />
                </div>
              </div>
              <div>
                <label className="block text-xs font-medium mb-1.5" style={{ color: textMuted }}>Fecha</label>
                <input aria-label="Fecha del gasto" required type="date" value={form.date} onChange={e => setForm(f => ({ ...f, date: e.target.value }))}
                  className="w-full px-3 py-2.5 rounded-xl text-sm outline-none"
                  style={{ background: inputBg, border: `1px solid ${border}`, color: textPrimary }} />
              </div>
            </div>
            <div>
              <label className="block text-xs font-medium mb-1.5" style={{ color: textMuted }}>Notas (opcional)</label>
              <textarea aria-label="Notas" maxLength={600} value={form.notes} onChange={e => setForm(f => ({ ...f, notes: e.target.value }))}
                rows={2} placeholder="Información adicional..."
                className="w-full px-3 py-2 rounded-xl text-xs outline-none resize-none"
                style={{ background: inputBg, border: `1px solid ${border}`, color: textPrimary }} />
            </div>
            <div className="flex gap-2 pt-1">
              <button type="button" onClick={()=>{if(!busy)onClose()}}
                className="flex-1 py-2.5 rounded-xl text-sm font-medium"
                style={{ background: darkMode ? 'rgba(255,255,255,0.06)' : '#F1F5F9', color: textMuted }}>
                Cancelar
              </button>
              {error&&<p role="alert">{error}</p>}
              <motion.button data-action="create" disabled={busy} type="submit" whileHover={{ scale: 1.02 }} whileTap={{ scale: 0.97 }}
                className="flex-1 py-2.5 rounded-xl text-sm font-medium text-white">
                Registrar gasto
              </motion.button>
            </div>
          </form>
        </motion.div>
      </motion.div>
    </AnimatePresence>
  );
}

export function ExpenseBoard({expenses,revenue,addExpense,remove,darkMode,currency,canCreate=true}:{canCreate?:boolean;expenses:Expense[];revenue:number;addExpense:(data:ExpenseInput)=>Promise<void>;remove:(id:string)=>Promise<void>;darkMode:boolean;currency:string}) {
  const {ask,confirmation}=useConfirmation();
  const success=useActionSuccess()
  const [status,setStatus]=useState('');
  const [period,setPeriod]=useState<Period>({mode:'all',day:localDay(new Date()),month:localDay(new Date()).slice(0,7),year:localDay(new Date()).slice(0,4),from:localDay(new Date()),to:localDay(new Date())});
  const deleting=useRef(false)
  const [removing,setRemoving]=useState(false)
  async function deleteExpense(expense:Expense){
    if(deleting.current)return
    deleting.current=true
    setRemoving(true)
    try{
      if(!await ask({title:'Eliminar gasto',message:'¿Eliminar '+expense.description+' por '+money(expense.amount,currency)+'?',action:'Eliminar gasto',danger:true}))return
      setStatus('')
      await remove(expense.id)
      success('Gasto eliminado correctamente.')
    }catch{setStatus('No se pudo eliminar el gasto.')}
    finally{deleting.current=false;setRemoving(false)}
  }
  const [showModal, setShowModal] = useState(false);
  const [filterCat, setFilterCat] = useState('Todas');

  const totalExpenses = expenses.reduce((s, e) => s + e.amount, 0);
  const totalRevenue = revenue;
  const netProfit = totalRevenue - totalExpenses;

  const filtered = expenses.filter(e=>(filterCat==='Todas'||filterCat===e.category)&&inPeriod(e.date,period));

  const pieData = categories.map(cat => ({
    name: cat,
    value: expenses.filter(e => e.category === cat).reduce((s, e) => s + e.amount, 0),
    color: categoryColors[cat],
  })).filter(d => d.value > 0);

  const card = darkMode ? '#1E293B' : 'white';
  const border = darkMode ? 'rgba(255,255,255,0.06)' : '#E2E8F0';
  const textPrimary = darkMode ? '#F1F5F9' : '#1E293B';
  const textMuted = darkMode ? '#64748B' : '#94A3B8';

  return (
    <div className="expense-board space-y-5">
      {confirmation}{status&&<p role="status">{status}</p>}
      {/* Balance summary */}
      <div className="grid grid-cols-1 sm:grid-cols-3 gap-4">
        {[
          { label: 'Ingresos totales', value: `${money(totalRevenue,currency)}`, color: '#10B981', icon: TrendingUp, bg: '#DCFCE7' },
          { label: 'Gastos totales', value: `${money(totalExpenses,currency)}`, color: '#EF4444', icon: TrendingDown, bg: '#FEE2E2' },
          { label: 'Ganancia neta', value: `${money(netProfit,currency)}`, color: netProfit >= 0 ? '#2563EB' : '#EF4444', icon: DollarSign, bg: netProfit >= 0 ? '#DBEAFE' : '#FEE2E2' },
        ].map((item, i) => {
          const Icon = item.icon;
          return (
            <motion.div key={item.label} initial={{ opacity: 0, y: 16 }} animate={{ opacity: 1, y: 0 }} transition={{ delay: i * 0.07 }}
              whileHover={{ y: -2 }}
              className="rounded-2xl p-5" style={{ background: card, border: `1px solid ${border}`, boxShadow: darkMode ? '0 4px 16px rgba(0,0,0,0.2)' : '0 1px 4px rgba(0,0,0,0.06)' }}>
              <div className="w-9 h-9 rounded-xl flex items-center justify-center mb-3" style={{ background: item.bg }}>
                <Icon size={16} style={{ color: item.color }} />
              </div>
              <div className="text-xl font-bold mb-0.5" style={{ color: item.color }}>{item.value}</div>
              <div className="text-xs" style={{ color: textMuted }}>{item.label}</div>
            </motion.div>
          );
        })}
      </div>

      <ExpenseFilters period={period} change={setPeriod}/>
      <div className="grid grid-cols-1 lg:grid-cols-3 gap-4">
        {/* Expenses table */}
        <div className="lg:col-span-2 min-w-0 space-y-3">
          {/* Toolbar */}
          <div className="flex flex-col sm:flex-row flex-wrap gap-3 items-start sm:items-center">
            <div className="flex flex-wrap gap-1.5">
              {['Todas', ...categories].map(cat => (
                <motion.button key={cat} whileHover={{ scale: 1.03 }} whileTap={{ scale: 0.97 }}
                  aria-pressed={filterCat===cat} onClick={() => setFilterCat(cat)}
                  className="px-3 py-1.5 rounded-xl text-xs font-medium transition-all duration-200"
                  style={{
                    background: filterCat === cat ? (cat === 'Todas' ? '#2563EB' : `${categoryColors[cat] || '#2563EB'}`) : (darkMode ? 'rgba(255,255,255,0.06)' : 'white'),
                    color: filterCat === cat ? 'white' : textMuted,
                    border: `1px solid ${filterCat === cat ? 'transparent' : border}`,
                  }}>
                  {cat}
                </motion.button>
              ))}
            </div>
            <motion.button data-action="create" whileHover={{ scale: 1.02 }} whileTap={{ scale: 0.97 }}
              disabled={!canCreate} onClick={() => setShowModal(true)}
              className="sm:ml-auto flex items-center gap-2 px-4 py-2.5 rounded-xl text-sm font-medium text-white">
              <Plus size={16} /> Registrar gasto
            </motion.button>
          </div>

          <motion.div initial={{ opacity: 0, y: 16 }} animate={{ opacity: 1, y: 0 }} transition={{ delay: 0.15 }}
            className="rounded-2xl overflow-hidden"
            style={{ background: card, border: `1px solid ${border}`, boxShadow: darkMode ? '0 4px 16px rgba(0,0,0,0.2)' : '0 1px 4px rgba(0,0,0,0.06)' }}>
            <div className="px-6 py-4" style={{ borderBottom: `1px solid ${border}` }}>
              <h3 className="text-sm font-semibold" style={{ color: textPrimary }}>
                Registro de Gastos <span className="font-normal text-xs" style={{ color: textMuted }}>({filtered.length})</span>
              </h3>
            </div>
            <div className="overflow-x-auto">
              <table className="w-full text-sm">
                <thead>
                  <tr style={{ borderBottom: `1px solid ${border}`, background: darkMode ? 'rgba(255,255,255,0.02)' : '#FAFAFA' }}>
                    {['Categoría', 'Descripción', 'Fecha', 'Monto', ''].map(h => (
                      <th key={h} className="text-left px-5 py-3 text-xs font-medium" style={{ color: textMuted }}>{h}</th>
                    ))}
                  </tr>
                </thead>
                <tbody>
                  <AnimatePresence>
                    {filtered.map((expense, i) => (
                      <motion.tr key={expense.id}
                        initial={{ opacity: 0, x: -8 }} animate={{ opacity: 1, x: 0 }} exit={{ opacity: 0, x: -8 }}
                        transition={{ duration: 0.12 }}
                        style={{ borderBottom: `1px solid ${border}` }}
                        onMouseEnter={e => { e.currentTarget.style.background = darkMode ? 'rgba(255,255,255,0.02)' : '#F8FAFC'; }}
                        onMouseLeave={e => { e.currentTarget.style.background = 'transparent'; }}
                        className="transition-colors duration-150">
                        <td className="px-5 py-3.5">
                          <span className="flex items-center gap-1.5">
                            <div className="w-2 h-2 rounded-full" style={{ background: categoryColors[expense.category] }} />
                            <span className="text-xs font-medium px-2 py-0.5 rounded-lg"
                              style={{ background: `${categoryColors[expense.category]}15`, color: categoryColors[expense.category] }}>
                              {expense.category}
                            </span>
                          </span>
                        </td>
                        <td className="px-5 py-3.5">
                          <div className="text-xs font-medium" style={{ color: textPrimary }}>{expense.description}</div>
                          {expense.branchName&&<div className="text-xs text-blue-600">{expense.branchName}</div>}
                          {expense.notes && <div className="text-xs" style={{ color: textMuted }}>{expense.notes}</div>}
                        </td>
                        <td className="px-5 py-3.5 text-xs" style={{ color: textMuted }}>{expense.date}</td>
                        <td className="px-5 py-3.5">
                          <span className="text-xs font-semibold" style={{ color: '#EF4444' }}>− {money(expense.amount,currency)}</span>
                        </td>
                        <td className="px-5 py-3.5">
                          <motion.button whileHover={{ scale: 1.1 }} whileTap={{ scale: 0.9 }}
                            data-action="delete" disabled={removing} aria-label={'Eliminar '+expense.description} onClick={() => deleteExpense(expense)}
                            className="w-7 h-7 rounded-lg flex items-center justify-center transition-colors duration-150">
                            <Trash2 size={13} />
                          </motion.button>
                        </td>
                      </motion.tr>
                    ))}
                  </AnimatePresence>
                </tbody>
              </table>
              {filtered.length === 0 && (
                <div className="py-12 text-center">
                  <Receipt size={28} style={{ color: textMuted, margin: '0 auto 8px' }} />
                  <p className="text-xs" style={{ color: textMuted }}>No hay gastos en esta categoría</p>
                </div>
              )}
            </div>
          </motion.div>
        </div>

        <aside className="min-w-0 space-y-4">
        <motion.div initial={{ opacity: 0, y: 16 }} animate={{ opacity: 1, y: 0 }} transition={{ delay: 0.2 }}
          className="rounded-2xl p-5"
          style={{ background: card, border: `1px solid ${border}`, boxShadow: darkMode ? '0 4px 16px rgba(0,0,0,0.2)' : '0 1px 4px rgba(0,0,0,0.06)' }}>
          <h3 className="text-sm font-semibold mb-1" style={{ color: textPrimary }}>Gastos por categoría</h3>
          <p className="text-xs mb-4" style={{ color: textMuted }}>Distribución general · Todo el historial</p>
          <div role="img" aria-label="Distribución general por categoría" className="mx-auto my-6 size-[150px] rounded-full" style={{background:pieData.length?'conic-gradient('+pieData.map((d,i)=>{const start=pieData.slice(0,i).reduce((n,v)=>n+v.value,0);return d.color+' '+start/totalExpenses*100+'% '+(start+d.value)/totalExpenses*100+'%'}).join(',')+')':'#e2e8f0'}}/>
          <div className="space-y-2.5 mt-3">
            {pieData.map(d => (
              <div key={d.name} className="flex items-center gap-2">
                <div className="w-2.5 h-2.5 rounded-sm flex-shrink-0" style={{ background: d.color }} />
                <span className="text-xs flex-1" style={{ color: textPrimary }}>{d.name}</span>
                <span className="text-xs font-semibold" style={{ color: textMuted }}>{money(d.value,currency)}</span>
              </div>
            ))}
            <div className="pt-2 flex items-center justify-between" style={{ borderTop: `1px solid ${border}` }}>
              <span className="text-xs font-semibold" style={{ color: textPrimary }}>Total</span>
              <span className="text-xs font-bold" style={{ color: '#EF4444' }}>{money(totalExpenses,currency)}</span>
            </div>
          </div>
        </motion.div>
        <ExpenseCharts rows={filtered} currency={currency} period={period}/>
        </aside>
      </div>
      {showModal&&<AddExpenseModal currency={currency} open={showModal} onClose={() => setShowModal(false)} onAdd={async expense=>{await addExpense(expense);success('Gasto registrado correctamente.')}} darkMode={darkMode} />}
    </div>
  );
}
