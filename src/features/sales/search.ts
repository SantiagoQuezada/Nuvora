const fold=(value:string)=>value.toLocaleLowerCase('es').normalize('NFD').replace(/\p{M}/gu,'').trim()
function closeWord(a:string,b:string){
  if(a.length<4||Math.abs(a.length-b.length)>1)return false
  let i=0,j=0,errors=0
  while(i<a.length&&j<b.length){
    if(a[i]===b[j]){i++;j++;continue}
    if(++errors>1)return false
    if(a.length>=b.length)i++
    if(b.length>=a.length)j++
  }
  return errors+a.length-i+b.length-j<=1
}
export function saleMatch(name:string,id:string,query:string){
  const term=fold(query).replace(/^#/,'')
  if(!term)return 1
  if(fold(id).includes(term)||fold(name).includes(term))return 3
  const words=fold(name).split(/\s+/),parts=term.split(/\s+/)
  if(parts.every(p=>words.some(w=>w.startsWith(p))))return 2
  return parts.every(p=>words.some(w=>w.startsWith(p)||closeWord(p,w)))?1:0
}
