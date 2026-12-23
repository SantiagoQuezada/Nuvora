import {defineConfig} from '@playwright/test'

export default defineConfig({
  testDir: './tests/e2e',
  workers: 1,
  fullyParallel: false,
  timeout: 120000,
  expect: {timeout: 15000},
  reporter: 'line',
  use: {baseURL:'http://127.0.0.1:4183',browserName:'chromium',viewport:{width:1440,height:900},actionTimeout:15000,trace:'off',screenshot:'off',video:'off'},
})
