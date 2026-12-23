export const minimumPasswordLength = 12
export const maximumPasswordBytes = 72

export function passwordError(password: string): string | undefined {
  if ([...password].length < minimumPasswordLength || new TextEncoder().encode(password).length > maximumPasswordBytes) {
    return `Usa al menos ${minimumPasswordLength} caracteres y un máximo de ${maximumPasswordBytes} bytes.`
  }
}

export function recentPasswordAuthentication(methods: unknown, now = Math.floor(Date.now()/1000)): boolean {
  if (!Array.isArray(methods)) return false
  return methods.some(entry=>entry && ['password','otp','recovery','magiclink'].includes(entry.method)
    && typeof entry.timestamp==='number' && Number.isFinite(entry.timestamp)
    && entry.timestamp<=now && now-entry.timestamp<86400)
}
