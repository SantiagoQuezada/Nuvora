import { createClient } from '@supabase/supabase-js'

const url = import.meta.env.VITE_SUPABASE_URL
const key = import.meta.env.VITE_SUPABASE_PUBLISHABLE_KEY
export const db = url && typeof key === 'string' && key.startsWith('sb_publishable_')
  ? createClient(url, key, {global:{fetch:(input,init)=>{
      const url=String(input)
      if(init?.method && init.method!=='GET' && !url.includes('/auth/v1/') && !url.includes('/rpc/customer_timeline') && !url.includes('/rpc/workspace_'))return fetch(input,init)
      const signal=AbortSignal.timeout(30000)
      return fetch(input,{...init,signal:init?.signal?AbortSignal.any([init.signal,signal]):signal})
    }}})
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
