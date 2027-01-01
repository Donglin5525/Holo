// 4 个中文功能页（升级版）+ 3 个英文页（/en + 2 核心功能页）。

export const zhFeaturePages = [
  {
    path: '/screenshot-bookkeeping',
    lang: 'zh-CN',
    title: 'iPhone 截图记账 App：账单截图交给 HoloAI 自动识别 - Holo',
    description:
      'iPhone 消费凭证不用手抄。微信、支付宝、外卖、打车截图发给 HoloAI，或轻点背面一键触发，自动识别金额、商家、分类与部分/全额退款，确认后入账，支持 iCloud 同步。',
    ogTitle: 'iPhone 截图记账，把账单交给 HoloAI - Holo',
    ogDescription:
      '支持敲背面或操作按钮一键截屏识图。识别金额、商家、多笔合并与退款，核对无误再入账。',
    kicker: '功能 · iPhone 截图记账',
    crumbLabel: '截图记账',
    h1Html: '账单截图，<span>扔给 HoloAI</span>',
    heroLead:
      '消费凭证不用手抄。在 iPhone 上直接发截图给 HoloAI，或绑到「轻点背面 / 操作按钮」一键识别——金额、商家、时间读好给你过目，确认了才入账。',
    heroImage: {
      src: '/media/app-finance.webp',
      alt: 'Holo iPhone 账本界面演示，显示本月支出、预算和所选日期的交易明细',
    },
    langSwitch: { label: 'EN', href: '/en/screenshot-expense-tracker', lang: 'en' },
    alternates: [
      { lang: 'zh-CN', href: '/screenshot-bookkeeping' },
      { lang: 'en', href: '/en/screenshot-expense-tracker' },
      { lang: 'x-default', href: '/screenshot-bookkeeping' },
    ],
    sections: [
      {
        headingHtml: '识别之后，<em>由你确认</em>',
        body: 'AI 负责「读」，你负责「认」。识别结果里的金额、分类、账户、项目与时间，入账前每一项都能改，确认后也能在账本明细里随时调整。遇到微信、支付宝的订单退款，系统会自动区分全额退款与部分退款，还能在账本里长按退款直接反查原消费。',
        image: {
          src: '/media/app-holoai.webp',
          alt: 'HoloAI 对话与消费分析演示，从近 30 天记录中总结支出变化',
        },
      },
      {
        flip: true,
        headingHtml: '一张截图，<em>多笔合并</em>',
        body: '一张外卖或网购小票上有餐费、配送费，还有红包与立减——不用拆成三条分开记。HoloAI 会把整张截图里的消费合并成同一笔记录，回看时它是一段完整的消费，不是一堆碎片。',
        bullets: [
          '识别前整体预览，合并后的真实实付金额一眼核对；',
          '部分退款与全额退款清晰归位，不把带退款的订单误记成收入；',
          '账本支持按金额搜索、直跳当日明细，查账不用翻半天。',
        ],
      },
      {
        headingHtml: '敲两下背面，<em>免打开 App 记账</em>',
        body: '借助 iOS 快捷指令动作「用 Holo 识别图片」，把截屏和识图串成一条两步指令，再绑到 iPhone 的操作按钮或「轻点背面」。付完款停在支付成功页敲两下手机背面，截图自动交给 Holo 识别，省去手动切 App、选相册的步骤。',
        link: {
          href: '/guides/iphone-back-tap-screenshot-bookkeeping',
          label: '查看 iPhone 敲背面截图记账完整配置教程 →',
        },
      },
      {
        flip: true,
        headingHtml: '不止截图，<em>说话和导旧账都行</em>',
        body: '排队时想起两笔现金账，直接对 HoloAI 说一句就行；如果是从微信、支付宝或其他记账软件换过来，也支持直接导入历史账单，不用从零开始。',
        bullets: [
          '「早上买了个包子 6 块，打车花了 23，下午记得还书」——账目进账本、待办进清单，一段话自动分流；',
          '支持导入微信账单、支付宝账单、Excel（.xlsx）与标准 CSV，自动识别表头和部分退款；',
          '项目预算功能让装修、旅行开销独立统计，不和日常账混在一起。',
        ],
        image: {
          src: '/media/app-thoughts.webp',
          alt: 'Holo 随手记与多模块联动界面演示',
        },
        link: {
          href: '/guides/import-wechat-alipay-csv-bills',
          label: '查看微信/支付宝/CSV 账单导入指南 →',
        },
      },
    ],
    steps: {
      heading: '三步，完成一笔截图记账',
      items: [
        {
          title: '发截图或一键触发',
          desc: '打开 HoloAI 发送账单、外卖、打车截图，或通过 iPhone 轻点背面 / 操作按钮快捷指令直接截屏识别。',
        },
        {
          title: 'HoloAI 自动读取',
          desc: '金额、商家、分类、消费时间与退款状态自动识别出来，同一笔订单里的多笔明细合并呈现。',
        },
        {
          title: '过目确认入账',
          desc: '核对识别结果，有出入随手改，没问题一键入账，自动通过你的 iCloud 同步到 iPad 和 Mac。',
        },
      ],
    },
    faqs: [
      {
        q: '识别错了怎么办？',
        a: '入账前，金额、分类、账户、项目与时间每一项都能修改；确认入账后，也能在账本明细里随时调整。',
      },
      {
        q: '支持微信和支付宝支付截图吗？',
        a: '支持。微信支付、支付宝账单、美团/饿了么外卖、打车行程单、纸质小票拍照都能识别，也支持批量导入微信/支付宝导出的历史账单文件。',
      },
      {
        q: '截图记账需要联网吗？隐私怎么保障？',
        a: 'HoloAI 的识图在云端完成，需要联网，且需要你的明确 AI 数据处理授权；截图仅用于生成本次账目草稿，不会被保存为个人资料。你的账本记录保存在本地并通过你自己的 iCloud 私有同步。',
      },
      {
        q: '如果关闭 AI 授权，还能正常记账吗？',
        a: '可以。关闭 AI 后，手动记账、多账户、固定支出、项目预算与 CSV 账单导入导出全部正常可用。',
      },
    ],
    related: [
      {
        tag: '实操教程',
        title: 'iPhone 敲两下背面自动截图记账教程',
        desc: '3 分钟用系统快捷指令把「截屏 + 用 Holo 识别图片」绑到操作按钮或轻点背面。',
        href: '/guides/iphone-back-tap-screenshot-bookkeeping',
      },
      {
        tag: '数据迁移',
        title: 'iPhone 导入微信、支付宝与 CSV 账单指南',
        desc: '换记账软件不想丢旧账？看怎么把历史账单完整迁进 Holo。',
        href: '/guides/import-wechat-alipay-csv-bills',
      },
      {
        tag: '预算方法',
        title: '装修记账与旅行预算怎么做？',
        desc: '用项目预算把大额专项花销和日常账分开看清。',
        href: '/guides/project-budget-renovation-travel',
      },
      {
        tag: '产品总览',
        title: '一个 App 管好生活的五件事',
        desc: '看记账如何与待办、习惯、专注、想法和记忆长廊打通。',
        href: '/all-in-one-planner',
        moreLabel: '查看功能 →',
      },
    ],
  },
  {
    path: '/habit-tracker',
    lang: 'zh-CN',
    title: 'iPhone 习惯打卡与专注计时 App：完成就记，坚持看得见 - Holo',
    description:
      'Holo iOS 习惯打卡与番茄专注：完成就点一下，读书页数、跑步距离按次累计；支持补记、坏习惯标记、桌面小组件一键打卡，以及带锁屏与灵动岛倒计时的五款东方意向专注计时。',
    ogTitle: '习惯打卡与灵动岛专注，完成就记一笔 - Holo',
    ogDescription:
      '好习惯每天点一下，量化数据按次累计，坏习惯也有位置；开启专注还能在锁屏与灵动岛同步倒计时。',
    kicker: '功能 · 习惯打卡与专注',
    crumbLabel: '习惯打卡',
    h1Html: '完成，<span>就打一下</span>',
    heroLead:
      '好习惯每天点一下，读了多少页、跑了多远按次累计，坏习惯也能记录克制。需要静下心做事时，在习惯页直接开启「专注」，锁屏与灵动岛安静陪你倒计时。',
    heroImage: {
      src: '/media/app-habits.webp',
      alt: 'Holo iPhone 习惯回顾演示，按月查看阅读、健身和跑步的累计记录',
    },
    langSwitch: { label: 'EN', href: '/en/all-in-one-ios-planner', lang: 'en' },
    sections: [
      {
        headingHtml: '打卡之外，<em>还能累计与测量</em>',
        body: '「今天读没读书」打勾就行；「今天读了多少页」「跑了多少公里」值得记个数字。Holo 支持打卡、累计、测量三种习惯记法，一个月下来，页数、公里数和趋势曲线自己会说话。放上 iPhone 桌面小组件，不进 App 也能点一下完成打卡。',
      },
      {
        flip: true,
        headingHtml: '忘了打卡，<em>可以补记，也能暂停</em>',
        body: '昨天忙忘了，或者生病出差需要休整几天，坚持的链条就要白白断掉吗？不用。补记把漏掉的那天真实补上，暂停功能让休整期不计入中断——不造假数据，也不让一次意外毁掉长期节奏。',
        bullets: [
          '补记日期自己选，量化习惯补记时连数值一起补；',
          '习惯支持主题文件夹分类与暂停管理，长期坚持更轻松；',
          '月视图和足迹热力图按月摊开，坚持与波动一目了然。',
        ],
      },
      {
        headingHtml: '坏习惯，<em>也有位置</em>',
        body: '习惯可以标记为「这是坏习惯」。少熬一次夜、少点一次奶茶、少刷一次手机——克制不是什么都没发生，它同样值得被看见、被记录。',
      },
      {
        flip: true,
        headingHtml: '新增「专注」，<em>锁屏与灵动岛同步倒计时</em>',
        body: '在习惯页切到「专注」，拨动跟手时长刻度尺即可开始一段番茄计时。内置线香、月相、墨晕、潮汐、年轮五款免费动态东方意向画面，专注时长可以直接关联到某个习惯或任务，并在 iPhone 锁屏与灵动岛实时显示倒计时与暂停控制。',
        link: {
          href: '/guides/iphone-dynamic-island-pomodoro',
          label: '看看灵动岛番茄钟如何关联习惯与任务 →',
        },
      },
    ],
    steps: {
      heading: '开始一个习惯，只要三步',
      items: [
        {
          title: '建一个习惯',
          desc: '填好名称、频率与记法（打卡、累计或测量），需要戒掉的习惯勾上「这是坏习惯」。',
        },
        {
          title: '每天打一下或开一段专注',
          desc: '完成了在 App 或桌面小组件点一下；阅读、学习类习惯直接开一段专注计时，结束后自动归档。',
        },
        {
          title: '按月回看足迹',
          desc: '整月习惯足迹与累计趋势摊开在眼前，哪些节奏顺、哪些容易断，下个月心里有数。',
        },
      ],
    },
    faqs: [
      {
        q: '忘了打卡怎么办？',
        a: '支持补记，把漏掉的那天补上；如果需要短期休整，也可以暂停习惯，不让一次疏忽或出差打断整段坚持。',
      },
      {
        q: '带数字的习惯怎么记？',
        a: '读书页数、跑步距离、喝水杯数这类习惯可以设为累计或测量型，每次填个数字，按月自动统计。',
      },
      {
        q: '专注计时是免费的吗？支持灵动岛吗？',
        a: '免费。线香、月相、墨晕、潮汐、年轮五款动态画面全部免费，并支持 iPhone 锁屏实时活动与灵动岛倒计时和暂停控制。',
      },
      {
        q: '习惯数据会和记账、任务打通吗？',
        a: '打通。你可以把专注时长关联到具体习惯或任务，在「今天」页和每周回顾里一起回看日常节奏。',
      },
    ],
    related: [
      {
        tag: '专注指南',
        title: 'iPhone 锁屏与灵动岛番茄钟用法',
        desc: '五款东方意向画面 + 把专注分钟数直接攒进你的习惯与任务。',
        href: '/guides/iphone-dynamic-island-pomodoro',
      },
      {
        tag: '时间管理',
        title: 'iPhone 四象限时间管理怎么排？',
        desc: '把今天要做的事按轻重缓急放进四象限，少焦虑多完成。',
        href: '/guides/iphone-eisenhower-matrix-tasks',
      },
      {
        tag: '方案对比',
        title: '记账、待办、习惯总切 5 个 App？对比看看',
        desc: '分着装 vs 一体化管理，哪种更适合日常坚持。',
        href: '/guides/iphone-all-in-one-life-app-comparison',
      },
      {
        tag: '功能介绍',
        title: '记忆长廊：哪一天都能翻回去',
        desc: '把习惯、账目和想法放到同一条时间线上回看。',
        href: '/memory-gallery',
        moreLabel: '查看功能 →',
      },
    ],
  },
  {
    path: '/all-in-one-planner',
    lang: 'zh-CN',
    title: 'iPhone 一体化生活管理 App：记账、待办、习惯、专注、想法、健康 - Holo',
    description:
      '告别在五个 App 之间来回切换。Holo 把记账、四象限待办、习惯打卡、番茄专注、灵感想法与 Apple 健康放在一个清爽的纸本工作台，支持 iPhone、iPad、Mac 与私有 iCloud 同步。',
    ogTitle: '一个 iPhone App，管好生活的五件事 - Holo',
    ogDescription:
      '记账、待办、习惯、专注、想法、健康——它们本来就是同一段生活，不该被五个 App 拆开管。',
    kicker: 'Holo · 一体化生活记录',
    crumbLabel: '一个 App 管五件事',
    h1Html: '生活的五件事，<span>一个 App</span>',
    heroLead:
      '记账、待办、习惯与专注、想法、健康。它们本来就是同一段生活，不该被五个彼此不通的 App 拆成碎片。',
    heroImage: {
      src: '/media/app-home.webp',
      alt: 'Holo 首页演示，橙色光球周围有任务、财务、习惯、健康和想法五个入口',
    },
    langSwitch: { label: 'EN', href: '/en/all-in-one-ios-planner', lang: 'en' },
    alternates: [
      { lang: 'zh-CN', href: '/all-in-one-planner' },
      { lang: 'en', href: '/en/all-in-one-ios-planner' },
      { lang: 'x-default', href: '/all-in-one-planner' },
    ],
    sections: [
      {
        headingHtml: '五个模块，<em>一个入口</em>',
        body: '首页那颗光球周围就是生活的五个侧面，同时配套「今天」工作台和桌面快捷入口，日常随手记不用找来找去：',
        bullets: [
          '<strong>记账</strong>——日常收支、多账户、项目预算、固定支出、截图识图与 CSV 导入；',
          '<strong>待办</strong>——清单、日历、时间轴、全屏四象限，外加时间冲突提示与纪念日年轮；',
          '<strong>习惯与专注</strong>——打卡/累计/测量、补记与坏习惯，以及锁屏与灵动岛番茄钟；',
          '<strong>想法</strong>——随手写灵感，支持配图、标签、语音口述双稿对照与纸面扫码；',
          '<strong>健康</strong>——授权 Apple 健康后，只读回看睡眠阶段时间轴、步数与活动趋势。',
        ],
      },
      {
        flip: true,
        headingHtml: '四象限，<em>分清轻重缓急</em>',
        body: '待办不只是一条越拉越长的清单。全屏四象限把「重要」和「紧急」摊开在同一屏：拖动任务直接换象限，排期遇到时间撞车还会给出本地轻提示和改期建议。',
        image: {
          src: '/media/app-tasks.webp',
          alt: 'Holo 全屏四象限演示，任务按重要与紧急分布在四个格子',
        },
        link: {
          href: '/guides/iphone-eisenhower-matrix-tasks',
          label: '看四象限 + 日历排期完整用法 →',
        },
      },
      {
        headingHtml: '一段话，<em>分别归位</em>',
        body: '对 HoloAI 说一段话：「早上买了包子 6 块，下午记得还书，跑步 5 公里」——账目进账本、还书进待办、跑步进习惯，各归各位。记录放在一起后，每周回顾和「一个发现」才能看出睡眠、花销和习惯之间的真实关联。',
        image: {
          src: '/media/app-holoai.webp',
          alt: 'HoloAI 跨模块复盘演示，结合近 30 天记录梳理变化',
        },
        link: {
          href: '/guides/iphone-all-in-one-life-app-comparison',
          label: '看看“装 5 个 App”和“用 1 个 App”的客观对比 →',
        },
      },
      {
        flip: true,
        headingHtml: '数据归你，<em>存在你自己的 iCloud</em>',
        body: 'Holo 采用本地优先架构，通过你自己的 Apple iCloud 私有数据库在 iPhone、iPad 和 Mac 间同步，不把你的私密生活锁在第三方服务器里。Apple 健康读取与 AI 数据处理各有独立开关，关闭 AI 后全部本地记录功能照常可用。',
      },
    ],
    steps: {
      heading: '装好之后，从哪开始最顺手',
      items: [
        {
          title: '先选你最想管的一件事',
          desc: '不用一次把五个模块全开满——从记一笔账、列一条待办或建一个习惯开始就够了。',
        },
        {
          title: '配上顺手的快捷入口',
          desc: '给桌面加上习惯小组件或「今日全览」大组件，或者把截图记账绑到 iPhone 轻点背面。',
        },
        {
          title: '周末翻看一次回顾',
          desc: '账单、任务、习惯和想法聚在同一处，每周回顾替你把这一周的脉络理出来。',
        },
      ],
    },
    faqs: [
      {
        q: 'Holo 支持哪些设备？支持 Android 吗？',
        a: 'Holo 目前支持 iPhone、iPad 和 Mac，通过你的 iCloud 私有同步，暂不支持 Android。',
      },
      {
        q: '换手机或换电脑数据会丢吗？',
        a: '不会。记录通过你自己的 iCloud 私有数据库同步，在新设备登录同一个 Apple ID 即可恢复，同一账号也自动共享 Holo Plus 权益。',
      },
      {
        q: '功能这么多，打开会不会很重、很复杂？',
        a: '不会。五个模块入口清晰分离，未开启 AI 时完全是本地纸本体验，记一笔账打开即弹键盘，日常只需几秒钟。',
      },
      {
        q: '不用 AI 可以长期免费用吗？',
        a: '可以。记账、待办、四象限、习惯、专注计时、想法与记忆长廊等核心本地功能都可以正常使用，AI 授权完全由你决定。',
      },
    ],
    related: [
      {
        tag: '方案对比',
        title: '记账、待办、习惯总切 5 个 App？一体化方案对比',
        desc: '对比多 App 拼装、Notion 自建与 Holo 原生一体化的取舍。',
        href: '/guides/iphone-all-in-one-life-app-comparison',
      },
      {
        tag: '实操教程',
        title: 'iPhone 敲两下背面自动截图记账教程',
        desc: '付完款敲两下手机背面就能把账单交给 HoloAI 识别。',
        href: '/guides/iphone-back-tap-screenshot-bookkeeping',
      },
      {
        tag: '专注指南',
        title: 'iPhone 锁屏与灵动岛番茄钟用法',
        desc: '五款东方意向画面，专注计时直接联动习惯与任务。',
        href: '/guides/iphone-dynamic-island-pomodoro',
      },
      {
        tag: '功能介绍',
        title: '记忆长廊：哪一天都能翻回去',
        desc: '时间线、日历与人生年鉴，把记录变成能翻看的回忆。',
        href: '/memory-gallery',
        moreLabel: '查看功能 →',
      },
    ],
  },
  {
    path: '/memory-gallery',
    lang: 'zh-CN',
    title: 'iPhone 生活记录与复盘日记 App：记忆长廊，哪一天都能翻回去 - Holo',
    description:
      'Holo 记忆长廊用时间线、日历、每周回顾与「人生年鉴」回看每一天的笔记、账目、任务和习惯；「一个发现」只从你已有的记录里找出值得留意的变化，iCloud 长期保存。',
    ogTitle: '哪一天，都能翻回去 - Holo 记忆长廊',
    ogDescription:
      '今天随手记下的一笔，是将来某天想找回的回忆。时间线、日历、每周回顾与人生年鉴，把每一天摊开在你面前。',
    kicker: '功能 · 记忆长廊与复盘',
    crumbLabel: '记忆长廊',
    h1Html: '哪一天，<span>都能翻回去</span>',
    heroLead:
      '今天随手记下的一笔，是将来某天想找回的回忆。时间线、日历、每周回顾与人生年鉴，把分散在各模块的每一天拼回完整的样子。',
    heroImage: {
      src: '/media/app-memory.webp',
      alt: 'Holo 记忆长廊时间线演示，按日期回看每一天的任务、账目和想法',
    },
    langSwitch: { label: 'EN', href: '/en/all-in-one-ios-planner', lang: 'en' },
    sections: [
      {
        headingHtml: '时间线与日历，<em>两种翻法</em>',
        body: '顺着时间线往回翻，像看一本按日归档的生活日记；想找特定某天，直接用周历或月历跳过去。那一天的账单、完成过的事、打卡记录和随手写下的想法，都按原来的样子摆在一起。',
      },
      {
        flip: true,
        headingHtml: '人生年鉴与每周回顾，<em>一年一面</em>',
        body: '翻开「人生年鉴」，一整年摊开成一面：哪些日子留下了记录、哪些月份最密集，一眼可见；每到周末，每周回顾自动把消费、任务、习惯和笔记的变化整理成一页纸面卡片，还能一键生成纸面质感分享图。',
        image: {
          src: '/media/app-thoughts.webp',
          alt: 'Holo 想法列表演示，带着配图的记录按日期排列',
        },
      },
      {
        headingHtml: '一个发现，<em>只说有对照的变化</em>',
        body: 'HoloAI 从你已有的记录里寻找值得留意的变化——比如近两周睡眠时间后移了、某类开销悄悄涨了，或者坚持运动后精力变化。不是干巴巴的计数汇报，而是有对照、有依据的观察，点击即可查看原记录依据。',
        image: {
          src: '/media/app-holoai.webp',
          alt: 'HoloAI 深度分析演示，从近 30 天记录里总结消费、睡眠和跑步变化',
        },
      },
      {
        flip: true,
        headingHtml: '纪念日年轮，<em>替你翻出去年写下的话</em>',
        body: '重要日子不只是倒数日。每个纪念日都可以留下一句话和一张照片点亮当年的「年轮」；等明年纪念日到来，Holo 会替你翻出去年写下的话，让时间留下真实刻度。',
      },
    ],
    steps: {
      heading: '回忆是这样攒下来的',
      items: [
        {
          title: '日常随手记',
          desc: '一笔账、一句语音想法、一次打卡或一张照片——长廊的每一块砖都是日常顺手放下的。',
        },
        {
          title: '在 iCloud 里安静沉淀',
          desc: '不用专门花时间整理文件夹，所有记录按日期自动排好，通过你自己的 iCloud 长期保存。',
        },
        {
          title: '某天翻回去看',
          desc: '半年或一年后的某个晚上，跳到那一天——当时的账、当时的念头、当年的年轮，都在。',
        },
      ],
    },
    faqs: [
      {
        q: '记录会过期或被清理吗？',
        a: '不会。记录保存在你的设备和自己的 iCloud 私有数据库里，时间线和年鉴里任何时候都能翻回去。',
      },
      {
        q: '「一个发现」和深度分析会不会乱编数据？',
        a: '不会。HoloAI 只从你真实存在的记录里做对照和归纳，点开就能看到对应依据，并且你可以随时纠错或关闭 AI 授权。',
      },
      {
        q: '想法支持配图、语音和扫描纸面文字吗？',
        a: '支持。想法可以配图、加标签、用相机直接扫纸上文字，也支持语音口述后原稿与整理稿双稿对照。',
      },
    ],
    related: [
      {
        tag: '方案对比',
        title: '记账、待办、习惯总切 5 个 App？一体化方案对比',
        desc: '为什么记录放在同一个地方，复盘才有真正的上下文。',
        href: '/guides/iphone-all-in-one-life-app-comparison',
      },
      {
        tag: '功能介绍',
        title: '截图记账：把账单交给 HoloAI',
        desc: '把日常花销轻松留下来，月底与年底回看更有据可查。',
        href: '/screenshot-bookkeeping',
        moreLabel: '查看功能 →',
      },
      {
        tag: '功能介绍',
        title: '习惯打卡与灵动岛专注',
        desc: '每天点一下或开启专注，把坚持留在日历和记忆长廊里。',
        href: '/habit-tracker',
        moreLabel: '查看功能 →',
      },
      {
        tag: '全部指南',
        title: '浏览全部 Holo 使用指南',
        desc: '查看截图记账、四象限、专注、项目预算与账单导入教程。',
        href: '/guides',
        moreLabel: '查看全部 →',
      },
    ],
  },
  {
    path: '/holo-ai',
    lang: 'zh-CN',
    title: 'HoloAI：基于你真实生活记录的私人 AI 复盘与记账助理 - Holo',
    description:
      'HoloAI 是内置在 Holo 人生数据库里的私人 AI 助理：支持账单截图识图、自然语言随手记、跨模块深度复盘与「一个发现」洞察。需你明确授权开启，关闭后本地记录全部照常可用。',
    ogTitle: 'HoloAI · 只基于你真实记录的私人 AI 助理',
    ogDescription:
      '不编造、不灌鸡汤。从你的账单、待办、习惯、想法与健康记录里整理日常、找出值得留意的变化。',
    kicker: '功能 · HoloAI 私人助理',
    crumbLabel: 'HoloAI',
    h1Html: '懂你的 AI，<span>只看你的真实记录</span>',
    heroLead:
      '不用每次重新向通用大模型解释自己是谁、最近花了多少钱、睡得怎么样。HoloAI 直接长在你的日常记录之上——帮你在平时减负记账，在周末把零散生活串成有依据的复盘。',
    heroImage: {
      src: '/media/app-holoai.webp',
      alt: 'HoloAI 对话与深度分析界面演示，结合近 30 天消费、睡眠和习惯给出有依据的观察',
    },
    langSwitch: { label: 'EN', href: '/en/holo-ai', lang: 'en' },
    alternates: [
      { lang: 'zh-CN', href: '/holo-ai' },
      { lang: 'en', href: '/en/holo-ai' },
      { lang: 'x-default', href: '/holo-ai' },
    ],
    sections: [
      {
        headingHtml: '平时帮你减负：<em>一句话、一张截图都能记</em>',
        body: '把支付截图、外卖单或打车收据发给 HoloAI，自动解析金额、商家、分类、多笔合并与部分退款；或者直接用大白话告诉它“今天午饭 38，下午三点提醒我回电话”，生成待确认卡片，你点头后才真正入账或建待办。',
        bullets: [
          '所有 AI 写入都会先给你过目确认，不会自作主张乱改账本',
          '配合 iPhone 快捷指令，敲两下手机背面即可静默识图入账',
          '支持语音口述想法，自动整理出清晰易读的双稿对照笔记',
        ],
        image: {
          src: '/media/app-finance.webp',
          alt: 'Holo 账本与截图记账识别演示',
        },
        link: { label: '看敲两下背面自动截图记账教程 →', href: '/guides/iphone-back-tap-screenshot-bookkeeping' },
      },
      {
        flip: true,
        headingHtml: '周末帮你复盘：<em>跨模块找出真正的变化</em>',
        body: '只看账本看不出为什么这周花钱变多，只看习惯看不出为什么连续三天没打卡。因为账单、任务、习惯、想法和 Apple 健康都在同一个数据库里，HoloAI 可以结合你的个人档案做跨维度深度分析。',
        bullets: [
          '<strong>每周回顾</strong>：把一周的消费、完成任务、习惯轨迹和想法变化理成一页纸面总结',
          '<strong>一个发现</strong>：只提炼有真实记录对照的异常或趋势，每条结论都可回溯到原记录',
          '<strong>Human 3.0 人生审计</strong>：直接用 AI 检视心智、身体、精神与职业四个象限的失衡点',
        ],
        image: {
          src: '/media/app-memory.webp',
          alt: 'Holo 记忆长廊与每周回顾界面',
        },
      },
      {
        headingHtml: '隐私边界清晰：<em>独立授权，随时可关</em>',
        body: '你的日常记录默认保存在本机并通过你自己的 Apple iCloud 私有数据库同步。开启 HoloAI 需要你单独阅读并明确同意数据使用说明；如果你不想让任何数据经过 AI 处理，随时在设置里关闭开关即可，记账、待办、习惯、想法与记忆长廊全部照常离线可用。',
        bullets: [
          '默认零广告追踪，不出售用户生活记录',
          'Apple 健康数据权限与 HoloAI 权限彼此独立，按需开启',
          '支持随时导出个人数据或彻底删除账号与云端记录',
        ],
      },
    ],
    steps: {
      heading: '三步把 HoloAI 用成你的私人复盘教练',
      items: [
        {
          title: '先积累 7 天真实日常',
          desc: '不用刻意写长文，每天随手截图记几笔账、打几个习惯卡、记一两条想法就够了。',
        },
        {
          title: '在需要时明确开启 HoloAI',
          desc: '首次使用 AI 时按提示授权，之后可直接在对话页提问，或触发截图识别与深度分析。',
        },
        {
          title: '每周日做一次 5 分钟复盘',
          desc: '问它“我这周时间与钱主要花在哪？下周最该调整哪一件事？”，拿到基于事实而非空话的建议。',
        },
      ],
    },
    faqs: [
      {
        q: '不开通 HoloAI，Holo 还能正常使用吗？',
        a: '完全可以。记账、账单导入、四象限待办、习惯打卡、灵动岛番茄钟、想法、Apple 健康回看和记忆长廊全部属于本地核心能力，不依赖 AI，也不受关闭 AI 开关影响。',
      },
      {
        q: 'HoloAI 和直接把记录复制给通用大模型有什么区别？',
        a: '通用大模型没有你的连续上下文，每次都要手动复制账单、睡眠和待办；HoloAI 直接在你的授权范围内读取跨模块结构化记录，既省去搬运整理，也能把每条观察直接回链到原始记录核对。',
      },
      {
        q: 'HoloAI 免费用户能体验吗？',
        a: '可以。免费下载后即可体验基础记录与部分 AI 能力，高频截图识别与深度复盘额度可通过按需订阅 Holo Plus 解锁。',
      },
    ],
    related: [
      {
        tag: '免费自测',
        title: 'Human 3.0 四象限人生状态自测工具',
        desc: '2 分钟测出你的四象限雷达图，一键生成可直接发给 HoloAI 的深度复盘提示词。',
        href: '/tools/human-3-assessment',
        moreLabel: '开始免费自测 →',
      },
      {
        tag: '方法论落地',
        title: 'Human 3.0 人生操作系统怎么在 iPhone 上落地？',
        desc: '把心智、身体、精神与职业四个象限落到每天 3 分钟记录与每周 AI 复盘。',
        href: '/guides/human-3-life-os-iphone',
      },
      {
        tag: '功能介绍',
        title: '截图记账：把账单交给 HoloAI',
        desc: '了解 AI 如何自动处理多笔合并账单与部分退款。',
        href: '/screenshot-bookkeeping',
        moreLabel: '查看功能 →',
      },
      {
        tag: '功能介绍',
        title: '记忆长廊：哪一天都能翻回去',
        desc: '时间线、日历与人生年鉴，把记录沉淀为可翻看的生活档案。',
        href: '/memory-gallery',
        moreLabel: '查看功能 →',
      },
    ],
  },
]

export const enPages = [
  {
    path: '/en',
    lang: 'en',
    ogType: 'website',
    title: 'Holo: Expense Log, Tasks, Habits & Focus Timer for iPhone, iPad & Mac',
    description:
      'Holo is your personal life database for iPhone, iPad, and Mac. Track expenses with AI receipt scanning, organize tasks in an Eisenhower matrix, log habits, run a Dynamic Island focus timer, and sync privately via iCloud.',
    ogTitle: 'Holo — Your Personal Life Database for iPhone, iPad & Mac',
    ogDescription:
      'Expenses, tasks, habits, focus timer, notes, and Apple Health trends in one calm, paper-inspired app — synced through your own iCloud.',
    kicker: 'iPhone · iPad · Mac',
    crumbLabel: 'Home',
    breadcrumbs: [{ label: 'Home', href: '/en' }],
    h1Html: 'Your Personal <span>Life Database</span>',
    heroLead:
      'Bring expenses, tasks, habits, focus sessions, notes, and Apple Health trends into one calm, paper-inspired workspace. Capture in seconds; look back anytime.',
    heroImage: {
      src: '/media/app-home.webp',
      alt: 'Holo home screen showing tasks, finance, habits, health, and notes around the central hub',
    },
    secondaryCtaHref: '#how',
    secondaryCtaLabel: 'How it works',
    langSwitch: { label: '中文', href: '/', lang: 'zh-CN' },
    alternates: [
      { lang: 'en', href: '/en' },
      { lang: 'zh-CN', href: '/' },
      { lang: 'x-default', href: '/' },
    ],
    sections: [
      {
        headingHtml: 'Turn bill screenshots into <em>reviewed expenses</em>',
        body: 'Hand a payment screenshot or receipt photo to HoloAI — or trigger it with one press via an iPhone Action Button or Back Tap Shortcut. Amount, merchant, category, date, and partial or full refunds are prepared for you to review before saving.',
        image: {
          src: '/media/app-finance.webp',
          alt: 'Holo expense tracker displaying monthly spending, budgets, and daily transactions',
        },
        link: {
          href: '/en/screenshot-expense-tracker',
          label: 'Learn about AI screenshot bookkeeping →',
        },
      },
      {
        flip: true,
        headingHtml: 'Tasks, habits, and <em>Dynamic Island focus</em>',
        body: 'Sort to-dos across lists, calendar, timeline, and an interactive Important/Urgent matrix. Check off daily or measurable habits, then start a Pomodoro focus session with five free animated themes (Incense, Moon Phase, Ink Wash, Tide, Tree Rings) live on your Lock Screen and Dynamic Island.',
        image: {
          src: '/media/app-tasks.webp',
          alt: 'Holo Eisenhower priority matrix organizing important and urgent tasks',
        },
        link: {
          href: '/en/all-in-one-ios-planner',
          label: 'Explore the all-in-one iPhone workflow →',
        },
      },
      {
        headingHtml: 'Memory Gallery & <em>grounded AI reviews</em>',
        body: 'Because your spending, tasks, habits, and notes live together, your Weekly Review and Memory Gallery timeline show the real picture of any day or year. With opt-in AI enabled, HoloAI spots concrete shifts across your own records — with citations you can inspect or correct.',
        image: {
          src: '/media/app-memory.webp',
          alt: 'Holo Memory Gallery timeline showing daily notes, tasks, and expenses together',
        },
      },
      {
        flip: true,
        headingHtml: 'Private by default, <em>synced with your iCloud</em>',
        body: 'Your records stay on your devices and sync across iPhone, iPad, and Mac via your own private Apple iCloud database — never sold to advertisers. Both Apple Health access and AI data processing require separate opt-in consent, and every local feature works offline even with AI turned off.',
      },
    ],
    steps: {
      heading: 'Start simple in three steps',
      items: [
        {
          title: 'Pick one thing to log',
          desc: 'Start with a single expense, task, habit, or focus timer — you never have to set up all five modules at once.',
        },
        {
          title: 'Capture effortlessly',
          desc: 'Use Quick Expense, voice notes, Home Screen widgets, or an iPhone Back Tap shortcut for receipt scanning.',
        },
        {
          title: 'Review with clarity',
          desc: 'Open your Memory Gallery or Weekly Review to see where your money, time, and energy actually went.',
        },
      ],
    },
    faqs: [
      {
        q: 'Which Apple devices does Holo support?',
        a: 'Holo runs on iPhone, iPad, and Mac, syncing your local records through your private iCloud account. An Android version is not available at this time.',
      },
      {
        q: 'Is Holo free to use?',
        a: 'Yes. Core offline features — manual expense tracking, budgets, CSV import, tasks, priority matrix, habits, focus timer with all 5 animated themes, and notes — are free to use. Optional Holo Plus unlocks higher AI credits and advanced features.',
      },
      {
        q: 'Can I use Holo without AI?',
        a: 'Completely. AI data processing is strictly opt-in and can be toggled off at any time without limiting your local ledger, tasks, habits, focus timer, or notes.',
      },
    ],
    related: [
      {
        tag: 'Feature',
        title: 'AI Screenshot & Receipt Expense Tracker for iOS',
        desc: 'How Holo turns payment screenshots and CSV exports into clean, reviewed ledger entries.',
        href: '/en/screenshot-expense-tracker',
        moreLabel: 'Read more →',
      },
      {
        tag: 'Workflow',
        title: 'All-in-One iPhone Life Planner with iCloud Sync',
        desc: 'Replace five disconnected productivity apps with one private Apple-native workspace.',
        href: '/en/all-in-one-ios-planner',
        moreLabel: 'Read more →',
      },
    ],
  },
  {
    path: '/en/screenshot-expense-tracker',
    lang: 'en',
    title: 'iOS Screenshot & Receipt Expense Tracker with AI Review - Holo',
    description:
      'Turn payment screenshots and receipts into structured expenses on iPhone. Trigger with Action Button or Back Tap Shortcuts, merge multi-item receipts, handle partial refunds, and review before saving.',
    ogTitle: 'Screenshot Expense Tracker for iPhone - Holo',
    ogDescription:
      'AI reads your receipt screenshot; you review and confirm. Supports iPhone Shortcuts, project budgets, CSV import, and iCloud sync.',
    kicker: 'Feature · Expense Tracker',
    crumbLabel: 'Screenshot Expense Tracker',
    h1Html: 'Receipt Screenshots, <span>Parsed in Seconds</span>',
    heroLead:
      'Stop re-typing payment confirmations by hand. Send a bill screenshot to HoloAI — or trigger it from your iPhone Action Button or Back Tap — then review and save in one tap.',
    heroImage: {
      src: '/media/app-finance.webp',
      alt: 'Holo expense ledger showing monthly spending, category breakdown, and budgets',
    },
    langSwitch: { label: '中文', href: '/screenshot-bookkeeping', lang: 'zh-CN' },
    alternates: [
      { lang: 'en', href: '/en/screenshot-expense-tracker' },
      { lang: 'zh-CN', href: '/screenshot-bookkeeping' },
      { lang: 'x-default', href: '/screenshot-bookkeeping' },
    ],
    sections: [
      {
        headingHtml: 'AI reads fast; <em>you stay in control</em>',
        body: 'Before any entry hits your ledger, Holo displays the parsed amount, merchant, category, account, project, and date for you to verify. Multi-item delivery receipts merge cleanly into a single real spend, and full or partial refunds stay linked to their original purchase.',
        bullets: [
          'Edit any field before saving — or adjust anytime later in transaction details;',
          'Supports dedicated project budgets (trips, renovations, events) separate from monthly living costs;',
          'Manage recurring bills, subscriptions, installments, and due-date reminders in one ledger.',
        ],
        image: {
          src: '/media/app-holoai.webp',
          alt: 'HoloAI summarizing 30-day spending and lifestyle patterns',
        },
      },
      {
        flip: true,
        headingHtml: 'One-press capture with <em>Apple Shortcuts</em>',
        body: 'Holo exposes a native Shortcuts action so you can chain "Take Screenshot" → "Recognize Image with Holo" and bind it to your iPhone Action Button or Back Tap. Right after paying, tap once and let Holo prepare the draft in the background.',
      },
      {
        headingHtml: 'Bring your history with <em>CSV & Excel import</em>',
        body: 'Switching from another budget tracker? Import existing CSV or Excel (.xlsx) statements with automatic column mapping and streaming support for large histories, while keeping everything synced privately through your iCloud.',
      },
    ],
    steps: {
      heading: 'Three steps from screenshot to ledger',
      items: [
        {
          title: 'Capture or share',
          desc: 'Send a payment screenshot to HoloAI or press your Action Button / Back Tap shortcut right on the receipt screen.',
        },
        {
          title: 'Automatic parsing',
          desc: 'HoloAI extracts amount, merchant, category, time, discounts, and refund status into a clean review draft.',
        },
        {
          title: 'Confirm & sync',
          desc: 'Verify in one glance, tap Save, and your ledger updates across iPhone, iPad, and Mac via iCloud.',
        },
      ],
    },
    faqs: [
      {
        q: 'What if the AI misreads a receipt?',
        a: 'Every parsed field — amount, category, account, project, and timestamp — is editable before saving and anytime afterward.',
      },
      {
        q: 'How are my receipt screenshots handled?',
        a: 'AI processing is strictly opt-in. Screenshots are only sent to extract transaction details when you trigger recognition and are not stored as personal profile data.',
      },
      {
        q: 'Can I track expenses manually without AI?',
        a: 'Yes. Quick Expense opens straight to the keypad so manual entry takes seconds even completely offline.',
      },
    ],
    related: [
      {
        tag: 'Overview',
        title: 'Holo — Your Personal Life Database',
        desc: 'See how expenses connect with tasks, habits, focus timer, and Memory Gallery.',
        href: '/en',
        moreLabel: 'Explore Holo →',
      },
      {
        tag: 'Workflow',
        title: 'All-in-One iPhone Life Planner',
        desc: 'Compare running five separate apps vs one private iCloud workspace.',
        href: '/en/all-in-one-ios-planner',
        moreLabel: 'Read more →',
      },
    ],
  },
  {
    path: '/en/all-in-one-ios-planner',
    lang: 'en',
    title: 'All-in-One iPhone Life Planner: Budget, Tasks, Habits & Focus - Holo',
    description:
      'Replace five disconnected iOS apps with one calm paper-inspired planner. Combine expense tracking, Eisenhower priority matrix, habits, Dynamic Island Pomodoro focus timer, notes, and private iCloud sync.',
    ogTitle: 'All-in-One iPhone Planner with iCloud Sync - Holo',
    ogDescription:
      'Budget, Eisenhower tasks, habits, focus timer, notes, and Apple Health in one native app for iPhone, iPad, and Mac.',
    kicker: 'Workflow · All-in-One iOS',
    crumbLabel: 'All-in-One Planner',
    h1Html: 'Five Daily Tools, <span>One Calm App</span>',
    heroLead:
      'Your budget, tasks, habits, focus sessions, and notes belong to the same life. Keep them in one native Apple workspace without spending weekends configuring templates.',
    heroImage: {
      src: '/media/app-home.webp',
      alt: 'Holo home screen with five core life modules',
    },
    langSwitch: { label: '中文', href: '/all-in-one-planner', lang: 'zh-CN' },
    alternates: [
      { lang: 'en', href: '/en/all-in-one-ios-planner' },
      { lang: 'zh-CN', href: '/all-in-one-planner' },
      { lang: 'x-default', href: '/all-in-one-planner' },
    ],
    sections: [
      {
        headingHtml: 'Everything built in, <em>zero setup tax</em>',
        body: 'Unlike blank-canvas databases that take hours to wire up on a phone screen, Holo gives you fast, opinionated native views right out of the box:',
        bullets: [
          '<strong>Expenses & Budgets</strong> — accounts, project budgets, recurring bills, AI receipt scan, CSV import;',
          '<strong>Tasks & Matrix</strong> — lists, calendar, timeline, Eisenhower matrix, conflict hints, anniversaries;',
          '<strong>Habits & Focus</strong> — check-ins, numeric tracking, bad habits, Dynamic Island Pomodoro timer;',
          '<strong>Notes & Voice</strong> — photo notes, tags, OCR scan, and side-by-side voice transcription cleanup;',
          '<strong>Health & Memory Gallery</strong> — read-only Apple Health trends plus a chronological daily timeline.',
        ],
      },
      {
        flip: true,
        headingHtml: 'Capture one sentence, <em>split across modules</em>',
        body: 'Tell HoloAI "Coffee $5, return library books at 4pm, ran 5km" and it routes the expense, task, and habit log into the right modules for your confirmation. One capture habit feeds your entire life log.',
        image: {
          src: '/media/app-holoai.webp',
          alt: 'HoloAI splitting natural language notes into expenses, tasks, and habits',
        },
      },
      {
        headingHtml: 'Native across <em>iPhone, iPad, and Mac</em>',
        body: 'Sync everything directly through your personal Apple iCloud container. Add Home Screen widgets, Control Center shortcuts, and Lock Screen Live Activities so logging takes seconds wherever you are.',
        image: {
          src: '/media/app-habits.webp',
          alt: 'Holo monthly habit calendar and progress summary',
        },
      },
    ],
    steps: {
      heading: 'How to move in without overwhelm',
      items: [
        {
          title: 'Start with one anchor habit',
          desc: 'Begin with whichever daily log matters most right now — usually expenses or today’s top three tasks.',
        },
        {
          title: 'Add a second module naturally',
          desc: 'Link a Focus session to a reading habit, or jot down a quick evening thought in the same timeline.',
        },
        {
          title: 'Let your Weekly Review connect the dots',
          desc: 'Watch spending, completed tasks, sleep, and habits tell one coherent story every week.',
        },
      ],
    },
    faqs: [
      {
        q: 'How is Holo different from Notion?',
        a: 'Notion excels at team wikis and custom desktop workspaces, while Holo is built specifically for fast one-handed daily life logging on iPhone — with native receipt scanning, Apple Health integration, Dynamic Island focus timer, and private iCloud sync out of the box.',
      },
      {
        q: 'Does Holo require an account on third-party cloud servers to sync?',
        a: 'Your personal records sync through your own Apple iCloud private database across devices signed into the same Apple ID.',
      },
      {
        q: 'Can I export my data anytime?',
        a: 'Yes. Holo supports data export and provides full in-app account and data deletion controls.',
      },
    ],
    related: [
      {
        tag: 'Feature',
        title: 'AI Screenshot Expense Tracker for iOS',
        desc: 'Log bills in seconds with receipt recognition and iPhone Shortcuts.',
        href: '/en/screenshot-expense-tracker',
        moreLabel: 'Read more →',
      },
      {
        tag: 'Overview',
        title: 'Holo — Personal Life Database',
        desc: 'Back to the full English overview of Holo.',
        href: '/en',
        moreLabel: 'View home →',
      },
    ],
  },
  {
    path: '/en/holo-ai',
    lang: 'en',
    title: 'HoloAI: Private AI Life Review & Receipt Assistant on iPhone - Holo',
    description:
      'HoloAI turns your own expenses, habits, tasks, notes, and Apple Health trends into grounded weekly reviews and fast receipt parsing — with explicit opt-in consent and offline-first recording.',
    ogTitle: 'HoloAI — Grounded Personal AI Built on Your Own Life Logs',
    ogDescription:
      'Skip generic AI advice. HoloAI helps capture receipts in seconds and delivers weekly insights anchored strictly in your own records.',
    kicker: 'Feature · HoloAI Personal Assistant',
    crumbLabel: 'HoloAI',
    h1Html: 'Personal AI grounded in <span>your real records</span>',
    heroLead:
      'Stop re-explaining your week to a generic chatbot. HoloAI sits directly on top of your personal life database—parsing payment screenshots on busy days and connecting spending, habits, notes, and sleep into honest weekly reviews.',
    heroImage: {
      src: '/media/app-holoai.webp',
      alt: 'HoloAI deep life review screen summarizing 30-day spending, sleep, and habit trends',
    },
    langSwitch: { label: '中文', href: '/holo-ai', lang: 'zh-CN' },
    alternates: [
      { lang: 'en', href: '/en/holo-ai' },
      { lang: 'zh-CN', href: '/holo-ai' },
      { lang: 'x-default', href: '/holo-ai' },
    ],
    sections: [
      {
        headingHtml: 'Frictionless capture: <em>screenshots & natural language</em>',
        body: 'Send a receipt, ride-share invoice, or payment screenshot to HoloAI—it extracts amount, merchant, category, multi-item splits, and partial refunds for your confirmation. You can also log expenses or tasks in plain language and review every card before saving.',
        bullets: [
          'Always shows a clear confirmation card before writing to your ledger or tasks',
          'Pairs with iPhone Back Tap or Action Button Shortcuts for one-gesture receipt logging',
          'Turns spoken thoughts into clean dual-draft notes without losing your raw words',
        ],
        image: {
          src: '/media/app-finance.webp',
          alt: 'Holo receipt recognition and expense ledger view',
        },
        link: { label: 'Explore AI Screenshot Expense Tracker →', href: '/en/screenshot-expense-tracker' },
      },
      {
        flip: true,
        headingHtml: 'Cross-domain reviews: <em>connect spending, habits & sleep</em>',
        body: 'An expense tracker alone cannot explain why dining spend spiked, and a habit app alone cannot see your sleep dip. Because Holo unifies five life domains, HoloAI surfaces concrete patterns across your real history.',
        bullets: [
          '<strong>Weekly Review</strong>: Summarizes your week’s finances, tasks, habits, and reflections on one calm page',
          '<strong>One Discovery</strong>: Highlights meaningful shifts backed by links to your underlying records',
          '<strong>Human 3.0 Life Audit</strong>: Audit Mind, Body, Spirit, and Vocation from actual logs instead of guesswork',
        ],
        image: {
          src: '/media/app-memory.webp',
          alt: 'Holo Memory Gallery timeline and weekly review',
        },
      },
      {
        headingHtml: 'Strict opt-in privacy: <em>turn AI off anytime</em>',
        body: 'Your records live locally first and sync through your own Apple iCloud private database. HoloAI requires separate, explicit consent before processing any request, and turning it off leaves every offline recording feature working at full speed.',
        bullets: [
          'No third-party ad tracking or data resale',
          'Apple Health access and HoloAI permissions are completely separate toggles',
          'Full data export and in-app account deletion built in',
        ],
      },
    ],
    steps: {
      heading: 'How to get real value from HoloAI in one week',
      items: [
        {
          title: 'Log 7 days with minimal friction',
          desc: 'Snap receipts, check off 2 core habits, and drop quick thoughts as they happen.',
        },
        {
          title: 'Opt in to HoloAI when you are ready',
          desc: 'Grant explicit consent once, then use AI for receipt parsing or cross-domain questions.',
        },
        {
          title: 'Run a 5-minute Sunday review',
          desc: 'Ask what quietly drained your energy or budget this week and pick one concrete adjustment.',
        },
      ],
    },
    faqs: [
      {
        q: 'Can I use Holo without enabling HoloAI?',
        a: 'Yes. All core recording features—manual & CSV bookkeeping, Eisenhower tasks, habits, Dynamic Island focus timer, notes, Apple Health trends, and Memory Gallery—work fully offline without AI.',
      },
      {
        q: 'How is HoloAI different from pasting my journal into ChatGPT?',
        a: 'You never have to manually export or copy-paste fragmented spreadsheets and journals. HoloAI works directly over your structured multi-domain history when you ask, and grounds observations in verifiable records.',
      },
      {
        q: 'Is HoloAI available on iPad and Mac as well?',
        a: 'Yes. Holo runs natively on iPhone, iPad, and Mac with your private iCloud sync and shared Holo Plus subscription.',
      },
    ],
    related: [
      {
        tag: 'Free Tool',
        title: 'Human 3.0 Four Quadrants Life Audit',
        desc: 'Map Mind, Body, Spirit, and Vocation in 2 minutes and generate a custom AI audit prompt.',
        href: '/en/tools/human-3-assessment',
        moreLabel: 'Take free audit →',
      },
      {
        tag: 'Playbook',
        title: 'How to Build a Human 3.0 Life OS on iPhone',
        desc: 'Turn the four-quadrant framework into a sustainable 3-minute daily workflow.',
        href: '/en/guides/human-3-life-os-iphone',
        moreLabel: 'Read playbook →',
      },
      {
        tag: 'Comparison',
        title: 'Notion Life OS Alternative for iPhone',
        desc: 'Compare native capture speed and zero-maintenance sync against Notion templates.',
        href: '/en/guides/notion-life-os-alternative-iphone',
        moreLabel: 'Read comparison →',
      },
    ],
  },
]
