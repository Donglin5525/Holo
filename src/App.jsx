import {
  ArrowDown,
  ArrowRight,
  ArrowUpRight,
  BookOpen,
  CircleCheck,
  HeartPulse,
  ListTodo,
  Wallet,
} from 'lucide-react'
import { appStoreUrl, legalLinks, navItems, productModules } from './landing/content'
import holoIcon from './landing/media/holo-icon.png'
import homeImage from './landing/media/app-home.webp'
import holoAIImage from './landing/media/app-holoai.webp'
import memoryImage from './landing/media/app-memory.webp'
import './App.css'

const moduleIcons = {
  记账: Wallet,
  待办: ListTodo,
  习惯: CircleCheck,
  想法: BookOpen,
  健康: HeartPulse,
}

const standalonePages = {
  '/privacy': { src: '/privacy.html', title: 'Holo 隐私政策' },
  '/terms': { src: '/terms.html', title: 'Holo 用户协议' },
  '/support': { src: '/support.html', title: 'Holo 用户支持' },
  '/data-deletion': { src: '/data-deletion.html', title: 'Holo 账号与数据删除' },
}

function Brand() {
  return (
    <a className="brand" href="/" aria-label="Holo 首页">
      <img src={holoIcon} width="36" height="36" alt="" />
      <span>Holo</span>
    </a>
  )
}

function DownloadLink({ compact = false }) {
  return (
    <a className={compact ? 'store-link store-link--compact' : 'store-link'} href={appStoreUrl}>
      {compact ? 'App Store' : '在 App Store 下载'}
      <ArrowUpRight size={compact ? 15 : 18} aria-hidden="true" />
    </a>
  )
}

function Header() {
  return (
    <header className="site-header" id="top">
      <div className="site-width header-inner">
        <Brand />
        <nav className="primary-nav" aria-label="主要导航">
          {navItems.map(({ label, href }) => <a key={href} href={href}>{label}</a>)}
        </nav>
        <DownloadLink compact />
      </div>
    </header>
  )
}

function PhoneScreen({ src, alt, priority = false }) {
  return (
    <div className="phone-shell">
      <img
        className="phone-screen"
        src={src}
        alt={alt}
        width="804"
        height="1748"
        loading={priority ? 'eager' : 'lazy'}
        fetchPriority={priority ? 'high' : 'auto'}
        decoding="async"
      />
    </div>
  )
}

function Hero() {
  return (
    <section className="site-width hero" aria-labelledby="hero-title">
      <div className="hero-copy">
        <h1 id="hero-title">你的人生<span>数据库</span></h1>
        <p className="hero-lead">
          把账单、待办、习惯、想法和健康放在一起。随手记下今天，想回看时，每一件事都有迹可循。
        </p>
        <div className="hero-actions">
          <DownloadLink />
          <a className="text-link" href="#modules">
            看看能做什么 <ArrowDown size={16} aria-hidden="true" />
          </a>
        </div>
        <p className="device-note">适用于 iPhone 和 iPad</p>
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
  return (
    <section className="site-width modules-section" id="modules" aria-labelledby="modules-title">
      <h2 id="modules-title">生活的五个侧面</h2>
      <ul className="module-list">
        {productModules.map(({ title, description }) => {
          const Icon = moduleIcons[title]
          return (
            <li key={title}>
              <Icon size={22} strokeWidth={1.7} aria-hidden="true" />
              <h3>{title}</h3>
              <p>{description}</p>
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

function DownloadSection() {
  return (
    <section className="site-width download-section" id="download" aria-labelledby="download-title">
      <div className="download-inner">
        <h2 id="download-title">从今天，记下一件事。</h2>
        <DownloadLink />
      </div>
    </section>
  )
}

function Footer() {
  return (
    <footer className="site-width site-footer">
      <Brand />
      <nav className="footer-links" aria-label="帮助与政策">
        {legalLinks.map(({ title, href }) => <a href={href} key={href}>{title}</a>)}
      </nav>
      <a className="registration" href="https://beian.miit.gov.cn/">粤ICP备2026075484号-1</a>
    </footer>
  )
}

export default function App() {
  const path = window.location.pathname.replace(/\/+$/, '')
  const standalonePage = standalonePages[path]
  if (standalonePage) {
    return (
      <iframe
        className="standalone-page"
        src={standalonePage.src + window.location.hash}
        title={standalonePage.title}
      />
    )
  }

  return (
    <>
      <a className="skip-link" href="#main">跳到主要内容</a>
      <Header />
      <main id="main">
        <Hero />
        <ModulesSection />
        <FeatureSections />
        <PrivacySection />
        <DownloadSection />
      </main>
      <Footer />
    </>
  )
}
