import assert from 'node:assert/strict'
import test from 'node:test'
import { api, ApiError } from '../src/api.js'

test('Ошибки API следуют языку страницы при недоступном localStorage', async (t) => {
  const detail = 'Неверный email или пароль'
  t.mock.method(globalThis, 'fetch', async () => Response.json({ detail }, { status: 401 }))
  const storage = Object.getOwnPropertyDescriptor(globalThis, 'localStorage')
  t.after(() => {
    delete globalThis.document
    if (storage) Object.defineProperty(globalThis, 'localStorage', storage)
    else delete globalThis.localStorage
  })
  Object.defineProperty(globalThis, 'localStorage', {
    configurable: true,
    get() { throw new DOMException('Storage blocked', 'SecurityError') },
  })
  globalThis.document = { documentElement: { lang: 'en' } }
  for (const [lang, message] of [['en', 'Wrong email or password'], ['ru', detail]]) {
    document.documentElement.lang = lang
    await assert.rejects(api.me(), (error) => {
      assert.ok(error instanceof ApiError)
      assert.equal(error.status, 401)
      assert.equal(error.message, message)
      return true
    })
  }
})
