import assert from 'node:assert/strict'
import { test } from 'node:test'
import { readBytes, responseHeaders, validExpenseFile } from '../functions/_shared/requests.ts'

const encoder = new TextEncoder()

test('CORS accepts the habitual installation and configured origins', () => {
  const headers = origin => responseHeaders(new Request('https://example.invalid', {
    headers: { Origin: origin },
  }), 'https://authorized.example', 'POST, OPTIONS')
  for (const origin of ['http://127.0.0.1:4183', 'https://authorized.example']) {
    const result = headers(origin)
    assert.equal(result.allowed, true)
    assert.equal(result.headers.get('Access-Control-Allow-Origin'), origin)
    assert.equal(result.headers.get('Vary'), 'Origin')
  }
  for (const origin of ['https://unauthorized.example', 'http://localhost.evil.example', 'null']) {
    const result = headers(origin)
    assert.equal(result.allowed, false)
    assert.equal(result.headers.has('Access-Control-Allow-Origin'), false)
  }
})

test('request size is bounded even when Content-Length is missing or false', async () => {
  const request = (body, headers) => new Request('https://example.invalid', { method: 'POST', body, headers })
  assert.deepEqual(await readBytes(request('ok'), 2), encoder.encode('ok'))
  assert.equal(await readBytes(request('too long'), 2), null)
  assert.equal(await readBytes(request('too long', { 'Content-Length': '1' }), 2), null)
  assert.equal(await readBytes(request('ok', { 'Content-Length': '10' }), 2), null)
})

test('expense file checks reject MIME mismatches and incomplete files', () => {
  const pdf = encoder.encode('%PDF-1.7\nxref\n0 0\nstartxref\n9\n%%EOF\n')
  assert.equal(validExpenseFile(pdf, 'application/pdf'), true)
  assert.equal(validExpenseFile(pdf, 'image/jpeg'), false)
  assert.equal(validExpenseFile(encoder.encode('%PDF-1.7\nxref\n0 0\nstartxref\n10\n%%EOF\n'), 'application/pdf'), false)
  assert.equal(validExpenseFile(encoder.encode('%PDF-1.7\n'), 'application/pdf'), false)
  assert.equal(validExpenseFile(encoder.encode('<html>'), 'application/pdf'), false)
  assert.equal(validExpenseFile(new Uint8Array([0xff, 0xd8, 0xff, 0xd9]), 'image/jpeg'), false)
  assert.equal(validExpenseFile(new Uint8Array([137, 80, 78, 71, 13, 10, 26, 10]), 'image/png'), false)
  const png = Buffer.from('iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAQAAAC1HAwCAAAAC0lEQVR42mP8/x8AAwMCAO+/lYQAAAAASUVORK5CYII=', 'base64')
  assert.equal(validExpenseFile(png, 'image/png'), true)
  assert.equal(validExpenseFile(png.subarray(0, png.length - 1), 'image/png'), false)
})
