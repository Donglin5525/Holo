// 新增高转化 SEO 指南：Human 3.0 人生操作系统落地（中英）+ Notion / Apple 手记 / 多 App 替代对比（中英）。

export const zhLifeOsGuides = [
  {
    lang: 'zh-CN',
    path: '/guides/human-3-life-os-iphone',
    shortTitle: 'Human 3.0 人生操作系统落地',
    tag: '方法论落地 · 人生系统',
    title: 'Human 3.0 人生操作系统怎么落地？在 iPhone 上打通心智、身体、精神与职业 - Holo',
    description:
      '拆解 Dan Koe 的 Human 3.0 四象限模型（Mind/Body/Spirit/Vocation）与三级意识演进，避开只搭复杂模板却坚持不了的“虚假成长”，用每天 3 分钟 iPhone 日常记录与每周 AI 复盘真正落地。',
    h1: 'Human 3.0 人生操作系统怎么落地？在 iPhone 上打通心智、身体、精神与职业',
    lead: '很多人看完 Human 3.0 热血沸腾，买了 Notion 模板或收藏了一堆提示词，两周后却因为记录太麻烦而彻底弃坑。这套体系真正的门槛不在理解理论，而在能不能在手机上用极低摩擦每天跑起来。',
    readTime: '6 分钟',
    tldr: 'Human 3.0 把人生分为心智（Mind）、身体（Body）、精神（Spirit）和职业（Vocation）四个相互影响的象限。想要真正从 1.0/2.0 跃迁到 3.0，关键不是搭建花哨的仪表盘，而是把四象限放进同一个手机端日常记录入口，每天花 3 分钟留下真实数据，每周末用 AI 做一次跨象限审计。',
    langSwitch: { label: 'EN', href: '/en/guides/human-3-life-os-iphone', lang: 'en' },
    alternates: [
      { lang: 'zh-CN', href: '/guides/human-3-life-os-iphone' },
      { lang: 'en', href: '/en/guides/human-3-life-os-iphone' },
      { lang: 'x-default', href: '/guides/human-3-life-os-iphone' },
    ],
    howToSteps: [
      {
        name: '先做一次四象限现状审计',
        text: '分别评估自己当前在心智、身体、精神和职业四个象限的真实状态，找出拖累全局的最低分短板。',
      },
      {
        name: '写下一句清晰的「反愿景」',
        text: '明确 3 年后你绝对不想过上的生活状态，作为每天筛选任务与消费的清醒锚点。',
      },
      {
        name: '为四个象限绑定每天 3 分钟的手机记录动作',
        text: '在 Holo 里用随手记想法承接心智、Apple 健康与习惯打卡承接身体、记忆长廊与纪念日承接精神、截图记账与四象限待办承接职业与财务。',
      },
      {
        name: '每周末跑一次 10 分钟 AI 跨象限复盘',
        text: '基于过去 7 天的真实记录，用 HoloAI 检视睡眠、支出、专注与情绪之间的隐藏因果，只挑 1 个小动作在下周微调。',
      },
    ],
    blocks: [
      { type: 'h2', text: '为什么大家都在聊 Human 3.0？它解决什么真问题？' },
      {
        type: 'p',
        html: '海外创作者 Dan Koe 提出的 <strong>Human 3.0（人类 3.0）</strong>，本质上是对抗“偏科式内卷”的一套人生操作系统框架。传统成长方式把人切成了碎片：健身软件只管体脂、记账软件只管省钱、待办软件只管加班——结果很多人陷入了典型的 2.0 陷阱：工作和收入冲上去了，睡眠和情绪却彻底透支。',
      },
      {
        type: 'p',
        html: 'Human 3.0 借鉴了全谱整合模型，把人生拆成 4 个互相关联、彼此解锁的象限：<strong>Mind（心智）</strong>、<strong>Body（身体）</strong>、<strong>Spirit（精神）</strong>、<strong>Vocation（职业与财务）</strong>。当某一个象限严重失衡时，其他三个象限的天花板也会被锁死。',
      },
      {
        type: 'toolBanner',
        tag: '2 分钟免费自测 · 免登录',
        title: '先测测你现在的 Human 3.0 四象限雷达图',
        desc: '12 道具体生活行为题，即时生成心智/身体/精神/职业得分雷达图，并附一份可直接粘贴给 AI 的专属复盘提示词。',
        href: '/tools/human-3-assessment',
        ctaLabel: '立即免费自测 →',
      },
      { type: 'h2', text: '为什么大多数人学完理论后，会陷入“虚假成长”？' },
      {
        type: 'p',
        html: 'Human 3.0 里有一个很扎心的提醒：<strong>疯狂看视频、收藏长文、在电脑上花整个周末搭一套豪华 Notion 仪表盘，往往只是大脑制造的“我在变好”的幻觉。</strong>真正落地失败通常只有两个原因：',
      },
      {
        type: 'ul',
        items: [
          '<strong>手机端记录阻力太大</strong>：现实生活发生在通勤路上、付完款的 3 秒里、睡前躺下的瞬间。如果在手机上打开一个数据库要等 5 秒、填 8 个字段，第三天你就会放弃。',
          '<strong>数据分散在 5 个孤立 App 里</strong>：账单在记账 App、睡眠在健康 App、待办在清单 App、想法在备忘录——到周末想做一次 Human 3.0 复盘时，根本拼不齐上下文，最后又变成凭感觉写日记。',
        ],
      },
      { type: 'h2', text: '把 Human 3.0 四个象限，直接映射成 iPhone 每日 3 分钟闭环' },
      {
        type: 'p',
        html: '一套能跑满一年的系统必须足够轻。在 <a href="/all-in-one-planner">Holo 人生数据库</a> 里，四个象限天然落在同一个私有 iCloud 数据库中，不需要你自己建表维护：',
      },
      {
        type: 'table',
        headers: ['Human 3.0 象限', '核心关注点', '在 Holo 里的每天极简动作', '每周复盘看什么'],
        rows: [
          [
            '<strong>Mind（心智）</strong>',
            '思想、情绪、认知偏见与觉察',
            '灵感或情绪冒头时，30 秒随手记文字或口述语音转双稿笔记',
            '翻看本周想法轨迹，识别反复消耗你的思维卡点',
          ],
          [
            '<strong>Body（身体）</strong>',
            '睡眠、精力、运动与坏习惯',
            '授权只读 Apple 健康趋势；每天点一下 1–3 个核心习惯或坏习惯打卡',
            '对照睡眠时长与白天完成度，找出精力滑坡的诱因',
          ],
          [
            '<strong>Spirit（精神）</strong>',
            '重要关系、生活意义、反愿景',
            '留下一张当天照片或一句话进记忆长廊；用纪念日年轮锚定重要的人',
            '检查这周除了工作，是否留出了真正感到充实的生活瞬间',
          ],
          [
            '<strong>Vocation（职业与财务）</strong>',
            '价值创造、深度专注与现金流',
            '敲两下背面截图记账；早上用四象限排 1 件核心事，开灵动岛专注计时',
            '核对真实月度现金流与高价值深度专注小时数',
          ],
        ],
      },
      { type: 'h2', text: '用 AI 做每周 10 分钟「人生审计」：不靠意志力硬撑' },
      {
        type: 'p',
        html: 'Dan Koe 强调在 AI 时代，要把大模型当成冷酷而客观的“人生教练”。但通用聊天工具最大的问题是<strong>它不掌握你的日常事实</strong>，你每次都得手动整理一大段背景贴过去。',
      },
      {
        type: 'p',
        html: '当四象限记录都在 Holo 里持续沉淀后，你可以每周末打开 <a href="/holo-ai">HoloAI</a>，直接基于你过去 7 天到 30 天的真实账单、习惯、想法与睡眠趋势做交叉复盘：比如“我这周哪类消费明显失控、是不是和连续熬夜有关？”或者“我的深度专注时间到底花在重要不紧急的事上，还是全被杂事吃掉了？”。',
      },
      {
        type: 'callout',
        title: '实操建议：先从最低分的那一个象限启动',
        html: '不要在第一天就同时开启记账、5 个习惯、四象限和每日长文。先用上面的<a href="/tools/human-3-assessment">四象限自测</a>找出你分数最低的一环，只为它挑 1 个每天不超过 2 分钟的记录习惯，跑顺两周后再自然加上第二个模块。',
      },
      { type: 'h2', text: '从 Level 1.0 到 Level 3.0：看清自己的长期轨迹' },
      {
        type: 'p',
        html: 'Human 3.0 把成长分为 <strong>1.0 顺从自动驾驶</strong>、<strong>2.0 个人突破但易偏科</strong> 和 <strong>3.0 跨维度系统整合</strong>。真正让人从 2.0 迈向 3.0 的，不是多看几本书，而是当你翻开 <a href="/memory-gallery">记忆长廊与人生年鉴</a> 时，能清晰看见自己过去半年在哪里失衡、又是怎么通过微调日常习惯重新拉回正轨的。',
      },
    ],
    faqs: [
      {
        q: '没有看过 Dan Koe 的原版长文，也能用这套四象限方法吗？',
        a: '完全可以。Human 3.0 的核心其实非常朴素：别只顾着赚钱或加班而把身体、关系和情绪搞垮。先做一次 2 分钟四象限自测，就能立刻知道自己当下最该补哪条腿。',
      },
      {
        q: '为什么不直接用 Notion 套 Human 3.0 模板？',
        a: '如果你习惯每天在电脑前花时间维护表格，Notion 很灵活；但如果你更需要在手机上几秒钟记一笔账、看 Apple 健康趋势、用灵动岛计时并确保数据只存在自己 iCloud 里，原生一体化 App 更容易长期坚持。可以看这篇详细的 Notion 对比指南。',
      },
      {
        q: '开启 AI 复盘会不会泄露我的私密日记和账单？',
        a: 'Holo 默认本地优先并通过你自己的 Apple iCloud 私有同步。HoloAI 是独立可选项，必须由你明确授权才启用，且随时可以关闭，关闭后全部日常记录与回看功能照常可用。',
      },
    ],
    related: [
      {
        tag: '免费工具',
        title: 'Human 3.0 四象限人生状态自测（含 AI 提示词）',
        desc: '2 分钟画出你的四象限雷达图，找出当前最大短板。',
        href: '/tools/human-3-assessment',
        moreLabel: '开始免费自测 →',
      },
      {
        tag: '方案对比',
        title: '用 Notion 搭人生管理系统太重怎么办？',
        desc: '从记录速度、离线体验与维护成本，对比 Notion 模板与原生 App。',
        href: '/guides/notion-life-os-alternative-iphone',
      },
      {
        tag: '功能介绍',
        title: 'HoloAI · 基于真实记录的私人复盘助理',
        desc: '了解 AI 如何跨模块串联账单、习惯、想法与睡眠趋势。',
        href: '/holo-ai',
        moreLabel: '查看功能 →',
      },
      {
        tag: '实操教程',
        title: 'iPhone 四象限时间管理怎么排？',
        desc: '用重要/紧急矩阵守住 Vocation 象限里的真正高价值产出。',
        href: '/guides/iphone-eisenhower-matrix-tasks',
      },
    ],
    ctaHeading: '把 Human 3.0 变成每天 3 分钟跑得起来的日常系统',
  },
  {
    lang: 'zh-CN',
    path: '/guides/notion-life-os-alternative-iphone',
    shortTitle: 'Notion 人生系统替代对比',
    tag: '选型对比 · Notion 替代',
    title: '用 Notion 搭人生管理系统太重怎么办？iPhone 原生一体化替代方案对比 - Holo',
    description:
      '很多人在 Notion 上搭了豪华的 Life OS 人生管理系统，最后却因为手机端打开慢、记账打卡太繁琐而沦为“装修工程”。本文客观对比 Notion 与 Holo 在 iPhone 日常记录上的真实差异。',
    h1: '用 Notion 搭人生管理系统太重怎么办？iPhone 原生一体化替代方案对比',
    lead: 'Notion 是极强的文档与知识库工具，但当你试图用它做每天的个人记账、习惯打卡、番茄钟和随手日记时，手机端的高摩擦往往会在两周内消耗光你的热情。',
    readTime: '5 分钟',
    tldr: '如果你需要写长文档、搭团队 Wiki 或复杂项目看板，Notion 依然是首选；但如果你要的是每天在 iPhone 上 3 秒记账、顺手打卡、联动 Apple 健康、离线可用且数据存在自己 iCloud 里的个人生活记录系统，像 Holo 这样的原生一体化 App 维护成本低得多。',
    langSwitch: { label: 'EN', href: '/en/guides/notion-life-os-alternative-iphone', lang: 'en' },
    alternates: [
      { lang: 'zh-CN', href: '/guides/notion-life-os-alternative-iphone' },
      { lang: 'en', href: '/en/guides/notion-life-os-alternative-iphone' },
      { lang: 'x-default', href: '/guides/notion-life-os-alternative-iphone' },
    ],
    blocks: [
      { type: 'h2', text: '为什么 Notion Life OS 经常止步于“装修完成那天”？' },
      {
        type: 'p',
        html: '在 B 站和小红书上，各种“Life OS 人生操作系统”“第二大脑” Notion 模板看起来极其优雅。但真正拿来记录日常生活一周后，iPhone 用户通常会撞上四个绕不开的墙：',
      },
      {
        type: 'ul',
        items: [
          '<strong>手机端启动与录入偏慢</strong>：结完账站在收银台前，点开 Notion、等页面加载、切到账本数据库、新建一行、手填金额和分类——一套流程下来，你很快就懒得记了。',
          '<strong>缺少 iOS 原生系统级能力</strong>：无法直接读取 Apple 健康睡眠与运动数据、没有锁屏和灵动岛实时专注计时，也很难把多笔外卖截图自动识别合并与匹配退款。',
          '<strong>弱网/离线体验不稳定</strong>：在地铁、飞机或信号差的地下车库，想随手记一个念头或查一笔旧账容易卡住。',
          '<strong>越改越重，沦为“整理工具本身”</strong>：花了大量时间调公式、修关联视图，真正用在生活复盘上的时间反而变少。',
        ],
      },
      { type: 'h2', text: 'Notion Life OS vs Holo 原生一体化：核心维度客观对比' },
      {
        type: 'table',
        headers: ['对比维度', 'Notion 自建 Life OS', 'Holo（iPhone / iPad / Mac 原生）'],
        rows: [
          ['<strong>核心定位</strong>', '高自由度文档、团队 Wiki 与自定义数据库', '开箱即用的个人生活记录与人生数据库'],
          ['<strong>手机端记一笔速度</strong>', '需加载页面并填写多个属性（通常 15–30 秒）', '打开即弹数字键盘，或敲两下背面 AI 截图识账（3–5 秒）'],
          ['<strong>离线与数据归属</strong>', '强依赖云端网络，数据存于第三方服务器', '本地优先离线可用，通过你自己的 Apple iCloud 私有同步'],
          ['<strong>iOS 原生深度能力</strong>', '不支持 Apple 健康读取与灵动岛实时倒计时', '支持只读 Apple 健康、锁屏/灵动岛专注、桌面小组件与快捷指令'],
          ['<strong>历史账单迁移</strong>', '需手动清洗 CSV 字段再导入映射', '内置微信、支付宝与 CSV/Excel 智能导入，自动识别退款'],
          ['<strong>后期维护成本</strong>', '高（需自己修公式、调移动端排版）', '极低（结构与复盘视图已做好，专注记录本身）'],
        ],
      },
      { type: 'h2', text: '坦诚的选型建议：你该留在 Notion 还是切换到 Holo？' },
      {
        type: 'p',
        html: '工具没有绝对好坏，关键是分清<strong>“生产资料（工作/知识库）”</strong>和<strong>“生活数据（日常流水/状态）”</strong>：',
      },
      {
        type: 'ul',
        items: [
          '<strong>继续用 Notion 的场景</strong>：多人协作文档、深度读书笔记与长文写作、高度定制的研发/内容排期看板。',
          '<strong>更适合切到 Holo 的场景</strong>：每天高频发生的个人生活记录——消费记账、项目预算、每日待办与四象限、习惯打卡、番茄钟专注、随手想法以及 Apple 健康趋势回看。',
          '<strong>很多人的最佳实践</strong>：工作知识库继续留在 Notion，个人生活流水全部交给 Holo。分工明确后，两边都轻快了很多。',
        ],
      },
      {
        type: 'callout',
        title: '从 Notion 迁移过来需要重头再来吗？',
        html: '不用。你在 Notion 里记过的历史账单只要导出为 CSV，可以直接通过 Holo 的<a href="/guides/import-wechat-alipay-csv-bills">账单导入功能</a>一次性带入；其余习惯与待办直接从今天轻装开始，5 分钟就能跑起来。',
      },
    ],
    faqs: [
      {
        q: 'Holo 有 Mac 和 iPad 版吗？还是只能在手机上用？',
        a: '支持 iPhone、iPad 和 Mac 三端原生运行，数据通过你自己的 Apple iCloud 自动同步，平时在手机随手记，周末也可以在 Mac 或 iPad 大屏上翻看复盘。',
      },
      {
        q: '我习惯在 Notion 里用 Human 3.0 模板复盘，Holo 能承接吗？',
        a: '完全可以。Holo 的五个模块天然对应 Human 3.0 的心智、身体、精神与职业四个象限，而且省去了手动汇总填表的时间，可以直接参考我们的 Human 3.0 落地指南。',
      },
      {
        q: 'Holo 的数据以后能导出吗？会不会被锁死？',
        a: '不会锁死。Holo 支持完整的个人数据导出，也支持随时在 App 内清除本地与 iCloud 数据。',
      },
    ],
    related: [
      {
        tag: '方法论落地',
        title: 'Human 3.0 人生操作系统怎么在 iPhone 上落地？',
        desc: '不用折腾复杂模板，用每天 3 分钟日常记录跑通四象限。',
        href: '/guides/human-3-life-os-iphone',
      },
      {
        tag: '方案对比',
        title: '记账、待办、习惯总切 5 个 App？一体化方案对比',
        desc: '对比多 App 拼装与原生一体化在成本与体验上的区别。',
        href: '/guides/iphone-all-in-one-life-app-comparison',
      },
      {
        tag: '功能介绍',
        title: '一个 App 管好生活的五件事',
        desc: '全面了解 Holo 的记账、待办、习惯、想法与健康模块。',
        href: '/all-in-one-planner',
        moreLabel: '查看功能 →',
      },
      {
        tag: '数据迁移',
        title: '导入微信、支付宝与 CSV 账单完整指南',
        desc: '把过往记账数据平滑迁入 Holo。',
        href: '/guides/import-wechat-alipay-csv-bills',
      },
    ],
    ctaHeading: '把“装修模板”的时间，还给真正的生活记录',
  },
  {
    lang: 'zh-CN',
    path: '/guides/apple-journal-alternative-life-database',
    shortTitle: 'Apple 手记升级替代对比',
    tag: '选型对比 · 日记与复盘',
    title: 'Apple 手记（日记）不够用怎么办？把想法、账单、习惯和健康放进同一条时间线 - Holo',
    description:
      'iPhone 自带的 Apple 手记适合偶尔写情绪日记，但缺少消费账单、任务待办、习惯打卡与跨维度 AI 复盘。本文对比 Apple 手记与 Holo 记忆长廊，帮你找到更完整的个人人生数据库。',
    h1: 'Apple 手记（日记）不够用怎么办？把想法、账单、习惯和健康放进同一条时间线',
    lead: 'iOS 自带的 Apple 手记免费、干净、隐私好，很多人的第一篇电子日记就是从它开始的。但坚持几个月后，不少人会发现：只写几句心情，回看时还是想不起那一天到底忙了什么、花了什么钱、状态为什么起伏。',
    readTime: '5 分钟',
    tldr: 'Apple 手记擅长“写下一段带照片的纯日记”，而 Holo 记忆长廊在此基础上把你同一天的账单、完成任务、习惯打卡、专注时长、想法和 Apple 健康趋势自然拼在同一条时间线上——同样走私有 iCloud，同样干净无广告，但回看和复盘的信息密度高出一个量级。',
    langSwitch: { label: 'EN', href: '/en/guides/day-one-things-ynab-all-in-one-alternative', lang: 'en' },
    blocks: [
      { type: 'h2', text: '用了一段时间 Apple 手记，常见会遇到哪三个瓶颈？' },
      {
        type: 'ul',
        items: [
          '<strong>只有文字与照片，缺少生活上下文</strong>：三个月后翻到某天写着“今天很累很焦虑”，却看不到那天其实连续熬夜三天、排了 8 个待办，还冲动消费了一大笔。',
          '<strong>容易断更，空白日子一片苍白</strong>：不是每天都有心情写一段话。只要连续忙一周没写手记，那一周在日记里就彻底消失了。',
          '<strong>只适合“翻看”，很难做结构化复盘</strong>：无法按周或按月把支出、习惯坚持率、睡眠波动与情绪想法放在一起找规律。',
        ],
      },
      { type: 'h2', text: 'Apple 手记 vs Holo 记忆长廊：差异一眼看清' },
      {
        type: 'table',
        headers: ['对比项', 'Apple 手记（iOS 自带）', 'Holo（想法 + 记忆长廊）'],
        rows: [
          ['<strong>记录内容</strong>', '文字、照片、录音、定位等纯日记片段', '想法图文/语音 + 账单 + 待办 + 习惯 + 专注 + Apple 健康'],
          ['<strong>没空写日记的日子</strong>', '时间线留白', '只要记过账、打过卡或做过任务，这一天依然完整留档'],
          ['<strong>跨端体验</strong>', '以 iPhone 为主，多端编辑能力受限', 'iPhone / iPad / Mac 原生同步，支持纸面质感分享卡'],
          ['<strong>年度与周度复盘</strong>', '基础统计与回忆建议', '每周回顾、人生年鉴（一年一面）、纪念日年轮与 HoloAI 洞察'],
          ['<strong>隐私与同步</strong>', 'Apple iCloud 私有同步', '同样采用你自己的 Apple iCloud 私有同步，无广告追踪'],
        ],
      },
      { type: 'h2', text: '为什么“生活流水 + 想法”合在一起，记忆才真正立体？' },
      {
        type: 'p',
        html: '真正让人产生共鸣的回忆，往往藏在细节里：去年秋天某天你在哪家店喝了咖啡（账单）、那天读完了哪本书（习惯累计）、临睡前随手记下的一句感悟（想法）、以及那周的睡眠曲线（Apple 健康）。',
      },
      {
        type: 'p',
        html: '在 <a href="/memory-gallery">Holo 记忆长廊</a> 里，你不需要每天强迫自己写 500 字日记。平时该记账记账、该打卡打卡、有灵感随手语音口述一条想法，系统会自动把这一天的所有碎片按时间拼成完整的一页。',
      },
      {
        type: 'callout',
        title: '同样尊重你的隐私边界',
        html: '很多用户选择 Apple 手记，是因为放心 Apple iCloud 的私密性。Holo 同样采用本地优先 + 你自己的 Apple iCloud 私有数据库同步，不把你的日记与账单锁在第三方账号里，AI 功能也完全由你按需开关。',
      },
    ],
    faqs: [
      {
        q: '在 Holo 里只记想法和日记，不用记账和待办可以吗？',
        a: '可以。五个模块互不强绑定，你可以只把 Holo 当成带时间线、人生年鉴和语音整理能力的极简日记本，以后有需要再随时启用记账或习惯。',
      },
      {
        q: '支持语音口述记录想法吗？',
        a: '支持。走路或睡前直接口述，Holo 可以保留你的原始口述文本，并整理出一份顺畅易读的整理稿供双稿对照。',
      },
      {
        q: '记下来的内容会同步到 Mac 上看吗？',
        a: '会的。在 iPhone、iPad 和 Mac 上登录同一个 Apple ID，通过你的 iCloud 私有库自动同步。',
      },
    ],
    related: [
      {
        tag: '功能介绍',
        title: '记忆长廊：哪一天都能翻回去',
        desc: '了解时间线、日历、每周回顾与人生年鉴的完整体验。',
        href: '/memory-gallery',
        moreLabel: '查看功能 →',
      },
      {
        tag: 'AI 复盘',
        title: 'HoloAI · 只基于你真实记录的私人助理',
        desc: '看看 AI 如何从你的日常碎片里发现有对照的真实变化。',
        href: '/holo-ai',
        moreLabel: '了解 HoloAI →',
      },
      {
        tag: '方法论落地',
        title: 'Human 3.0 人生操作系统怎么在 iPhone 上落地？',
        desc: '把日记升级为涵盖心智、身体、精神与职业的全维度系统。',
        href: '/guides/human-3-life-os-iphone',
      },
    ],
    ctaHeading: '把每一天的碎片，沉淀成能随时翻回的人生年鉴',
  },
]

export const enLifeOsGuides = [
  {
    lang: 'en',
    path: '/en/guides/human-3-life-os-iphone',
    shortTitle: 'Human 3.0 Life OS on iPhone',
    tag: 'Playbook · Life OS',
    title: 'How to Build a Human 3.0 Life OS on iPhone: Mind, Body, Spirit & Vocation - Holo',
    description:
      'Turn Dan Koe’s Human 3.0 four-quadrant framework (Mind, Body, Spirit, Vocation) into a 3-minute daily iPhone workflow and grounded weekly AI life audit—without maintaining bloated Notion templates.',
    h1: 'How to Build a Human 3.0 Life OS on iPhone: Mind, Body, Spirit & Vocation',
    lead: 'Most people love the Human 3.0 framework, download a massive dashboard template, and quietly abandon it two weeks later. The bottleneck is rarely understanding the theory—it is mobile capture friction.',
    readTime: '6 min',
    tldr: 'Human 3.0 organizes holistic growth into four interdependent quadrants: Mind, Body, Spirit, and Vocation. Instead of building a fragile desktop dashboard, map all four quadrants into one fast native iPhone database, log real behavior in 3 minutes a day, and run a 10-minute AI audit every Sunday.',
    langSwitch: { label: '中文', href: '/guides/human-3-life-os-iphone', lang: 'zh-CN' },
    alternates: [
      { lang: 'en', href: '/en/guides/human-3-life-os-iphone' },
      { lang: 'zh-CN', href: '/guides/human-3-life-os-iphone' },
      { lang: 'x-default', href: '/guides/human-3-life-os-iphone' },
    ],
    howToSteps: [
      {
        name: 'Audit your four quadrants honestly',
        text: 'Score Mind, Body, Spirit, and Vocation to find which single quadrant is bottlenecking the rest of your life.',
      },
      {
        name: 'Define your one-sentence Anti-Vision',
        text: 'Write down the exact life you refuse to drift into three years from now so daily choices have a clear filter.',
      },
      {
        name: 'Attach a 3-minute daily mobile loop',
        text: 'Use one private iPhone database (Holo) to capture thoughts, Apple Health & habits, memories, receipts, and deep focus hours.',
      },
      {
        name: 'Run a grounded Sunday AI review',
        text: 'Let AI examine your actual 7-day logs across quadrants and propose one concrete adjustment for next week.',
      },
    ],
    blocks: [
      { type: 'h2', text: 'Why Human 3.0 resonates—and why single-domain apps fall short' },
      {
        type: 'p',
        html: 'Popularized by Dan Koe, <strong>Human 3.0</strong> is a holistic life operating system built to cure single-domain burnout. Traditional self-improvement splits your life into disconnected silos: a budget app for money, a fitness app for workouts, a task app for work. You end up hitting career goals (Level 2.0) while silently wrecking your sleep, clarity, or relationships.',
      },
      {
        type: 'p',
        html: 'Human 3.0 maps your whole life across four interconnected quadrants—<strong>Mind</strong> (thoughts & metacognition), <strong>Body</strong> (sleep, energy & habits), <strong>Spirit</strong> (relationships, presence & meaning), and <strong>Vocation</strong> (deep work, leverage & finances). Because they cascade into each other, lifting your lowest quadrant unlocks the entire system.',
      },
      {
        type: 'toolBanner',
        tag: 'Free 2-Minute Self-Audit · No Login',
        title: 'Map Your Human 3.0 Four Quadrants Radar Chart',
        desc: 'Answer 12 concrete behavioral questions in your browser to see your real bottleneck and copy a tailored AI life-audit prompt.',
        href: '/en/tools/human-3-assessment',
        ctaLabel: 'Take Free Audit →',
      },
      { type: 'h2', text: 'The hidden trap: "false transformation" through dashboard building' },
      {
        type: 'p',
        html: 'Spending a weekend designing an aesthetic Life OS dashboard feels productive, but real life happens at coffee shops, on commutes, and right before bed. When logging takes 20 seconds and five taps on a phone—or lives across five separate apps—consistency dies quickly.',
      },
      { type: 'h2', text: 'Mapping all four quadrants into one 3-minute iPhone workflow' },
      {
        type: 'p',
        html: 'In <a href="/en/all-in-one-ios-planner">Holo</a>, all four Human 3.0 quadrants already live inside one calm, private iCloud database on iPhone, iPad, and Mac—zero templates to maintain:',
      },
      {
        type: 'table',
        headers: ['Quadrant', 'Core Focus', 'Daily 3-Minute Action in Holo', 'Sunday Review Signal'],
        rows: [
          ['<strong>Mind</strong>', 'Thoughts, beliefs & clarity', 'Capture quick text or voice-to-dual-draft notes as ideas arise', 'Spot recurring mental loops in your weekly timeline'],
          ['<strong>Body</strong>', 'Sleep, energy & execution', 'Read-only Apple Health trends + 1–3 core habit & bad-habit check-ins', 'See how sleep shifts directly impact next-day focus'],
          ['<strong>Spirit</strong>', 'Relationships & meaning', 'Save one daily moment in Memory Gallery + track Anniversary Rings', 'Protect meaningful life milestones from urgent busywork'],
          ['<strong>Vocation</strong>', 'Leverage, focus & finances', 'Snap receipts with AI + pick 1 Eisenhower priority + Dynamic Island Pomodoro', 'Verify real cash flow and measurable deep-work hours'],
        ],
      },
      { type: 'h2', text: 'Using AI as your grounded weekly life coach' },
      {
        type: 'p',
        html: 'Dan Koe recommends feeding personal context into AI for honest life audits. Instead of manually copying spreadsheets and journal entries into a chatbot every Sunday, <a href="/en/holo-ai">HoloAI</a> sits directly on top of your structured multi-domain records (strictly opt-in, turn off anytime) to surface verifiable patterns across spending, sleep, habits, and mood.',
      },
      {
        type: 'callout',
        title: 'Start small: fix one quadrant first',
        html: 'Take the <a href="/en/tools/human-3-assessment">Human 3.0 self-audit</a>, pick only your lowest-scoring quadrant, and commit to one 2-minute daily log for 14 days before expanding.',
      },
    ],
    faqs: [
      {
        q: 'Do I need to subscribe to start building a Human 3.0 workflow in Holo?',
        a: 'No. Core offline logging for expenses, tasks, habits, Dynamic Island focus timer, notes, Apple Health trends, and Memory Gallery is free to start, with optional Holo Plus for higher AI usage.',
      },
      {
        q: 'Is my personal journal and financial data stored on third-party servers?',
        a: 'No. Holo is local-first and syncs across your iPhone, iPad, and Mac using your own Apple iCloud private database.',
      },
    ],
    related: [
      {
        tag: 'Free Tool',
        title: 'Human 3.0 Four Quadrants Life Audit',
        desc: 'Generate your SVG radar chart and custom AI reflection prompt in 2 minutes.',
        href: '/en/tools/human-3-assessment',
        moreLabel: 'Take free audit →',
      },
      {
        tag: 'Comparison',
        title: 'Notion Life OS Too Heavy on iPhone? Native Alternative',
        desc: 'Compare capture speed, offline reliability, and private iCloud sync.',
        href: '/en/guides/notion-life-os-alternative-iphone',
        moreLabel: 'Read comparison →',
      },
      {
        tag: 'Feature',
        title: 'HoloAI: Private AI Life Review',
        desc: 'See how grounded AI reviews connect your daily logs with strict privacy control.',
        href: '/en/holo-ai',
        moreLabel: 'Explore HoloAI →',
      },
    ],
    ctaHeading: 'Run your Human 3.0 Life OS in 3 calm minutes a day',
  },
  {
    lang: 'en',
    path: '/en/guides/notion-life-os-alternative-iphone',
    shortTitle: 'Notion Life OS Alternative',
    tag: 'Comparison · Notion Alternative',
    title: 'Notion Life OS Too Heavy on iPhone? Native All-in-One Alternative - Holo',
    description:
      'Love the idea of a unified Life OS but tired of slow mobile loading, brittle templates, and no Apple Health or offline sync? Compare Notion Life OS against Holo’s native iPhone experience.',
    h1: 'Notion Life OS Too Heavy on iPhone? Native All-in-One Alternative Comparison',
    lead: 'Notion is unmatched for team wikis and long-form docs. Yet when people try to run daily expense tracking, habit check-ins, focus timers, and personal journaling inside Notion on an iPhone, mobile friction quietly breaks the habit.',
    readTime: '5 min',
    tldr: 'Keep Notion for work docs, wikis, and desktop project databases. For high-frequency daily life logging on iPhone—receipts, tasks, habits, Pomodoro focus, Apple Health, and private journaling—a native iCloud app like Holo is dramatically faster, works offline, and requires zero template maintenance.',
    langSwitch: { label: '中文', href: '/guides/notion-life-os-alternative-iphone', lang: 'zh-CN' },
    alternates: [
      { lang: 'en', href: '/en/guides/notion-life-os-alternative-iphone' },
      { lang: 'zh-CN', href: '/guides/notion-life-os-alternative-iphone' },
      { lang: 'x-default', href: '/guides/notion-life-os-alternative-iphone' },
    ],
    blocks: [
      { type: 'h2', text: 'Four friction points that break Notion Life OS on mobile' },
      {
        type: 'ul',
        items: [
          '<strong>Slow one-handed capture</strong>: Waiting for mobile views to load and filling five database properties after buying a coffee kills consistency.',
          '<strong>No native iOS hardware integration</strong>: No read-only Apple Health sleep trends, no Lock Screen / Dynamic Island focus timer, and no AI receipt-screenshot parsing with refund handling.',
          '<strong>Cloud dependency</strong>: Poor signal on flights or subways interrupts quick thought and expense capture.',
          '<strong>Template maintenance tax</strong>: Tweaking formulas and rollups eats the time meant for actual reflection.',
        ],
      },
      { type: 'h2', text: 'Notion Life OS vs Holo: side-by-side comparison' },
      {
        type: 'table',
        headers: ['Dimension', 'Notion Life OS Template', 'Holo (Native iOS / iPadOS / macOS)'],
        rows: [
          ['<strong>Best for</strong>', 'Wikis, collaborative docs, custom desktop databases', 'Fast daily personal life logging & weekly reflection'],
          ['<strong>Expense capture</strong>', 'Manual table entry (15–30s on mobile)', 'Instant keypad or AI receipt screenshot scan (3–5s)'],
          ['<strong>Offline & privacy</strong>', 'Cloud-hosted on third-party servers', 'Offline-first, synced via your own private Apple iCloud'],
          ['<strong>iOS native features</strong>', 'Limited mobile widgets', 'Apple Health trends, Dynamic Island timer, Shortcuts & Back Tap'],
          ['<strong>Setup overhead</strong>', 'High (templates, relations, formulas)', 'Zero — structured out of the box'],
        ],
      },
      { type: 'h2', text: 'An honest recommendation' },
      {
        type: 'p',
        html: 'You do not have to choose one tool for everything. Many Holo users keep Notion for work documentation and long-form research, while moving their <strong>personal daily logs</strong> (spending, habits, Eisenhower tasks, thoughts, and health) into <a href="/en/all-in-one-ios-planner">Holo</a> so mobile capture stays effortless.',
      },
    ],
    faqs: [
      {
        q: 'Does Holo work on Mac and iPad too?',
        a: 'Yes. Holo runs natively on iPhone, iPad, and Mac with automatic private iCloud sync.',
      },
      {
        q: 'Can I import my existing expense CSV exported from Notion?',
        a: 'Yes. Holo includes a smart CSV and Excel importer that maps columns automatically and handles refunds cleanly.',
      },
    ],
    related: [
      {
        tag: 'Playbook',
        title: 'How to Build a Human 3.0 Life OS on iPhone',
        desc: 'Run Mind, Body, Spirit, and Vocation in 3 minutes a day without template fatigue.',
        href: '/en/guides/human-3-life-os-iphone',
        moreLabel: 'Read playbook →',
      },
      {
        tag: 'Comparison',
        title: 'Replacing Day One, Things 3 & Expense Trackers',
        desc: 'Compare subscription fatigue and fragmented data against one private iCloud app.',
        href: '/en/guides/day-one-things-ynab-all-in-one-alternative',
        moreLabel: 'Read comparison →',
      },
      {
        tag: 'Feature',
        title: 'AI Screenshot Expense Tracker for iOS',
        desc: 'Turn payment screenshots into reviewed expense records in seconds.',
        href: '/en/screenshot-expense-tracker',
        moreLabel: 'Explore feature →',
      },
    ],
    ctaHeading: 'Spend less time fixing templates, more time living',
  },
  {
    lang: 'en',
    path: '/en/guides/day-one-things-ynab-all-in-one-alternative',
    shortTitle: 'Consolidating 4 iOS Apps',
    tag: 'Comparison · App Consolidation',
    title: 'Replacing Day One, Things 3 & Expense Trackers with One Private iCloud App - Holo',
    description:
      'Paying for separate journal, task, habit, and budget apps on iPhone? Compare keeping a fragmented stack versus unifying your daily life database in Holo with private iCloud sync.',
    h1: 'Replacing Day One, Things 3, and Expense Trackers with One Private iCloud App',
    lead: 'Individual best-in-class iOS apps are great—until you are paying four separate subscriptions and realizing your journal has no idea what you spent, shipped, or slept like that week.',
    readTime: '5 min',
    tldr: 'If you need deep specialist workflows (like double-entry business accounting or multi-team project management), dedicated tools still win. If you want personal daily clarity—lower subscription cost, one private iCloud database, and cross-domain weekly reviews—consolidating into Holo removes friction and connects the dots.',
    langSwitch: { label: '中文', href: '/guides/iphone-all-in-one-life-app-comparison', lang: 'zh-CN' },
    blocks: [
      { type: 'h2', text: 'The hidden cost of the 4-app productivity stack' },
      {
        type: 'ul',
        items: [
          '<strong>Subscription creep</strong>: Separate annual plans for journaling, tasks, habits, and budgeting easily stack past $150–$250/year.',
          '<strong>Context fragmentation</strong>: Your finance app knows you overspent on delivery, your habit app knows you skipped workouts, and your journal knows you felt drained—but none of them can connect those three facts.',
          '<strong>Four different privacy policies</strong>: Spreading your most intimate life data across four third-party clouds increases lock-in and exposure.',
        ],
      },
      { type: 'h2', text: 'Fragmented Stack vs Holo All-in-One: honest trade-offs' },
      {
        type: 'table',
        headers: ['Criteria', '4 Dedicated Apps (Journal + Tasks + Habits + Budget)', 'Holo (All-in-One Life Database)'],
        rows: [
          ['<strong>Depth per niche</strong>', 'Maximum specialist features in each app', 'Focused on the 90% daily personal workflows that matter'],
          ['<strong>Cross-domain review</strong>', 'Manual copy-paste across apps', 'Built-in Memory Gallery, Weekly Review & HoloAI insights'],
          ['<strong>Data privacy</strong>', 'Split across multiple vendor accounts', 'One private Apple iCloud database owned by your Apple ID'],
          ['<strong>Daily friction</strong>', 'Switch apps 4–5 times every day', 'One home screen, one timeline, shared widgets'],
        ],
      },
      { type: 'h2', text: 'When to consolidate—and when not to' },
      {
        type: 'p',
        html: 'If your job requires heavy team task dependencies or complex envelope-budgeting bank feeds, keep those specialist tools. If you are tracking your <strong>own life</strong>—expenses via quick receipts, Eisenhower priorities, daily habits, Dynamic Island focus sessions, thoughts, and Apple Health trends—putting them in <a href="/en/all-in-one-ios-planner">Holo</a> gives you a calmer daily routine and far richer weekly reviews.',
      },
    ],
    faqs: [
      {
        q: 'Will an all-in-one app feel bloated on iPhone?',
        a: 'Holo keeps its five core modules cleanly separated with fast native navigation—logging an expense pops up the keypad immediately, and unused modules stay quietly out of your way.',
      },
      {
        q: 'Does Holo support CSV import from my previous expense tracker?',
        a: 'Yes. You can import historical CSV or Excel statements with automatic header detection and refund matching.',
      },
    ],
    related: [
      {
        tag: 'Free Tool',
        title: 'Human 3.0 Four Quadrants Life Audit',
        desc: 'See how your Mind, Body, Spirit, and Vocation stack up in 2 minutes.',
        href: '/en/tools/human-3-assessment',
        moreLabel: 'Take free audit →',
      },
      {
        tag: 'Feature',
        title: 'All-in-One iPhone Life Planner',
        desc: 'Explore all five unified modules and private iCloud sync.',
        href: '/en/all-in-one-ios-planner',
        moreLabel: 'Explore feature →',
      },
      {
        tag: 'Feature',
        title: 'HoloAI: Private Life Review',
        desc: 'Let AI connect your unified records into actionable weekly observations.',
        href: '/en/holo-ai',
        moreLabel: 'Explore HoloAI →',
      },
    ],
    ctaHeading: 'Replace app-switching with one calm iCloud life database',
  },
]
