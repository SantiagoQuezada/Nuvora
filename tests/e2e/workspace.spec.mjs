import {intake} from './custody.mjs'
import {test,expect} from '@playwright/test'
import axe from 'axe-core'
import {readFileSync} from 'node:fs'
import {createHmac,randomBytes} from 'node:crypto'
import {setTimeout as wait} from 'node:timers/promises'

if(!process.env.NUVORA_E2E_FIXTURE)throw Error('Requiere la instalación sintética aislada de CI')
const fixture=JSON.parse(readFileSync(process.env.NUVORA_E2E_FIXTURE,'utf8'))
const {accounts}=fixture
if(!accounts.owner.email.endsWith('@example.com')||![fixture.recoveryLink,fixture.ownerRecoveryLink].every(link=>['127.0.0.1','localhost'].includes(new URL(link).hostname)))throw Error('Fixture no sintética')

function totp(secret){
  let bits=0,value=0; const bytes=[]
  for(const symbol of secret.replace(/=+$/,'')){
    value=(value<<5)|'ABCDEFGHIJKLMNOPQRSTUVWXYZ234567'.indexOf(symbol);bits+=5
    if(bits>=8){bits-=8;bytes.push((value>>>bits)&255)}
  }
  const counter=Buffer.alloc(8);counter.writeBigUInt64BE(BigInt(Math.floor(Date.now()/30000)))
  const signature=createHmac('sha1',Buffer.from(bytes)).update(counter).digest()
  return String((signature.readUInt32BE(signature.at(-1)&15)&0x7fffffff)%1000000).padStart(6,'0')
}

async function login(page,account,path='/'){
  await page.goto(path)
  await page.getByLabel('Correo electrónico').fill(account.email)
  await page.locator('input[name="password"]').fill(account.password)
  await page.getByRole('button',{name:'Iniciar sesión'}).click()
  if(account.secret){
    await expect(page.getByRole('heading',{name:'Verifica tu identidad'})).toBeVisible()
    while(totp(account.secret)===account.initialCode)await wait(1000)
    await page.getByLabel('Código de autenticación').fill(totp(account.secret))
    await page.getByRole('button',{name:'Verificar autenticador'}).click()
  }
}
const navigation=(page,label)=>page.locator('aside nav').getByRole('button',{name:new RegExp('^'+label+'(?:\\s|$)')})
async function open(page,label,path){
  const menu=page.getByRole('button',{name:'Abrir menú'})
  if(await menu.isVisible())await menu.click()
  await navigation(page,label).click()
  await expect(page).toHaveURL(new RegExp('/app/'+path+'(?:$|[?#])'))
}

async function auditWorkspace(page,info){
  const modules=[
    ['Dashboard','dashboard'],['Clientes','customers'],['Historial','history'],['Órdenes','orders'],
    ['Catálogo','catalog'],['Facturación','billing'],['Ventas','sales'],['Caja','cash'],['Gastos','expenses'],
    ['Delivery','delivery'],['Reportes','reports'],['Usuarios','users'],['Configuración','settings'],['Empresa','laundries'],
  ]
  const reports=[]
  await page.emulateMedia({reducedMotion:'reduce'})
  await page.addScriptTag({content:axe.source})
  for(const viewport of [{width:1440,height:900},{width:768,height:1024},{width:390,height:844}]){
    await page.setViewportSize(viewport)
    for(const theme of ['claro','oscuro']){
      const container=page.locator('.reference-users')
      const mode=theme==='claro'?'light':'dark'
      if(await container.getAttribute('data-theme')!==mode)await page.getByRole('button',{name:'Activar tema '+theme}).click()
      await expect(container).toHaveAttribute('data-theme',mode)
      for(const [label,path] of modules){
        await open(page,label,path)
        await expect(page.getByRole('main')).toBeVisible()
        await expect(page.getByText(/^(?:Cargando módulo|Consultando órdenes|Consultando clientes)…$/i)).toHaveCount(0)
        const contrastTarget=theme==='claro'&&['catalog','reports'].includes(path)
          ?page.locator(path==='catalog'?'.catalog-heading .primary':'.billing-results-header .workspace-secondary'):null
        if(contrastTarget)await expect(contrastTarget).toBeVisible()
        const result=await page.evaluate(async()=>{
          const report=await window.axe.run(document,{runOnly:{type:'tag',values:['wcag2a','wcag2aa','wcag21a','wcag21aa','wcag22aa']}})
          const rules=entries=>entries.map(rule=>({id:rule.id,targets:rule.nodes.map(node=>node.target)}))
          return {violations:rules(report.violations),incomplete:rules(report.incomplete),overflow:document.documentElement.scrollWidth>innerWidth}
        })
        if(contrastTarget){
          const failures=result.violations.filter(v=>v.id==='color-contrast').flatMap(v=>v.targets)
          for(const selectors of failures){
            const found=await contrastTarget.evaluate((node,selector)=>node.matches(selector),selectors[0])
            expect(found,'Contraste del botón de '+label+' en '+viewport.width+' px').toBe(false)
          }
        }
        reports.push({path,theme,width:viewport.width,...result})
      }
    }
  }
  await info.attach('axe-workspace', {body:JSON.stringify(reports,null,2),contentType:'application/json'})
  console.log('axe: '+JSON.stringify({screens:reports.length,withFindings:reports.filter(report=>report.violations.length).length,overflow:reports.filter(report=>report.overflow).length,rules:[...new Set(reports.flatMap(report=>report.violations.map(rule=>rule.id)))]}))
  for(const {path,theme,width,violations} of reports.filter(report=>report.violations.length)){
    console.log('axe finding: '+JSON.stringify({path,theme,width,rules:violations.map(rule=>({id:rule.id,nodes:rule.targets.length,first:rule.targets[0]}))}))
  }
}

test('administrador MFA, clientes, órdenes, facturación, cobros, caja, gastos y sucursales',async({page})=>{
  test.setTimeout(420000)
  await login(page,accounts.owner)
  await open(page,'Clientes','customers')
  await expect(page.getByRole('region',{name:'Directorio de clientes'}).getByText('Cliente E2E principal',{exact:true})).toBeVisible()
  await page.getByRole('button',{name:'Nuevo Cliente'}).click()
  await page.getByPlaceholder('Ej: María García López').fill('Cliente creado desde navegador')
  await page.getByRole('button',{name:'Crear cliente',exact:true}).click()
  await page.getByRole('button',{name:'Aceptar',exact:true}).click()
  await expect(page.getByText('Cliente creado desde navegador',{exact:true})).toBeVisible()
  const name='Cliente creado desde navegador'
  await page.getByRole('button',{name:'Ficha de '+name,exact:true}).click()
  const profile=page.getByRole('dialog',{name:'Ficha del cliente'})
  await expect(profile.getByText('Sin órdenes',{exact:false})).toBeVisible()
  await page.keyboard.press('Escape')
  await page.getByRole('button',{name:'Editar a '+name}).click()
  await page.getByLabel('Número de cédula').fill('00112345678')
  await expect(page.getByLabel('Número de cédula')).toHaveValue('001-1234567-8')
  await page.getByLabel('Preferencias e instrucciones de servicio').fill('Sin fragancia')
  await page.getByRole('button',{name:'Guardar cambios',exact:true}).click()
  await page.getByRole('alertdialog',{name:'Editar cliente'}).getByRole('button',{name:'Guardar cambios'}).click()
  await page.getByRole('button',{name:'Aceptar',exact:true}).click()
  await page.getByRole('button',{name:'Archivar a '+name}).click()
  await page.getByRole('alertdialog').getByRole('button',{name:'Archivar cliente'}).click()
  await page.getByRole('button',{name:'Aceptar',exact:true}).click()
  await expect(page.getByRole('button',{name:'Ficha de '+name})).toHaveCount(0)
  await page.getByRole('combobox',{name:'Estado del cliente',exact:true}).selectOption('archived')
  await page.getByRole('button',{name:'Reactivar a '+name}).click()
  await page.getByRole('alertdialog').getByRole('button',{name:'Reactivar cliente'}).click()
  await page.getByRole('button',{name:'Aceptar',exact:true}).click()
  await page.getByRole('button',{name:'Limpiar filtros'}).click()
  await page.getByRole('textbox',{name:'Buscar clientes'}).fill('001-1234567-8')
  await page.getByRole('button',{name:'Ficha de '+name}).click()
  await expect(profile.getByText('Sin fragancia')).toBeVisible()
  await page.keyboard.press('Escape')
  await page.getByRole('textbox',{name:'Buscar clientes'}).fill('ZZ Cliente paginado')
  await expect(page.getByText('Cliente creado desde navegador',{exact:true})).toHaveCount(0)
  await expect(page.getByText('(30 registros)',{exact:true})).toBeVisible()
  await expect(page.getByRole('region',{name:'Directorio de clientes'}).locator('tbody tr')).toHaveCount(25)
  await page.getByRole('button',{name:'Siguiente',exact:true}).click()
  await expect(page.getByRole('region',{name:'Directorio de clientes'}).locator('tbody tr')).toHaveCount(5)
  await page.getByRole('textbox',{name:'Buscar clientes'}).fill('')
  await open(page,'Órdenes','orders')
  await page.getByLabel('Sucursal',{exact:true}).selectOption(fixture.branch)
  await expect(page.getByText('Cliente E2E principal',{exact:true})).toBeVisible()
  await expect(page.getByText('Cliente E2E secundario',{exact:true})).toHaveCount(0)
  const orderSearch=page.getByRole('searchbox',{name:'Buscar órdenes'})
  let releaseSearch
  let interceptedSearch
  const blocked=new Promise(resolve=>{releaseSearch=resolve})
  const arrived=new Promise(resolve=>{interceptedSearch=resolve})
  const orderEndpoint='**/rest/v1/rpc/order_board'
  await page.route(orderEndpoint,async route=>{
    if(route.request().postDataJSON()?.search!=='Cliente E2E principal')return route.continue()
    interceptedSearch()
    await blocked
    await route.continue().catch(()=>{})
  })
  try{
    await orderSearch.fill('Cliente E2E principal')
    await expect(page.getByText('Cliente E2E principal',{exact:true})).toHaveCount(0)
    await Promise.race([arrived,wait(10000,undefined,{ref:false}).then(()=>{throw Error('No llegó la consulta de órdenes')})])
    await orderSearch.fill('Cliente E2E secundario')
    await expect(page.getByText('No hay órdenes para mostrar.')).toBeVisible()
  }finally{
    releaseSearch()
    await page.unroute(orderEndpoint)
  }
  await expect(page.getByText('Cliente E2E principal',{exact:true})).toHaveCount(0)
  await orderSearch.clear()
  await expect(page.getByText('Cliente E2E principal',{exact:true})).toBeVisible()
  await page.getByRole('button',{name:'Nueva Orden'}).click()
  await page.getByPlaceholder('Nombre, cédula, pasaporte o teléfono').fill('Cliente creado desde navegador')
  await page.getByRole('button',{name:/Cliente creado desde navegador/}).click()
  await page.getByRole('button',{name:/Lavado E2E/}).click()
  await page.getByLabel('Fecha estimada').fill(new Date(Date.now()+2*86400000).toISOString().slice(0,10))
  await page.locator('.order-line summary').first().click()
  await page.getByLabel('Color 1',{exact:true}).fill('Azul')
  await page.getByLabel('Manchas 1',{exact:true}).fill('Cuello')
  await page.locator('input[name=hour]').fill('17:30')
  // Discard the first committed response. The recovery RPC must find the one order.
  const intakeUrl='**/rest/v1/rpc/receive_order'
  let persisted=false
  await page.route(intakeUrl,async route=>{
    const reply=await route.fetch()
    if(!reply.ok())return route.fulfill({response:reply})
    persisted=true
    return route.abort('failed')
  })
  await page.getByRole('button',{name:'Crear orden',exact:true}).click()
  await page.getByRole('button',{name:'Aceptar',exact:true}).click()
  await expect(page.getByText('Cliente creado desde navegador',{exact:true})).toBeVisible()
  await page.unroute(intakeUrl)
  expect(persisted).toBe(true)
  const ticketRow=page.getByRole('row').filter({hasText:'Cliente creado desde navegador'})
  await expect(ticketRow).toHaveCount(1)
  await ticketRow.getByRole('button',{name:/Más acciones/}).click()
  await expect(page.locator('.nv-tracking')).toContainText('Azul')
  await expect(page.locator('.nv-tracking')).toContainText('Cuello')
  await page.locator('.nv-tracking summary').first().click()
  await page.locator('.nv-tag-grid input').first().check()
  const labelCode=await page.locator('.nv-tag-print code').innerText()
  expect(labelCode).toMatch(/^[0-9]{18}$/)
  await page.locator('.nv-tag-tools button').click()
  await expect(page.locator('.nv-tag-print svg')).toHaveCount(2)
  await page.locator('.nv-tag-tools select').selectOption('small')
  await expect(page.locator('.nv-tag-print')).toHaveAttribute('data-format','small')
  await page.keyboard.press('Escape')
  await expect(page.locator('.nv-tag-print')).toHaveCount(0)
  await page.getByLabel('Buscar órdenes',{exact:true}).fill(labelCode)
  await expect(ticketRow).toHaveCount(1)
  await page.getByLabel('Buscar órdenes',{exact:true}).clear()
  await open(page,'Clientes','customers')
  await page.getByRole('textbox',{name:'Buscar clientes'}).fill('Cliente E2E principal')
  await page.getByRole('button',{name:'Historial de Cliente E2E principal',exact:true}).click()
  await page.getByRole('button',{name:'Volver a Clientes',exact:true}).click()
  await expect(page.getByRole('textbox',{name:'Buscar clientes'})).toHaveValue('Cliente E2E principal')
  await page.getByRole('button',{name:'Historial de Cliente E2E principal',exact:true}).click()
  await page.goBack()
  await expect(page.getByRole('textbox',{name:'Buscar clientes'})).toHaveValue('Cliente E2E principal')
  await open(page,'Historial','history')
  await page.getByRole('searchbox',{name:'Buscar cliente',exact:true}).fill('Cliente E2E principal')
  await page.getByRole('button',{name:'Ver historial de Cliente E2E principal',exact:true}).click()
  await page.getByRole('button',{name:'Volver al directorio de Historial'}).click()
  await expect(page.getByRole('searchbox',{name:'Buscar cliente',exact:true})).toHaveValue('Cliente E2E principal')
  await page.getByRole('button',{name:'Ver historial de Cliente E2E principal',exact:true}).click()
  await page.goBack()
  await expect(page.getByRole('searchbox',{name:'Buscar cliente',exact:true})).toHaveValue('Cliente E2E principal')
  await page.goForward()
  await expect(page.getByRole('button',{name:'Volver al directorio de Historial'})).toBeVisible()
  await page.getByPlaceholder('Número completo o parcial').fill(fixture.order.slice(0,12))
  await expect(page.getByRole('checkbox',{name:/Seleccionar comprobante/})).toHaveCount(1)
  await expect(page.locator('.nv-timeline .nv-events')).toContainText('Recibo')
  await page.getByRole('checkbox',{name:/Seleccionar comprobante/}).check()
  await expect(page.locator('body > .print-receipts section')).toHaveCount(1)
  await page.getByLabel('Pedido desde').fill('2100-01-01')
  await expect(page.locator('body > .print-receipts')).toHaveCount(0)
  await expect(page.locator('.nv-timeline')).toContainText('No hay órdenes')
  await page.getByRole('button',{name:'Limpiar filtros'}).click()
  await expect(page.getByRole('checkbox',{name:/Seleccionar comprobante/})).not.toBeChecked()
  await open(page,'Facturación','billing')
  await expect(page.getByText('Facturación interna',{exact:true}).first()).toBeVisible()
  await open(page,'Ventas','sales')
  await expect(page.getByText('Registro de Ventas',{exact:true}).first()).toBeVisible()
  await open(page,'Caja','cash')
  await expect(page.getByRole('heading',{name:'Caja',exact:true})).toBeVisible()
  await page.getByRole('button',{name:'Conciliación',exact:true}).click()
  await expect(page.getByText(/Conciliación financiera/i).first()).toBeVisible()
  await open(page,'Gastos','expenses')
  await expect(page.getByRole('heading',{name:'Gastos',exact:true})).toBeVisible()
  await open(page,'Delivery','delivery')
  await expect(page.getByText('Servicio de Delivery',{exact:true}).first()).toBeVisible()
  const board=page.locator('.dv')
  const filter=board.getByRole('searchbox',{name:'Buscar servicio'})
  await filter.fill('Cliente E2E principal')
  const card=board.locator('.dv-card').first()
  await expect(card).toBeVisible()
  const mode=board.getByLabel('Tipo de servicio')
  for(const [value,name,length] of [['pickup','Solo retiro',3],['dropoff','Solo entrega',4],['both','Retiro y entrega',6]]){
    await mode.selectOption(value)
    await expect(card.getByText(name,{exact:true})).toBeVisible()
    await expect(card.locator('ol li')).toHaveCount(length)
    await expect(card.getByText('Retiro',{exact:true})).toHaveCount(value==='dropoff'?0:1)
    await expect(card.getByText('Entrega',{exact:true})).toHaveCount(value==='pickup'?0:1)
  }
  for(const stat of await board.locator('.dv-stats button').all()){
    const amount=stat.locator('b')
    await expect(amount).toHaveText(/^\d+$/)
    const n=Number(await amount.innerText())
    await stat.click()
    await expect(board.locator('.dv-top strong[role="status"]')).toHaveText(new RegExp('^'+n+' servicios'))
    await expect(board.locator('.dv-card')).toHaveCount(n)
  }
  await mode.selectOption('pickup')
  await board.locator('.dv-stats button').first().click()
  await expect(card.getByText('Solo retiro',{exact:true})).toBeVisible()
  await card.locator('.dv-link').first().click()
  const linked=page.getByRole('dialog',{name:'Consultar orden'})
  await expect(linked.getByRole('heading',{name:'Prendas y servicios'})).toBeVisible()
  await linked.getByText('Volver a Delivery').click()
  await expect(filter).toHaveValue('Cliente E2E principal')
  await board.getByRole('button',{name:'Agenda',exact:true}).click()
  await expect(board.locator('.dv-list article').first()).toBeVisible()
  await board.getByText('Nuevo Delivery',{exact:true}).click()
  await expect(page.getByRole('dialog',{name:'Nuevo Delivery'})).toBeVisible()
  await page.keyboard.press('Escape')
  await board.getByText('Limpiar filtros').click()
  await expect(filter).toHaveValue('')
  await expect(card).toBeVisible()
  await page.getByLabel('Sucursal',{exact:true}).selectOption(fixture.branch)
  await board.getByRole('button',{name:'Zonas y tarifas'}).click()
  await expect(board.getByText(/Centro sintético/).first()).toBeVisible()
  await expect(board.getByRole('button',{name:'Editar tarifa'})).toHaveCount(3)
  await board.getByRole('button',{name:'Operación',exact:true}).click()
  for(const mode of ['pickup','dropoff','both']){
    const name='Trayecto sintético '+mode
    await board.getByText('Nuevo Delivery',{exact:true}).click()
    const dialog=page.getByRole('dialog',{name:'Nuevo Delivery'})
    await dialog.getByLabel('Modalidad').selectOption(mode)
    await dialog.getByLabel('Orden del cliente').fill(name)
    await dialog.locator('.dv-options button').filter({hasText:name}).first().click()
    const date=new Date(Date.now()+4*86400000).toISOString().slice(0,10)
    for(const prefix of mode==='both'?['pickup','dropoff']:[mode]){
      const fill=(key,value)=>dialog.locator('input[name="'+prefix+key+'"]').fill(value)
      await fill('phone','8095550123')
      await fill('address','Calle de la prueba 12')
      await fill('day',date)
      await fill('start',prefix==='pickup'?'09:00':'13:00')
      await fill('end',prefix==='pickup'?'10:00':'14:00')
    }
    await dialog.getByRole('button',{name:/Centro sintético/}).first().click()
    await dialog.getByText('Consultar tarifa',{exact:true}).click()
    await expect(dialog.getByText(/Un cargo por servicio/)).toContainText(mode==='both'?'150.00':'95.00')
    await dialog.locator('button[type=submit]').last().click()
    const confirm=page.getByRole('alertdialog')
    await confirm.getByRole('button',{name:'Confirmar',exact:true}).click()
    await page.getByRole('alertdialog',{name:/Delivery programado/}).getByRole('button',{name:'Aceptar'}).click()
    await expect(dialog).toHaveCount(0)
    await filter.fill(name)
    await expect(board.locator('.dv-card').filter({hasText:name})).toHaveCount(1)
    await filter.clear()
  }
  await board.getByText('Recepción de Delivery',{exact:true}).click()
  await board.getByRole('button',{name:'Solicitar retiro'}).click()
  const booking=page.getByRole('dialog',{name:'Programar retiro'})
  await booking.getByPlaceholder('Nombre o teléfono',{exact:true}).fill('Trayecto sintético pickup')
  await booking.locator('.dv-options button').filter({hasText:'Trayecto sintético pickup'}).first().click()
  const bookField=(key,value)=>booking.locator('input[name="pickup'+key+'"]').fill(value)
  await bookField('phone','8095550172')
  await bookField('address','Calle del transporte sintético 8')
  await bookField('day',new Date(Date.now()+604800000).toISOString().slice(0,10))
  await bookField('start','08:00')
  await bookField('end','09:00')
  await booking.getByPlaceholder('Buscar por nombre',{exact:true}).fill('courier')
  await booking.locator('.dv-options button').first().click()
  await booking.getByRole('button',{name:/Centro sintético/}).first().click()
  await booking.getByText('Consultar tarifa',{exact:true}).click()
  // The server commits the authenticated transaction, but the browser loses its response.
  let writes=0
  const intercept=async route=>{
    writes++
    const committed=await route.fetch()
    expect(committed.ok()).toBeTruthy()
    await route.abort()
  }
  await page.route('**/rpc/custody_write',intercept,{times:1})
  await booking.locator('button[type=submit]').last().click()
  await expect(booking.getByRole('alert').last()).toBeVisible()
  const marker=await page.evaluate(()=>Object.keys(sessionStorage).filter(key=>key.startsWith('custody:')).map(k=>sessionStorage.getItem(k)))
  expect(marker).toHaveLength(1)
  expect(marker[0]).toMatch(/^[a-f0-9-]{36}$/i)
  await page.reload()
  await expect(page.getByLabel('Sucursal',{exact:true})).toBeVisible()
  if(!await board.isVisible())await open(page,'Delivery','delivery')
  await page.getByLabel('Sucursal',{exact:true}).selectOption(fixture.branch)
  await board.getByText('Recepción de Delivery',{exact:true}).click()
  const seats=board.getByLabel('Sucursal de recepción',{exact:true})
  if(await seats.count())await seats.selectOption(fixture.branch)
  await expect(board.getByRole('status').filter({hasText:/confirmó.*custodia/i})).toBeVisible()
  expect(writes).toBe(1)
  await board.getByLabel('Etapa del retiro').selectOption('planned')
  await expect(booking).toHaveCount(0)
  const pending=board.locator('.wh-cards article').filter({hasText:'Solicitud sin orden'}).filter({hasText:'Trayecto sintético pickup'})
  await expect(pending).toHaveCount(1)
  await expect(pending.locator('code')).toHaveText(/^NV-[A-F0-9]{32}$/)
  await pending.getByText('Ver trazabilidad').click()
  await expect(page.getByRole('dialog').getByText('Programado',{exact:true})).toBeVisible()
  await page.keyboard.press('Escape')
  await intake(page,board,pending,login,accounts.courier)
  await board.getByRole('button',{name:'Operación',exact:true}).click()
  await board.getByPlaceholder('Buscar por nombre',{exact:true}).fill('courier')
  await board.locator('.dv-options button').first().click()
  await filter.fill('Cliente E2E principal')
  await board.getByText('Nuevo Delivery',{exact:true}).click()
  // Emulate a scope change while the modal owns focus; a native modal makes the header inert.
  await page.evaluate(next=>{
    const seat=Array.from(document.querySelectorAll('select')).find(el=>Array.from(el.options).some(o=>o.value===next)&&!el.closest('dialog'))
    if(!seat)throw Error('Falta selector de sucursal')
    seat.value=next
    seat.dispatchEvent(new Event('change',{bubbles:true}))
  },fixture.secondBranch)
  await expect(page.locator('.dv-dialog')).toHaveCount(0)
  await expect(board.getByRole('searchbox',{name:'Buscar servicio'})).toHaveValue('')
  await expect(board.getByPlaceholder('Buscar por nombre',{exact:true})).toHaveValue('')
  await expect(board.getByText('Cliente E2E principal',{exact:true})).toHaveCount(0)
  await auditWorkspace(page,test.info())
})

test('recuperación, cambio de contraseña y permisos de cajero',async({page})=>{
  const password='Nv!7'+randomBytes(20).toString('hex')
  await page.goto(fixture.recoveryLink)
  await expect(page.getByRole('heading',{name:'Guardar contraseña'})).toBeVisible()
  await page.locator('input[name="password"]').fill(password)
  await page.locator('input[name="confirmation"]').fill(password)
  await page.getByRole('button',{name:'Guardar contraseña',exact:true}).click()
  await page.getByRole('button',{name:'Guardar contraseña',exact:true}).last().click()
  await page.getByRole('button',{name:'Aceptar',exact:true}).click()
  await expect(navigation(page,'Caja')).toBeVisible()
  await expect(navigation(page,'Usuarios')).toHaveCount(0)
  await page.getByRole('button',{name:'Cerrar sesión',exact:true}).click()
  await expect(page.getByRole('button',{name:'Iniciar sesión',exact:true})).toBeVisible()
  await login(page,{email:accounts.cashier.email,password},'/app/users')
  await expect(navigation(page,'Caja')).toBeVisible()
  await expect(navigation(page,'Usuarios')).toHaveCount(0)
})

test('el administrador con MFA puede recuperar su contraseña mediante el autenticador',async({page})=>{
  await page.goto(fixture.ownerRecoveryLink)
  await expect(page.getByRole('heading',{name:'Verifica tu identidad'})).toBeVisible()
  await expect(page.getByRole('heading',{name:'Guardar contraseña'})).toHaveCount(0)
  // A TOTP used during the preceding owner journey cannot be replayed.
  const previous=totp(accounts.owner.secret)
  while(totp(accounts.owner.secret)===previous)await wait(1000)
  await page.getByLabel('Código de autenticación').fill(totp(accounts.owner.secret))
  await page.getByRole('button',{name:'Verificar autenticador'}).click()
  await expect(page.getByRole('heading',{name:'Guardar contraseña'})).toBeVisible()
  const password='Nv!7'+randomBytes(20).toString('hex')
  await page.locator('input[name="password"]').fill(password)
  await page.locator('input[name="confirmation"]').fill(password)
  await page.getByRole('button',{name:'Guardar contraseña',exact:true}).click()
  await page.getByRole('button',{name:'Guardar contraseña',exact:true}).last().click()
  await page.getByRole('button',{name:'Aceptar',exact:true}).click()
  await expect(navigation(page,'Usuarios')).toBeVisible()
})

test('gerente y operador conservan su alcance y los enlaces prohibidos se resuelven',async({browser})=>{
  for(const role of ['manager','operator']){
    const page=await browser.newPage()
    try{
      await login(page,accounts[role],'/app/settings')
      await expect(navigation(page,'Órdenes')).toBeVisible()
      await expect(navigation(page,'Configuración')).toHaveCount(0)
      await open(page,'Órdenes','orders')
      await expect(page.getByText(role==='manager'?'Cliente E2E secundario':'Cliente E2E principal',{exact:true})).toBeVisible()
      await expect(page.getByText(role==='manager'?'Cliente E2E principal':'Cliente E2E secundario',{exact:true})).toHaveCount(0)
      if(role==='manager'){
        await open(page,'Empresa','laundries')
        const security=page.getByRole('region',{name:'Seguridad de la cuenta'})
        await security.getByRole('button',{name:'Configurar autenticador'}).click()
        const secret=await security.locator('.company-enrollment code').textContent()
        await security.getByLabel('Código de autenticación').fill(totp(secret))
        await security.getByRole('button',{name:'Verificar autenticador'}).click()
        await page.getByRole('button',{name:'Aceptar',exact:true}).click()
        await expect(security.getByText(/Sesión verificada con doble factor/)).toBeVisible()
        await open(page,'Usuarios','users')
        await expect(page.getByText('Usuarios del sistema',{exact:true}).first()).toBeVisible()
      }
      if(role==='operator')await expect(navigation(page,'Caja')).toHaveCount(0)
    }finally{await page.close()}
  }
})

test('agenda privada: retiro, entrega y confirmación recuperable',async({page},info)=>{
  test.setTimeout(150000)
  await login(page,accounts.courier,'/app/users')
  const desk=page.locator('.courier-agenda')
  await expect(desk.getByText('Cliente E2E principal',{exact:true}).first()).toBeVisible()
  await expect(navigation(page,'Usuarios')).toHaveCount(0)
  await expect(desk.getByText('Centro sintético')).toHaveCount(0)
  for(const width of [320,390,768,1440])for(const theme of ['light','dark']){
    await page.setViewportSize({width,height:844})
    await page.emulateMedia({colorScheme:theme,reducedMotion:'reduce'})
    await page.evaluate(theme=>document.documentElement.dataset.theme=theme,theme)
    await expect.poll(()=>page.evaluate(()=>document.documentElement.scrollWidth<=window.innerWidth)).toBe(true)
    if(width===390)await info.attach('agenda-'+theme,{body:await page.screenshot({fullPage:true}),contentType:'image/png'})
  }
  await page.addScriptTag({content:axe.source})
  const violations=await page.evaluate(async()=> (await window.axe.run('.courier-agenda',{
    runOnly:{type:'tag',values:['wcag2a','wcag2aa','wcag21aa']}
  })).violations.map(rule=>rule.id))
  expect(violations).toEqual([])
  const accept=()=>page.getByRole('alertdialog').getByRole('button',{name:'Aceptar'}).click()
  for(const [name,code] of [['Cliente E2E principal',fixture.handoff],['Entrega de prueba interna',fixture.finalCode]]){
    const stop=desk.locator('article').filter({hasText:name})
    await stop.getByRole('button',{name:'Iniciar recorrido',exact:true}).click()
    await page.getByRole('alertdialog').getByRole('button',{name:'Iniciar recorrido',exact:true}).click()
    await accept()
    const confirm=stop.getByRole('button',{name:'Confirmar con código'})
    await confirm.click()
    const input=stop.locator('input[name="code"]')
    if(name==='Cliente E2E principal'){
      const bags=stop.locator('input[name="packages"]')
      await expect(bags).toBeVisible()
      await bags.fill('2')
    }
    if(name==='Cliente E2E principal'){
      await input.fill(code==='00000000'?'00000001':'00000000')
      await stop.getByText('Registrar confirmación').click()
      await expect(desk.getByText(/Código incorrecto/)).toBeVisible()
      await page.route('**/rpc/confirm_packages',async route=>{
        await route.fetch()
        await route.abort()
      },{times:1})
    }
    if(name==='Cliente E2E principal')await stop.locator('input[name="packages"]').fill('2')
    await input.fill(code)
    await stop.getByText('Registrar confirmación').click()
    if(name==='Cliente E2E principal'){
      await expect(desk.getByText('Recuperar resultado')).toBeVisible()
      await page.reload()
    }
    await expect(desk.getByText(/Confirmación exitosa/)).toBeVisible()
    await expect(stop).toHaveCount(0)
  }
  await desk.getByRole('button',{name:'Historial',exact:true}).click()
  await expect(desk.locator('article')).toHaveCount(2)
  await expect(desk.getByText('Histórico sin recepción verificada')).toHaveCount(0)
  await desk.getByRole('button',{name:/^En custodia/}).click()
  await expect(desk.locator('article')).toHaveCount(1)
  await expect(desk.getByText(/2 bultos · Pendiente de entregar en la sucursal/)).toBeVisible()
  await expect(desk.locator('a[href^="tel:"]')).toHaveCount(0)
  await expect(desk.getByText('Cliente E2E principal')).toHaveCount(0)
})

test('el administrador revocado no recupera el área de trabajo con MFA',async({page})=>{
  await login(page,accounts.revoked)
  await expect(page.getByRole('heading',{name:'Acceso a la empresa'})).toBeVisible()
  await expect(navigation(page,'Usuarios')).toHaveCount(0)
})
