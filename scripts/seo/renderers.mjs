// 官网静态内容页、指南页、英文页、404、sitemap 与 llms.txt 的统一渲染器。
// 所有页面经此生成，保证 canonical / hreflang / og:image / JSON-LD / 标签配平与统计埋点一致。

export const SITE_ORIGIN = 'https://holoapp.cn'
export const LAST_MOD = '2027-01-01'
export const APP_STORE_CN = 'https://apps.apple.com/cn/app/id6770199832'
export const APP_STORE_EN = 'https://apps.apple.com/app/id6770199832'
export const OG_ZH = `${SITE_ORIGIN}/media/og-cover.png`
export const OG_EN = `${SITE_ORIGIN}/media/og-cover-en.png`

export function esc(str = '') {
  return String(str)
    .replace(/&/g, '&amp;')
    .replace(/</g, '&lt;')
    .replace(/>/g, '&gt;')
    .replace(/"/g, '&quot;')
}

function jsonLdScript(objects) {
  return objects
    .filter(Boolean)
    .map((obj) => `<script type="application/ld+json">\n${JSON.stringify(obj, null, 2)}\n</script>`)
    .join('\n')
}

function buildAlternates(alternates = []) {
  return alternates
    .map(({ lang, href }) => `<link rel="alternate" hreflang="${esc(lang)}" href="${SITE_ORIGIN}${href}">`)
    .join('\n')
}

export function buildHead({
  lang = 'zh-CN',
  title,
  description,
  path,
  ogType = 'article',
  ogTitle,
  ogDescription,
  alternates = [],
  schemas = [],
  noindex = false,
}) {
  const isEn = lang.startsWith('en')
  const ogImg = isEn ? OG_EN : OG_ZH
  const ogLocale = isEn ? 'en_US' : 'zh_CN'
  const canonicalUrl = `${SITE_ORIGIN}${path}`

  return `<head>
<meta charset="UTF-8">
<meta name="viewport" content="width=device-width, initial-scale=1.0">
<meta name="theme-color" content="#faf6ee">
<title>${esc(title)}</title>
<meta name="description" content="${esc(description)}">
${noindex ? '<meta name="robots" content="noindex, follow">' : ''}
<meta property="og:type" content="${esc(ogType)}">
<meta property="og:site_name" content="Holo">
<meta property="og:locale" content="${ogLocale}">
<meta property="og:title" content="${esc(ogTitle || title)}">
<meta property="og:description" content="${esc(ogDescription || description)}">
<meta property="og:url" content="${canonicalUrl}">
<meta property="og:image" content="${ogImg}">
<meta property="og:image:width" content="1200">
<meta property="og:image:height" content="630">
<meta name="twitter:card" content="summary_large_image">
<meta name="twitter:title" content="${esc(ogTitle || title)}">
<meta name="twitter:description" content="${esc(ogDescription || description)}">
<meta name="twitter:image" content="${ogImg}">
<meta name="apple-itunes-app" content="app-id=6770199832">
${noindex ? '' : `<link rel="canonical" href="${canonicalUrl}">`}
${buildAlternates(alternates)}
<link rel="icon" href="/favicon.ico" sizes="any">
<link rel="icon" type="image/png" href="/icons/icon-512.png">
<link rel="apple-touch-icon" href="/icons/icon-512.png">
<link rel="stylesheet" href="/media/content.css?v=20270101b">
${jsonLdScript(schemas)}
</head>`
}

export function buildHeader({ lang = 'zh-CN', currentPath = '', langSwitch }) {
  const isEn = lang.startsWith('en')
  const homeHref = isEn ? '/en' : '/'
  const storeHref = isEn ? APP_STORE_EN : APP_STORE_CN
  const nav = isEn
    ? [
        { label: 'Receipt Scan', href: '/en/screenshot-expense-tracker' },
        { label: 'HoloAI', href: '/en/holo-ai' },
        { label: 'Guides', href: '/en/guides' },
        { label: 'Human 3.0 Audit', href: '/en/tools/human-3-assessment' },
      ]
    : [
        { label: '截图记账', href: '/screenshot-bookkeeping' },
        { label: 'HoloAI', href: '/holo-ai' },
        { label: '使用指南', href: '/guides' },
        { label: 'Human 3.0 自测', href: '/tools/human-3-assessment' },
      ]

  const switchLink = langSwitch
    ? `<a class="lang-switch" href="${langSwitch.href}" lang="${langSwitch.lang}">${esc(langSwitch.label)}</a>`
    : ''

  return `<header class="site-header">
  <div class="header-inner">
    <a class="brand" href="${homeHref}"><img src="/icons/icon-512.png" width="28" height="28" alt="Holo">Holo</a>
    <nav class="page-nav" aria-label="${isEn ? 'Primary navigation' : '功能与指南导航'}">
      ${nav
        .map(
          ({ label, href }) =>
            `<a href="${href}"${currentPath === href ? ' aria-current="page"' : ''}>${esc(label)}</a>`,
        )
        .join('\n      ')}
    </nav>
    <div class="header-actions">
      ${switchLink}
      <a class="store-link" href="${storeHref}" data-hit="download">App Store</a>
    </div>
  </div>
</header>`
}

export function buildFooter({ lang = 'zh-CN' }) {
  const isEn = lang.startsWith('en')
  if (isEn) {
    return `<footer class="wrap site-footer">
  <div class="footer-group">
    <nav class="footer-links" aria-label="Product pages">
      <a href="/en">Home</a>
      <a href="/en/screenshot-expense-tracker">Screenshot Expense Tracker</a>
      <a href="/en/all-in-one-ios-planner">All-in-One iPhone Planner</a>
      <a href="/en/holo-ai">HoloAI</a>
      <a href="/en/guides">Guides</a>
      <a href="/en/tools/human-3-assessment">Human 3.0 Self-Audit</a>
      <a href="/">中文官网</a>
    </nav>
  </div>
  <div class="footer-group">
    <nav class="footer-links" aria-label="Support and legal">
      <a href="/support">Support</a>
      <a href="/privacy">Privacy Policy</a>
      <a href="/terms">Terms of Use</a>
      <a href="/data-deletion">Data Deletion</a>
    </nav>
  </div>
  <a class="registration" href="https://beian.miit.gov.cn/">粤ICP备2026075484号-1</a>
</footer>`
  }

  return `<footer class="wrap site-footer">
  <div class="footer-group">
    <nav class="footer-links" aria-label="功能介绍">
      <a href="/">首页</a>
      <a href="/screenshot-bookkeeping">截图记账</a>
      <a href="/habit-tracker">习惯打卡</a>
      <a href="/all-in-one-planner">一个 App 管五件事</a>
      <a href="/memory-gallery">记忆长廊</a>
      <a href="/holo-ai">HoloAI</a>
      <a href="/guides">使用指南</a>
      <a href="/tools/human-3-assessment">Human 3.0 自测</a>
      <a href="/en" lang="en">English</a>
    </nav>
  </div>
  <div class="footer-group">
    <nav class="footer-links" aria-label="帮助与政策">
      <a href="/support">用户支持</a>
      <a href="/privacy">隐私政策</a>
      <a href="/terms">用户协议</a>
      <a href="/data-deletion">账号与数据删除</a>
    </nav>
  </div>
  <a class="registration" href="https://beian.miit.gov.cn/">粤ICP备2026075484号-1</a>
</footer>`
}

export function breadcrumbHtml(items, containerClass = 'wrap') {
  if (!items?.length) return ''
  return `<nav class="${containerClass} breadcrumb" aria-label="Breadcrumb">
  ${items
    .map((item, idx) => {
      const isLast = idx === items.length - 1
      const sep = idx > 0 ? '<span aria-hidden="true">/</span>' : ''
      return isLast
        ? `${sep}<span aria-current="page">${esc(item.label)}</span>`
        : `${sep}<a href="${item.href}">${esc(item.label)}</a>`
    })
    .join('\n  ')}
</nav>`
}

export function breadcrumbSchema(items) {
  return {
    '@context': 'https://schema.org',
    '@type': 'BreadcrumbList',
    itemListElement: items.map((item, idx) => ({
      '@type': 'ListItem',
      position: idx + 1,
      name: item.label,
      item: `${SITE_ORIGIN}${item.href}`,
    })),
  }
}

function softwareSchema(lang) {
  const isEn = lang.startsWith('en')
  return {
    '@context': 'https://schema.org',
    '@type': 'MobileApplication',
    name: isEn ? 'Holo: Budget, Tasks & Habits' : 'Holo',
    operatingSystem: 'iOS, iPadOS, macOS',
    applicationCategory: 'LifestyleApplication',
    inLanguage: isEn ? 'en' : 'zh-CN',
    url: isEn ? `${SITE_ORIGIN}/en` : `${SITE_ORIGIN}/`,
    downloadUrl: isEn ? APP_STORE_EN : APP_STORE_CN,
    image: `${SITE_ORIGIN}/icons/icon-512.png`,
    offers: {
      '@type': 'Offer',
      price: '0',
      priceCurrency: isEn ? 'USD' : 'CNY',
    },
  }
}

export function faqSchema(faqs) {
  if (!faqs?.length) return null
  return {
    '@context': 'https://schema.org',
    '@type': 'FAQPage',
    mainEntity: faqs.map(({ q, a }) => ({
      '@type': 'Question',
      name: q,
      acceptedAnswer: { '@type': 'Answer', text: a },
    })),
  }
}

export function renderRelatedCards(related = [], heading = '延伸阅读', defaultMore = '阅读指南 →') {
  if (!related.length) return ''
  return `<section class="wrap related-section">
    <h2>${esc(heading)}</h2>
    <div class="guides-grid">
      ${related
        .map(
          (r) => `<a class="guide-card" href="${r.href}">
        <div>
          <span class="guide-tag">${esc(r.tag)}</span>
          <h3>${esc(r.title)}</h3>
          <p>${esc(r.desc)}</p>
        </div>
        <span class="guide-more">${esc(r.moreLabel || defaultMore)}</span>
      </a>`,
        )
        .join('\n      ')}
    </div>
  </section>`
}

export function renderFeaturePage(page) {
  const lang = page.lang || 'zh-CN'
  const isEn = lang.startsWith('en')
  const storeHref = isEn ? APP_STORE_EN : APP_STORE_CN
  const crumbs = page.breadcrumbs || [
    { label: isEn ? 'Home' : '首页', href: isEn ? '/en' : '/' },
    { label: page.crumbLabel || page.kicker, href: page.path },
  ]

  const schemas = [
    crumbs.length > 1 ? breadcrumbSchema(crumbs) : null,
    softwareSchema(lang),
    faqSchema(page.faqs),
  ]

  const sectionsHtml = page.sections
    .map((sec) => {
      const flip = sec.flip ? ' section--flip' : ''
      const listHtml = sec.bullets?.length
        ? `\n      <ul class="detail-list">\n        ${sec.bullets.map((b) => `<li>${b}</li>`).join('\n        ')}\n      </ul>`
        : ''
      const linkHtml = sec.link
        ? `\n      <p><a class="text-link" href="${sec.link.href}">${esc(sec.link.label)}</a></p>`
        : ''
      const artHtml = sec.image
        ? `\n    <div class="section-art">
      <div class="phone-shell">
        <img class="phone-screen" src="${sec.image.src}" width="603" height="1311" alt="${esc(sec.image.alt)}" loading="lazy">
      </div>
    </div>`
        : ''

      return `  <section class="wrap section${flip}">
    <div class="section-copy">
      <h2>${sec.headingHtml}</h2>
      <p>${sec.body}</p>${listHtml}${linkHtml}
    </div>${artHtml}
  </section>`
    })
    .join('\n\n')

  const stepsHtml = page.steps
    ? `\n  <section class="wrap steps" id="how">
    <h2>${esc(page.steps.heading)}</h2>
    <ol>
      ${page.steps.items.map((s) => `<li><strong>${esc(s.title)}</strong><p>${esc(s.desc)}</p></li>`).join('\n      ')}
    </ol>
  </section>`
    : ''

  const faqHtml = page.faqs?.length
    ? `\n  <section class="wrap faq">
    <h2>${isEn ? 'Frequently Asked Questions' : '常见问题'}</h2>
    ${page.faqs.map(({ q, a }) => `<h3>${esc(q)}</h3>\n    <p>${esc(a)}</p>`).join('\n    ')}
  </section>`
    : ''

  const relatedHtml = renderRelatedCards(page.related, isEn ? 'Explore More' : '相关教程与功能')

  return `<!DOCTYPE html>
<html lang="${lang}">
${buildHead({
  lang,
  title: page.title,
  description: page.description,
  path: page.path,
  ogType: page.ogType || 'article',
  ogTitle: page.ogTitle,
  ogDescription: page.ogDescription,
  alternates: page.alternates,
  schemas,
})}
<body>
${buildHeader({ lang, currentPath: page.path, langSwitch: page.langSwitch })}

<main>
  ${crumbs.length > 1 ? breadcrumbHtml(crumbs) : ''}
  <section class="wrap hero">
    <div>
      <p class="kicker">${esc(page.kicker)}</p>
      <h1>${page.h1Html}</h1>
      <p class="hero-lead">${esc(page.heroLead)}</p>
      <div class="hero-actions">
        <a class="store-link store-link--big" href="${storeHref}" data-hit="download">${isEn ? 'Download on the App Store' : '在 App Store 下载'}</a>
        <a class="text-link" href="${page.secondaryCtaHref || '#how'}">${esc(page.secondaryCtaLabel || (isEn ? 'See how it works' : '看看怎么用'))}</a>
      </div>
      <p class="device-note">${esc(page.deviceNote || (isEn ? 'Available for iPhone, iPad, and Mac · Syncs via your iCloud' : '适用于 iPhone、iPad 和 Mac · 通过你的 iCloud 同步'))}</p>
    </div>
    <div class="phone-shell">
      <img class="phone-screen" src="${page.heroImage.src}" width="603" height="1311" alt="${esc(page.heroImage.alt)}" loading="eager">
    </div>
  </section>

${sectionsHtml}${stepsHtml}${faqHtml}

  ${relatedHtml}

  <section class="cta-band">
    <h2>${esc(page.ctaHeading || (isEn ? 'Start logging today in one calm place.' : '从今天，记下一件事。'))}</h2>
    <a class="store-link store-link--big" href="${storeHref}" data-hit="download">${isEn ? 'Download Holo on the App Store' : '在 App Store 下载 Holo'}</a>
    <p>${esc(page.deviceNote || (isEn ? 'For iPhone, iPad, and Mac' : '适用于 iPhone、iPad 和 Mac'))}</p>
  </section>
</main>

${buildFooter({ lang })}
<script src="/media/site.js" defer></script>
</body>
</html>
`
}

export function renderBlock(block) {
  switch (block.type) {
    case 'h2':
      return `<h2>${esc(block.text)}</h2>`
    case 'h3':
      return `<h3>${esc(block.text)}</h3>`
    case 'p':
      return `<p>${block.html}</p>`
    case 'ul':
      return `<ul>\n      ${block.items.map((item) => `<li>${item}</li>`).join('\n      ')}\n    </ul>`
    case 'ol':
      return `<ol>\n      ${block.items.map((item) => `<li>${item}</li>`).join('\n      ')}\n    </ol>`
    case 'callout':
      return `<aside class="callout">
      <div class="callout-title">${esc(block.title)}</div>
      <p>${block.html}</p>
    </aside>`
    case 'toolBanner':
      return `<aside class="tool-banner">
      <div class="tool-banner-copy">
        <span class="tool-banner-tag">${esc(block.tag)}</span>
        <h3>${esc(block.title)}</h3>
        <p>${esc(block.desc)}</p>
      </div>
      <a class="store-link" href="${block.href}">${esc(block.ctaLabel)}</a>
    </aside>`
    case 'table':
      return `<div class="table-scroll">
      <table class="compare-table">
        <thead><tr>${block.headers.map((h) => `<th>${esc(h)}</th>`).join('')}</tr></thead>
        <tbody>
          ${block.rows.map((row) => `<tr>${row.map((cell) => `<td>${cell}</td>`).join('')}</tr>`).join('\n          ')}
        </tbody>
      </table>
    </div>`
    case 'figure':
      return `<figure class="article-figure">
      <div class="phone-shell">
        <img class="phone-screen" src="${block.src}" width="603" height="1311" alt="${esc(block.alt)}" loading="lazy">
      </div>
      <figcaption>${esc(block.caption)}</figcaption>
    </figure>`
    default:
      throw new Error(`Unknown block type: ${block.type}`)
  }
}

export function renderGuideArticle(guide) {
  const lang = guide.lang || 'zh-CN'
  const isEn = lang.startsWith('en')
  const storeHref = isEn ? APP_STORE_EN : APP_STORE_CN
  const ogImg = isEn ? OG_EN : OG_ZH
  const updated = guide.lastmod || LAST_MOD
  const hubsHref = isEn ? '/en/guides' : '/guides'

  const crumbs = [
    { label: isEn ? 'Home' : '首页', href: isEn ? '/en' : '/' },
    { label: isEn ? 'Guides' : '使用指南', href: hubsHref },
    { label: guide.shortTitle, href: guide.path },
  ]

  const articleSchema = {
    '@context': 'https://schema.org',
    '@type': 'Article',
    headline: guide.h1,
    description: guide.description,
    inLanguage: lang,
    image: ogImg,
    datePublished: guide.datePublished || updated,
    dateModified: updated,
    author: { '@type': 'Organization', name: 'Holo', url: `${SITE_ORIGIN}/` },
    publisher: {
      '@type': 'Organization',
      name: 'Holo',
      logo: { '@type': 'ImageObject', url: `${SITE_ORIGIN}/icons/icon-512.png` },
    },
    mainEntityOfPage: `${SITE_ORIGIN}${guide.path}`,
  }

  const howToSchema = guide.howToSteps?.length
    ? {
        '@context': 'https://schema.org',
        '@type': 'HowTo',
        name: guide.h1,
        description: guide.description,
        step: guide.howToSteps.map((s, idx) => ({
          '@type': 'HowToStep',
          position: idx + 1,
          name: s.name,
          text: s.text,
        })),
      }
    : null

  const schemas = [breadcrumbSchema(crumbs), articleSchema, howToSchema, faqSchema(guide.faqs)]
  const bodyHtml = guide.blocks.map(renderBlock).join('\n    ')

  const faqHtml = guide.faqs?.length
    ? `<section class="article-wrap faq">
    <h2>${isEn ? 'Frequently Asked Questions' : '常见问题'}</h2>
    ${guide.faqs.map(({ q, a }) => `<h3>${esc(q)}</h3>\n    <p>${esc(a)}</p>`).join('\n    ')}
  </section>`
    : ''

  const langSwitch =
    guide.langSwitch ||
    (isEn ? { label: '中文', href: '/guides', lang: 'zh-CN' } : { label: 'EN', href: '/en/guides', lang: 'en' })

  return `<!DOCTYPE html>
<html lang="${lang}">
${buildHead({
  lang,
  title: guide.title,
  description: guide.description,
  path: guide.path,
  ogType: 'article',
  ogTitle: guide.h1,
  ogDescription: guide.description,
  alternates: guide.alternates,
  schemas,
})}
<body>
${buildHeader({ lang, currentPath: hubsHref, langSwitch })}

<main>
  ${breadcrumbHtml(crumbs, 'article-wrap')}

  <article>
    <header class="article-wrap article-head">
      <p class="kicker">${esc(guide.tag)}</p>
      <h1>${esc(guide.h1)}</h1>
      <p class="article-lead">${esc(guide.lead)}</p>
      <div class="article-meta">
        <span>${isEn ? 'Devices: iPhone / iPad / Mac' : '适用设备：iPhone / iPad / Mac'}</span>
        <span>${isEn ? `Updated ${updated}` : `更新于 ${updated}`}</span>
        <span>${isEn ? `${esc(guide.readTime)} read` : `阅读约 ${esc(guide.readTime)}`}</span>
      </div>
      <div class="article-summary">
        <strong>${isEn ? 'TL;DR' : '一分钟看懂'}</strong>
        <p>${esc(guide.tldr)}</p>
      </div>
    </header>

    <div class="article-wrap article-body">
    ${bodyHtml}
    </div>
  </article>

  ${faqHtml}

  ${renderRelatedCards(
    guide.related,
    isEn ? 'Continue Reading' : '继续阅读',
    isEn ? 'Read guide →' : '阅读指南 →',
  )}

  <section class="cta-band">
    <h2>${esc(guide.ctaHeading || (isEn ? 'Try it directly on your iPhone' : '在 iPhone 上直接试一次'))}</h2>
    <a class="store-link store-link--big" href="${storeHref}" data-hit="download">${isEn ? 'Download Holo Free on the App Store' : '在 App Store 免费下载 Holo'}</a>
    <p>${isEn ? 'Available for iPhone, iPad, and Mac · Syncs privately via your own iCloud' : '适用于 iPhone、iPad 和 Mac · 记录通过你的 iCloud 私有同步'}</p>
  </section>
</main>

${buildFooter({ lang })}
<script src="/media/site.js" defer></script>
</body>
</html>
`
}

export function renderGuidesHub({
  lang = 'zh-CN',
  guides,
  featureCards,
  toolCards = [],
  alternates = [],
}) {
  const isEn = lang.startsWith('en')
  const hubPath = isEn ? '/en/guides' : '/guides'
  const storeHref = isEn ? APP_STORE_EN : APP_STORE_CN
  const crumbs = [
    { label: isEn ? 'Home' : '首页', href: isEn ? '/en' : '/' },
    { label: isEn ? 'Guides' : '使用指南', href: hubPath },
  ]
  const pageTitle = isEn
    ? 'Holo Guides: Human 3.0 Life OS, Notion Alternatives & iPhone Workflows'
    : 'Holo 使用指南：Human 3.0 人生系统、截图记账、四象限与工具对比教程'
  const pageDesc = isEn
    ? 'Practical guides for iPhone, iPad, and Mac users: Human 3.0 Life OS setup, Notion Life OS alternatives, replacing fragmented apps with private iCloud sync, and AI life reviews.'
    : '面向 iPhone、iPad 与 Mac 用户的实操教程与方法论：Human 3.0 人生操作系统落地、Notion 与 Apple 手记对比替代、敲背面自动截图记账、四象限时间管理与微信支付宝账单导入。'

  const schemas = [
    breadcrumbSchema(crumbs),
    {
      '@context': 'https://schema.org',
      '@type': 'CollectionPage',
      name: pageTitle,
      description: pageDesc,
      inLanguage: lang,
      url: `${SITE_ORIGIN}${hubPath}`,
    },
  ]

  const toolSectionHtml = toolCards.length
    ? `\n  <section class="wrap hub-group">
    <h2>${isEn ? 'Free Interactive Self-Audit' : '免费互动自测工具'}</h2>
    <div class="guides-grid">
      ${toolCards
        .map(
          (t) => `<a class="guide-card" href="${t.href}">
        <div>
          <span class="guide-tag">${esc(t.tag)}</span>
          <h3>${esc(t.title)}</h3>
          <p>${esc(t.desc)}</p>
        </div>
        <span class="guide-more">${esc(t.moreLabel || (isEn ? 'Start free audit →' : '开始免费自测 →'))}</span>
      </a>`,
        )
        .join('\n      ')}
    </div>
  </section>`
    : ''

  return `<!DOCTYPE html>
<html lang="${lang}">
${buildHead({
  lang,
  title: pageTitle,
  description: pageDesc,
  path: hubPath,
  ogType: 'website',
  alternates,
  schemas,
})}
<body>
${buildHeader({
  lang,
  currentPath: hubPath,
  langSwitch: isEn
    ? { label: '中文', href: '/guides', lang: 'zh-CN' }
    : { label: 'EN', href: '/en/guides', lang: 'en' },
})}

<main>
  ${breadcrumbHtml(crumbs)}

  <section class="wrap hub-head">
    <p class="kicker">${isEn ? 'Holo · Guides & Frameworks' : 'Holo · 使用指南与方法论'}</p>
    <h1>${isEn ? 'Practical workflows for a <span>calm life database</span>' : '把日常记顺手的<span>实操方法与系统</span>'}</h1>
    <p>${isEn ? 'Actionable playbooks for iPhone, iPad, and Mac — from implementing a Human 3.0 Life OS to replacing bloated templates with one fast, private iCloud app.' : '写给 iPhone、iPad 和 Mac 用户的具体教程——从 Human 3.0 人生操作系统落地、Notion 与独立 App 方案对比，到敲两下手机背面自动记账，每篇都能照着一步步用起来。'}</p>
  </section>${toolSectionHtml}

  <section class="wrap hub-group">
    <h2>${isEn ? 'Playbooks & Comparisons' : '实操教程、方法论与方案对比'}</h2>
    <div class="guides-grid">
      ${guides
        .map(
          (g) => `<a class="guide-card" href="${g.path}">
        <div>
          <span class="guide-tag">${esc(g.tag)}</span>
          <h3>${esc(g.h1)}</h3>
          <p>${esc(g.lead)}</p>
        </div>
        <span class="guide-more">${isEn ? `Read guide (${esc(g.readTime)}) →` : `阅读教程（${esc(g.readTime)}）→`}</span>
      </a>`,
        )
        .join('\n      ')}
    </div>
  </section>

  <section class="wrap hub-group">
    <h2>${isEn ? 'Core Features' : '核心功能介绍'}</h2>
    <div class="guides-grid">
      ${featureCards
        .map(
          (f) => `<a class="guide-card" href="${f.href}">
        <div>
          <span class="guide-tag">${esc(f.tag)}</span>
          <h3>${esc(f.title)}</h3>
          <p>${esc(f.desc)}</p>
        </div>
        <span class="guide-more">${isEn ? 'Explore feature →' : '查看功能 →'}</span>
      </a>`,
        )
        .join('\n      ')}
    </div>
  </section>

  <section class="cta-band">
    <h2>${isEn ? 'Start logging today in one calm place.' : '从今天，记下一件事。'}</h2>
    <a class="store-link store-link--big" href="${storeHref}" data-hit="download">${isEn ? 'Download Holo on the App Store' : '在 App Store 下载 Holo'}</a>
    <p>${isEn ? 'For iPhone, iPad, and Mac · Syncs privately via your iCloud' : '适用于 iPhone、iPad 和 Mac · 记录通过你的 iCloud 同步'}</p>
  </section>
</main>

${buildFooter({ lang })}
<script src="/media/site.js" defer></script>
</body>
</html>
`
}

export function renderNotFoundPage() {
  return `<!DOCTYPE html>
<html lang="zh-CN" data-no-hit="1">
${buildHead({
  lang: 'zh-CN',
  title: '页面不存在 - Holo',
  description: '你访问的页面不存在或已迁移。回到 Holo 首页或使用指南继续浏览。',
  path: '/404',
  ogType: 'website',
  noindex: true,
})}
<body>
${buildHeader({ lang: 'zh-CN', currentPath: '' })}

<main>
  <section class="wrap not-found">
    <p class="kicker">404</p>
    <h1>这个页面找不到了</h1>
    <p>链接可能已经变更，或者输入有误。你可以回到首页，或者直接看 Holo 的功能介绍与使用指南。</p>
    <div class="hero-actions">
      <a class="store-link store-link--big" href="/">回到首页</a>
      <a class="text-link" href="/guides">浏览使用指南</a>
      <a class="text-link" href="/en" lang="en">English Home</a>
    </div>
  </section>
</main>

${buildFooter({ lang: 'zh-CN' })}
<script src="/media/site.js" defer></script>
</body>
</html>
`
}

export function renderSitemap(entries) {
  const rows = entries
    .map((entry) => {
      const altXml = (entry.alternates || [])
        .map(
          ({ lang, href }) =>
            `    <xhtml:link rel="alternate" hreflang="${esc(lang)}" href="${SITE_ORIGIN}${href}" />`,
        )
        .join('\n')
      return `  <url>
    <loc>${SITE_ORIGIN}${entry.path}</loc>
    <lastmod>${entry.lastmod || LAST_MOD}</lastmod>
    <changefreq>${entry.changefreq || 'monthly'}</changefreq>${
      entry.priority ? `\n    <priority>${entry.priority}</priority>` : ''
    }${altXml ? `\n${altXml}` : ''}
  </url>`
    })
    .join('\n')

  return `<?xml version="1.0" encoding="UTF-8"?>
<urlset xmlns="http://www.sitemaps.org/schemas/sitemap/0.9"
        xmlns:xhtml="http://www.w3.org/1999/xhtml">
${rows}
</urlset>
`
}

export function renderLlmsTxt({ guides, enGuides = [] }) {
  const guideLines = guides
    .map((g) => `- [${g.h1}](${SITE_ORIGIN}${g.path}): ${g.description}`)
    .join('\n')
  const enGuideLines = enGuides
    .map((g) => `- [${g.h1}](${SITE_ORIGIN}${g.path}): ${g.description}`)
    .join('\n')

  return `# Holo — 你的人生数据库 / Your Personal Life Database

> Holo is an all-in-one personal life recording app for iPhone, iPad, and Mac that combines expense tracking (with AI receipt/screenshot recognition), tasks & Eisenhower matrix, habit tracking, focus timer (Pomodoro with Dynamic Island & Lock Screen Live Activities), notes, health trends (Apple Health), and a chronological Memory Gallery — synced via your own private iCloud database.

## Key Facts
- Platforms: iPhone (iOS), iPad (iPadOS), Mac (macOS). Android is not currently supported.
- Pricing: Free to download and use for core offline recording; optional Holo Plus subscription unlocks advanced AI credits and Pro features.
- Privacy & Sync: Local-first with your private Apple iCloud (CloudKit). No third-party ad tracking. Apple Health access and HoloAI data processing require separate, explicit opt-in consent and can be turned off at any time without affecting local recording.
- Official Website: ${SITE_ORIGIN}/
- English Homepage: ${SITE_ORIGIN}/en
- App Store: ${APP_STORE_CN}
- Support Email: support@holoapp.cn

## Core Capabilities
- **AI Screenshot & Receipt Bookkeeping**: Send payment, delivery, or taxi screenshots — or trigger via iPhone Action Button / Back Tap Shortcut ("用 Holo 识别图片") — to parse amount, merchant, category, time, merge multi-item receipts, and handle partial/full refunds. You review before saving.
- **CSV / WeChat / Alipay Bill Import**: Stream-import CSV, Excel (.xlsx), WeChat Pay, Alipay, and third-party bookkeeping exports with automatic header detection and refund matching.
- **Tasks & Eisenhower Matrix**: Lists, calendar, timeline, and full-screen Important/Urgent matrix, with local schedule conflict hints and Anniversary annual rings.
- **Habits & Focus Timer**: Check-in, cumulative (pages/km), and measurement habits; bad-habit tracking; backfill missed days; Pomodoro focus timer with 5 free animated themes (Incense, Moon Phase, Ink Wash, Tide, Tree Rings) plus Lock Screen & Dynamic Island countdown.
- **Memory Gallery & HoloAI**: Daily timeline, calendar, Life Almanac, Weekly Review, and "One Discovery" observational insights grounded strictly in your own records — ideal for implementing a Human 3.0 Life OS (Mind, Body, Spirit, Vocation) without maintaining heavy Notion templates.

## Feature Pages
- [首页 / Home (zh-CN)](${SITE_ORIGIN}/): Holo 产品总览
- [English Home](${SITE_ORIGIN}/en): Holo overview in English
- [截图记账 / Screenshot Bookkeeping](${SITE_ORIGIN}/screenshot-bookkeeping): iPhone 账单截图 AI 识别、多笔合并与退款处理
- [习惯打卡与专注 / Habits & Focus](${SITE_ORIGIN}/habit-tracker): 打卡、量化累计、补记、坏习惯与专注计时
- [一个 App 管五件事 / All-in-One Planner](${SITE_ORIGIN}/all-in-one-planner): 记账、待办、习惯、想法、健康打通管理
- [记忆长廊 / Memory Gallery](${SITE_ORIGIN}/memory-gallery): 时间线、日历、人生年鉴与一个发现
- [HoloAI 私人生活复盘与助理](${SITE_ORIGIN}/holo-ai): 基于你自己的真实生活记录做截图识账、日常整理与跨维度复盘，独立授权可随时关闭
- [AI Screenshot Expense Tracker (EN)](${SITE_ORIGIN}/en/screenshot-expense-tracker): Turn receipt & payment screenshots into reviewed expense records on iPhone
- [All-in-One iPhone Life Planner (EN)](${SITE_ORIGIN}/en/all-in-one-ios-planner): Expenses, tasks, habits, focus timer, and notes synced with private iCloud
- [HoloAI Private Life Assistant (EN)](${SITE_ORIGIN}/en/holo-ai): Grounded AI life reviews, receipt parsing, and personal insights built strictly on your own records

## Interactive Tools (Free, No Login)
- [Human 3.0 四象限人生状态自测 (zh-CN)](${SITE_ORIGIN}/tools/human-3-assessment): 2 分钟评估心智、身体、精神与职业四象限状态，生成 SVG 雷达图、瓶颈诊断与可直接复制的 AI 复盘提示词
- [Human 3.0 Four Quadrants Life Audit (EN)](${SITE_ORIGIN}/en/tools/human-3-assessment): Free 2-minute interactive self-audit across Mind, Body, Spirit, and Vocation with instant radar chart and custom AI audit prompt

## Practical Guides (zh-CN)
- [全部使用指南 / Guides Hub](${SITE_ORIGIN}/guides)
${guideLines}

## Practical Guides (EN)
- [All English Guides](${SITE_ORIGIN}/en/guides)
${enGuideLines}

## Support & Policies
- [用户支持 / Support](${SITE_ORIGIN}/support)
- [隐私政策 / Privacy Policy](${SITE_ORIGIN}/privacy)
- [用户协议 / Terms of Use](${SITE_ORIGIN}/terms)
- [账号与数据删除 / Data Deletion](${SITE_ORIGIN}/data-deletion)
`
}
