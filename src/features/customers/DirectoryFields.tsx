import React, { useState } from 'react'
import { motion, AnimatePresence } from 'motion/react'
import { X, type LucideIcon } from 'lucide-react'

export function Modal({ open, onClose, title, children, darkMode }: { open: boolean; onClose: () => void; title: string; children: React.ReactNode; darkMode: boolean }) {
  if (!open) return null;
  return (
    <AnimatePresence>
      {open && (
        <motion.div
          initial={{ opacity: 0 }} animate={{ opacity: 1 }} exit={{ opacity: 0 }}
          className="fixed inset-0 z-50 flex items-center justify-center p-4"
          style={{ background: 'rgba(0,0,0,0.5)', backdropFilter: 'blur(4px)' }}
          onClick={onClose}
        >
          <motion.div
            initial={{ opacity: 0, scale: 0.95, y: 16 }}
            animate={{ opacity: 1, scale: 1, y: 0 }}
            exit={{ opacity: 0, scale: 0.95, y: 16 }}
            transition={{ duration: 0.2, ease: [0.16, 1, 0.3, 1] }}
            onClick={e => e.stopPropagation()}
            className="w-full max-w-md max-h-[90dvh] overflow-y-auto rounded-2xl"
            style={{
              background: darkMode ? '#1E293B' : 'white',
              border: darkMode ? '1px solid rgba(255,255,255,0.08)' : '1px solid #E2E8F0',
              boxShadow: '0 24px 64px rgba(0,0,0,0.25)',
            }}
          >
            <div className="flex items-center justify-between px-6 py-4" style={{ borderBottom: darkMode ? '1px solid rgba(255,255,255,0.06)' : '1px solid #F1F5F9' }}>
              <h2 className="text-sm font-semibold" style={{ color: darkMode ? '#F1F5F9' : '#1E293B' }}>{title}</h2>
              <button onClick={onClose} className="w-7 h-7 rounded-lg flex items-center justify-center transition-colors duration-200"
                style={{ color: '#64748B' }}
                onMouseEnter={e => { e.currentTarget.style.background = darkMode ? 'rgba(255,255,255,0.08)' : '#F1F5F9'; }}
                onMouseLeave={e => { e.currentTarget.style.background = 'transparent'; }}>
                <X size={15} />
              </button>
            </div>
            <div className="px-6 py-4">{children}</div>
          </motion.div>
        </motion.div>
      )}
    </AnimatePresence>
  );
}

export function InputField({ label, value, onChange, type = 'text', placeholder, icon: Icon, darkMode, options }: { label:string; value:string|undefined; onChange:(value:string)=>void; type?:string; placeholder?:string; icon?:LucideIcon; darkMode:boolean; options?:string[][] }) {
  const Control=options?'select':'input';
  const [focused, setFocused] = useState(false);
  return (
    <div>
      <label className="block text-xs font-medium mb-1.5" style={{ color: darkMode ? '#94A3B8' : '#64748B' }}>{label}</label>
      <div className="relative">
        {Icon && <Icon size={15} className="absolute left-3 top-1/2 -translate-y-1/2" style={{ color: focused ? '#2563EB' : (darkMode ? '#475569' : '#94A3B8') }} />}
        <Control
          aria-label={label} type={type}
          value={value}
          onChange={e => onChange(e.target.value)}
          onFocus={() => setFocused(true)}
          onBlur={() => setFocused(false)}
          placeholder={placeholder}
          children={options?.map(([key,title]:string[])=><option key={key} value={key}>{title}</option>)}
          className="w-full py-2.5 rounded-xl text-sm outline-none transition-all duration-200"
          style={{
            paddingLeft: Icon ? '36px' : '12px',
            paddingRight: '12px',
            background: darkMode ? 'rgba(255,255,255,0.05)' : '#F8FAFC',
            border: focused ? '1px solid #2563EB' : `1px solid ${darkMode ? 'rgba(255,255,255,0.08)' : '#E2E8F0'}`,
            boxShadow: focused ? '0 0 0 3px rgba(37,99,235,0.12)' : 'none',
            color: darkMode ? '#F1F5F9' : '#1E293B',
          }}
        />
      </div>
    </div>
  );
}
