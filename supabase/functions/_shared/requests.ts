export function responseHeaders(request: Request, origins: string, methods: string, extraHeaders = '') {
  const origin = request.headers.get('origin')
  const loopback = /^http:\/\/(?:localhost|127\.0\.0\.1|\[::1\])(?::[0-9]{1,5})?$/
  const authorized = origin && (loopback.test(origin) || origins.split(',').some(value => value.trim() === origin))
  const headers = new Headers({
    'Access-Control-Allow-Methods': methods,
    'Access-Control-Allow-Headers': 'authorization, apikey, content-type, x-client-info' + extraHeaders,
    'Cache-Control': 'no-store',
    'Vary': 'Origin',
    'X-Content-Type-Options': 'nosniff',
  })
  if (authorized) headers.set('Access-Control-Allow-Origin', origin)
  return { headers, allowed: !origin || Boolean(authorized) }
}

export async function readBytes(request: Request, limit: number) {
  const contentLength = request.headers.get('content-length')
  if (contentLength && (!/^\d+$/.test(contentLength) || Number(contentLength) > limit)) return null
  const reader = request.body?.getReader()
  if (!reader) return new Uint8Array()
  const chunks: Uint8Array[] = []
  let size = 0
  try {
    for (;;) {
      const { done, value } = await reader.read()
      if (done) break
      size += value.length
      if (size > limit) {
        await reader.cancel()
        return null
      }
      chunks.push(value)
    }
  } finally {
    reader.releaseLock()
  }
  const bytes = new Uint8Array(size)
  let offset = 0
  for (const chunk of chunks) {
    bytes.set(chunk, offset)
    offset += chunk.length
  }
  return bytes
}

function hasBytes(bytes: Uint8Array, offset: number, signature: Uint8Array) {
  return signature.every((value, index) => bytes[offset + index] === value)
}

function validPng(bytes: Uint8Array) {
  if (!hasBytes(bytes, 0, new Uint8Array([137, 80, 78, 71, 13, 10, 26, 10]))) return false
  const view = new DataView(bytes.buffer, bytes.byteOffset, bytes.byteLength)
  let imageData = false
  for (let at = 8; at + 12 <= bytes.length;) {
    const length = view.getUint32(at)
    const end = at + length + 12
    if (end > bytes.length) return false
    const type = String.fromCharCode(...bytes.subarray(at + 4, at + 8))
    if (!/^[A-Za-z]{4}$/.test(type)) return false
    if (at === 8) {
      if (type !== 'IHDR' || length !== 13 || !view.getUint32(16) || !view.getUint32(20)) return false
    } else if (type === 'IHDR') {
      return false
    }
    if (type === 'IDAT' && length > 0) imageData = true
    if (type === 'IEND') return imageData && length === 0 && end === bytes.length &&
      hasBytes(bytes, at + 8, new Uint8Array([174, 66, 96, 130]))
    at = end
  }
  return false
}

export function validExpenseFile(bytes: Uint8Array, mime: string) {
  if (mime === 'application/pdf') {
    const decoder = new TextDecoder()
    const tail = decoder.decode(bytes.subarray(Math.max(0, bytes.length - 512)))
    const reference = tail.match(/startxref[\r\n]+(\d+)[\r\n]+%%EOF[\u0009\u000a\u000c\u000d\u0020]*$/)
    const offset = Number(reference?.[1])
    return /^%PDF-(?:1\.[0-7]|2\.0)[\r\n]/.test(decoder.decode(bytes.subarray(0, 10))) &&
      Number.isSafeInteger(offset) && offset >= 9 && offset < bytes.length &&
      /^(?:xref\s|\d+\s+\d+\s+obj\b)/.test(decoder.decode(bytes.subarray(offset, offset + 64)))
  }
  if (mime === 'image/jpeg') {
    return bytes.length >= 12 && bytes[0] === 0xff && bytes[1] === 0xd8 && bytes[2] === 0xff &&
      bytes.at(-2) === 0xff && bytes.at(-1) === 0xd9
  }
  if (mime === 'image/png') return validPng(bytes)
  return false
}
