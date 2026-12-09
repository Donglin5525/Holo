export const appStoreUrl = 'https://apps.apple.com/cn/app/id6770199832'

export const navItems = [
  { label: '功能', href: '#modules' },
  { label: 'HoloAI', href: '#holoai' },
  { label: '记忆长廊', href: '#memory-gallery' },
]

export const productModules = [
  {
    title: '记账',
    description: '管好日常收支、账户和项目预算。账单截图也能交给 HoloAI 识别，支持微信/支付宝 CSV 导入。',
    href: '/screenshot-bookkeeping',
    linkLabel: '了解截图记账',
  },
  {
    title: '待办',
    description: '用清单安排任务，用日历看时间，用全屏四象限分清轻重缓急。',
    href: '/guides/iphone-eisenhower-matrix-tasks',
    linkLabel: '看四象限排法',
  },
  {
    title: '习惯',
    description: '完成就打卡，读了多少页、走了多远也可以累计，还能开启锁屏与灵动岛专注计时。',
    href: '/habit-tracker',
    linkLabel: '看习惯与专注',
  },
  {
    title: '想法',
    description: '随手写下灵感，可配图、加标签，也可以把口述整理成双稿对照笔记。',
    href: '/memory-gallery',
    linkLabel: '翻看记忆长廊',
  },
  {
    title: '健康',
    description: '授权 Apple 健康后，只读回看睡眠阶段、活动分布和身体指标趋势。',
    href: '/all-in-one-planner',
    linkLabel: '了解五个模块',
  },
]

export const featuredGuides = [
  {
    tag: '记账教程',
    title: 'iPhone 敲两下背面自动截图记账教程',
    description: '3 分钟用系统快捷指令把「截屏 + 用 Holo 识别图片」绑到操作按钮或轻点背面。',
    href: '/guides/iphone-back-tap-screenshot-bookkeeping',
  },
  {
    tag: '选型对比',
    title: '总在 5 个 App 间来回切？一体化方案对比',
    description: '从单手速度、隐私同步和订阅成本，客观比较独立拼装、Notion 与原生一体化。',
    href: '/guides/iphone-all-in-one-life-app-comparison',
  },
  {
    tag: '专注计时',
    title: 'iPhone 锁屏与灵动岛番茄钟用法',
    description: '五款免费东方意向动效，把每一段专注时长直接关联进习惯与任务。',
    href: '/guides/iphone-dynamic-island-pomodoro',
  },
  {
    tag: '数据迁移',
    title: '导入微信、支付宝与 CSV 账单指南',
    description: '自动跳过表头废话、识别部分退款，把过去几年的账单完整迁进 Holo。',
    href: '/guides/import-wechat-alipay-csv-bills',
  },
]

export const legalLinks = [
  { title: '用户支持', href: '/support' },
  { title: '隐私政策', href: '/privacy' },
  { title: '用户协议', href: '/terms' },
  { title: '账号与数据删除', href: '/data-deletion' },
]

export const standalonePages = {
  '/privacy': { src: '/privacy.html', title: 'Holo 隐私政策' },
  '/terms': { src: '/terms.html', title: 'Holo 用户协议' },
  '/support': { src: '/support.html', title: 'Holo 用户支持' },
  '/data-deletion': { src: '/data-deletion.html', title: 'Holo 账号与数据删除' },
}

// 功能介绍内容页与指南入口（SEO 落地页）：官网页脚展示，静态文件在 public/ 下同名 .html。
export const contentPages = [
  { title: '截图记账', href: '/screenshot-bookkeeping' },
  { title: '习惯打卡', href: '/habit-tracker' },
  { title: '一个 App 管五件事', href: '/all-in-one-planner' },
  { title: '记忆长廊', href: '/memory-gallery' },
  { title: '使用指南', href: '/guides' },
]

// 首页以外的路径是嵌入独立页面的承接页。
export function isLandingRoute(path) {
  return !standalonePages[path.replace(/\/+$/, '')]
}
