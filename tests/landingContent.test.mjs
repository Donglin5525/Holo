import test from 'node:test'
import assert from 'node:assert/strict'
import { access, readFile, stat } from 'node:fs/promises'

import {
  appStoreUrl,
  contentPages,
  featuredGuides,
  legalLinks,
  navItems,
  productModules,
} from '../src/landing/content.js'

function countTag(html, tag) {
  const opens = (html.match(new RegExp(`<${tag}(?:\\s|>)`, 'g')) || []).length
  const closes = (html.match(new RegExp(`</${tag}>`, 'g')) || []).length
  return { opens, closes }
}

test('landing page describes the five Holo product modules in order', () => {
  assert.deepEqual(
    productModules.map((module) => module.title),
    ['记账', '待办', '习惯', '想法', '健康'],
  )

  for (const module of productModules) {
    assert.ok(module.description.trim(), `${module.title} should have description copy`)
    assert.ok(module.href?.startsWith('/'), `${module.title} should link to a detail page`)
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
  assert.ok(html.includes('property="og:image"'), 'index.html should declare og:image')
  assert.ok(html.includes('hreflang="en"'), 'index.html should link English alternate')
})

test('support and legal links point to their standalone pages', () => {
  assert.deepEqual(
    legalLinks.map((link) => link.href),
    ['/support', '/privacy', '/terms', '/data-deletion'],
  )
})

test('every content page exists in public/ and in the sitemap', async () => {
  const sitemap = await readFile(new URL('../public/sitemap.xml', import.meta.url), 'utf8')
  for (const page of contentPages) {
    const file = new URL(`../public${page.href}.html`, import.meta.url)
    const html = await readFile(file, 'utf8')
    assert.ok(html.includes('data-hit="download"'), `${page.href} should carry the download beacon`)
    assert.ok(html.includes('/media/site.js'), `${page.href} should load site.js for view & download tracking`)
    assert.ok(html.includes('粤ICP备'), `${page.href} should keep the ICP footer`)
    assert.ok(sitemap.includes(`<loc>https://holoapp.cn${page.href}</loc>`), `${page.href} missing from sitemap`)
  }
})

test('all sitemap URLs have matching files, valid SEO metadata, balanced tags, and analytics', async () => {
  const sitemap = await readFile(new URL('../public/sitemap.xml', import.meta.url), 'utf8')
  const locs = [...sitemap.matchAll(/<loc>https:\/\/holoapp\.cn([^<]*)<\/loc>/g)].map((m) => m[1])
  assert.ok(locs.length >= 15, `expected at least 15 sitemap URLs, got ${locs.length}`)

  const proxyPaths = new Set(['/privacy', '/terms'])
  for (const route of locs) {
    if (route === '/' || proxyPaths.has(route)) continue
    const file = new URL(`../public${route}.html`, import.meta.url)
    const html = await readFile(file, 'utf8')

    assert.ok(
      html.includes(`<link rel="canonical" href="https://holoapp.cn${route}">`),
      `${route} missing self-referencing canonical`,
    )
    assert.ok(html.includes('property="og:image"'), `${route} missing og:image`)
    assert.ok(html.includes('/media/site.js'), `${route} missing /media/site.js`)

    for (const tag of ['div', 'section', 'main', 'header', 'footer']) {
      const { opens, closes } = countTag(html, tag)
      assert.equal(opens, closes, `${route} has unbalanced <${tag}> tags (${opens} vs ${closes})`)
    }
  }

  for (const guide of featuredGuides) {
    assert.ok(locs.includes(guide.href), `featured guide ${guide.href} missing from sitemap`)
  }
})

test('core SEO assets exist and are non-empty', async () => {
  for (const rel of [
    '../public/favicon.ico',
    '../public/404.html',
    '../public/llms.txt',
    '../public/media/site.js',
    '../public/media/og-cover.png',
    '../public/media/og-cover-en.png',
  ]) {
    const file = new URL(rel, import.meta.url)
    await access(file)
    const info = await stat(file)
    assert.ok(info.size > 200, `${rel} should be non-empty`)
  }
})
