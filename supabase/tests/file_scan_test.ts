import { scanFile } from '../functions/_shared/fileScan.ts'

Deno.test('scanner fails closed and accepts only a digest-bound clean verdict', async () => {
  const data = new Uint8Array([1, 2, 3])
  const settings = { url: 'https://scanner.example.invalid/scan', token: 'a'.repeat(32) }
  const check = (actual: string, expected: string) => {
    if (actual !== expected) throw Error('Unexpected scanner verdict')
  }
  const fake = (verdict: string, status: number, different = false) => (async (_url, init) => {
    const hash = new Headers(init?.headers).get('X-File-Sha256')
    return Response.json({ engine: 'clamav', verdict, sha256: different ? 'bad' : hash }, { status })
  }) as typeof fetch
  check(await scanFile(data, 'image/png', {}, fake('clean', 200)), 'unavailable')
  check(await scanFile(data, 'image/png', { ...settings, url: 'http://scanner.example.invalid/scan' }, fake('clean', 200)), 'unavailable')
  check(await scanFile(data, 'image/png', settings, fake('clean', 200)), 'clean')
  check(await scanFile(data, 'image/png', settings, fake('clean', 200, true)), 'unavailable')
  check(await scanFile(data, 'image/png', settings, fake('infected', 422)), 'infected')
  check(await scanFile(data, 'image/png', settings, fake('rejected', 422)), 'rejected')
  check(await scanFile(data, 'image/png', settings, fake('clean', 503)), 'unavailable')
})
