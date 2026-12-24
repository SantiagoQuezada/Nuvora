import { createClient } from 'npm:@supabase/supabase-js@2.98.0'
import { readBytes, responseHeaders, validExpenseFile } from '../_shared/requests.ts'
import { configuredFileScan } from '../_shared/fileScan.ts'

const limit = 10 * 1024 * 1024
const pathPattern = /^(?:[a-f0-9-]{36}\/){3}[a-f0-9-]{36}\.(pdf|jpg|png)$/
const contentTypes = { pdf: 'application/pdf', jpg: 'image/jpeg', png: 'image/png' }

Deno.serve(async request => {
  const { headers, allowed } = responseHeaders(
    request, Deno.env.get('NUVORA_ALLOWED_ORIGINS') ?? '', 'POST, OPTIONS', ', x-evidence-path, x-evidence-size, x-evidence-sha256',
  )
  const reply = (status: number, error?: string) =>
    Response.json(error ? { error } : { saved: true }, { status, headers })
  if (!allowed) return reply(403, 'Origen no autorizado.')
  if (request.method === 'OPTIONS') return new Response(null, { status: 204, headers })
  if (request.method !== 'POST') return reply(405, 'Método no permitido.')
  const token = request.headers.get('authorization')?.match(/^Bearer (\S+)$/i)?.[1]
  if (!token) return reply(401, 'Inicia sesión.')
  const path = request.headers.get('x-evidence-path') ?? ''
  const extension = path.match(pathPattern)?.[1] as keyof typeof contentTypes | undefined
  const mime = request.headers.get('content-type') ?? ''
  const sizeHeader = request.headers.get('x-evidence-size') ?? ''
  const bytes = /^\d{1,8}$/.test(sizeHeader) ? Number(sizeHeader) : 0
  if (!extension || contentTypes[extension] !== mime || !bytes || bytes > limit) {
    return reply(400, 'Selecciona un PDF, JPG o PNG de hasta 10 MB.')
  }
  const auth = { persistSession: false, autoRefreshToken: false }
  const url = Deno.env.get('SUPABASE_URL')!
  const caller = createClient(url, Deno.env.get('SUPABASE_ANON_KEY')!, {
    auth, global: { headers: { Authorization: 'Bearer ' + token } },
  })
  const fingerprint = request.headers.get('x-evidence-sha256')
  if (fingerprint !== null && !/^[a-f0-9]{64}$/.test(fingerprint)) return reply(400, 'Firma de solicitud inválida.')
  const readStatus = () => caller.rpc('expense_evidence_status', { object_path: path, mime, bytes, fingerprint })
  const { data: status, error } = await readStatus()
  if (status === 'uploaded') return reply(200)
  if (error || status !== 'reserved') return reply(403, 'La reserva del comprobante no está disponible.')
  const { data: withinLimit, error: limitError } = await caller.rpc('consume_edge_limit', { p_action: 'expense-evidence' })
  if (limitError) return reply(503, 'No se pudo comprobar el límite de solicitudes.')
  if (withinLimit !== true) return reply(429, 'Espera antes de volver a intentarlo.')

  const file = await readBytes(request, bytes).catch(() => null)
  if (!file || file.length !== bytes || !validExpenseFile(file, mime)) {
    return reply(415, 'El contenido del archivo no corresponde al comprobante reservado.')
  }
  if (fingerprint !== null) {
    const digest = await crypto.subtle.digest('SHA-256', file)
    const computed = Array.from(new Uint8Array(digest), byte => byte.toString(16).padStart(2, '0')).join('')
    if (computed !== fingerprint) return reply(415, 'El archivo cambió después de reservar el comprobante.')
  }
  const verdict = await configuredFileScan(file, mime)
  if (verdict !== 'clean') return reply(verdict === 'unavailable' ? 503 : 415, 'El comprobante no superó la inspección de seguridad.')
  const storage = createClient(url, Deno.env.get('SUPABASE_SERVICE_ROLE_KEY')!, { auth }).storage.from('expense-evidence')
  const { error: uploadError } = await storage.upload(path, file, { upsert: false, contentType: mime, cacheControl: '0' })
  if (!uploadError) return reply(201)
  const { data: recovered } = await readStatus()
  return recovered === 'uploaded' ? reply(200) : reply(409, 'No se pudo guardar el comprobante.')
})
