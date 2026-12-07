import { useRef, useState, type FormEvent, type ReactNode } from 'react'
import {useActionSuccess,type ActionTone} from './ActionFeedback'
import {useConfirmation,type Question} from './useConfirmation'

export function ActionForm({ children, label, onSubmit,tone,confirm,success }: {
  children: ReactNode; label: string; onSubmit: (fields: FormData) => Promise<void>
  tone?:ActionTone;confirm?:Question;success?:string
}) {
  const pending=useRef(false)
  const notify=useActionSuccess()
  const {ask,confirmation}=useConfirmation()
  const [busy, setBusy] = useState(false)
  const [error, setError] = useState('')
  async function submit(event: FormEvent<HTMLFormElement>) {
    event.preventDefault()
    if(pending.current)return
    const form = event.currentTarget
    const fields=new FormData(form)
    pending.current=true
    setBusy(true)
    setError('')
    try {
      if(confirm&&!await ask(confirm))return
      await onSubmit(fields)
      form.reset()
      if(success)notify(success)
    } catch (failure) {
      setError(failure instanceof Error ? failure.message : 'No se pudo guardar.')
    } finally {
      pending.current=false
      setBusy(false)
    }
  }
  return <><form onSubmit={submit}>
    <fieldset disabled={busy} className="form-grid">
      {children}<button className="primary self-end" data-action={tone}>{busy ? 'Guardando…' : label}</button>
    </fieldset>
    {error && <p role="alert" className="error">{error}</p>}
  </form>{confirmation}</>
}

export function field(data: FormData, key: string) {
  return String(data.get(key) ?? '').trim()
}

export function Empty({ children }: { children: ReactNode }) {
  return <p className="empty">{children}</p>
}
