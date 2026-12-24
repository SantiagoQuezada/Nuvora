import { useRef,useState } from 'react';
import { motion, AnimatePresence } from 'motion/react';
import { Plus, Trash2, Receipt, TrendingUp, TrendingDown, DollarSign } from 'lucide-react';
import {useConfirmation} from '../../components/useConfirmation'
import {useActionSuccess} from '../../components/ActionFeedback'
import {ExpenseFilters,ExpenseCharts,inPeriod,type Period} from './ExpenseAnalysis'
import {localDay, money} from '../../lib/formatting'
import type { Expense, ExpenseInput } from './legacyExpenseTypes'
import {categories,categoryColors} from './legacyExpenseCategories'
import { AddExpenseModal } from './AddExpenseModal'

const lightCategoryInk:Record<string,string>={Servicios:'#1d4ed8',Suministros:'#047857',
  Mantenimiento:'#92400e',Personal:'#6d28d9',Transporte:'#155e75',Otros:'#b91c1c'}
const darkCategoryInk:Record<string,string>={Servicios:'#a8c6ff',Suministros:'#6ee7b7',
  Mantenimiento:'#fcd34d',Personal:'#c4b5fd',Transporte:'#67e8f9',Otros:'#fca5a5'}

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
  const textMuted = darkMode ? '#B6C6DB' : '#526682';

  return (
    <div className="expense-board space-y-5">
      {confirmation}{status&&<p role="status">{status}</p>}
      {/* Balance summary */}
      <div className="grid grid-cols-1 sm:grid-cols-3 gap-4">
        {[
          { label: 'Ingresos totales', value: `${money(totalRevenue,currency)}`, color: darkMode?'#6ee7b7':'#047857', icon: TrendingUp, bg: '#DCFCE7' },
          { label: 'Gastos totales', value: `${money(totalExpenses,currency)}`, color: darkMode?'#fca5a5':'#b91c1c', icon: TrendingDown, bg: '#FEE2E2' },
          { label: 'Ganancia neta', value: `${money(netProfit,currency)}`, color: netProfit >= 0 ? (darkMode?'#a8c6ff':'#1d4ed8') : (darkMode?'#fca5a5':'#b91c1c'), icon: DollarSign, bg: netProfit >= 0 ? '#DBEAFE' : '#FEE2E2' },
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
                    background: filterCat === cat ? (lightCategoryInk[cat] ?? '#2563EB') : (darkMode ? 'rgba(255,255,255,0.06)' : 'white'),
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
                    {filtered.map(expense => (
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
                              style={{ background: `${categoryColors[expense.category]??'#64748b'}15`, color: (darkMode?darkCategoryInk:lightCategoryInk)[expense.category]??textMuted }}>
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
                          <span className="text-xs font-semibold" style={{ color: darkMode?'#fca5a5':'#b91c1c' }}>− {money(expense.amount,currency)}</span>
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
              <span className="text-xs font-bold" style={{ color: darkMode?'#fca5a5':'#b91c1c' }}>{money(totalExpenses,currency)}</span>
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
