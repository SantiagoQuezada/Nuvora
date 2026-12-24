export type ScanVerdict = 'clean' | 'infected' | 'rejected' | 'unavailable'

export async function scanFile(file: Uint8Array<ArrayBuffer>, mime: string,
  config: { url?: string; token?: string; isolated?: boolean }, request: typeof fetch = fetch): Promise<ScanVerdict> {
  if (!config.url || !config.token || config.token.length < 32) return 'unavailable'
  try {
    const endpoint = new URL(config.url)
    const privateFixture = config.isolated && endpoint.protocol === 'http:' &&
      endpoint.hostname === 'nuvora-scanner' && endpoint.port === '8789'
    if ((!privateFixture && endpoint.protocol !== 'https:') || endpoint.username || endpoint.password || endpoint.search || endpoint.hash)
      return 'unavailable'
    const digest = Array.from(new Uint8Array(await crypto.subtle.digest('SHA-256', file)),
      byte => byte.toString(16).padStart(2, '0')).join('')
    const response = await request(endpoint, {
      method: 'POST',
      headers: {
        Authorization: 'Bearer ' + config.token,
        'Content-Type': 'application/octet-stream',
        'X-File-Mime': mime,
        'X-File-Sha256': digest,
      },
      body: file, redirect: 'error', signal: AbortSignal.timeout(45000),
    })
    const result = await response.json()
    if (result?.engine !== 'clamav' || result?.sha256 !== digest) return 'unavailable'
    if (response.ok && result.verdict === 'clean') return 'clean'
    if (response.status === 422 && ['infected', 'rejected'].includes(result.verdict)) return result.verdict
    return 'unavailable'
  } catch {
    return 'unavailable'
  }
}

export function configuredFileScan(file: Uint8Array<ArrayBuffer>, mime: string) {
  const internal = Deno.env.get('SUPABASE_URL') ?? ''
  return scanFile(file, mime, {
    url: Deno.env.get('NUVORA_SCANNER_URL'),
    token: Deno.env.get('NUVORA_SCANNER_TOKEN'),
    isolated: /^http:\/\/(kong|supabase_kong_nuvora-local):8000\/?$/.test(internal),
  })
}
