import { createClient } from 'npm:@supabase/supabase-js@2.98.0'
import { readBytes, responseHeaders, validExpenseFile } from '../_shared/requests.ts'

const limit = 10 * 1024 * 1024
const pathPattern = /^(?:[a-f0-9-]{36}\/){3}[a-f0-9-]{36}\.(pdf|jpg|png)$/
const contentTypes = { pdf: 'application/pdf', jpg: 'image/jpeg', png: 'image/png' }

Deno.serve(async request => {
  const { headers, allowed } = responseHeaders(
    request, Deno.env.get('NUVORA_ALLOWED_ORIGINS') ?? '', 'POST, OPTIONS', ', x-evidence-path, x-evidence-size',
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
  const { data: authorized, error } = await caller.rpc('may_upload_expense_evidence', { object_path: path, mime, bytes })
  if (error || authorized !== true) return reply(403, 'La reserva del comprobante no está disponible.')
  const { data: withinLimit, error: limitError } = await caller.rpc('consume_edge_limit', { p_action: 'expense-evidence' })
  if (limitError) return reply(503, 'No se pudo comprobar el límite de solicitudes.')
  if (withinLimit !== true) return reply(429, 'Espera antes de volver a intentarlo.')

  const file = await readBytes(request, bytes).catch(() => null)
  if (!file || file.length !== bytes || !validExpenseFile(file, mime)) {
    return reply(415, 'El contenido del archivo no corresponde al comprobante reservado.')
  }
  const storage = createClient(url, Deno.env.get('SUPABASE_SERVICE_ROLE_KEY')!, { auth }).storage.from('expense-evidence')
  const { error: uploadError } = await storage.upload(path, file, { upsert: false, contentType: mime, cacheControl: '0' })
  return uploadError ? reply(409, 'No se pudo guardar el comprobante.') : reply(201)
})
