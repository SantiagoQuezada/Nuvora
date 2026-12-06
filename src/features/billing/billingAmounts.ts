export function billingCents(value:string){
  const normalized=value.trim().replace(',','.')
  if(!/^\d{1,12}(\.\d{1,2})?$/.test(normalized))return NaN
  const [whole,decimal='']=normalized.split('.')
  return Number(whole)*100+Number(decimal.padEnd(2,'0'))
}
