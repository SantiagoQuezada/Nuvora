import assert from 'node:assert/strict'
import { test } from 'node:test'
import { allowedPaths, initialModule, loginPath, moduleRoutes } from '../src/app/moduleRoutes.ts'

test('workspace navigation preserves the five existing role matrices', () => {
  const all = Object.keys(moduleRoutes)
  const without = (...hidden) => all.filter(path => !hidden.includes(path))
  assert.deepEqual(allowedPaths('owner'), all)
  assert.deepEqual(allowedPaths('manager'), without('/app/settings', '/app/catalog'))
  assert.deepEqual(allowedPaths('cashier'), without('/app/delivery', '/app/reports', '/app/users', '/app/settings', '/app/laundries', '/app/catalog'))
  assert.deepEqual(allowedPaths('operator'), ['/app/customers', '/app/history', '/app/orders'])
  assert.deepEqual(allowedPaths('courier'), ['/app/delivery'])
})

test('unavailable deep links fall back to the existing entry module', () => {
  globalThis.location = { pathname: '/app/settings', search: '' }
  assert.equal(initialModule('owner'), 'Configuración')
  assert.equal(initialModule('cashier'), 'Órdenes')
  assert.equal(initialModule('courier'), 'Delivery')
  globalThis.location = { pathname: '/', search: '?volver=%2Fapp%2Fcash' }
  assert.equal(initialModule('manager'), 'Caja')
  assert.equal(initialModule('operator'), 'Órdenes')
  assert.equal(loginPath(false, '/app/cash'), '/?volver=%2Fapp%2Fcash')
  assert.equal(loginPath(false, '/unavailable'), '/')
})
