// Human 3.0 四象限人生状态自测工具（中英双语，纯静态无登录，即时出 SVG 雷达图与 AI 复盘 Prompt）。
import {
  APP_STORE_CN,
  APP_STORE_EN,
  SITE_ORIGIN,
  breadcrumbHtml,
  breadcrumbSchema,
  buildFooter,
  buildHead,
  buildHeader,
  esc,
  faqSchema,
  renderRelatedCards,
} from './renderers.mjs'

export const human3Tools = [
  {
    lang: 'zh-CN',
    path: '/tools/human-3-assessment',
    title: 'Human 3.0 四象限人生状态自测：2 分钟生成雷达图与 AI 复盘提示词 - Holo',
    description:
      '免费、免登录的 Human 3.0 人生操作系统自测工具。用 12 道具体生活行为题评估心智、身体、精神与职业四个象限，2 分钟生成四象限雷达图、当前阶段诊断与专属 AI 复盘提示词。',
    kicker: 'Human 3.0 · 免费互动自测',
    h1Html: 'Human 3.0 <span>四象限人生状态自测</span>',
    lead: '基于 Dan Koe 的 Human 3.0 四象限框架（心智、身体、精神、职业），用 12 道可验证的日常行为题，2 分钟看清你当前卡在哪一环，并生成一份可直接发给 AI 的深度复盘提示词。',
    crumbLabel: 'Human 3.0 四象限自测',
    langSwitch: { label: 'EN', href: '/en/tools/human-3-assessment', lang: 'en' },
    alternates: [
      { lang: 'zh-CN', href: '/tools/human-3-assessment' },
      { lang: 'en', href: '/en/tools/human-3-assessment' },
      { lang: 'x-default', href: '/tools/human-3-assessment' },
    ],
    scaleLabels: ['几乎没有', '偶尔如此', '有时做到', '大多如此', '稳定坚持'],
    scaleLegend: '1 分 = 几乎没有 · 2 分 = 偶尔如此 · 3 分 = 有时做到 · 4 分 = 大多如此 · 5 分 = 稳定坚持（所有计算仅在你的浏览器本地完成，不上传服务器）',
    progressLabel: '已完成进度',
    submitLabel: '生成四象限雷达图与诊断',
    resetLabel: '重新测评',
    missingMsg: '还有未选完的题目，请先完成标红或剩余的选项。',
    copyBtnLabel: '一键复制 AI 提示词',
    copiedLabel: '已复制到剪贴板',
    shareBtnLabel: '生成纸面分享卡片图',
    shareModalTitle: '你的 Human 3.0 结果卡片',
    shareModalHint: '手机端可直接长按上方图片保存到相册，电脑端点击下方按钮下载 PNG',
    shareDownloadLabel: '下载高清图片（PNG）',
    shareCloseLabel: '关闭',
    promptHeading: '你的专属 Human 3.0 AI 复盘提示词',
    promptHint: '可直接粘贴到 HoloAI 或任意 AI 对话中，围绕你的最低分象限做 15 分钟深度审计：',
    quadrants: [
      {
        key: 'mind',
        badge: 'MIND · 心智',
        title: '心智象限（认知、想法与情绪）',
        subtitle: '你如何看待世界、沉淀思考与觉察情绪',
        holoMap: 'Holo 想法 + 记忆长廊 + HoloAI 复盘',
        questions: [
          '当灵感、困惑或强烈情绪出现时，我习惯在几分钟内随手记下来，而不是全靠脑子硬扛。',
          '我每周至少花 15 分钟回看自己的记录，能说清最近哪些念头在反复消耗我。',
          '面对重要决定时，我能跳出单一视角，结合自己过往的真实记录来判断，而不是随大流。',
        ],
        lowTip: '心智偏弱通常表现为“想得多、沉淀少、情绪反复内耗”。建议先建立 30 秒随手记想法的入口，每周末固定花 10 分钟翻看本周记录。',
        midTip: '你已经有不错的觉察力，下一步是把零散想法和实际行动串联起来，避免只停留在“看懂道理”。',
        highTip: '你的元认知和复盘节奏很稳，适合把心智优势用来拉动你目前分数最低的那个象限。',
      },
      {
        key: 'body',
        badge: 'BODY · 身体',
        title: '身体象限（睡眠、习惯与精力）',
        subtitle: '你的物理精力底座、作息与日常执行节律',
        holoMap: 'Holo Apple 健康趋势 + 习惯打卡与坏习惯追踪',
        questions: [
          '最近一个月，我的睡眠时长和起床时间大体稳定，白天很少靠咖啡或硬撑续命。',
          '我有 1–3 个雷打不动的身体微习惯（如运动、饮水、拉伸、控制晚睡），并且有真实打卡轨迹。',
          '我清楚哪些坏习惯或高消耗日程会直接拉垮第二天的精力，并在主动减少它们。',
        ],
        lowTip: '身体是其余三个象限的杠杆底座。不要一次立 5 个目标，先只盯住“固定入睡时间 + 每天 20 分钟活动”这两个最小习惯。',
        midTip: '你的精力底座基本在线，但容易在忙季被打断。配合 Apple 健康睡眠趋势和习惯补记，能很快看出精力波动规律。',
        highTip: '你的身体节律非常扎实，这会为你提供远超同龄人的持续输出底气。',
      },
      {
        key: 'spirit',
        badge: 'SPIRIT · 精神',
        title: '精神象限（关系、意义与长期连接）',
        subtitle: '你与他人、生活细节以及长期价值的连接感',
        holoMap: 'Holo 纪念日年轮 + 人生年鉴 + 记忆长廊',
        questions: [
          '即使工作很忙，我也会有意识地投入时间在真正重要的人和关系上，而不是总说“改天再约”。',
          '回头看过去三个月，我能清晰说出几个让我感到平静、满足或值得记住的生活瞬间。',
          '我清楚自己“绝对不想过什么样的生活（反愿景）”，并以此校准当下的选择。',
        ],
        lowTip: '长期只盯效率和待办，很容易出现“忙完却很空虚”的断裂感。试着每天只留下一张照片或一句话，把生活本身记录下来。',
        midTip: '你对意义和关系有感知，但容易被紧急琐事挤占。可以用纪念日年轮和月度回顾，给自己留出不被工作侵占的锚点。',
        highTip: '你有很强的内在稳定感与生活连接度，这是避免在高压期迷失的关键护城河。',
      },
      {
        key: 'vocation',
        badge: 'VOCATION · 职业与财务',
        title: '职业与财务象限（价值创造、专注与现金流）',
        subtitle: '你的核心产出、时间分配与财务掌控力',
        holoMap: 'Holo 截图记账 + 项目预算 + 四象限待办 + 灵动岛专注',
        questions: [
          '我知道自己每个月钱主要花在哪里、结余多少，不会到了月底才对账单感到意外。',
          '每天开始工作前，我能迅速区分“重要但不紧急”的核心事和纯消耗型杂事。',
          '我每周都有可统计的深度专注时段，用来推进真正能带来长期复利的作品、技能或项目。',
        ],
        lowTip: '财务模糊 + 日程被杂事切碎，会直接放大焦虑。先从“每笔消费随手截图记账 + 每天只排 1 件四象限核心任务”开始止血。',
        midTip: '你的执行力和财务秩序已有雏形，下一步是用专注计时和项目预算，把时间与资金向高复利方向集中。',
        highTip: '你在职业产出和财务掌控上已经很清晰，注意检查是否存在“事业高歌猛进、但身体或精神被透支”的偏科现象。',
      },
    ],
    stages: {
      s1: {
        badge: 'Level 1.0 · 自动驾驶期',
        title: '你目前较多被外部节奏推着走',
        desc: '多个象限还没有建立起稳定的个人记录和反馈闭环，生活容易在“被动应付”和“间歇性焦虑”之间循环。好消息是：只要先挑最低分的一个象限建立最小记录习惯，整体状态就会迅速改观。',
      },
      s2: {
        badge: 'Level 2.0 · 个人突破与偏科期',
        title: '你已经觉醒并开始主动掌控，但存在明显短板',
        desc: '这是最常见的成长阶段：你在 1–2 个象限已经跑得很不错，但另外 1–2 个象限正在悄悄拖后腿（例如工作拼命却透支睡眠，或想得很多却缺少财务/行动落地）。跨象限补短板，比在强项上继续内卷回报高得多。',
      },
      s3: {
        badge: 'Level 3.0 · 系统整合者',
        title: '你的四个象限已形成正向飞轮',
        desc: '你在心智、身体、精神与职业之间建立了较均衡的个人操作系统，不再靠稀缺的意志力硬撑。接下来可以借助长期积累的个人数据与 AI 复盘，持续微调方向、放大复利。',
      },
    },
    mappingHeading: '测完之后：如何把四个象限落地成每天 3 分钟的日常记录？',
    mappingLead: 'Human 3.0 最强调拒绝“虚假成长”——只看理论、只做一次测试不会带来改变，必须把四个象限拆解成极低摩擦的日常记录与每周反馈。在 Holo 里，四个象限天然落在同一个人生数据库里：',
    mappingRows: [
      ['Mind（心智）', '随手记想法、语音口述转双稿笔记、HoloAI 每周洞察', '把情绪和灵感留存下来，而不是靠脑子空转'],
      ['Body（身体）', 'Apple 健康睡眠/活动趋势、习惯打卡与坏习惯追踪', '看清熬夜、运动与白天专注度的真实因果'],
      ['Spirit（精神）', '记忆长廊时间线、纪念日年轮、人生年鉴', '把值得记住的人与瞬间沉淀成属于自己的档案'],
      ['Vocation（职业与财务）', 'AI 截图记账、项目预算、四象限待办、灵动岛专注计时', '管清现金流与深度专注时长，远离无效忙碌'],
    ],
    mappingHeaders: ['Human 3.0 象限', 'Holo 对应落地方式', '解决什么问题'],
    faqs: [
      {
        q: '这个 Human 3.0 自测会收集或上传我的答案吗？',
        a: '不会。所有打分、雷达图绘制和 AI 复盘提示词生成全部在你的浏览器本地即时计算，不需要登录，也不会上传任何个人答题数据到服务器。',
      },
      {
        q: '什么是 Human 3.0 的四个象限？',
        a: 'Human 3.0 是由作家 Dan Koe 提出的一套现代个人成长与人生操作系统框架，将人生拆分为心智（Mind）、身体（Body）、精神（Spirit）和职业/财务（Vocation）四个相互影响的维度，主张避免单一维度内卷，通过全维度整合实现跃迁。',
      },
      {
        q: '测完发现有明显短板，第一步该做什么？',
        a: '不要同时大改四个象限。建议先复制上面生成的 AI 提示词，花 10 分钟深挖最低分象限的根因，然后只为它设定一个每天不到 2 分钟就能坚持的记录动作，连续坚持两周再复测一次。',
      },
    ],
    related: [
      {
        tag: '方法论落地',
        title: 'Human 3.0 人生操作系统怎么在 iPhone 上落地？',
        desc: '从四象限框架到每天 3 分钟日常记录与每周 AI 复盘的完整实操指南。',
        href: '/guides/human-3-life-os-iphone',
      },
      {
        tag: 'AI 复盘',
        title: 'HoloAI · 基于你真实记录的私人复盘助理',
        desc: '看看 HoloAI 如何用你自己的账单、习惯和想法，每周给你一个有依据的洞察。',
        href: '/holo-ai',
        moreLabel: '了解 HoloAI →',
      },
      {
        tag: '方案对比',
        title: '用 Notion 搭人生系统太重怎么办？',
        desc: '客观对比 Notion 模板与原生 iPhone 一体化 App 的真实维护成本。',
        href: '/guides/notion-life-os-alternative-iphone',
      },
    ],
    ctaHeading: '把你的四象限，沉淀进自己的私人人生数据库',
  },
  {
    lang: 'en',
    path: '/en/tools/human-3-assessment',
    title: 'Free Human 3.0 Four Quadrants Life Audit & AI Prompt Generator - Holo',
    description:
      'Take a free, no-login Human 3.0 self-audit across Mind, Body, Spirit, and Vocation. Get an instant four-quadrant radar chart, bottleneck diagnosis, and a custom AI reflection prompt.',
    kicker: 'Human 3.0 · Free Interactive Self-Audit',
    h1Html: 'Human 3.0 <span>Four Quadrants Life Audit</span>',
    lead: 'Built around Dan Koe’s Human 3.0 framework (Mind, Body, Spirit, Vocation). Answer 12 concrete behavioral questions in 2 minutes to map your real bottleneck and generate a tailored AI audit prompt.',
    crumbLabel: 'Human 3.0 Self-Audit',
    langSwitch: { label: '中文', href: '/tools/human-3-assessment', lang: 'zh-CN' },
    alternates: [
      { lang: 'en', href: '/en/tools/human-3-assessment' },
      { lang: 'zh-CN', href: '/tools/human-3-assessment' },
      { lang: 'x-default', href: '/tools/human-3-assessment' },
    ],
    scaleLabels: ['Rarely', 'Seldom', 'Sometimes', 'Often', 'Consistent'],
    scaleLegend: '1 = Rarely · 2 = Seldom · 3 = Sometimes · 4 = Often · 5 = Consistent (100% client-side calculation — no login, nothing sent to any server)',
    progressLabel: 'Progress',
    submitLabel: 'Generate Radar Chart & AI Prompt',
    resetLabel: 'Reset Audit',
    missingMsg: 'Please answer all 12 questions before generating your radar chart.',
    copyBtnLabel: 'Copy AI Audit Prompt',
    copiedLabel: 'Copied to clipboard',
    shareBtnLabel: 'Generate Shareable Result Card',
    shareModalTitle: 'Your Human 3.0 Result Card',
    shareModalHint: 'On mobile, press and hold the image to save to Photos; on desktop, click Download PNG below.',
    shareDownloadLabel: 'Download PNG Card',
    shareCloseLabel: 'Close',
    promptHeading: 'Your Custom Human 3.0 AI Audit Prompt',
    promptHint: 'Paste this into HoloAI, ChatGPT, or Claude to run a focused 15-minute life audit on your lowest quadrant:',
    quadrants: [
      {
        key: 'mind',
        badge: 'MIND · Interior Personal',
        title: 'Mind Quadrant (Clarity, Notes & Metacognition)',
        subtitle: 'How you process thoughts, beliefs, and emotional patterns',
        holoMap: 'Holo Notes + Memory Gallery + HoloAI Weekly Review',
        questions: [
          'When an idea, doubt, or strong emotion hits, I capture it within minutes instead of letting it loop in my head.',
          'I spend at least 15 minutes every week reviewing my own notes so I can spot recurring mental bottlenecks.',
          'Before major decisions, I can zoom out and check my past records rather than reacting on autopilot.',
        ],
        lowTip: 'A low Mind score usually means high mental noise with low capture. Start with one frictionless place to dump raw thoughts daily, then review them for 10 minutes every Sunday.',
        midTip: 'You have solid self-awareness. Your next leap is connecting your reflections directly to daily behaviors so insights turn into action.',
        highTip: 'Your clarity and reflection loop are strong. Use this strength to diagnose and lift whichever quadrant scored lowest.',
      },
      {
        key: 'body',
        badge: 'BODY · Exterior Personal',
        title: 'Body Quadrant (Sleep, Habits & Energy)',
        subtitle: 'Your physical energy foundation, daily rhythm, and execution',
        holoMap: 'Holo Apple Health Trends + Habit & Bad-Habit Tracker',
        questions: [
          'Over the past month, my sleep schedule has been steady enough that I rarely rely on willpower or caffeine to survive the afternoon.',
          'I maintain 1–3 non-negotiable physical habits (movement, hydration, sleep cutoff) with real tracking history.',
          'I know which bad habits or late-night triggers drain my next-day energy, and I actively measure and reduce them.',
        ],
        lowTip: 'Body is the multiplier for every other quadrant. Skip ambitious 5-habit overhauls—lock in just sleep consistency and 20 minutes of daily movement first.',
        midTip: 'Your baseline energy holds up most weeks but slips under stress. Pairing Apple Health sleep trends with simple habit check-ins exposes hidden energy leaks fast.',
        highTip: 'Your physical rhythm is a serious competitive edge, giving you sustainable energy for long-term creative output.',
      },
      {
        key: 'spirit',
        badge: 'SPIRIT · Interior Collective',
        title: 'Spirit Quadrant (Relationships, Meaning & Presence)',
        subtitle: 'How deeply you connect with people, moments, and long-term purpose',
        holoMap: 'Holo Memory Gallery + Life Almanac + Anniversary Rings',
        questions: [
          'Even during busy weeks, I intentionally invest time in the people who matter most rather than endlessly postponing.',
          'Looking back over the last 90 days, I can clearly recall meaningful moments and milestones that felt deeply alive.',
          'I have a clear "anti-vision" of the life I refuse to settle for, and I use it to filter my daily commitments.',
        ],
        lowTip: 'Optimizing productivity without documenting meaning leads to hollow burnout. Capture one photo or one sentence a day about something real outside work.',
        midTip: 'You care about depth and connection, though urgent tasks still crowd them out. Annual anniversary rings and monthly memory reviews help protect what matters.',
        highTip: 'You carry strong emotional grounding and relational clarity—the exact anchor that prevents burnout during ambitious sprints.',
      },
      {
        key: 'vocation',
        badge: 'VOCATION · Exterior Collective',
        title: 'Vocation Quadrant (Deep Work, Leverage & Cash Flow)',
        subtitle: 'How you create value, guard focus, and control personal finances',
        holoMap: 'Holo AI Receipt Scan + Project Budgets + Eisenhower Matrix + Focus Timer',
        questions: [
          'I know where my money went this month and my real savings rate—no end-of-month bank statement surprises.',
          'Each morning I separate high-leverage "Important, Not Urgent" work from reactive busywork.',
          'Every week I log measurable deep-focus hours toward skills, projects, or assets that compound over time.',
        ],
        lowTip: 'Unclear finances plus fragmented days create constant background stress. Start with 5-second receipt logging and one Eisenhower Quadrant-2 priority per morning.',
        midTip: 'Your execution and finances are functional, but focus can still leak. Linking Pomodoro focus sessions directly to key tasks and project budgets sharpens leverage.',
        highTip: 'Your career output and financial awareness are dialed in—double-check that your Body or Spirit quadrants are not quietly paying the price.',
      },
    ],
    stages: {
      s1: {
        badge: 'Level 1.0 · Autopilot Stage',
        title: 'External defaults are still steering most of your week',
        desc: 'Multiple quadrants currently lack a simple capture-and-review loop, making it easy to drift between reactive busyness and frustration. Focus on just your lowest-scoring quadrant with a 2-minute daily log—momentum compounds quickly.',
      },
      s2: {
        badge: 'Level 2.0 · Seeker & Imbalance Stage',
        title: 'Strong self-drive, but one or two quadrants are holding you back',
        desc: 'This is the classic high-performer trap: you have leveled up 1–2 areas while another quadrant silently drains the system (like strong vocation paired with exhausted sleep or neglected meaning). Fixing your bottleneck unlocks far more growth than over-optimizing your strength.',
      },
      s3: {
        badge: 'Level 3.0 · Synthesist / Life Architect',
        title: 'Your four quadrants are reinforcing each other',
        desc: 'You have built a balanced personal operating system across Mind, Body, Spirit, and Vocation without relying on brittle willpower. Keep feeding clean real-world logs into your weekly AI reviews to refine long-term direction.',
      },
    },
    mappingHeading: 'After the audit: turning four quadrants into a 3-minute daily loop',
    mappingLead: 'Human 3.0 warns against "false transformation"—consuming frameworks without changing daily behavior. In Holo, all four quadrants live inside one calm, private iCloud database on iPhone, iPad, and Mac:',
    mappingHeaders: ['Human 3.0 Quadrant', 'How It Maps in Holo', 'What It Fixes'],
    mappingRows: [
      ['Mind', 'Quick Notes, voice-to-dual-draft thoughts, HoloAI Weekly Review', 'Turns mental noise into searchable, reviewable insight'],
      ['Body', 'Read-only Apple Health sleep/activity trends, Habits & Bad-Habit tracker', 'Connects sleep and habits directly to daily energy'],
      ['Spirit', 'Chronological Memory Gallery, Life Almanac, Anniversary Rings', 'Preserves meaningful people and moments alongside daily logs'],
      ['Vocation', 'AI Screenshot Expense Tracker, Project Budgets, Eisenhower Matrix, Dynamic Island Pomodoro', 'Keeps cash flow clear and deep work measurable'],
    ],
    faqs: [
      {
        q: 'Does this Human 3.0 self-audit store or upload my answers?',
        a: 'No. Every score, SVG radar chart, and custom AI prompt is calculated locally inside your browser. There is no account required and zero data sent to any server.',
      },
      {
        q: 'What are the four quadrants of Human 3.0?',
        a: 'Popularized by Dan Koe, the Human 3.0 framework organizes holistic personal development into four interdependent quadrants: Mind (personal interior), Body (personal exterior), Spirit (collective interior), and Vocation (collective exterior).',
      },
      {
        q: 'What should I do right after seeing my radar chart?',
        a: 'Avoid trying to overhaul all four quadrants at once. Copy your generated AI prompt to diagnose your single lowest quadrant, pick one 2-minute daily log for it, and re-take the audit in 14 days.',
      },
    ],
    related: [
      {
        tag: 'Life OS Playbook',
        title: 'How to Build a Human 3.0 Life OS on iPhone',
        desc: 'A practical blueprint mapping Mind, Body, Spirit, and Vocation into a 3-minute daily workflow.',
        href: '/en/guides/human-3-life-os-iphone',
        moreLabel: 'Read playbook →',
      },
      {
        tag: 'Private AI',
        title: 'HoloAI: Private Life Review Built on Your Own Records',
        desc: 'See how HoloAI connects receipts, habits, notes, and health trends with explicit privacy control.',
        href: '/en/holo-ai',
        moreLabel: 'Explore HoloAI →',
      },
      {
        tag: 'Comparison',
        title: 'Notion Life OS Too Heavy on iPhone? Native Alternative',
        desc: 'An honest look at capture speed, offline reliability, and maintenance overhead.',
        href: '/en/guides/notion-life-os-alternative-iphone',
        moreLabel: 'Read comparison →',
      },
    ],
    ctaHeading: 'Turn your four quadrants into one private iCloud life database',
  },
]

export function renderAssessmentToolPage(tool) {
  const isEn = tool.lang.startsWith('en')
  const storeHref = isEn ? APP_STORE_EN : APP_STORE_CN
  const crumbs = [
    { label: isEn ? 'Home' : '首页', href: isEn ? '/en' : '/' },
    { label: isEn ? 'Guides' : '使用指南', href: isEn ? '/en/guides' : '/guides' },
    { label: tool.crumbLabel, href: tool.path },
  ]

  const webAppSchema = {
    '@context': 'https://schema.org',
    '@type': 'WebApplication',
    name: tool.crumbLabel,
    description: tool.description,
    url: `${SITE_ORIGIN}${tool.path}`,
    applicationCategory: 'LifestyleApplication',
    operatingSystem: 'Any',
    inLanguage: tool.lang,
    offers: { '@type': 'Offer', price: '0', priceCurrency: isEn ? 'USD' : 'CNY' },
  }

  const schemas = [breadcrumbSchema(crumbs), webAppSchema, faqSchema(tool.faqs)]

  const questionsHtml = tool.quadrants
    .map((qGroup, gIdx) => {
      const itemsHtml = qGroup.questions
        .map((qText, qIdx) => {
          const name = `${qGroup.key}_${qIdx}`
          const num = gIdx * 3 + qIdx + 1
          const optsHtml = tool.scaleLabels
            .map((label, sIdx) => {
              const val = sIdx + 1
              const id = `${name}_${val}`
              return `<div class="quiz-opt">
                <input type="radio" id="${id}" name="${name}" value="${val}" data-quadrant="${qGroup.key}">
                <label for="${id}"><strong>${val}</strong><span>${esc(label)}</span></label>
              </div>`
            })
            .join('\n              ')

          return `<div class="quiz-item" data-question="${name}">
            <p class="quiz-q">${num}. ${esc(qText)}</p>
            <div class="quiz-options">
              ${optsHtml}
            </div>
          </div>`
        })
        .join('\n          ')

      return `<div class="quiz-quadrant">
        <div class="quiz-quadrant-head">
          <span class="quiz-quadrant-badge">${esc(qGroup.badge)}</span>
          <h2>${esc(qGroup.title)}</h2>
          <span>${esc(qGroup.subtitle)}</span>
        </div>
        ${itemsHtml}
      </div>`
    })
    .join('\n      ')

  const clientConfig = {
    isEn,
    missingMsg: tool.missingMsg,
    copiedLabel: tool.copiedLabel,
    copyBtnLabel: tool.copyBtnLabel,
    stages: tool.stages,
    quadrants: tool.quadrants.map((q) => ({
      key: q.key,
      short: q.badge.split('·')[0].trim(),
      title: q.title,
      holoMap: q.holoMap,
      lowTip: q.lowTip,
      midTip: q.midTip,
      highTip: q.highTip,
    })),
  }

  const inlineScript = `(function () {
  var cfg = ${JSON.stringify(clientConfig)};
  var form = document.getElementById('h3-form');
  var progressText = document.getElementById('h3-progress-text');
  var progressFill = document.getElementById('h3-progress-fill');
  var errorEl = document.getElementById('h3-error');
  var resultBox = document.getElementById('h3-result');
  var radarSlot = document.getElementById('h3-radar-svg');
  var stageBadge = document.getElementById('h3-stage-badge');
  var stageTitle = document.getElementById('h3-stage-title');
  var stageDesc = document.getElementById('h3-stage-desc');
  var metricsBox = document.getElementById('h3-metrics');
  var promptArea = document.getElementById('h3-prompt');
  var copyBtn = document.getElementById('h3-copy-btn');
  var resetBtn = document.getElementById('h3-reset-btn');
  var shareBtn = document.getElementById('h3-share-btn');
  var shareModal = document.getElementById('h3-share-modal');
  var sharePreview = document.getElementById('h3-share-preview');
  var shareDownload = document.getElementById('h3-share-download');
  var shareClose = document.getElementById('h3-share-close');
  if (!form) return;

  var latestState = null;
  var totalQuestions = 12;

  function countAnswered() {
    return form.querySelectorAll('input[type="radio"]:checked').length;
  }

  function updateProgress() {
    var done = countAnswered();
    if (progressText) progressText.textContent = done + ' / ' + totalQuestions;
    if (progressFill) progressFill.style.width = Math.round((done / totalQuestions) * 100) + '%';
    if (done === totalQuestions && errorEl) errorEl.textContent = '';
  }

  form.addEventListener('change', updateProgress);

  function buildRadarSvg(scores) {
    var cx = 150, cy = 150, maxR = 104;
    var angles = [-Math.PI / 2, 0, Math.PI / 2, Math.PI];
    var keys = ['mind', 'body', 'vocation', 'spirit'];
    var labels = cfg.isEn
      ? ['Mind', 'Body', 'Vocation', 'Spirit']
      : ['心智 Mind', '身体 Body', '职业 Vocation', '精神 Spirit'];

    var svgNS = 'http://www.w3.org/2000/svg';
    var svg = document.createElementNS(svgNS, 'svg');
    svg.setAttribute('viewBox', '0 0 300 300');
    svg.setAttribute('role', 'img');
    svg.setAttribute('aria-label', cfg.isEn ? 'Human 3.0 Four Quadrants Radar Chart' : 'Human 3.0 四象限雷达图');

    [0.25, 0.5, 0.75, 1].forEach(function (ratio) {
      var pts = angles.map(function (a) {
        return (cx + Math.cos(a) * maxR * ratio).toFixed(1) + ',' + (cy + Math.sin(a) * maxR * ratio).toFixed(1);
      }).join(' ');
      var poly = document.createElementNS(svgNS, 'polygon');
      poly.setAttribute('points', pts);
      poly.setAttribute('fill', 'none');
      poly.setAttribute('stroke', '#dcd6cc');
      poly.setAttribute('stroke-width', '1');
      svg.appendChild(poly);
    });

    angles.forEach(function (a) {
      var line = document.createElementNS(svgNS, 'line');
      line.setAttribute('x1', cx);
      line.setAttribute('y1', cy);
      line.setAttribute('x2', (cx + Math.cos(a) * maxR).toFixed(1));
      line.setAttribute('y2', (cy + Math.sin(a) * maxR).toFixed(1));
      line.setAttribute('stroke', '#dcd6cc');
      line.setAttribute('stroke-width', '1');
      svg.appendChild(line);
    });

    var dataPts = keys.map(function (k, i) {
      var r = maxR * (scores[k] / 100);
      return (cx + Math.cos(angles[i]) * r).toFixed(1) + ',' + (cy + Math.sin(angles[i]) * r).toFixed(1);
    }).join(' ');

    var dataPoly = document.createElementNS(svgNS, 'polygon');
    dataPoly.setAttribute('points', dataPts);
    dataPoly.setAttribute('fill', 'rgba(158, 65, 38, 0.22)');
    dataPoly.setAttribute('stroke', '#9e4126');
    dataPoly.setAttribute('stroke-width', '2.5');
    svg.appendChild(dataPoly);

    keys.forEach(function (k, i) {
      var r = maxR * (scores[k] / 100);
      var dot = document.createElementNS(svgNS, 'circle');
      dot.setAttribute('cx', (cx + Math.cos(angles[i]) * r).toFixed(1));
      dot.setAttribute('cy', (cy + Math.sin(angles[i]) * r).toFixed(1));
      dot.setAttribute('r', '4.5');
      dot.setAttribute('fill', '#9e4126');
      svg.appendChild(dot);

      var lr = maxR + 24;
      var tx = cx + Math.cos(angles[i]) * lr;
      var ty = cy + Math.sin(angles[i]) * lr + 4;
      var txt = document.createElementNS(svgNS, 'text');
      txt.setAttribute('x', tx.toFixed(1));
      txt.setAttribute('y', ty.toFixed(1));
      txt.setAttribute('text-anchor', 'middle');
      txt.setAttribute('font-size', '12');
      txt.setAttribute('font-weight', '600');
      txt.setAttribute('fill', '#252923');
      txt.textContent = labels[i] + ' ' + scores[k];
      svg.appendChild(txt);
    });

    return svg;
  }

  function buildPrompt(scores, avg, minQ, maxQ, stage) {
    if (cfg.isEn) {
      return [
        'Act as my candid Human 3.0 Life OS coach. Here is my latest 4-quadrant self-audit (out of 100):',
        '- Mind (thoughts, reflection, clarity): ' + scores.mind + '/100',
        '- Body (sleep, energy, physical habits): ' + scores.body + '/100',
        '- Spirit (relationships, meaning, anti-vision): ' + scores.spirit + '/100',
        '- Vocation (deep focus, leverage, finances): ' + scores.vocation + '/100',
        'Overall average: ' + avg + '/100 (' + stage.badge + ').',
        'Strongest quadrant: ' + maxQ.short + ' (' + scores[maxQ.key] + '). Bottleneck quadrant: ' + minQ.short + ' (' + scores[minQ.key] + ').',
        '',
        'Please do three things:',
        '1. Ask me 3 sharp diagnostic questions about why my ' + minQ.short + ' quadrant is currently the bottleneck.',
        '2. Help me define a clear 1-sentence "Anti-Vision" (what I refuse to let my life look like in 3 years).',
        '3. Design ONE 2-minute daily logging habit and ONE 10-minute Sunday review ritual to lift ' + minQ.short + ' over the next 14 days without breaking my ' + maxQ.short + ' momentum.'
      ].join('\\n');
    }
    return [
      '请扮演我的 Human 3.0 人生操作系统复盘教练，语气坦诚、直接、不灌鸡汤。以下是我刚测完的四象限自测结果（满分 100）：',
      '- 心智（Mind · 认知、想法与复盘）：' + scores.mind + ' 分',
      '- 身体（Body · 睡眠、精力与习惯）：' + scores.body + ' 分',
      '- 精神（Spirit · 关系、意义与反愿景）：' + scores.spirit + ' 分',
      '- 职业与财务（Vocation · 专注、产出与现金流）：' + scores.vocation + ' 分',
      '综合均分：' + avg + ' 分（当前判定：' + stage.badge + '）。',
      '最强象限：' + maxQ.short + '（' + scores[maxQ.key] + ' 分）；当前核心短板：' + minQ.short + '（' + scores[minQ.key] + ' 分）。',
      '',
      '请你帮我做三件事：',
      '1. 先向我提 3 个尖锐但具体的问题，帮我挖出「' + minQ.short + '」象限分数偏低的真正卡点。',
      '2. 引导我写下一句清晰的「反愿景」（3 年后我绝对不想过上的生活状态）。',
      '3. 在不破坏我「' + maxQ.short + '」优势的前提下，只给我设计 1 个每天不到 2 分钟的日常记录动作 + 1 个每周末 10 分钟的复盘问题，让我先连续执行 14 天。'
    ].join('\\n');
  }

  form.addEventListener('submit', function (e) {
    e.preventDefault();
    var items = form.querySelectorAll('.quiz-item');
    var firstMissing = null;
    var raw = { mind: 0, body: 0, spirit: 0, vocation: 0 };

    items.forEach(function (item) {
      var checked = item.querySelector('input[type="radio"]:checked');
      if (!checked) {
        if (!firstMissing) firstMissing = item;
      } else {
        raw[checked.getAttribute('data-quadrant')] += Number(checked.value);
      }
    });

    if (firstMissing) {
      if (errorEl) errorEl.textContent = cfg.missingMsg;
      firstMissing.scrollIntoView({ behavior: 'smooth', block: 'center' });
      return;
    }

    if (errorEl) errorEl.textContent = '';

    var scores = {
      mind: Math.round((raw.mind / 15) * 100),
      body: Math.round((raw.body / 15) * 100),
      spirit: Math.round((raw.spirit / 15) * 100),
      vocation: Math.round((raw.vocation / 15) * 100),
    };
    var vals = [scores.mind, scores.body, scores.spirit, scores.vocation];
    var avg = Math.round((vals[0] + vals[1] + vals[2] + vals[3]) / 4);
    var spread = Math.max.apply(null, vals) - Math.min.apply(null, vals);

    var stage = avg < 52 ? cfg.stages.s1 : (avg >= 78 && spread <= 22 ? cfg.stages.s3 : cfg.stages.s2);

    var sorted = cfg.quadrants.slice().sort(function (a, b) { return scores[a.key] - scores[b.key]; });
    var minQ = sorted[0];
    var maxQ = sorted[sorted.length - 1];

    if (radarSlot) {
      radarSlot.textContent = '';
      radarSlot.appendChild(buildRadarSvg(scores));
    }
    if (stageBadge) stageBadge.textContent = stage.badge + ' · ' + avg + '/100';
    if (stageTitle) stageTitle.textContent = stage.title;
    if (stageDesc) stageDesc.textContent = stage.desc;

    if (metricsBox) {
      metricsBox.textContent = '';
      cfg.quadrants.forEach(function (q) {
        var s = scores[q.key];
        var tip = s < 55 ? q.lowTip : (s < 80 ? q.midTip : q.highTip);
        var card = document.createElement('div');
        card.className = 'metric-card';
        var top = document.createElement('div');
        top.className = 'metric-card-top';
        var h3 = document.createElement('h3');
        h3.textContent = q.short;
        var sc = document.createElement('span');
        sc.className = 'metric-score';
        sc.textContent = s + ' / 100';
        top.appendChild(h3);
        top.appendChild(sc);
        var p = document.createElement('p');
        p.textContent = tip;
        card.appendChild(top);
        card.appendChild(p);
        metricsBox.appendChild(card);
      });
    }

    if (promptArea) {
      promptArea.value = buildPrompt(scores, avg, minQ, maxQ, stage);
    }

    latestState = { scores: scores, avg: avg, minQ: minQ, maxQ: maxQ, stage: stage };

    if (resultBox) {
      resultBox.hidden = false;
      resultBox.scrollIntoView({ behavior: 'smooth', block: 'start' });
    }
  });

  function drawRoundRect(ctx, x, y, w, h, r) {
    ctx.beginPath();
    ctx.moveTo(x + r, y);
    ctx.arcTo(x + w, y, x + w, y + h, r);
    ctx.arcTo(x + w, y + h, x, y + h, r);
    ctx.arcTo(x, y + h, x, y, r);
    ctx.arcTo(x, y, x + w, y, r);
    ctx.closePath();
  }

  function wrapCanvasText(ctx, text, x, y, maxWidth, lineHeight, maxLines) {
    var lines = [];
    var words = cfg.isEn ? text.split(' ') : text.split('');
    var line = '';
    for (var i = 0; i < words.length; i++) {
      var test = line ? (cfg.isEn ? line + ' ' + words[i] : line + words[i]) : words[i];
      if (ctx.measureText(test).width > maxWidth && line) {
        lines.push(line);
        line = words[i];
      } else {
        line = test;
      }
    }
    if (line) lines.push(line);
    if (maxLines && lines.length > maxLines) {
      lines = lines.slice(0, maxLines);
      lines[maxLines - 1] = lines[maxLines - 1].slice(0, -1) + '…';
    }
    lines.forEach(function (l, idx) {
      ctx.fillText(l, x, y + idx * lineHeight);
    });
    return y + lines.length * lineHeight;
  }

  function renderShareCardDataUrl(state) {
    var W = 1080, H = 1440;
    var canvas = document.createElement('canvas');
    canvas.width = W;
    canvas.height = H;
    var ctx = canvas.getContext('2d');

    var serifFont = cfg.isEn
      ? 'Georgia, "Times New Roman", serif'
      : '"Songti SC", "STSong", "Noto Serif SC", Georgia, serif';
    var sansFont = cfg.isEn
      ? '-apple-system, BlinkMacSystemFont, "Helvetica Neue", sans-serif'
      : '"PingFang SC", "Noto Sans SC", -apple-system, sans-serif';

    // 纸底背景与顶部暖光晕
    ctx.fillStyle = '#faf6ee';
    ctx.fillRect(0, 0, W, H);

    var glow = ctx.createRadialGradient(W * 0.82, H * 0.12, 20, W * 0.82, H * 0.12, 560);
    glow.addColorStop(0, 'rgba(158, 65, 38, 0.11)');
    glow.addColorStop(1, 'rgba(158, 65, 38, 0)');
    ctx.fillStyle = glow;
    ctx.fillRect(0, 0, W, H);

    // 外框装帧
    drawRoundRect(ctx, 44, 44, W - 88, H - 88, 28);
    ctx.fillStyle = '#fffdf8';
    ctx.fill();
    ctx.lineWidth = 2;
    ctx.strokeStyle = '#dcd6cc';
    ctx.stroke();

    // 顶部眉标与日期
    var today = new Date();
    var dateStr = today.getFullYear() + '.' + String(today.getMonth() + 1).padStart(2, '0') + '.' + String(today.getDate()).padStart(2, '0');
    ctx.fillStyle = '#9e4126';
    ctx.font = '600 24px ' + sansFont;
    ctx.textAlign = 'left';
    ctx.fillText('HOLO · HUMAN 3.0 LIFE AUDIT', 92, 118);

    ctx.fillStyle = '#575c53';
    ctx.font = '500 24px ' + sansFont;
    ctx.textAlign = 'right';
    ctx.fillText(dateStr, W - 92, 118);

    ctx.beginPath();
    ctx.moveTo(92, 146);
    ctx.lineTo(W - 92, 146);
    ctx.strokeStyle = '#e6dfd3';
    ctx.lineWidth = 1.5;
    ctx.stroke();

    // 阶段徽章
    var badgeText = state.stage.badge + '  ·  ' + state.avg + ' / 100';
    ctx.font = '600 24px ' + sansFont;
    var badgeW = ctx.measureText(badgeText).width + 44;
    drawRoundRect(ctx, 92, 178, badgeW, 50, 25);
    ctx.fillStyle = 'rgba(158, 65, 38, 0.11)';
    ctx.fill();
    ctx.fillStyle = '#9e4126';
    ctx.textAlign = 'left';
    ctx.fillText(badgeText, 114, 211);

    // 标题
    ctx.fillStyle = '#252923';
    ctx.font = '600 44px ' + serifFont;
    wrapCanvasText(ctx, state.stage.title, 92, 290, W - 184, 58, 2);

    // 中央四象限雷达图
    var cx = W / 2, cy = 620, maxR = 200;
    var angles = [-Math.PI / 2, 0, Math.PI / 2, Math.PI];
    var keys = ['mind', 'body', 'vocation', 'spirit'];
    var labels = cfg.isEn
      ? ['Mind', 'Body', 'Vocation', 'Spirit']
      : ['心智 Mind', '身体 Body', '职业 Vocation', '精神 Spirit'];

    [0.25, 0.5, 0.75, 1].forEach(function (ratio) {
      ctx.beginPath();
      angles.forEach(function (a, i) {
        var px = cx + Math.cos(a) * maxR * ratio;
        var py = cy + Math.sin(a) * maxR * ratio;
        if (i === 0) ctx.moveTo(px, py);
        else ctx.lineTo(px, py);
      });
      ctx.closePath();
      ctx.strokeStyle = '#dcd6cc';
      ctx.lineWidth = 2;
      ctx.stroke();
    });

    angles.forEach(function (a) {
      ctx.beginPath();
      ctx.moveTo(cx, cy);
      ctx.lineTo(cx + Math.cos(a) * maxR, cy + Math.sin(a) * maxR);
      ctx.strokeStyle = '#dcd6cc';
      ctx.lineWidth = 2;
      ctx.stroke();
    });

    ctx.beginPath();
    keys.forEach(function (k, i) {
      var r = maxR * (state.scores[k] / 100);
      var px = cx + Math.cos(angles[i]) * r;
      var py = cy + Math.sin(angles[i]) * r;
      if (i === 0) ctx.moveTo(px, py);
      else ctx.lineTo(px, py);
    });
    ctx.closePath();
    ctx.fillStyle = 'rgba(158, 65, 38, 0.22)';
    ctx.fill();
    ctx.strokeStyle = '#9e4126';
    ctx.lineWidth = 4.5;
    ctx.stroke();

    keys.forEach(function (k, i) {
      var r = maxR * (state.scores[k] / 100);
      var px = cx + Math.cos(angles[i]) * r;
      var py = cy + Math.sin(angles[i]) * r;
      ctx.beginPath();
      ctx.arc(px, py, 8, 0, Math.PI * 2);
      ctx.fillStyle = '#9e4126';
      ctx.fill();

      var lr = maxR + 46;
      var lx = cx + Math.cos(angles[i]) * lr;
      var ly = cy + Math.sin(angles[i]) * lr + 8;
      ctx.fillStyle = '#252923';
      ctx.font = '600 26px ' + sansFont;
      ctx.textAlign = 'center';
      ctx.fillText(labels[i] + ' ' + state.scores[k], lx, ly);
    });

    // 2x2 四象限得分卡
    var cardW = 434, cardH = 128, gapX = 28, gapY = 22;
    var startX = 92, startY = 918;
    cfg.quadrants.forEach(function (q, idx) {
      var col = idx % 2;
      var row = Math.floor(idx / 2);
      var x = startX + col * (cardW + gapX);
      var y = startY + row * (cardH + gapY);
      var isMin = q.key === state.minQ.key;
      var isMax = q.key === state.maxQ.key;

      drawRoundRect(ctx, x, y, cardW, cardH, 18);
      ctx.fillStyle = isMin ? '#f8ede4' : '#faf6ee';
      ctx.fill();
      ctx.lineWidth = isMin ? 2 : 1.5;
      ctx.strokeStyle = isMin ? '#9e4126' : '#dcd6cc';
      ctx.stroke();

      ctx.textAlign = 'left';
      ctx.fillStyle = '#252923';
      ctx.font = '600 27px ' + sansFont;
      ctx.fillText(q.short, x + 26, y + 50);

      ctx.textAlign = 'right';
      ctx.fillStyle = '#9e4126';
      ctx.font = '700 34px ' + serifFont;
      ctx.fillText(state.scores[q.key] + ' / 100', x + cardW - 26, y + 52);

      ctx.textAlign = 'left';
      ctx.fillStyle = isMin ? '#9e4126' : '#575c53';
      ctx.font = '500 21px ' + sansFont;
      var tag = isMin
        ? (cfg.isEn ? 'Current Bottleneck · Focus here first' : '当前核心短板 · 建议优先补齐')
        : (isMax
            ? (cfg.isEn ? 'Strongest Quadrant · Keep momentum' : '当前最强优势 · 保持正向惯性')
            : (cfg.isEn ? 'Steady · Keep logging weekly' : '运行平稳 · 保持每周记录与复盘'));
      ctx.fillText(tag, x + 26, y + 96);
    });

    // 底部品牌落款
    ctx.beginPath();
    ctx.moveTo(92, 1236);
    ctx.lineTo(W - 92, 1236);
    ctx.strokeStyle = '#e6dfd3';
    ctx.lineWidth = 1.5;
    ctx.stroke();

    ctx.textAlign = 'left';
    ctx.fillStyle = '#252923';
    ctx.font = '600 30px ' + serifFont;
    ctx.fillText(cfg.isEn ? 'Holo · Your Personal Life Database' : 'Holo · 你的人生数据库', 92, 1296);

    ctx.fillStyle = '#575c53';
    ctx.font = '400 22px ' + sansFont;
    ctx.fillText(
      cfg.isEn
        ? 'Free 2-min audit: holoapp.cn/en/tools/human-3-assessment'
        : '免费 2 分钟自测：holoapp.cn/tools/human-3-assessment',
      92,
      1340
    );

    return canvas.toDataURL('image/png');
  }

  function closeShareModal() {
    if (shareModal) shareModal.hidden = true;
  }

  if (shareBtn) {
    shareBtn.addEventListener('click', function () {
      if (!latestState) return;
      var url = renderShareCardDataUrl(latestState);
      if (sharePreview) sharePreview.src = url;
      if (shareDownload) {
        shareDownload.href = url;
        shareDownload.download = cfg.isEn ? 'holo-human-3-audit.png' : 'holo-human3-四象限自测结果.png';
      }
      if (shareModal) shareModal.hidden = false;
    });
  }

  if (shareClose) shareClose.addEventListener('click', closeShareModal);
  if (shareModal) {
    shareModal.addEventListener('click', function (ev) {
      if (ev.target === shareModal) closeShareModal();
    });
    document.addEventListener('keydown', function (ev) {
      if (ev.key === 'Escape' && !shareModal.hidden) closeShareModal();
    });
  }

  if (copyBtn && promptArea) {
    copyBtn.addEventListener('click', function () {
      if (navigator.clipboard && navigator.clipboard.writeText) {
        navigator.clipboard.writeText(promptArea.value).then(function () {
          copyBtn.textContent = cfg.copiedLabel;
          setTimeout(function () { copyBtn.textContent = cfg.copyBtnLabel; }, 2200);
        });
      } else {
        promptArea.select();
        document.execCommand('copy');
        copyBtn.textContent = cfg.copiedLabel;
        setTimeout(function () { copyBtn.textContent = cfg.copyBtnLabel; }, 2200);
      }
    });
  }

  if (resetBtn) {
    resetBtn.addEventListener('click', function () {
      form.reset();
      updateProgress();
      if (resultBox) resultBox.hidden = true;
      if (errorEl) errorEl.textContent = '';
      form.scrollIntoView({ behavior: 'smooth', block: 'start' });
    });
  }
})();`

  const mappingRowsHtml = tool.mappingRows
    .map((row) => `<tr>${row.map((cell) => `<td>${esc(cell)}</td>`).join('')}</tr>`)
    .join('\n          ')

  const faqHtml = `<section class="article-wrap faq">
    <h2>${isEn ? 'Frequently Asked Questions' : '常见问题'}</h2>
    ${tool.faqs.map(({ q, a }) => `<h3>${esc(q)}</h3>\n    <p>${esc(a)}</p>`).join('\n    ')}
  </section>`

  return `<!DOCTYPE html>
<html lang="${tool.lang}">
${buildHead({
  lang: tool.lang,
  title: tool.title,
  description: tool.description,
  path: tool.path,
  ogType: 'website',
  ogTitle: tool.title,
  ogDescription: tool.description,
  alternates: tool.alternates,
  schemas,
})}
<body>
${buildHeader({ lang: tool.lang, currentPath: tool.path, langSwitch: tool.langSwitch })}

<main>
  ${breadcrumbHtml(crumbs)}

  <section class="wrap tool-head">
    <p class="kicker">${esc(tool.kicker)}</p>
    <h1>${tool.h1Html}</h1>
    <p>${esc(tool.lead)}</p>
  </section>

  <section class="wrap quiz-shell">
    <form class="quiz-card" id="h3-form" novalidate>
      <div class="quiz-progress-row">
        <span>${esc(tool.progressLabel)}</span>
        <strong id="h3-progress-text">0 / 12</strong>
      </div>
      <div class="quiz-progress-bar">
        <div class="quiz-progress-fill" id="h3-progress-fill"></div>
      </div>
      <div class="quiz-scale-legend">${esc(tool.scaleLegend)}</div>

      ${questionsHtml}

      <div class="quiz-actions">
        <button class="store-link store-link--big quiz-submit" type="submit">${esc(tool.submitLabel)}</button>
        <button class="quiz-reset" type="button" id="h3-reset-btn">${esc(tool.resetLabel)}</button>
        <span class="quiz-error" id="h3-error" role="alert"></span>
      </div>
    </form>

    <div class="quiz-result" id="h3-result" hidden>
      <div class="result-top">
        <div class="radar-box" id="h3-radar-svg"></div>
        <div class="result-summary">
          <span class="result-stage-badge" id="h3-stage-badge"></span>
          <h2 id="h3-stage-title"></h2>
          <p id="h3-stage-desc"></p>
          <div class="result-actions">
            <button class="share-card-btn" type="button" id="h3-share-btn">${esc(tool.shareBtnLabel)}</button>
            <a class="share-card-secondary" href="${storeHref}" data-hit="download">${isEn ? 'Try Holo on App Store' : '在 App Store 体验 Holo'}</a>
          </div>
        </div>
      </div>

      <div class="result-metrics" id="h3-metrics"></div>

      <div class="prompt-box">
        <div class="prompt-box-head">
          <h3>${esc(tool.promptHeading)}</h3>
          <button class="prompt-copy-btn" type="button" id="h3-copy-btn">${esc(tool.copyBtnLabel)}</button>
        </div>
        <p style="font-size:13.5px;color:var(--muted);margin-bottom:10px;">${esc(tool.promptHint)}</p>
        <textarea id="h3-prompt" readonly aria-label="${esc(tool.promptHeading)}"></textarea>
      </div>
    </div>

    <div class="share-modal-backdrop" id="h3-share-modal" role="dialog" aria-modal="true" aria-labelledby="h3-share-title" hidden>
      <div class="share-modal">
        <div class="share-modal-head">
          <h3 id="h3-share-title">${esc(tool.shareModalTitle)}</h3>
          <button class="share-modal-close" type="button" id="h3-share-close">${esc(tool.shareCloseLabel)}</button>
        </div>
        <img class="share-modal-preview" id="h3-share-preview" alt="${esc(tool.shareModalTitle)}">
        <p class="share-modal-hint">${esc(tool.shareModalHint)}</p>
        <div class="share-modal-actions">
          <a class="share-card-btn" id="h3-share-download" download="holo-human-3-audit.png">${esc(tool.shareDownloadLabel)}</a>
        </div>
      </div>
    </div>
  </section>

  <section class="article-wrap article-body">
    <h2>${esc(tool.mappingHeading)}</h2>
    <p>${esc(tool.mappingLead)}</p>
    <div class="table-scroll">
      <table class="compare-table">
        <thead><tr>${tool.mappingHeaders.map((h) => `<th>${esc(h)}</th>`).join('')}</tr></thead>
        <tbody>
          ${mappingRowsHtml}
        </tbody>
      </table>
    </div>
  </section>

  ${faqHtml}

  ${renderRelatedCards(
    tool.related,
    isEn ? 'Continue Exploring' : '继续阅读',
    isEn ? 'Read more →' : '阅读指南 →',
  )}

  <section class="cta-band">
    <h2>${esc(tool.ctaHeading)}</h2>
    <a class="store-link store-link--big" href="${storeHref}" data-hit="download">${isEn ? 'Download Holo Free on the App Store' : '在 App Store 免费下载 Holo'}</a>
    <p>${isEn ? 'For iPhone, iPad, and Mac · Syncs privately via your iCloud' : '适用于 iPhone、iPad 和 Mac · 记录通过你的 iCloud 私有同步'}</p>
  </section>
</main>

${buildFooter({ lang: tool.lang })}
<script>${inlineScript}</script>
<script src="/media/site.js" defer></script>
</body>
</html>
`
}
