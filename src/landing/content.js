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
    tag: '免费自测',
    title: 'Human 3.0 四象限人生状态自测工具',
    description: '2 分钟生成心智、身体、精神与职业雷达图，并附可直接发给 AI 的复盘提示词。',
    href: '/tools/human-3-assessment',
  },
  {
    tag: '方法论落地',
    title: 'Human 3.0 人生操作系统怎么在 iPhone 上落地？',
    description: '避开复杂模板维护陷阱，用每天 3 分钟日常记录与每周 AI 复盘打通四象限。',
    href: '/guides/human-3-life-os-iphone',
  },
  {
    tag: '选型对比',
    title: '用 Notion 搭人生系统太重怎么办？替代方案对比',
    description: '从手机单手速度、离线可用性、Apple 健康联动与 iCloud 隐私做客观对比。',
    href: '/guides/notion-life-os-alternative-iphone',
  },
  {
    tag: '记账教程',
    title: 'iPhone 敲两下背面自动截图记账教程',
    description: '3 分钟用系统快捷指令把「截屏 + 用 Holo 识别图片」绑到操作按钮或轻点背面。',
    href: '/guides/iphone-back-tap-screenshot-bookkeeping',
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
  { title: 'HoloAI', href: '/holo-ai' },
  { title: '使用指南', href: '/guides' },
  { title: 'Human 3.0 自测', href: '/tools/human-3-assessment' },
]

// 首页以外的路径是嵌入独立页面的承接页。
export function isLandingRoute(path) {
  return !standalonePages[path.replace(/\/+$/, '')]
}
