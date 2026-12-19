import { createClient } from 'npm:@supabase/supabase-js@2.98.0'
import { readBytes, responseHeaders, validExpenseFile } from '../_shared/requests.ts'
import { configuredFileScan } from '../_shared/fileScan.ts'

Deno.serve(async request => {
  const { headers, allowed } = responseHeaders(request, Deno.env.get('NUVORA_ALLOWED_ORIGINS') ?? '', 'POST, OPTIONS', ', x-logo-shop')
  const reply = (status: number) => new Response(null, { status, headers })
  if (!allowed) return reply(403)
  if (request.method === 'OPTIONS') return reply(204)
  if (request.method !== 'POST') return reply(405)
  const token = request.headers.get('authorization')?.match(/^Bearer (\S+)$/i)?.[1]
  if (!token) return reply(401)
  const shop = request.headers.get('x-logo-shop') ?? ''
  if (!/^[a-f\d]{8}(?:-[a-f\d]{4}){3}-[a-f\d]{12}$/.test(shop)) return reply(400)
  const auth = { persistSession: false, autoRefreshToken: false }
  const url = Deno.env.get('SUPABASE_URL')!
  const caller = createClient(url, Deno.env.get('SUPABASE_ANON_KEY')!, {
    auth, global: { headers: { Authorization: 'Bearer ' + token } },
  })
  const { data: user, error: authError } = await caller.auth.getUser()
  if (authError || !user.user) return reply(401)
  const { data: role, error } = await caller.rpc('my_role', { p_laundry: shop })
  if (error || role !== 'owner') return reply(403)
  const { data: withinLimit, error: rateError } = await caller.rpc('consume_edge_limit', { p_action: 'staff-photo' })
  if (rateError || withinLimit !== true) return reply(rateError ? 503 : 429)
  const file = await readBytes(request, 73700).catch(() => null)
  if (!file || request.headers.get('content-type') !== 'image/jpeg' || !validExpenseFile(file, 'image/jpeg')) return reply(415)
  const verdict = await configuredFileScan(file, 'image/jpeg')
  if (verdict !== 'clean') return reply(verdict === 'unavailable' ? 503 : 415)
  const fingerprint = Array.from(new Uint8Array(await crypto.subtle.digest('SHA-256', file)),
    byte => byte.toString(16).padStart(2, '0')).join('')
  const admin = createClient(url, Deno.env.get('SUPABASE_SERVICE_ROLE_KEY')!, { auth })
  const { error: writeError } = await admin.rpc('record_logo_scan', { shop, actor_id: user.user.id, fingerprint })
  return reply(writeError ? 403 : 204)
})
