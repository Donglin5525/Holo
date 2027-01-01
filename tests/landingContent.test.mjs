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
  assert.ok(locs.length >= 25, `expected at least 25 sitemap URLs, got ${locs.length}`)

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

test('Human 3.0 assessment tools and HoloAI bilingual pages render interactive and SEO anchors', async () => {
  for (const toolPath of ['/tools/human-3-assessment', '/en/tools/human-3-assessment']) {
    const html = await readFile(new URL(`../public${toolPath}.html`, import.meta.url), 'utf8')
    assert.ok(html.includes('id="h3-form"'), `${toolPath} missing quiz form`)
    assert.ok(html.includes('id="h3-result"'), `${toolPath} missing quiz result panel`)
    assert.ok(html.includes('id="h3-prompt"'), `${toolPath} missing AI prompt output`)
    assert.ok(html.includes('id="h3-share-btn"'), `${toolPath} missing share card button`)
    assert.ok(html.includes('id="h3-share-modal"'), `${toolPath} missing share card modal`)
    assert.ok(html.includes('"@type": "WebApplication"'), `${toolPath} missing WebApplication schema`)
    assert.ok(html.includes('hreflang="en"'), `${toolPath} missing English hreflang`)
    assert.ok(html.includes('hreflang="zh-CN"'), `${toolPath} missing Chinese hreflang`)
  }

  const llms = await readFile(new URL('../public/llms.txt', import.meta.url), 'utf8')
  assert.ok(llms.includes('/tools/human-3-assessment'), 'llms.txt missing zh assessment tool')
  assert.ok(llms.includes('/en/tools/human-3-assessment'), 'llms.txt missing en assessment tool')
  assert.ok(llms.includes('/holo-ai'), 'llms.txt missing zh HoloAI page')
  assert.ok(llms.includes('/en/holo-ai'), 'llms.txt missing en HoloAI page')
  assert.ok(llms.includes('/en/guides/human-3-life-os-iphone'), 'llms.txt missing en Human 3.0 guide')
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
