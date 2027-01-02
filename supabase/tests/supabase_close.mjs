import {checkCustomerAccess,checkCustomerRaces} from './support/customer_access.mjs'
import assert from 'node:assert/strict'
import { createHash, createHmac, randomBytes } from 'node:crypto'
import { readFile, writeFile } from 'node:fs/promises'
import { setTimeout as wait } from 'node:timers/promises'
import { execFileSync } from 'node:child_process'
import { createClient } from '@supabase/supabase-js'

const [configPath] = process.argv.slice(2)
const config = JSON.parse(await readFile(configPath, 'utf8'))
const { API_URL: url, ANON_KEY: anon, SERVICE_ROLE_KEY: adminKey } = config
assert.equal(new URL(url).hostname, '127.0.0.1', 'Las cuentas sintéticas requieren una instalación local')
const client = key => createClient(url, key, { auth: { persistSession: false, autoRefreshToken: false, detectSessionInUrl: false } })
const infrastructure = client(adminKey)
const newPassword = () => 'Nv!7' + randomBytes(20).toString('hex')
const ownerPassword = newPassword()
const ownerEmail = 'nuvora-owner@example.com'
const employeeEmail = 'nuvora-manager@example.com'

async function checked(result, label) {
  const { data, error } = await result
  if (error) throw new Error(label + ' [' + (error.code ?? error.status ?? 'error') + ']')
  return data
}

async function edge(name, session, { body, method = 'POST', headers = {} }) {
  const token = typeof session === 'string' ? session : session.access_token
  return fetch(url + '/functions/v1/' + name, {
    method, headers: { apikey: anon, Authorization: 'Bearer ' + token, ...headers }, body,
  })
}

async function staff(session, body, status) {
  const result = await edge('create-staff', session, {
    body: JSON.stringify(body), headers: { 'Content-Type': 'application/json' },
  })
  assert.equal(result.status, status, 'Respuesta de alta, cambio inicial o recuperación')
  return result.json()
}

const rejected = await client(anon).auth.signUp({ email: 'nuvora-public@example.com', password: newPassword() })
assert.equal(rejected.error?.code, 'signup_disabled')
const { user: ownerUser } = await checked(
  infrastructure.auth.admin.createUser({ email: ownerEmail, password: ownerPassword, email_confirm: true }), 'Alta autorizada',
)
const shop = await checked(infrastructure.rpc('initialize_company', {
  company_name: 'Nuvora integración sintética', administrator: ownerUser.id,
}), 'Empresa sintética')
const owner = client(anon)
let { session: ownerSession } = await checked(owner.auth.signInWithPassword({ email: ownerEmail, password: ownerPassword }), 'Acceso de propietario')
const { id: branch } = await checked(owner.from('branches').select('id').eq('laundry_id', shop).eq('is_main', true).single(), 'Sucursal')

// Enroll the administrator before any manager or transfer exists.
const beforeEnrollment = await checked(owner.rpc('company_admin', { shop, action: 'read' }), 'Empresa antes del MFA')
assert.equal(beforeEnrollment.candidates.length, 0)
assert.equal(beforeEnrollment.pending, null)
const ownerFactor = await verifyMfa(owner)
let level = await checked(owner.auth.mfa.getAuthenticatorAssuranceLevel(), 'Sesión con MFA independiente')
assert.equal(level.currentLevel, 'aal2')
assert.equal(await checked(owner.rpc('my_role', { p_laundry: shop }), 'Administrador tras configurar MFA'), 'owner')
const afterEnrollment = await checked(owner.rpc('company_admin', { shop, action: 'read' }), 'Empresa después del MFA')
assert.deepEqual(afterEnrollment, beforeEnrollment)
await checked(owner.auth.signOut(), 'Cierre de sesión con MFA')
;({ session: ownerSession } = await checked(owner.auth.signInWithPassword({ email: ownerEmail, password: ownerPassword }), 'Nuevo acceso con MFA configurado'))
level = await checked(owner.auth.mfa.getAuthenticatorAssuranceLevel(), 'Sesión antes de confirmar MFA')
assert.equal(level.currentLevel, 'aal1')
assert.equal(level.nextLevel, 'aal2')
assert.ok((await checked(owner.auth.mfa.listFactors(), 'Autenticadores persistentes')).totp.some(factor => factor.id === ownerFactor.id))

await staff('token.invalid.synthetic', { action: 'send-recovery', shop, member: ownerUser.id }, 401)
const staffDetails={
  shop, first: 'Gerente', last: 'Sintético', email: employeeEmail, kind: 'passport', document: 'TEST12345',
  birth: '1990-01-01', role: 'manager', active: true, branches: [branch], work: { nationality: 'Dominicana' },
}
assert.equal(await checked(owner.rpc('admin_mfa_verified'), 'AAL1 de PostgreSQL'), false)
assert.equal((await owner.rpc('company_admin',{shop,action:'rename',value:'No autorizado'})).error?.code,'42501')
assert.equal((await owner.from('branches').insert({laundry_id:shop,name:'AAL1 denegado'})).error?.code,'42501')
await staff(ownerSession, staffDetails, 403)
while (totp(ownerFactor.totp.secret) === ownerFactor.initialCode) await wait(1000)
await checked(owner.auth.mfa.challengeAndVerify({ factorId: ownerFactor.id, code: totp(ownerFactor.totp.secret) }), 'Verificación del factor existente')
;({session:ownerSession}=await checked(owner.auth.getSession(),'Token AAL2'))
assert.equal(await checked(owner.rpc('admin_mfa_verified'), 'AAL2 de PostgreSQL'), true)
const created = await staff(ownerSession, staffDetails, 201)
const lowOwner=client(anon)
const {session:lowSession}=await checked(lowOwner.auth.signInWithPassword({email:ownerEmail,password:ownerPassword}),'Sesión AAL1 independiente')
await staff(lowSession,{action:'send-recovery',shop,member:created.userId},403)
assert.equal((await lowOwner.rpc('begin_staff_recovery',{shop,member:created.userId})).error?.code,'42501')
assert.equal((await lowOwner.rpc('may_manage_staff_photo',{shop,member:created.userId})).data,false)
const employee = client(anon)
let { session: employeeSession } = await checked(employee.auth.signInWithPassword({ email: employeeEmail, password: created.password }), 'Acceso inicial')
assert.equal(await checked(employee.rpc('my_role', { p_laundry: shop }), 'Cuenta inicial'), null)
await staff(employeeSession, { action: 'change-initial-password', password: created.password }, 400)
await staff(employeeSession, { action: 'change-initial-password', password: 'a'.repeat(11) }, 400)
await staff(employeeSession, { action: 'change-initial-password', password: '😀'.repeat(19) }, 400)
let employeePassword = newPassword()
await staff(employeeSession, { action: 'change-initial-password', password: employeePassword }, 200)
;({ session: employeeSession } = await checked(employee.auth.signInWithPassword({
  email: employeeEmail, password: employeePassword,
}), 'Acceso después del cambio obligatorio'))
assert.equal(await checked(employee.rpc('my_role', { p_laundry: shop }), 'Gerente habilitado'), 'manager')
await staff(employeeSession, { action: 'send-recovery', shop, member: ownerUser.id }, 403)
await staff(ownerSession, { action: 'send-recovery', shop, member: created.userId }, 200)
const mail = new URL(config.MAILPIT_URL ?? config.INBUCKET_URL ?? 'http://127.0.0.1:54324')
assert.ok(['127.0.0.1', 'localhost'].includes(mail.hostname), 'Correo sintético en loopback')
let recoveryToken
for (let attempt = 0; attempt < 15 && !recoveryToken; attempt++) {
  const inbox = await (await fetch(new URL('/api/v1/search?query=to:' + employeeEmail, mail))).json()
  for (const message of inbox.messages ?? []) {
    const detail = await (await fetch(new URL('/api/v1/message/' + message.ID, mail))).json()
    for (const link of (detail.Text ?? '').match(/https?:\/\/[^\s<>]+/g) ?? []) {
      const parsed = new URL(link)
      if (parsed.searchParams.get('type') === 'recovery' && ['127.0.0.1', 'localhost'].includes(parsed.hostname)) {
        assert.equal(parsed.searchParams.get('redirect_to'), 'http://127.0.0.1:4183/recuperar')
        recoveryToken = parsed.searchParams.get('token')
        break
      }
    }
  }
  if (!recoveryToken) await wait(300)
}
assert.ok(recoveryToken, 'Mailpit recibió un enlace sintético de recuperación')
const recovered = client(anon)
await checked(recovered.auth.verifyOtp({ type: 'recovery', token_hash: recoveryToken }), 'Validación del token de recuperación')
assert.ok((await recovered.auth.updateUser({ password: 'a'.repeat(11) })).error, 'Política de contraseña en Auth')
employeePassword = newPassword()
await checked(recovered.auth.updateUser({ password: employeePassword }), 'Actualización desde sesión de recuperación')
assert.ok((await client(anon).auth.verifyOtp({ type: 'recovery', token_hash: recoveryToken })).error, 'Enlace de recuperación de un solo uso')

// Solid 384 × 384 WebP encoded with VP8, matching the application's crop.
const photo = Buffer.from('UklGRlIBAABXRUJQVlA4IEYBAAAwIgCdASqAAYABPm02mUmkIyKhIAgAgA2JaW7hd2EbQAnsA99snIe+2TkPfbJyHvtk5D32ych77ZOQ99snIe+2TkPfbJyHvtk5D32ych77ZOQ99snIe+2TkPfbJyHvtk5D32ych77ZOQ99snIe+2TkPfbJyHvtk5D32ych77ZOQ99snIe+2TkPfbJyHvtk5D32ych77ZOQ99snIe+2TkPfbJyHvtk5D32ych77ZOQ99snIe+2TkPfbJyHvtk5D32ych77ZOQ99snIe+2TkPfbJyHvtk5D32ych77ZOQ99snIe+2TkPfbJyHvtk5D32ych77ZOQ99snIe+2TkPfbJyHvtk5D32ych77ZOQ99snIe+2TkPfbJyHvrAAA/v/le7///Qk//4mz/+k2fCK/0l0uNfvA3voEAAAAAAAAAAAAAAAAAAAAAA==', 'base64')
const photoHeaders = { 'Content-Type': 'image/webp', 'x-photo-shop': shop, 'x-photo-member': created.userId }
assert.equal((await edge('staff-photo', ownerSession, { body: photo, headers: photoHeaders })).status, 200)
const photoPathInBucket = shop + '/' + created.userId + '.webp'
const uploadedPhoto = await checked(owner.storage.from('staff-photos').download(photoPathInBucket), 'Descarga de foto autorizada')
assert.equal(Buffer.compare(Buffer.from(await uploadedPhoto.arrayBuffer()), photo), 0)
assert.equal((await edge('staff-photo', ownerSession, { method: 'DELETE', headers: photoHeaders })).status, 200)
assert.ok((await owner.storage.from('staff-photos').download(photoPathInBucket)).error)

const categories = await checked(owner.rpc('expense_read', { shop, branch_key: branch, section: 'categories', filters: {} }), 'Categorías')
const category = Array.isArray(categories) ? categories[0] : categories?.categories?.[0]
assert.ok(category?.id, 'Categoría de gasto sintética')
const command = (action, payload) => checked(owner.rpc('expense_command', { shop, branch_key: branch, op: action, payload }), 'Operación de gasto')
const date = new Intl.DateTimeFormat('sv-SE', { timeZone: 'America/Santo_Domingo' }).format(new Date())
const expense = await command('create', { key: crypto.randomUUID(), category_id: category.id, concept: 'Recibo sintético', amount: '20.00', spent_on: date })
const pdf = Buffer.from('%PDF-1.7\nxref\n0 0\nstartxref\n9\n%%EOF\n')
const mime = 'application/pdf'
const fingerprint = createHash('sha256').update(pdf).digest('hex')
const reservation = { id: expense, name: 'recibo.pdf', mime, size: pdf.length, fingerprint }
const object = await command('attachment', reservation)
assert.equal(await command('attachment', reservation), object)
const evidenceHeaders = { 'Content-Type': mime, 'x-evidence-path': object, 'x-evidence-size': String(pdf.length), 'x-evidence-sha256': fingerprint }
assert.equal((await edge('expense-evidence', employeeSession, { body: pdf, headers: evidenceHeaders })).status, 403)
assert.equal((await edge('expense-evidence', ownerSession, {
  body: pdf, headers: { ...evidenceHeaders, 'x-evidence-path': object.replace(/[^/]+$/, crypto.randomUUID() + '.pdf') },
})).status, 403)
assert.ok((await owner.storage.from('expense-evidence').upload(object, pdf, { contentType: mime })).error)
assert.equal((await edge('expense-evidence', ownerSession, { body: Buffer.from(pdf).fill(0), headers: evidenceHeaders })).status, 415)
assert.equal((await edge('expense-evidence', ownerSession, { body: pdf, headers: evidenceHeaders })).status, 201)
assert.equal((await edge('expense-evidence', ownerSession, { body: pdf, headers: evidenceHeaders })).status, 200)
const evidence = await checked(owner.storage.from('expense-evidence').download(object), 'Descarga de comprobante verificado')
assert.equal(Buffer.compare(Buffer.from(await evidence.arrayBuffer()), pdf), 0)
assert.ok((await owner.storage.from('expense-evidence').upload(object, pdf, { upsert: true, contentType: mime })).error)
assert.ok((await client(anon).storage.from('expense-evidence').download(object)).error)
console.log('Auth, alta, recuperación y Storage validados con servicios Supabase locales')

function totp(secret) {
  const alphabet = 'ABCDEFGHIJKLMNOPQRSTUVWXYZ234567'
  let bits = 0, value = 0
  const bytes = []
  for (const symbol of secret.replace(/=+$/, '')) {
    value = (value << 5) | alphabet.indexOf(symbol)
    bits += 5
    if (bits >= 8) { bits -= 8; bytes.push((value >>> bits) & 255) }
  }
  const counter = Buffer.alloc(8)
  counter.writeBigUInt64BE(BigInt(Math.floor(Date.now() / 30000)))
  const signature = createHmac('sha1', Buffer.from(bytes)).update(counter).digest()
  return String((signature.readUInt32BE(signature.at(-1) & 15) & 0x7fffffff) % 1000000).padStart(6, '0')
}

async function verifyMfa(account) {
  const factor = await checked(account.auth.mfa.enroll({ factorType: 'totp' }), 'Inscripción del factor sintético')
  const initialCode = totp(factor.totp.secret)
  await checked(account.auth.mfa.challengeAndVerify({ factorId: factor.id, code: initialCode }), 'MFA real')
  return { ...factor, initialCode }
}

const currentEmployee = client(anon)
;({ session: employeeSession } = await checked(currentEmployee.auth.signInWithPassword({
  email: employeeEmail, password: employeePassword,
}), 'Sesión antes de la transferencia'))
const transfer = (account, action, target, value) => account.rpc('company_admin', { shop, action, target, value })
assert.equal((await transfer(lowOwner, 'offer', created.userId, 'Sucesión sintética controlada')).error?.code, '42501')
const cancelled = await checked(transfer(owner, 'offer', created.userId, 'Propuesta a cancelar'), 'Oferta con MFA')
await checked(transfer(owner, 'cancel', cancelled.id), 'Cancelación con MFA')
const offer = await checked(transfer(owner, 'offer', created.userId, 'Sucesión sintética controlada'), 'Nueva oferta con MFA')
assert.equal((await transfer(currentEmployee, 'accept', offer.id)).error?.code, '42501')
const successorFactor=await verifyMfa(currentEmployee)
const {session:managerSession}=await checked(currentEmployee.auth.getSession(),'Sesión AAL2 de gerente')
assert.equal(await checked(currentEmployee.rpc('admin_mfa_verified'),'MFA de gerente'),true)
const subordinate={...staffDetails,first:'Empleado',last:'Sintético',email:'nuvora-subordinate@example.com',document:'TEST67890',role:'operator'}
await staff(employeeSession,subordinate,403)
const scopedStaff=await staff(managerSession,subordinate,201)
await checked(currentEmployee.rpc('set_staff_active',{shop,member:scopedStaff.userId,enabled:false}),'Gerente administra empleado de su sucursal')
assert.ok((await currentEmployee.rpc('set_staff_active',{shop,member:ownerUser.id,enabled:false})).error,'Gerente no puede desactivar propietario')
await checked(transfer(currentEmployee, 'accept', offer.id), 'Transferencia con tokens de GoTrue')
assert.equal(await checked(owner.rpc('my_role', { p_laundry: shop }), 'Revocación del administrador anterior'), null)
assert.equal(await checked(currentEmployee.rpc('my_role', { p_laundry: shop }), 'Administrador sucesor'), 'owner')
console.log('Transferencia, cancelación y revocación validadas con MFA de GoTrue')

// Browser data exists only in the disposable stack and the runner's temporary directory.
if(process.env.NUVORA_E2E_FIXTURE){
  // Match the usual installation's activated ledger using the isolated database only.
  assert.equal(new URL(config.DB_URL).hostname,'127.0.0.1')
  assert.match(shop,/^[0-9a-f-]{36}$/)
  execFileSync('psql',[config.DB_URL,'-X','-v','ON_ERROR_STOP=1','-c',`insert into nuvora_private.billing_enabled(laundry_id) values('${shop}') on conflict do nothing`],{stdio:'ignore'})
  const {session:adminSession}=await checked(currentEmployee.auth.getSession(),'Sesión del administrador de pruebas')
  const secondBranch=await checked(currentEmployee.rpc('open_branch',{p_shop:shop,p_name:'Sucursal E2E secundaria',p_address:null,p_phone:null,p_hours:null,p_manager:null}),'Sucursal E2E')
  const accounts={owner:{email:employeeEmail,password:employeePassword,secret:successorFactor.totp.secret,initialCode:successorFactor.initialCode},revoked:{email:ownerEmail,password:ownerPassword,secret:ownerFactor.totp.secret,initialCode:ownerFactor.initialCode}}
  for(const role of ['manager','cashier','operator','courier']){
    const email='nuvora-browser-'+role+'@example.com'
    const account=await staff(adminSession,{shop,first:'Prueba',last:role,email,kind:'passport',document:'E2E'+role.toUpperCase(),birth:'1990-01-01',role,active:true,branches:[role==='manager'?secondBranch:branch],work:{nationality:'Dominicana'}},201)
    const browserUser=client(anon)
    const {session}=await checked(browserUser.auth.signInWithPassword({email,password:account.password}),'Acceso inicial E2E')
    const password=newPassword()
    await staff(session,{action:'change-initial-password',password},200)
    accounts[role]={email,password,id:account.userId}
  }
  const createContact=(name,document_no='')=>checked(currentEmployee.rpc('customer_change',{shop,branch,person:null,expected:null,
    operation:'create',fields:{name,document_type:'passport',document_no},confirmed:false}),'Alta RPC de prueba')
  const customer=await createContact('Cliente E2E principal','DOCX887766')
  const remoteCustomer=await createContact('Cliente E2E secundario')
  for(let i=1;i<=30;i++)await createContact('ZZ Cliente paginado '+String(i).padStart(2,'0'))
  await checkCustomerAccess({client:()=>client(anon),accounts,owner:currentEmployee,shop,branch,secondBranch,customer,checked})
  await checkCustomerRaces(currentEmployee,shop,branch)
  const {id:categoryId}=await checked(currentEmployee.from('catalog_categories').select('id').eq('laundry_id',shop).eq('name','Básico').single(),'Categoría comercial')
  const {id:unitId}=await checked(currentEmployee.from('catalog_units').select('id').eq('laundry_id',shop).eq('abbreviation','kg').single(),'Unidad comercial')
  const service=await checked(currentEmployee.rpc('save_commercial_catalog',{shop,kind:'services',target:null,operation:'save',fields:{name:'Lavado E2E',price:'100',category_id:categoryId,unit_id:unitId}}),'Servicio E2E')
  const createOrder=(seat,person)=>checked(currentEmployee.rpc('create_branch_order',{p_shop:shop,p_branch:seat,p_customer:person,p_due:new Date(Date.now()+86400000).toISOString(),p_priority:'normal',p_notes:'',p_lines:[{service_id:service,quantity:1}]}),'Orden E2E')
  const order=await createOrder(branch,customer)
  await createOrder(secondBranch,remoteCustomer)
  const bill=(command,payload)=>checked(currentEmployee.rpc('internal_billing',{shop,branch,command,payload}),'Facturación E2E '+command)
  const invoice=await bill('draft',{order,revision:0,condition:'cash'})
  const review=await bill('draft_review',{order,invoice})
  await bill('issue',{order,invoice,review:review.review})
  const cash=(command,target,payload)=>checked(currentEmployee.rpc('cash_command',{shop,command,target,payload}),'Caja E2E')
  const register=await cash('save',null,{branch,name:'Caja E2E'})
  const shift=await cash('open',register,{request:crypto.randomUUID(),fund:100})
  await bill('collect',{order,invoice,expected_revision:0,balance:100,mode:'full',key:crypto.randomUUID(),methods:[{method:'cash',amount:100}],cash_shift:shift})
  const advanceCustomer=await createContact('Cliente E2E anticipo')
  const raceClient=await checked(currentEmployee.rpc('customer_change',{shop,branch,person:null,expected:null,
    operation:'create',fields:{name:'Cliente paralelo de prueba',document_type:'passport'},confirmed:false}),'Alta concurrente de cliente')
  const patchClient=label=>currentEmployee.rpc('customer_change',{shop,branch,person:raceClient,expected:0,
    operation:'edit',fields:{name:label,document_type:'passport'},confirmed:true})
  const updates=await Promise.all([patchClient('Ficha concurrente A'),patchClient('Ficha concurrente B')])
  assert.equal(updates.filter(reply=>reply.data===raceClient).length,1)
  assert.equal(updates.filter(reply=>reply.error?.code==='P4090').length,1)
  const readProfile=person=>checked(currentEmployee.rpc('customer_profile',{shop,branch,person}),'Ficha comercial E2E')
  const paidCustomer=await readProfile(customer)
  assert.equal(paidCustomer.orders_count,1)
  const paidDop=paidCustomer.finance.find(row=>row.currency==='DOP')
  assert.equal(paidDop.billed,100)
  assert.equal(paidDop.collected,100)
  assert.equal(paidDop.pending,0)
  const advanceOrder=await createOrder(branch,advanceCustomer)
  const advance={order:advanceOrder,expected_revision:0,balance:100,mode:'partial',key:crypto.randomUUID(),
    methods:[{method:'cash',amount:20},{method:'debit',amount:10}],cash_shift:shift}
  const [firstAdvance,retriedAdvance]=await Promise.all([bill('collect',advance),bill('collect',advance)])
  assert.equal(firstAdvance.id,retriedAdvance.id,'El reintento concurrente conserva el mismo cobro')
  const advanceReceipt=await bill('receipt',{payment:firstAdvance.id})
  assert.equal(Number(advanceReceipt.balance_after),70,'El anticipo mixto se descuenta una sola vez')
  const beforeIssue=(await readProfile(advanceCustomer)).finance.find(row=>row.currency==='DOP')
  assert.equal(beforeIssue.collected,30)
  assert.equal(beforeIssue.reserved,30)
  assert.equal(beforeIssue.free,0)
  const advanceInvoice=await bill('draft',{order:advanceOrder,revision:0,condition:'cash'})
  const advanceReview=await bill('draft_review',{order:advanceOrder,invoice:advanceInvoice})
  await bill('issue',{order:advanceOrder,invoice:advanceInvoice,review:advanceReview.review})
  const afterIssue=(await readProfile(advanceCustomer)).finance.find(row=>row.currency==='DOP')
  assert.equal(afterIssue.collected,30)
  assert.equal(afterIssue.pending,70)
  assert.equal(afterIssue.reserved,0)
  const history=(person,criteria={},seat=branch,start=0)=>checked(currentEmployee.rpc('customer_timeline',
    {shop,branch:seat,person,criteria,page_start:start}),'Historial sintético')
  // Cuenta real de prueba del entorno efímero. La orden tiene líneas y cobro.
  const worker=client(anon)
  await checked(worker.auth.signInWithPassword({email:accounts.operator.email,password:accounts.operator.password}),'Operador para historial')
  const operational=await checked(worker.rpc('customer_timeline',{shop,branch,person:customer,criteria:{},page_start:0}),'Historial operativo')
  assert.equal(operational.count,1)
  const projection=operational.rows[0]
  assert.equal(projection.id,order)
  assert.equal(projection.total,null)
  assert.equal(projection.unit_price,null)
  assert.ok(projection.order_items.length>0)
  assert.ok(projection.order_items.every(i=>i.unit_price===null))
  assert.equal(projection.financial,null)
  assert.equal(projection.events,null)
  assert.equal(operational.totals,null)
  assert.equal(operational.profile.finance,null)
  // Scope, isolation and projection are checked using signed-in sessions.
  const inaccessible={shop,branch,request_id:crypto.randomUUID(),person:customer,due:new Date(Date.now()+86400000).toISOString(),
    priority:'normal',notes:'',lines:[{service_id:service,quantity:1}],ticket:null,expected:null,expected_state:null}
  assert.equal((await worker.rpc('receive_order',inaccessible)).error?.code,'42501')
  assert.equal((await worker.rpc('find_order_request',{shop,branch,request_id:inaccessible.request_id})).data,null)
  const managerProbe=client(anon)
  await checked(managerProbe.auth.signInWithPassword({email:accounts.manager.email,password:accounts.manager.password}),'Gerente de la segunda sede')
  assert.equal((await managerProbe.rpc('receive_order',inaccessible)).error?.code,'42501')
  async function deniedCustody(session){
    const nonce=crypto.randomUUID()
    const scope={s:shop,b:branch}
    assert.equal((await session.rpc('custody_read',{...scope,kind:'all',pattern:'',skip_count:0})).error?.code,'42501')
    assert.equal((await session.rpc('custody_write',{...scope,nonce,op:'receive',p:{leg:crypto.randomUUID()}})).error?.code,'42501')
    assert.equal((await session.rpc('custody_result',{...scope,nonce})).error?.code,'42501')
  }
  await deniedCustody(managerProbe)
  await deniedCustody(worker)
  for(const role of ['cashier','courier']){
    const probe=client(anon)
    await checked(probe.auth.signInWithPassword({email:accounts[role].email,password:accounts[role].password}),'Perfil sintético '+role)
    await deniedCustody(probe)
    await probe.auth.signOut({scope:'local'})
  }
  await managerProbe.auth.signOut({scope:'local'})
  await worker.auth.signOut({scope:'local'})
  const linked=await history(customer,{financial:'settled',document:'issued'})
  assert.equal(linked.count,1)
  assert.equal(linked.rows[0].id,order)
  assert.deepEqual(linked.rows[0].events.map(row=>row.kind).sort(),['invoice','payment'])
  assert.equal(linked.totals[0].collected,100)
  assert.equal((await history(customer,{},secondBranch)).count,0)
  assert.deepEqual((await history(customer,{},branch,20)).rows,[])
  assert.equal((await history(customer,{from:'2100-01-01'})).count,0)
  const deposits=await history(advanceCustomer)
  assert.equal(deposits.totals[0].collected,30)
  assert.equal(deposits.totals[0].pending,70)
  assert.equal(deposits.rows[0].events.filter(e=>e.kind==='payment').length,1)
  const otherSeat=await checked(currentEmployee.rpc('customer_profile',{shop,branch:secondBranch,person:customer}),'Ficha E2E de otra sucursal')
  assert.equal(otherSeat.orders_count,0)
  assert.deepEqual(otherSeat.finance,[])
  const intakeContact=await createContact('Órdenes QA aisladas')
  const incoming={...inaccessible,person:intakeContact,lines:[{service_id:service,quantity:1,article:'Prenda de prueba',intake:{color:'Azul',stains:'Manga'}}]}
  const submit=payload=>currentEmployee.rpc('receive_order',payload)
  const readTicket=async(term,operational='')=>checked(currentEmployee.rpc('order_board',{shop,branch,search:term,order_state:'',first_day:null,last_day:null,
    financial_state:'',document_state:'',page_start:0,operational}),'Tablero 1.3')
  const saved=await Promise.all([submit(incoming),submit(incoming)])
  assert.equal(saved[0].error,null)
  assert.equal(saved[1].error,null)
  assert.ok(saved[0].data)
  assert.equal(saved[0].data,saved[1].data)
  const ticket=saved[0].data
  const initial=(await readTicket(ticket,'active')).orders[0]
  assert.equal(initial.total,100)
  assert.equal(initial.steps.length,1)
  const mark=initial.order_items[0].receipt_code
  assert.match(mark,/^[0-9]{18}$/)
  assert.notEqual(mark,initial.reference)
  assert.equal((await readTicket(mark)).orders[0].id,ticket)
  assert.equal((await readTicket(initial.reference)).total,1)
  assert.equal((await submit({...incoming,notes:'Distinta'})).error?.code,'P4091')
  assert.equal(await checked(currentEmployee.rpc('find_order_request',{shop,branch,request_id:incoming.request_id}),'Recuperación'),ticket)
  const patch={...incoming,expected:0,ticket,expected_state:'received',priority:'urgent',
    lines:[{...incoming.lines[0],original_position:1}]}
  const orderUpdates=await Promise.all([submit({...patch,request_id:crypto.randomUUID()}),submit({...patch,request_id:crypto.randomUUID()})])
  assert.equal(orderUpdates.filter(r=>r.data===ticket).length,1)
  assert.equal(orderUpdates.filter(r=>r.error?.code==='P4092').length,1)
  const move=()=>currentEmployee.rpc('advance_order',{shop,branch,ticket,expected:1,previous:'received',target:'washing'})
  const progress=await Promise.all([move(),move()])
  assert.equal(progress.filter(r=>!r.error).length,1)
  assert.equal(progress.filter(r=>r.error?.code==='P4092').length,1)
  const tracked=(await readTicket(mark,'urgent')).orders[0]
  assert.equal(tracked.order_items[0].intake.color,'Azul')
  assert.equal(tracked.order_items[0].receipt_code,mark)
  assert.equal(tracked.total,initial.total)
  assert.equal(tracked.steps.length,3)
  assert.equal(tracked.status,'washing')
  assert.equal((await history(intakeContact)).rows[0].status,'washing')
  assert.equal((await history(intakeContact,{},secondBranch)).count,0)
  assert.ok((await submit({...patch,request_id:crypto.randomUUID(),person:customer,ticket:order,expected:0})).error)
  assert.equal((await history(customer)).totals[0].collected,100)
  // Exercise each modality on signed PostgREST, preserving the single active pickup for the browser.
  const route=({courier:accounts.courier.id,contact:'Cliente E2E principal',address:'Calle sintética E2E',phone:'8095550111',day:new Date(Date.now()+172800000).toISOString().slice(0,10),start:'09:00',end:'10:00'})
  for(const mode of ['dropoff','both']){
    const draft={order,customer,mode,legs:mode==='both'?[route,{...route,start:'16:00',end:'17:00'}]:[route]}
    const key=crypto.randomUUID()
    const invoke=(command,params,request_id=crypto.randomUUID())=>currentEmployee.rpc('delivery_action',{shop,branch,request_id,command,params})
    const id=await checked(invoke('create',draft,key),'Trayectos '+mode)
    assert.equal(await checked(invoke('lookup',{},key),'Recuperación '+mode),id)
    const filtered=await checked(currentEmployee.rpc('delivery_view',{shop,branch,purpose:'board',filters:{mode,q:id},page_start:0}),'Modalidad '+mode)
    assert.equal(filtered.count,1)
    assert.equal(filtered.rows[0].mode,mode)
    assert.equal(filtered.rows[0].legs.length,draft.legs.length)
    await checked(invoke('cancel',{id,status:'scheduled',revision:0,reason:'Fin de prueba temporal'}),'Cancelar '+mode)
  }
  const pickupId=await checked(currentEmployee.rpc('delivery_action',{shop,branch,request_id:crypto.randomUUID(),command:'create',params:{order,customer,mode:'pickup',legs:[{courier:accounts.courier.id,contact:'Cliente E2E principal',address:'Calle sintética E2E',phone:'8095550111',day:new Date(Date.now()+172800000).toISOString().slice(0,10),start:'09:00',end:'10:00'}]}}),'Delivery E2E')
  const commercial=(purpose,filters)=>checked(currentEmployee.rpc('delivery_commerce',{shop,branch,purpose,filters,page_start:0}),'Tarifas '+purpose)
  for(const mode of ['pickup','dropoff','both']){
    await createOrder(branch,await createContact('Trayecto sintético '+mode))
  }
  const assigned={id:pickupId}
  const handoff=await checked(currentEmployee.rpc('issue_delivery_code',{p_laundry:shop,p_delivery:assigned.id}),'Confirmación sintética')
  const addressBook=await createContact('Entrega de prueba interna')
  const outbound=await createOrder(branch,addressBook)
  for(const [previous,target] of [['received','washing'],['washing','ready']]){
    const {revision:expected}=await checked(currentEmployee.from('orders').select('revision').eq('id',outbound).single(),'Revisión de la orden preparada')
    await checked(currentEmployee.rpc('advance_order',{shop,branch,ticket:outbound,expected,previous,target}),'Preparar entrega')
  }
  const deliveryId=await checked(currentEmployee.rpc('delivery_action',{shop,branch,request_id:crypto.randomUUID(),command:'create',params:{
    order:outbound,customer:addressBook,mode:'dropoff',legs:[{...route,contact:'Entrega de prueba interna',start:'14:00',end:'15:00'}]
  }}),'Entrega sintética')
  const finalCode=await checked(currentEmployee.rpc('issue_delivery_code',{p_laundry:shop,p_delivery:deliveryId}),'Código de la entrega')
  const region=await commercial('zone',{code:'E2E',name:'Centro sintético',active:true,sectors:'Sector de prueba',priority:1})
  for(const mode of ['pickup','dropoff','both']){
    await commercial('rate',{zone:region,mode,active:true,amount:mode==='both'?150:95,authorized:true,service,start:new Date(Date.now()-86400000).toISOString().slice(0,10)})
  }
  const {properties:recovery}=await checked(infrastructure.auth.admin.generateLink({type:'recovery',email:accounts.cashier.email,options:{redirectTo:'http://127.0.0.1:4183/recuperar'}}),'Recuperación de navegador sintética')
  const {properties:ownerRecovery}=await checked(infrastructure.auth.admin.generateLink({type:'recovery',email:accounts.owner.email,options:{redirectTo:'http://127.0.0.1:4183/recuperar'}}),'Recuperación de administrador con MFA')
  assert.ok(['127.0.0.1','localhost'].includes(new URL(recovery.action_link).hostname))
  assert.ok(['127.0.0.1','localhost'].includes(new URL(ownerRecovery.action_link).hostname))
  await writeFile(process.env.NUVORA_E2E_FIXTURE,JSON.stringify({accounts,recoveryLink:recovery.action_link,ownerRecoveryLink:ownerRecovery.action_link,shop,branch,secondBranch,order,assigned,handoff,deliveryId,finalCode}),{mode:0o600})
}
