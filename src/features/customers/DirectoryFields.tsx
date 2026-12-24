import React, { useEffect,useId,useRef,useState } from 'react'
import { X, type LucideIcon } from 'lucide-react'

export function Modal({ open, onClose, title, children, darkMode,busy=false }: { open: boolean; onClose: () => void; title: string; children: React.ReactNode; darkMode: boolean;busy?:boolean }) {
  const ref=useRef<HTMLDialogElement>(null)
  const titleId=useId()
  useEffect(()=>{
    if(!open)return
    const dialog=ref.current
    dialog?.showModal()
    return ()=>dialog?.close()
  },[open])
  if(!open)return null
  function close(){if(!busy){ref.current?.close();onClose()}}
  return <dialog ref={ref} aria-labelledby={titleId} className="customer-dialog" data-theme={darkMode?'dark':'light'} onCancel={event=>{event.preventDefault();close()}}>
    <header><h2 id={titleId}>{title}</h2><button type="button" aria-label="Cerrar ventana" className="icon-control" disabled={busy} onClick={close}><X size={18}/></button></header>
    <div className="customer-dialog-body">{children}</div>
  </dialog>
}

export function InputField({ label, value, onChange, type = 'text', placeholder, icon: Icon, darkMode, options }: { label:string; value:string|undefined; onChange:(value:string)=>void; type?:string; placeholder?:string; icon?:LucideIcon; darkMode:boolean; options?:string[][] }) {
  const Control=options?'select':'input';
  const id=useId()
  const [focused, setFocused] = useState(false);
  return (
    <div>
      <label htmlFor={id} className="block text-xs font-medium mb-1.5" style={{ color: darkMode ? '#B6C6DB' : '#526682' }}>{label}</label>
      <div className="relative">
        {Icon && <Icon size={15} className="absolute left-3 top-1/2 -translate-y-1/2" style={{ color: focused ? '#2563EB' : (darkMode ? '#475569' : '#94A3B8') }} />}
        <Control
          id={id} type={type}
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
