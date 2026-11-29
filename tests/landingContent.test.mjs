import test from 'node:test'
import assert from 'node:assert/strict'
import { readFile } from 'node:fs/promises'

import {
  appStoreUrl,
  legalLinks,
  navItems,
  productModules,
} from '../src/landing/content.js'

test('landing page describes the five Holo product modules in order', () => {
  assert.deepEqual(
    productModules.map((module) => module.title),
    ['记账', '待办', '习惯', '想法', '健康'],
  )

  for (const module of productModules) {
    assert.ok(module.description.trim(), `${module.title} should have description copy`)
  }
})

test('primary navigation leads to the product, HoloAI, and memory sections', () => {
  assert.deepEqual(
    navItems.map((item) => item.href),
    ['#modules', '#holoai', '#memory-gallery'],
  )
})

test('download points to the same official listing with or without JavaScript', async () => {
  assert.equal(appStoreUrl, 'https://apps.apple.com/cn/app/id6770199832')

  const html = await readFile(new URL('../index.html', import.meta.url), 'utf8')
  const fallback = html.match(/<noscript>[\s\S]*?<\/noscript>/)?.[0]
  assert.ok(fallback?.includes(`href="${appStoreUrl}"`))
})

test('support and legal links point to their standalone pages', () => {
  assert.deepEqual(
    legalLinks.map((link) => link.href),
    ['/support', '/privacy', '/terms', '/data-deletion'],
  )
})
