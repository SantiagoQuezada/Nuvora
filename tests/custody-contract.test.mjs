import {test} from 'node:test'
import assert from 'node:assert/strict'
import {parseCustody} from '../src/features/delivery/custody/contract.ts'
const phases={planned:'Programados',review:'Incidencias',convert:'Crear orden'}
const modes={pickup:'Solo retiro',both:'Retiro y entrega'}
test('Custodia distingue una visita fallida y una recepción observada',()=>{
 const visit={
  id:'1',scheduled_at:'2027-01-01T09:30:00-04:00',stage:'failed',route_version:1,revision:1,
  person:'Prueba',tag:'NV-1',order_number:null,phase:'planned',driver:null,assignee:null,contact:'Prueba',
  address:'Dirección de prueba',mode:'both',requested:true,customer:'2',ticket:null,bags:null,counted:null,
  issue:null,taken:null,arrived:null,cleared:null,window:null,offer:null,instructions:null,run:'1',charged:null,revoked:null
 }
 const read=record=>parseCustody({counts:{[record.phase]:1},total:1,rows:[record]},phases,modes)
 assert.equal(read(visit)?.rows[0].status,'failed')
 const partial={...visit,stage:'delivered',phase:'review',issue:'Parcial',bags:3,counted:2,arrived:visit.scheduled_at}
 assert.equal(read(partial)?.rows[0].arrival,visit.scheduled_at)
 for(const change of [{stage:undefined},{arrived:undefined},{counted:'2'},{phase:'unknown'},{arrived:'ayer'}]){
  assert.equal(read({...partial,...change}),null)
 }
})
