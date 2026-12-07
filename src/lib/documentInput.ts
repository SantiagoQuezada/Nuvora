export function documentInput(value:string, kind?:string){
  if(kind==='passport')return value.replace(/[^a-z0-9]/gi,'').toUpperCase().slice(0,24)
  const digits=value.replace(/\D/g,'').slice(0,11)
  return [digits.slice(0,3),digits.slice(3,10),digits.slice(10)].filter(Boolean).join('-')
}
