// 统一生成官网所有静态 SEO 页面、指南栏目、英文页、404、sitemap.xml 与 llms.txt。
// 用法：node scripts/generate-site-pages.mjs（npm run build 时也会自动调用）。

import { mkdir, writeFile } from 'node:fs/promises'
import path from 'node:path'
import { fileURLToPath } from 'node:url'

import {
  LAST_MOD,
  renderFeaturePage,
  renderGuideArticle,
  renderGuidesHub,
  renderLlmsTxt,
  renderNotFoundPage,
  renderSitemap,
} from './seo/renderers.mjs'
import { enPages, zhFeaturePages } from './seo/feature-pages.mjs'
import { guidePages } from './seo/guide-pages.mjs'

const ROOT = path.resolve(path.dirname(fileURLToPath(import.meta.url)), '..')
const PUBLIC_DIR = path.join(ROOT, 'public')

async function writePublicFile(relPath, content) {
  const target = path.join(PUBLIC_DIR, relPath)
  await mkdir(path.dirname(target), { recursive: true })
  await writeFile(target, content, 'utf8')
  return relPath
}

export async function generateAllSitePages() {
  const written = []

  // 1. 四个中文功能页
  for (const page of zhFeaturePages) {
    const rel = `${page.path.slice(1)}.html`
    written.push(await writePublicFile(rel, renderFeaturePage(page)))
  }

  // 2. 六篇中文深度使用指南
  for (const guide of guidePages) {
    const rel = `${guide.path.slice(1)}.html`
    written.push(await writePublicFile(rel, renderGuideArticle(guide)))
  }

  // 3. 指南聚合页 /guides
  const featureCards = [
    {
      tag: '记账',
      title: '截图记账 · 把账单交给 HoloAI',
      desc: '自动识别金额、商家、多笔合并与部分/全额退款，核对后入账。',
      href: '/screenshot-bookkeeping',
    },
    {
      tag: '习惯与专注',
      title: '习惯打卡 · 完成就记，坚持看得见',
      desc: '打卡、累计、测量三种记法，坏习惯与补记，配锁屏灵动岛专注计时。',
      href: '/habit-tracker',
    },
    {
      tag: '一体化',
      title: '一个 App 管好生活的五件事',
      desc: '记账、待办、习惯、想法、健康打通，私有 iCloud 同步到 iPhone/iPad/Mac。',
      href: '/all-in-one-planner',
    },
    {
      tag: '复盘与回忆',
      title: '记忆长廊 · 哪一天都能翻回去',
      desc: '时间线、日历、每周回顾、人生年鉴与纪念日年轮。',
      href: '/memory-gallery',
    },
  ]
  written.push(await writePublicFile('guides.html', renderGuidesHub({ guides: guidePages, featureCards })))

  // 4. 英文首页与英文核心功能页（/en、/en/*）
  for (const page of enPages) {
    const rel = `${page.path.slice(1)}.html`
    written.push(await writePublicFile(rel, renderFeaturePage(page)))
  }

  // 5. 404 页面
  written.push(await writePublicFile('404.html', renderNotFoundPage()))

  // 6. sitemap.xml（含 lastmod 与中英 hreflang 双向映射）
  const sitemapEntries = [
    {
      path: '/',
      priority: '1.0',
      changefreq: 'weekly',
      alternates: [
        { lang: 'zh-CN', href: '/' },
        { lang: 'en', href: '/en' },
        { lang: 'x-default', href: '/' },
      ],
    },
    {
      path: '/en',
      priority: '0.9',
      changefreq: 'weekly',
      alternates: [
        { lang: 'en', href: '/en' },
        { lang: 'zh-CN', href: '/' },
        { lang: 'x-default', href: '/' },
      ],
    },
    {
      path: '/screenshot-bookkeeping',
      priority: '0.9',
      changefreq: 'monthly',
      alternates: [
        { lang: 'zh-CN', href: '/screenshot-bookkeeping' },
        { lang: 'en', href: '/en/screenshot-expense-tracker' },
        { lang: 'x-default', href: '/screenshot-bookkeeping' },
      ],
    },
    {
      path: '/en/screenshot-expense-tracker',
      priority: '0.8',
      changefreq: 'monthly',
      alternates: [
        { lang: 'en', href: '/en/screenshot-expense-tracker' },
        { lang: 'zh-CN', href: '/screenshot-bookkeeping' },
        { lang: 'x-default', href: '/screenshot-bookkeeping' },
      ],
    },
    {
      path: '/all-in-one-planner',
      priority: '0.9',
      changefreq: 'monthly',
      alternates: [
        { lang: 'zh-CN', href: '/all-in-one-planner' },
        { lang: 'en', href: '/en/all-in-one-ios-planner' },
        { lang: 'x-default', href: '/all-in-one-planner' },
      ],
    },
    {
      path: '/en/all-in-one-ios-planner',
      priority: '0.8',
      changefreq: 'monthly',
      alternates: [
        { lang: 'en', href: '/en/all-in-one-ios-planner' },
        { lang: 'zh-CN', href: '/all-in-one-planner' },
        { lang: 'x-default', href: '/all-in-one-planner' },
      ],
    },
    { path: '/habit-tracker', priority: '0.8', changefreq: 'monthly' },
    { path: '/memory-gallery', priority: '0.8', changefreq: 'monthly' },
    { path: '/guides', priority: '0.9', changefreq: 'weekly' },
    ...guidePages.map((g) => ({ path: g.path, priority: '0.8', changefreq: 'monthly', lastmod: LAST_MOD })),
    { path: '/support', priority: '0.5', changefreq: 'yearly' },
    { path: '/privacy', priority: '0.4', changefreq: 'yearly' },
    { path: '/terms', priority: '0.4', changefreq: 'yearly' },
    { path: '/data-deletion', priority: '0.4', changefreq: 'yearly' },
  ]
  written.push(await writePublicFile('sitemap.xml', renderSitemap(sitemapEntries)))

  // 7. llms.txt（AI 搜索与大模型抓取摘要）
  written.push(await writePublicFile('llms.txt', renderLlmsTxt({ guides: guidePages })))

  return written
}

if (process.argv[1] && path.resolve(process.argv[1]) === fileURLToPath(import.meta.url)) {
  const files = await generateAllSitePages()
  console.log(`Generated ${files.length} files:\n- ${files.join('\n- ')}`)
}
