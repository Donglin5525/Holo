export const appStoreUrl = 'https://apps.apple.com/cn/app/id6770199832'

export const navItems = [
  { label: '功能', href: '#modules' },
  { label: 'HoloAI', href: '#holoai' },
  { label: '记忆长廊', href: '#memory-gallery' },
]

export const productModules = [
  {
    title: '记账',
    description: '管好日常收支、账户和项目预算。账单截图也能交给 HoloAI 识别。',
  },
  {
    title: '待办',
    description: '用清单安排任务，用日历看时间，用四象限分清轻重缓急。',
  },
  {
    title: '习惯',
    description: '完成就打卡，读了多少页、走了多远也可以累计或测量。',
  },
  {
    title: '想法',
    description: '随手写下灵感，可配图、加标签，也可以把口述整理成笔记。',
  },
  {
    title: '健康',
    description: '授权 Apple 健康后，回看睡眠阶段、活动分布和身体指标趋势。',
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

// 功能介绍内容页（SEO 落地页）：官网页脚展示，静态文件在 public/ 下同名 .html。
export const contentPages = [
  { title: '截图记账', href: '/screenshot-bookkeeping' },
  { title: '习惯打卡', href: '/habit-tracker' },
  { title: '一个 App 管五件事', href: '/all-in-one-planner' },
  { title: '记忆长廊', href: '/memory-gallery' },
]

// 首页以外的路径是嵌入独立页面的承接页。
export function isLandingRoute(path) {
  return !standalonePages[path.replace(/\/+$/, '')]
}
