import React, { useState } from 'react'
import { motion, AnimatePresence } from 'motion/react'
import { X, FileText, DollarSign } from 'lucide-react'
import { localDay } from '../../lib/formatting'
import type { ExpenseInput } from './legacyExpenseTypes'
import {categories,categoryColors} from './legacyExpenseCategories'

const emptyForm = { category: 'Servicios', description: '', amount: '', date: '', notes: '' };

export function AddExpenseModal({ open, onClose, onAdd, darkMode,currency }: {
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
