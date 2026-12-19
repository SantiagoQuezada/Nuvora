import { createClient } from '@supabase/supabase-js'

const url = import.meta.env.VITE_SUPABASE_URL
const key = import.meta.env.VITE_SUPABASE_PUBLISHABLE_KEY
export const db = url && typeof key === 'string' && key.startsWith('sb_publishable_')
  ? createClient(url, key)
  : null

export function client() {
  if (!db) throw new Error('Falta configurar la conexión a Supabase.')
  return db
}

export async function result<Response extends { data: unknown; error: { message: string } | null }>(
  request: PromiseLike<Response>,
): Promise<Response['data']> {
  const response = await request
  if (response.error) throw new Error('No se pudo completar la operación. Revisa los datos o vuelve a intentarlo.')
  return response.data
}
