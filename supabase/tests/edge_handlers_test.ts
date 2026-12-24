Deno.test('Edge Functions reject unapproved origins and missing sessions', async () => {
  type Handler = (request: Request) => Response | Promise<Response>
  const handlers: Handler[] = []
  const originalServe = Deno.serve
  Reflect.set(Deno, 'serve', (handler: Handler) => { handlers.push(handler) })
  try {
    await import('../functions/create-staff/index.ts')
    await import('../functions/staff-photo/index.ts')
    await import('../functions/expense-evidence/index.ts')
    await import('../functions/invoice-logo/index.ts')
  } finally {
    Reflect.set(Deno, 'serve', originalServe)
  }
  if (handlers.length !== 4) throw new Error('No se cargaron las cuatro funciones Edge')
  for (const handler of handlers) {
    const request = (method: string, origin: string) =>
      new Request('https://nuvora.example.invalid', { method, headers: { Origin: origin } })
    const unauthorized = await handler(request('POST', 'https://unapproved.example.invalid'))
    if (unauthorized.status !== 403 || unauthorized.headers.has('Access-Control-Allow-Origin')) {
      throw new Error('La función aceptó un origen sin autorización')
    }
    const local = await handler(request('OPTIONS', 'http://127.0.0.1:4183'))
    if (local.status !== 204 || local.headers.get('Access-Control-Allow-Origin') !== 'http://127.0.0.1:4183') {
      throw new Error('La función rechazó la instalación habitual')
    }
    const session = await handler(request('POST', 'http://127.0.0.1:4183'))
    if (session.status !== 401 || session.headers.get('Cache-Control') !== 'no-store') {
      throw new Error('La función permitió una solicitud sin sesión o una respuesta cacheable')
    }
  }
})
