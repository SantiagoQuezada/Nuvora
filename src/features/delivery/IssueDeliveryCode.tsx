import { useEffect, useState } from 'react'
import { ActionForm } from '../../components/Actions'
import { client, result } from '../../lib/supabase'

export function IssueDeliveryCode({ laundryId, deliveryId }: { laundryId: string; deliveryId: string }) {
  const [code, setCode] = useState('')
  useEffect(() => {
    if (!code) return
    const timer = window.setTimeout(() => setCode(''),30 * 60 * 1000)
    return () => window.clearTimeout(timer)
  }, [code])
  if (code) return <div className="stack">
    <p>Código del cliente <strong>{code}</strong></p>
    <p className="muted">Comunícalo al cliente. Vence en 30 minutos.</p>
    <button className="secondary" onClick={() => setCode('')}>Ocultar código</button>
  </div>
  return <ActionForm label="Generar código" tone="advance" onSubmit={async () => {
    try {
      setCode(await result(client().rpc('issue_delivery_code',{ p_laundry: laundryId, p_delivery: deliveryId })))
    } catch {
      throw new Error('No se pudo generar el código. Verifica la asignación y si ya hay un código activo.')
    }
  }}>{null}</ActionForm>
}
