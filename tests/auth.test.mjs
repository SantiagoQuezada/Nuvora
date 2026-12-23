import assert from 'node:assert/strict'
import { test } from 'node:test'
import { createElement } from 'react'
import { renderToStaticMarkup } from 'react-dom/server'
import { createServer } from 'vite'
import { passwordError, recentPasswordAuthentication } from '../supabase/functions/_shared/passwordPolicy.ts'

test('new passwords share the 12-character and 72-byte policy', () => {
  assert.ok(passwordError('a'.repeat(11)))
  assert.equal(passwordError('a'.repeat(12)), undefined)
  assert.equal(passwordError('a'.repeat(72)), undefined)
  assert.ok(passwordError('a'.repeat(73)))
  assert.ok(passwordError('😀'.repeat(6)))
  assert.equal(passwordError('😀'.repeat(18)), undefined)
  assert.ok(passwordError('😀'.repeat(19)))
})

test('initial password change requires a recent real authentication method', () => {
  const now = 100000
  assert.equal(recentPasswordAuthentication([{ method: 'password', timestamp: now - 86399 }], now), true)
  assert.equal(recentPasswordAuthentication([{ method: 'recovery', timestamp: now }], now), true)
  assert.equal(recentPasswordAuthentication([{ method: 'password', timestamp: now - 86400 }, { method: 'token_refresh', timestamp: now }], now), false)
  assert.equal(recentPasswordAuthentication([{ method: 'password', timestamp: now + 1 }], now), false)
  assert.equal(recentPasswordAuthentication(undefined, now), false)
})

test('login, recovery, and account security retain their independent forms', async () => {
  Object.defineProperty(globalThis, 'localStorage', { configurable: true, value: { getItem: () => null } })
  globalThis.location = { pathname: '/', search: '' }
  const vite = await createServer({ configFile: false, server: { middlewareMode: true, hmr: false }, appType: 'custom' })
  try {
    const { Auth } = await vite.ssrLoadModule('/src/features/auth/Auth.tsx')
    const { InitialPassword } = await vite.ssrLoadModule('/src/features/auth/InitialPassword.tsx')
    const { CompanySettings } = await vite.ssrLoadModule('/src/features/settings/CompanySettings.tsx')
    const login = renderToStaticMarkup(createElement(Auth))
    assert.match(login, /Iniciar sesión/)
    assert.match(login, /Olvidé mi contraseña/)
    assert.doesNotMatch(login, /Crear cuenta|Reenviar confirmación|name="first_name"/)
    const reset = renderToStaticMarkup(createElement(Auth, { recovery: true }))
    const initial = renderToStaticMarkup(createElement(InitialPassword))
    for (const form of [reset, initial]) {
      assert.match(form, /minLength="12"|minlength="12"/i)
      assert.match(form, /maxLength="72"|maxlength="72"/i)
      assert.match(form, /name="confirmation"/)
    }
    for (const role of ['owner', 'manager']) {
      const company = renderToStaticMarkup(createElement(CompanySettings, {
        company: { id: 'synthetic-shop', name: 'Lavandería', currency: 'DOP' }, role, refresh: () => {},
      }))
      assert.match(company, /Seguridad de la cuenta/)
      assert.match(company, /Consultando el autenticador/)
      assert.doesNotMatch(company, /Proponer transferencia|Selecciona un gerente/)
    }
  } finally { await vite.close() }
})
