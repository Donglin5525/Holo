import assert from 'node:assert/strict'
import { readFile } from 'node:fs/promises'
import { test } from 'node:test'
import { runInNewContext } from 'node:vm'

const script = await readFile(new URL('../public/media/site.js', import.meta.url), 'utf8')

test('官网首页和静态页只上报活动短码，站内切页保留来源，外部再次访问不串活动', async () => {
  const beacons = []
  const storage = new Map()
  const page = (search, referrer) => {
    const window = {}
    const listener = {}
    runInNewContext(script, {
      window, URL, URLSearchParams, Blob,
      location: { origin: 'https://holoapp.cn', pathname: '/', search },
      document: { referrer, documentElement: { dataset: {} },
        querySelectorAll: () => [{ addEventListener: (name, fn) => { listener[name] = fn } }] },
      navigator: { userAgent: 'iPhone', sendBeacon: (_, body) => beacons.push(body) },
      sessionStorage: {
        setItem: (k, v) => storage.set(k, v), getItem: k => storage.get(k), removeItem: k => storage.delete(k),
      },
    })
    return { window, listener }
  }
  const home = page('?utm_campaign=ios_123&utm_source=blog&content=private', 'https://example.com/?q=private')
  home.window.holoSendWebHit('download')
  page('', 'https://holoapp.cn/').listener.click()
  page('', '')
  const rows = await Promise.all(beacons.map(async b => JSON.parse(await b.text())))
  assert.deepEqual(rows.map(r => r.kind), ['view', 'download', 'view', 'download', 'view'])
  assert.equal(rows[0].referrer, 'https://example.com')
  assert.equal(rows[3].campaign, 'ios_123')
  assert.equal(rows[3].trafficSource, 'blog')
  assert.equal(rows[4].campaign, undefined)
  assert.doesNotMatch(JSON.stringify(rows), /private/)
})
