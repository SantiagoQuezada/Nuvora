import {test,expect} from '@playwright/test'

test('navegación por teclado, modal y diseño adaptable en datos de demostración',async({browser})=>{
  for(const viewport of [{width:1440,height:900},{width:1024,height:768},{width:768,height:1024},{width:390,height:844}]){
    const context=await browser.newContext({viewport,reducedMotion:'reduce'})
    const page=await context.newPage()
    try{
      await page.goto('/vista-clientes')
      await expect(page.getByText('Directorio de Clientes',{exact:false}).first()).toBeVisible()
      expect(await page.evaluate(()=>document.documentElement.scrollWidth<=innerWidth)).toBe(true)
      if(viewport.width<1024){
        await expect(page.locator('aside')).toHaveAttribute('inert','')
        await page.getByRole('button',{name:'Abrir menú'}).focus()
        await page.keyboard.press('Enter')
        await expect(page.getByRole('button',{name:'Cerrar menú'})).toBeFocused()
        await page.keyboard.press('Escape')
        await expect(page.getByRole('button',{name:'Abrir menú'})).toBeFocused()
      }
      const create=page.getByRole('button',{name:'Nuevo Cliente'})
      await create.focus()
      await page.keyboard.press('Enter')
      await expect(page.getByRole('dialog',{name:'Nuevo Cliente'})).toBeVisible()
      await expect(page.getByLabel('Nombre completo',{exact:true})).toBeVisible()
      await page.keyboard.press('Escape')
      await expect(page.getByRole('dialog',{name:'Nuevo Cliente'})).toHaveCount(0)
      await expect(create).toBeFocused()
      await page.getByRole('button',{name:'Activar tema oscuro'}).click()
      await expect(page.locator('.reference-users')).toHaveAttribute('data-theme','dark')
      expect(await page.evaluate(()=>document.documentElement.scrollWidth<=innerWidth)).toBe(true)
      if(viewport.width===390){
        await page.getByRole('button',{name:'Abrir menú'}).click()
        await page.locator('aside nav').getByRole('button',{name:/^Órdenes/}).click()
        await expect(page.getByRole('button',{name:'Nueva Orden'})).toBeVisible()
        const panel=page.locator('.orders-panel')
        expect(await panel.evaluate(element=>getComputedStyle(element).backgroundColor)).toBe('rgb(30, 41, 59)')
        const orderTable=page.locator('.orders-data-table')
        expect(await orderTable.evaluate(element=>element.getBoundingClientRect().width<=element.parentElement.clientWidth+1)).toBe(true)
        await expect(orderTable.locator('td[data-label="Cliente"]').first()).toBeVisible()
      }
    }finally{await context.close()}
  }
})
