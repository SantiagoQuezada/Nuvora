// Never persist the booking payload. A retry can obtain a new signed quote.
export async function operationKey(scope:string,op:string,payload:object){
 if(op!=='book'){
  if(!('leg' in payload)||typeof payload.leg!=='string')throw Error('Falta la visita de custodia.')
  return [scope,op,payload.leg].join(':')
 }
 if(!('customer' in payload)||typeof payload.customer!=='string'||!('legs' in payload)||!Array.isArray(payload.legs)){
  throw Error('Revisa el cliente y los horarios.')
 }
 const slots=payload.legs.map(({day,start,end})=>[day,start,end])
 const input=new TextEncoder().encode(JSON.stringify([scope,payload.customer,slots]))
 const digest=await crypto.subtle.digest('SHA-256',input)
 return scope+':book:'+Array.from(new Uint8Array(digest),x=>x.toString(16).padStart(2,'0')).join('')
}

export function pendingKeys(storage:Storage,scope:string){
 return Object.keys(storage).filter(key=>key===scope||key.startsWith(scope+':'))
}

export function claim(storage:Storage,key:string){
 const existing=storage.getItem(key)
 const nonce=existing??crypto.randomUUID()
 if(!existing)storage.setItem(key,nonce)
 return {nonce,release:()=>{if(storage.getItem(key)===nonce)storage.removeItem(key)}}
}
