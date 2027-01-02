import {test} from 'node:test'
import assert from 'node:assert/strict'
import {claim,operationKey,pendingKeys} from '../src/features/delivery/custody/pending.ts'

function storage(){
 const items=Object.create(null)
 Object.defineProperties(items,{
   getItem:{value:k=>items[k]??null},
   setItem:{value:(k,v)=>{items[k]=v}},
   removeItem:{value:k=>{delete items[k]}}
 })
 return items
}
const seat='custody:owner:shop:branch'
test('aislar recibos pendientes al reservar, recibir, resolver y convertir',async()=>{
 const data=storage()
 const booking={customer:'person-id',legs:[{day:'2027-12-13',start:'09:00',end:'10:00',contact:'Contacto privado',phone:'8095550000',address:'Calle privada'}],confirmation:'temporal'}
 const book=await operationKey(seat,'book',booking)
 const original=claim(data,book)
 assert.equal(claim(data,await operationKey(seat,'book',{...booking,confirmation:'renovada'})).nonce,original.nonce)
 const next=await operationKey(seat,'book',{...booking,legs:[{...booking.legs[0],day:'2027-12-14'}]})
 assert.notEqual(claim(data,next).nonce,original.nonce)
 const calls=await Promise.all(['receive','resolve','convert'].map(action=>operationKey(seat,action,{leg:'leg-id'})))
 const tokens=calls.map(key=>claim(data,key).nonce)
 assert.equal(new Set(tokens).size,3)
 assert.notEqual(await operationKey(seat,'receive',{leg:'other'}),calls[0])
 assert.equal(pendingKeys(data,seat).length,5)
 assert.deepEqual(pendingKeys(data,'custody:other:shop:branch'),[])
 assert.deepEqual(pendingKeys(data,seat+'2'),[])
 assert.deepEqual(pendingKeys(data,'custody:owner:other:branch'),[])
 assert.doesNotMatch(JSON.stringify(data),/privad|809555|2027-12|temporal|person-id/)
 original.release()
 const fresh=claim(data,book)
 original.release()
 assert.notEqual(fresh.nonce,original.nonce)
 assert.equal(data.getItem(book),fresh.nonce)
 assert.equal(claim(data,calls[0]).nonce,tokens[0])
})
