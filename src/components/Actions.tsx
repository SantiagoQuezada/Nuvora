import { useState, type FormEvent, type ReactNode } from 'react'

export function ActionForm({ children, label, onSubmit }: {
  children: ReactNode; label: string; onSubmit: (fields: FormData) => Promise<void>
}) {
  const [busy, setBusy] = useState(false)
  const [error, setError] = useState('')
  async function submit(event: FormEvent<HTMLFormElement>) {
    event.preventDefault()
    const form = event.currentTarget
    setBusy(true)
    setError('')
    try {
      await onSubmit(new FormData(form))
      form.reset()
    } catch (failure) {
      setError(failure instanceof Error ? failure.message : 'No se pudo guardar.')
    } finally {
      setBusy(false)
    }
  }
  return <form onSubmit={submit}>
    <fieldset disabled={busy} className="form-grid">
      {children}<button className="primary self-end">{busy ? 'Guardando…' : label}</button>
    </fieldset>
    {error && <p role="alert" className="error">{error}</p>}
  </form>
}

export function field(data: FormData, key: string) {
  return String(data.get(key) ?? '').trim()
}

export function Empty({ children }: { children: ReactNode }) {
  return <p className="empty">{children}</p>
}
