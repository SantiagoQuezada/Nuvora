export function money(value: number, currency: string) {
  return new Intl.NumberFormat(currency==='DOP'?'es-DO':'es', { style: 'currency', currency }).format(value)
}

export function localDay(date: Date) {
  const local = new Date(date.getTime() - date.getTimezoneOffset() * 60_000)
  return local.toISOString().slice(0, 10)
}
