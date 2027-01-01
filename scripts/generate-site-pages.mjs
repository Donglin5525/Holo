// 统一生成官网所有静态 SEO 页面、指南栏目、互动自测工具、英文页、404、sitemap.xml 与 llms.txt。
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
import { enLifeOsGuides, zhLifeOsGuides } from './seo/life-os-guides.mjs'
import { human3Tools, renderAssessmentToolPage } from './seo/assessment-tool.mjs'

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
  const allZhGuides = [...zhLifeOsGuides, ...guidePages]

  // 1. 中文功能页（含 HoloAI）
  for (const page of zhFeaturePages) {
    const rel = `${page.path.slice(1)}.html`
    written.push(await writePublicFile(rel, renderFeaturePage(page)))
  }

  // 2. 中文深度指南（含 Human 3.0 落地与 Notion / Apple 手记对比）
  for (const guide of allZhGuides) {
    const rel = `${guide.path.slice(1)}.html`
    written.push(await writePublicFile(rel, renderGuideArticle(guide)))
  }

  // 3. 英文深度指南（Human 3.0 / Notion 替代 / 多 App 合一替代）
  for (const guide of enLifeOsGuides) {
    const rel = `${guide.path.slice(1)}.html`
    written.push(await writePublicFile(rel, renderGuideArticle(guide)))
  }

  // 4. 免费互动自测工具页（中英双语 Human 3.0 四象限自测）
  for (const tool of human3Tools) {
    const rel = `${tool.path.slice(1)}.html`
    written.push(await writePublicFile(rel, renderAssessmentToolPage(tool)))
  }

  // 5. 中文指南聚合页 /guides
  const zhFeatureCards = [
    {
      tag: '记账',
      title: '截图记账 · 把账单交给 HoloAI',
      desc: '自动识别金额、商家、多笔合并与部分/全额退款，核对后入账。',
      href: '/screenshot-bookkeeping',
    },
    {
      tag: '私人 AI',
      title: 'HoloAI · 只基于你真实记录的复盘助理',
      desc: '平时帮你识图记账，周末跨模块做深度复盘；独立授权，随时可关。',
      href: '/holo-ai',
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
  const zhToolCards = [
    {
      tag: '免费互动工具 · 免登录',
      title: 'Human 3.0 四象限人生状态自测',
      desc: '2 分钟回答 12 道具体行为题，即时生成心智/身体/精神/职业雷达图、瓶颈诊断与专属 AI 复盘提示词。',
      href: '/tools/human-3-assessment',
      moreLabel: '开始免费自测 →',
    },
  ]
  written.push(
    await writePublicFile(
      'guides.html',
      renderGuidesHub({
        lang: 'zh-CN',
        guides: allZhGuides,
        featureCards: zhFeatureCards,
        toolCards: zhToolCards,
        alternates: [
          { lang: 'zh-CN', href: '/guides' },
          { lang: 'en', href: '/en/guides' },
          { lang: 'x-default', href: '/guides' },
        ],
      }),
    ),
  )

  // 6. 英文指南聚合页 /en/guides
  const enFeatureCards = [
    {
      tag: 'Bookkeeping',
      title: 'AI Screenshot & Receipt Expense Tracker',
      desc: 'Turn payment screenshots into reviewed expense records with refund matching.',
      href: '/en/screenshot-expense-tracker',
    },
    {
      tag: 'Private AI',
      title: 'HoloAI · Grounded Personal Life Review',
      desc: 'Connect spending, habits, notes, and sleep into honest weekly reviews with explicit opt-in privacy.',
      href: '/en/holo-ai',
    },
    {
      tag: 'All-in-One',
      title: 'All-in-One iPhone Life Planner',
      desc: 'Unify finances, tasks, habits, focus timer, notes, and Apple Health with private iCloud sync.',
      href: '/en/all-in-one-ios-planner',
    },
  ]
  const enToolCards = [
    {
      tag: 'Free Tool · No Login',
      title: 'Human 3.0 Four Quadrants Life Audit',
      desc: 'Take a 2-minute client-side audit across Mind, Body, Spirit, and Vocation with an instant radar chart and AI prompt.',
      href: '/en/tools/human-3-assessment',
      moreLabel: 'Start free audit →',
    },
  ]
  written.push(
    await writePublicFile(
      'en/guides.html',
      renderGuidesHub({
        lang: 'en',
        guides: enLifeOsGuides,
        featureCards: enFeatureCards,
        toolCards: enToolCards,
        alternates: [
          { lang: 'en', href: '/en/guides' },
          { lang: 'zh-CN', href: '/guides' },
          { lang: 'x-default', href: '/guides' },
        ],
      }),
    ),
  )

  // 7. 英文首页与英文核心功能页（/en、/en/*）
  for (const page of enPages) {
    const rel = `${page.path.slice(1)}.html`
    written.push(await writePublicFile(rel, renderFeaturePage(page)))
  }

  // 8. 404 页面
  written.push(await writePublicFile('404.html', renderNotFoundPage()))

  // 9. sitemap.xml（含 lastmod 与中英 hreflang 双向映射）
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
    {
      path: '/holo-ai',
      priority: '0.9',
      changefreq: 'monthly',
      alternates: [
        { lang: 'zh-CN', href: '/holo-ai' },
        { lang: 'en', href: '/en/holo-ai' },
        { lang: 'x-default', href: '/holo-ai' },
      ],
    },
    {
      path: '/en/holo-ai',
      priority: '0.8',
      changefreq: 'monthly',
      alternates: [
        { lang: 'en', href: '/en/holo-ai' },
        { lang: 'zh-CN', href: '/holo-ai' },
        { lang: 'x-default', href: '/holo-ai' },
      ],
    },
    { path: '/habit-tracker', priority: '0.8', changefreq: 'monthly' },
    { path: '/memory-gallery', priority: '0.8', changefreq: 'monthly' },
    {
      path: '/tools/human-3-assessment',
      priority: '0.9',
      changefreq: 'monthly',
      alternates: [
        { lang: 'zh-CN', href: '/tools/human-3-assessment' },
        { lang: 'en', href: '/en/tools/human-3-assessment' },
        { lang: 'x-default', href: '/tools/human-3-assessment' },
      ],
    },
    {
      path: '/en/tools/human-3-assessment',
      priority: '0.9',
      changefreq: 'monthly',
      alternates: [
        { lang: 'en', href: '/en/tools/human-3-assessment' },
        { lang: 'zh-CN', href: '/tools/human-3-assessment' },
        { lang: 'x-default', href: '/tools/human-3-assessment' },
      ],
    },
    {
      path: '/guides',
      priority: '0.9',
      changefreq: 'weekly',
      alternates: [
        { lang: 'zh-CN', href: '/guides' },
        { lang: 'en', href: '/en/guides' },
        { lang: 'x-default', href: '/guides' },
      ],
    },
    {
      path: '/en/guides',
      priority: '0.9',
      changefreq: 'weekly',
      alternates: [
        { lang: 'en', href: '/en/guides' },
        { lang: 'zh-CN', href: '/guides' },
        { lang: 'x-default', href: '/guides' },
      ],
    },
    ...allZhGuides.map((g) => ({
      path: g.path,
      priority: '0.8',
      changefreq: 'monthly',
      lastmod: g.lastmod || LAST_MOD,
      alternates: g.alternates,
    })),
    ...enLifeOsGuides.map((g) => ({
      path: g.path,
      priority: '0.8',
      changefreq: 'monthly',
      lastmod: g.lastmod || LAST_MOD,
      alternates: g.alternates,
    })),
    { path: '/support', priority: '0.5', changefreq: 'yearly' },
    { path: '/privacy', priority: '0.4', changefreq: 'yearly' },
    { path: '/terms', priority: '0.4', changefreq: 'yearly' },
    { path: '/data-deletion', priority: '0.4', changefreq: 'yearly' },
  ]
  written.push(await writePublicFile('sitemap.xml', renderSitemap(sitemapEntries)))

  // 10. llms.txt（AI 搜索与大模型抓取摘要）
  written.push(
    await writePublicFile(
      'llms.txt',
      renderLlmsTxt({ guides: allZhGuides, enGuides: enLifeOsGuides }),
    ),
  )

  return written
}

if (process.argv[1] && path.resolve(process.argv[1]) === fileURLToPath(import.meta.url)) {
  const files = await generateAllSitePages()
  console.log(`Generated ${files.length} files:\n- ${files.join('\n- ')}`)
}
