import {
  ArrowDown,
  ArrowLeft,
  ArrowRight,
  ArrowUpRight,
  BookOpen,
  CircleCheck,
  HeartPulse,
  ListTodo,
  Wallet,
} from 'lucide-react'
import { useEffect, useRef, useState } from 'react'
import {
  appStoreUrl,
  contentPages,
  featuredGuides,
  isLandingRoute,
  legalLinks,
  navItems,
  productModules,
  standalonePages,
} from './landing/content'
import holoIcon from './landing/media/holo-icon.png'
import homeImage from './landing/media/app-home.webp'
import holoAIImage from './landing/media/app-holoai.webp'
import memoryImage from './landing/media/app-memory.webp'
import financeImage from './landing/media/app-finance.webp'
import tasksImage from './landing/media/app-tasks.webp'
import habitsImage from './landing/media/app-habits.webp'
import thoughtsImage from './landing/media/app-thoughts.webp'
import healthImage from './landing/media/app-health.webp'
import './App.css'

const modulePreviews = {
  记账: { Icon: Wallet, src: financeImage, tone: 'finance', alt: '账本演示，显示本月支出、预算和所选日期的交易' },
  待办: { Icon: ListTodo, src: tasksImage, tone: 'tasks', alt: '任务四象限演示，按轻重缓急安排待办' },
  习惯: { Icon: CircleCheck, src: habitsImage, tone: 'habits', alt: '习惯回顾演示，按月查看阅读、健身和跑步的累计记录' },
  想法: { Icon: BookOpen, src: thoughtsImage, tone: 'thoughts', alt: '想法列表演示，按日期回看随手记下的灵感' },
  健康: { Icon: HeartPulse, src: healthImage, tone: 'health', alt: '健康首页演示，查看睡眠与活动状态' },
}

function Brand() {
  return (
    <a className="brand" href="/" aria-label="Holo 首页">
      <img src={holoIcon} width="36" height="36" alt="" />
      <span>Holo</span>
    </a>
  )
}

// 官网埋点（后端 /v1/web/hit）：下载点击记 'download'，页面加载记 'view'。
// sendBeacon 用 text/plain 免预检，失败静默——统计不能影响浏览。
function sendWebHit(kind) {
  try {
    navigator.sendBeacon(
      'https://api.holoapp.cn/v1/web/hit',
      new Blob([JSON.stringify({ kind, path: window.location.pathname, referrer: document.referrer.slice(0, 300) })], { type: 'text/plain' }),
    )
  } catch { /* 统计失败不影响页面 */ }
}

function isAndroidDevice() {
  return typeof navigator !== 'undefined' && /Android/i.test(navigator.userAgent || '')
}

function DownloadLink({ compact = false, onAndroidTap }) {
  function handleClick(event) {
    sendWebHit('download')
    if (isAndroidDevice() && onAndroidTap) {
      event.preventDefault()
      onAndroidTap()
    }
  }

  return (
    <a className={compact ? 'store-link store-link--compact' : 'store-link'} href={appStoreUrl} onClick={handleClick}>
      {compact ? 'App Store' : '在 App Store 下载'}
      <ArrowUpRight size={compact ? 15 : 18} aria-hidden="true" />
    </a>
  )
}

function AndroidNoticeModal({ open, onClose }) {
  useEffect(() => {
    if (!open) return undefined
    function onKey(event) {
      if (event.key === 'Escape') onClose()
    }
    window.addEventListener('keydown', onKey)
    return () => window.removeEventListener('keydown', onKey)
  }, [open, onClose])

  if (!open) return null
  return (
    <div
      className="android-modal-backdrop"
      role="dialog"
      aria-modal="true"
      aria-labelledby="android-notice-title"
      onClick={(event) => {
        if (event.target === event.currentTarget) onClose()
      }}
    >
      <div className="android-modal">
        <h2 id="android-notice-title">Holo 目前仅支持苹果设备</h2>
        <p>
          Holo 面向 iPhone、iPad 与 Mac 打造，通过你的 iCloud 私有同步，暂未上线安卓版。如果你也有 iPad 或 Mac，仍可前往 App Store 查看。
        </p>
        <div className="android-modal-actions">
          <button type="button" className="store-link android-modal-close" onClick={onClose}>
            知道了
          </button>
          <a className="text-link" href={appStoreUrl} rel="noopener">
            仍去 App Store 查看
          </a>
        </div>
      </div>
    </div>
  )
}

function Header({ onAndroidTap }) {
  return (
    <header className="site-header" id="top">
      <div className="site-width header-inner">
        <Brand />
        <nav className="primary-nav" aria-label="主要导航">
          {navItems.map(({ label, href }) => <a key={href} href={href}>{label}</a>)}
          <a href="/guides">使用指南</a>
        </nav>
        <div className="header-actions">
          <a className="lang-switch" href="/en" lang="en" aria-label="English version">EN</a>
          <DownloadLink compact onAndroidTap={onAndroidTap} />
        </div>
      </div>
    </header>
  )
}

function PhoneScreen({ src, alt, priority = false, compact = false }) {
  return (
    <div className="phone-shell">
      <img
        className="phone-screen"
        src={src}
        alt={alt}
        width={compact ? 603 : 804}
        height={compact ? 1311 : 1748}
        loading={priority ? 'eager' : 'lazy'}
        fetchPriority={priority ? 'high' : 'auto'}
        decoding="async"
      />
    </div>
  )
}

function Hero({ onAndroidTap }) {
  return (
    <section className="site-width hero" aria-labelledby="hero-title">
      <div className="hero-copy">
        <h1 id="hero-title">你的人生<span>数据库</span></h1>
        <p className="hero-lead">
          把账单、待办、习惯、专注、想法和健康放在一起。随手记下今天，想回看时，每一件事都有迹可循。
        </p>
        <div className="hero-actions">
          <DownloadLink onAndroidTap={onAndroidTap} />
          <a className="text-link" href="#modules">
            看看能做什么 <ArrowDown size={16} aria-hidden="true" />
          </a>
        </div>
        <p className="device-note">适用于 iPhone、iPad 和 Mac</p>
      </div>
      <figure className="device-scene hero-art">
        <PhoneScreen
          src={homeImage}
          alt="Holo 首页演示，橙色光球周围有任务、财务、习惯、健康和想法入口"
          priority
        />
      </figure>
    </section>
  )
}

function ModulesSection() {
  const galleryRef = useRef(null)
  const [edges, setEdges] = useState({ atStart: true, atEnd: false })

  useEffect(() => {
    const gallery = galleryRef.current

    function updateEdges() {
      const atStart = gallery.scrollLeft < 2
      const atEnd = gallery.scrollLeft + gallery.clientWidth >= gallery.scrollWidth - 2
      setEdges((previous) => previous.atStart === atStart && previous.atEnd === atEnd ? previous : { atStart, atEnd })
    }

    const observer = new ResizeObserver(updateEdges)
    observer.observe(gallery)
    gallery.addEventListener('scroll', updateEdges, { passive: true })
    return () => {
      observer.disconnect()
      gallery.removeEventListener('scroll', updateEdges)
    }
  }, [])

  function moveGallery(direction) {
    const gallery = galleryRef.current
    const [first, next] = gallery.children
    gallery.scrollBy({ left: direction * (next.offsetLeft - first.offsetLeft) })
  }

  return (
    <section className="site-width modules-section" id="modules" aria-labelledby="modules-title">
      <div className="modules-heading">
        <h2 id="modules-title">生活的五个侧面</h2>
        <div className="module-controls" role="group" aria-label="浏览功能截图">
          <button type="button" aria-label="上一张" aria-controls="module-gallery" disabled={edges.atStart} onClick={() => moveGallery(-1)}>
            <ArrowLeft size={19} aria-hidden="true" />
          </button>
          <button type="button" aria-label="下一张" aria-controls="module-gallery" disabled={edges.atEnd} onClick={() => moveGallery(1)}>
            <ArrowRight size={19} aria-hidden="true" />
          </button>
        </div>
      </div>
      <ul className="module-list" id="module-gallery" ref={galleryRef}>
        {productModules.map(({ title, description, href, linkLabel }) => {
          const { Icon, src, tone, alt } = modulePreviews[title]
          return (
            <li key={title}>
              <figure className={`device-scene module-art module-art--${tone}`}>
                <PhoneScreen src={src} alt={alt} compact />
              </figure>
              <div className="module-title">
                <Icon size={20} strokeWidth={1.7} aria-hidden="true" />
                <h3>{title}</h3>
              </div>
              <p>{description}</p>
              {href && (
                <a className="module-link" href={href}>
                  {linkLabel} <ArrowRight size={14} aria-hidden="true" />
                </a>
              )}
            </li>
          )
        })}
      </ul>
    </section>
  )
}

function FeatureSections() {
  return (
    <div className="site-width feature-sections">
      <section className="feature" id="holoai" aria-labelledby="holoai-title">
        <div className="feature-copy">
          <p className="feature-label">HoloAI</p>
          <h2 id="holoai-title">想到哪，就记到哪</h2>
          <p>在你授权后，HoloAI 可以帮你识别账单截图、整理口述的想法，也能结合你已有的记录，生成复盘和深度报告。</p>
          <ul className="feature-list" id="memory-companion">
            <li>一段话里的账目、待办和习惯，可以分别记录。</li>
            <li>「一个发现」从已有记录中找出值得留意的变化。</li>
          </ul>
          <a className="text-link feature-more" href="/guides/iphone-back-tap-screenshot-bookkeeping">
            看 iPhone 敲背面截图记账教程 <ArrowRight size={16} aria-hidden="true" />
          </a>
        </div>
        <figure className="device-scene feature-art feature-art--ai">
          <PhoneScreen
            src={holoAIImage}
            alt="HoloAI 深度分析演示，从演示账号近 30 天的记录中总结消费、睡眠和跑步的变化"
          />
        </figure>
      </section>

      <section className="feature feature--reverse" id="memory-gallery" aria-labelledby="memory-title">
        <div className="feature-copy">
          <p className="feature-label">记忆长廊</p>
          <h2 id="memory-title">哪一天，都能翻回去</h2>
          <p>用时间线和日历找到某一天的笔记、账目和习惯。翻开「人生年鉴」，还能看到一年里哪些日子留下了记录。</p>
          <a className="text-link feature-more" href="/memory-gallery">
            了解记忆长廊与人生年鉴 <ArrowRight size={16} aria-hidden="true" />
          </a>
        </div>
        <figure className="device-scene feature-art feature-art--memory">
          <PhoneScreen
            src={memoryImage}
            alt="记忆长廊时间线演示，按日期回看演示账号里的任务、账目和想法"
          />
        </figure>
      </section>
    </div>
  )
}

function GuidesSection() {
  return (
    <section className="site-width guides-strip" aria-labelledby="guides-title">
      <div className="guides-strip-head">
        <div>
          <p className="feature-label">使用指南</p>
          <h2 id="guides-title">把日常记顺手的方法</h2>
        </div>
        <a className="text-link" href="/guides">
          查看全部 6 篇指南 <ArrowRight size={16} aria-hidden="true" />
        </a>
      </div>
      <div className="home-guides-grid">
        {featuredGuides.map(({ tag, title, description, href }) => (
          <a className="home-guide-card" href={href} key={href}>
            <div>
              <span className="home-guide-tag">{tag}</span>
              <h3>{title}</h3>
              <p>{description}</p>
            </div>
            <span className="home-guide-more">阅读教程 →</span>
          </a>
        ))}
      </div>
    </section>
  )
}

function PrivacySection() {
  return (
    <section className="site-width privacy-note" id="privacy" aria-labelledby="privacy-title">
      <h2 id="privacy-title">你的记录，由你管理</h2>
      <div>
        <p>Holo 支持通过你的 iCloud 同步记录。Apple 健康访问和 AI 数据处理各有独立授权，可以随时管理。</p>
        <a className="text-link" href="/privacy">
          阅读隐私政策 <ArrowRight size={16} aria-hidden="true" />
        </a>
      </div>
    </section>
  )
}

function DownloadSection({ onAndroidTap }) {
  return (
    <section className="site-width download-section" id="download" aria-labelledby="download-title">
      <div className="download-inner">
        <h2 id="download-title">从今天，记下一件事。</h2>
        <DownloadLink onAndroidTap={onAndroidTap} />
      </div>
    </section>
  )
}

function Footer() {
  return (
    <footer className="site-width site-footer">
      <Brand />
      <nav className="footer-links" aria-label="功能介绍">
        {contentPages.map(({ title, href }) => <a href={href} key={href}>{title}</a>)}
        <a href="/en" lang="en">English</a>
      </nav>
      <nav className="footer-links" aria-label="帮助与政策">
        {legalLinks.map(({ title, href }) => <a href={href} key={href}>{title}</a>)}
      </nav>
      <a className="registration" href="https://beian.miit.gov.cn/">粤ICP备2026075484号-1</a>
    </footer>
  )
}

export function LandingPage() {
  const [androidModalOpen, setAndroidModalOpen] = useState(false)
  const openAndroidModal = () => setAndroidModalOpen(true)

  return (
    <>
      <a className="skip-link" href="#main">跳到主要内容</a>
      <Header onAndroidTap={openAndroidModal} />
      <main id="main">
        <Hero onAndroidTap={openAndroidModal} />
        <ModulesSection />
        <FeatureSections />
        <GuidesSection />
        <PrivacySection />
        <DownloadSection onAndroidTap={openAndroidModal} />
      </main>
      <Footer />
      <AndroidNoticeModal open={androidModalOpen} onClose={() => setAndroidModalOpen(false)} />
    </>
  )
}

export default function App() {
  useEffect(() => {
    // 首次打开带锚点的链接时，等页面渲染后再定位。
    document.getElementById(window.location.hash.slice(1))?.scrollIntoView()
    // 官网页面访问统计（beacon 失败静默，不影响浏览）。
    sendWebHit('view')
  }, [])

  const path = window.location.pathname.replace(/\/+$/, '')
  if (isLandingRoute(path)) return <LandingPage />

  const standalonePage = standalonePages[path]
  return (
    <iframe
      className="standalone-page"
      src={standalonePage.src + window.location.hash}
      title={standalonePage.title}
    />
  )
}
