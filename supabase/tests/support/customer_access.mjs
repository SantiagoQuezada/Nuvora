import assert from 'node:assert/strict'

// Only invoked for the disposable Supabase browser fixture, using real signed sessions.
export async function checkCustomerAccess({client,accounts,owner,shop,branch,secondBranch,customer,checked}){
  const needle='DOCX887766'
  const shared=await checked(owner.rpc('customer_change',{shop,branch,person:null,expected:null,
    operation:'create',fields:{name:'Ficha compartida entre sedes',document_type:'passport'},confirmed:false}),'Ficha común temporal')
  for(const role of ['owner','manager','cashier','operator','courier']){
    const api=role==='owner'?owner:client()
    if(role!=='owner'){
      const {email,password}=accounts[role]
      await checked(api.auth.signInWithPassword({email,password}),'Sesión sintética '+role)
    }
    const seat=role==='manager'?secondBranch:branch
    const canRead=role!=='courier'
    const canIdentify=['owner','manager','cashier'].includes(role)
    const direct=await checked(api.from('customers').select('id,name,phone').eq('id',customer),'Contacto compartido '+role)
    assert.equal(direct.length,canRead?1:0,role)
    const blocked=[
      api.from('customers').select('document_no').eq('id',customer),
      api.from('customers').select('id').eq('document_no',needle),
      api.from('customers').insert({laundry_id:shop,name:'Ficha directa'}),
      api.from('customers').update({name:'Cambio directo'}).eq('id',customer),
      api.from('customers').update({archived:true}).eq('id',customer),
    ]
    for(const response of await Promise.all(blocked))assert.equal(response.error?.code,'42501',role+' acceso por tabla')
    const page=await api.rpc('customer_page',{shop,branch:seat,search:needle,page_start:0,state_filter:'active',sort_by:'name',with_stats:false})
    const detail=await api.rpc('customer_profile',{shop,branch:seat,person:customer})
    const args={shop,branch:seat,person:customer,criteria:{},page_start:0}
    const timeline=await api.rpc('customer_timeline',args)
    if(canRead){
      assert.equal(timeline.error,null,role)
      assert.equal(timeline.data.profile.id,customer)
      assert.equal(timeline.data.count,0)
      if(!canIdentify){
        assert.equal(timeline.data.profile.document_no,null)
        assert.equal(timeline.data.profile.finance,null)
        assert.equal(timeline.data.totals,null)
        for(const criteria of [{financial:'partial'},{document:'issued'}]){
          assert.equal((await api.rpc('customer_timeline',{...args,criteria})).error?.code,'42501')
        }
      }
    }else assert.equal(timeline.error?.code,'42501')
    const document=await checked(api.from('customer_contacts').select('id,document_no').eq('id',customer),'Proyección '+role)
    assert.equal(document.length,canRead?1:0)
    if(!canRead){
      assert.equal(page.error?.code,'42501')
      assert.equal(detail.error?.code,'42501')
    }else{
      assert.equal(page.error,null)
      assert.equal(page.data.total,canIdentify?1:0)
      assert.equal(detail.error,null)
      assert.equal(detail.data.document_no,canIdentify?needle:null)
      assert.equal(document[0].document_no,canIdentify?needle:null)
      if(!canIdentify){
        assert.equal(detail.data.document_type,null)
        assert.equal(detail.data.finance,null)
      }
    }
    const payload={shop,branch:seat,person:customer,expected:0,operation:'edit',
      fields:{name:'Cliente E2E principal',document_type:'passport',document_no:needle},confirmed:true}
    const edit=await api.rpc('customer_change',{...payload,expected:999})
    assert.equal(edit.error?.code,canIdentify?'P4090':'42501')
    const archive=await api.rpc('customer_change',{...payload,operation:'archive',expected:999})
    assert.equal(archive.error?.code,['owner','manager'].includes(role)?'P4090':'42501')
    if(canIdentify){
      const snapshot=await checked(api.rpc('customer_profile',{shop,branch:seat,person:shared}),'Versión inicial '+role)
      const revision=snapshot.record_revision
      const update=(session,seatId,marker)=>session.rpc('customer_change',{shop,branch:seatId,person:shared,
        expected:revision,operation:'edit',fields:{name:'Ficha compartida entre sedes',document_type:'passport',district:marker},confirmed:true})
      const label='Actualización de '+role
      const winner=await update(api,seat,label)
      assert.equal(winner.data,shared,role+' edición autorizada')
      const stale=await update(owner,branch,'Escritura anterior')
      assert.equal(stale.error?.code,'P4090','Versión ajena a '+role)
      const final=await checked(owner.rpc('customer_profile',{shop,branch,person:shared}),'Guardado de '+role)
      assert.equal(final.record_revision,revision+1)
      assert.equal(final.district,label)
    }
    if(role!=='owner'){
      const denied=await api.rpc('customer_profile',{shop,branch:role==='manager'?branch:secondBranch,person:customer})
      assert.equal(denied.error?.code,'42501')
      await api.auth.signOut({scope:'local'})
    }
    console.log('Contactos temporales',role,{contact:!!direct.length,document:!!detail.data?.document_no,directWrite:false})
  }
}

export async function checkCustomerRaces(owner,shop,branch){
  const create=(fields,confirmed=false)=>owner.rpc('customer_change',{shop,branch,person:null,expected:null,
    operation:'create',fields:{document_type:'passport',...fields},confirmed})
  for(const [key,pair] of [
    ['nombre',[{name:'Prueba   Igual'},{name:'prueba igual'}]],
    ['correo',[{name:'Correo A',email:'Compartido@EXAMPLE.invalid'},{name:'Correo B',email:'compartido@example.invalid'}]],
    ['teléfono',[{name:'Contacto A',phone:'809-555-3412'},{name:'Contacto B',phone:'8095553412'}]],
    ['alternativo',[{name:'Contacto C',phone:'8095553413',contact_phone:'8095553414'},{name:'Contacto D',phone:'8095553414'}]]
  ]){
    const replies=await Promise.all(pair.map(fields=>create(fields)))
    assert.equal(replies.filter(r=>!r.error).length,1,key)
    const loser=replies.findIndex(r=>r.error?.code==='P4091')
    assert.notEqual(loser,-1,key)
    assert.equal((await create(pair[loser],true)).error,null,key)
  }
  const document=await Promise.all(['Documento Alfa','Documento Beta'].map(name=>create({name,document_no:'QQXPRUEBA998'},true)))
  assert.equal(document.filter(r=>!r.error).length,1)
  assert.equal(document.filter(r=>r.error?.code==='23505').length,1)
}
