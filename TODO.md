# Holo 待办清单

---

## 🔴 Bug 修复

| 优先级 | 问题 | 位置 | 状态 |
| --- | --- | --- | --- |
| ~~高~~ | ~~HealthKit 授权失败：真机上点击授权按钮后卡死~~ | `HealthRepository.swift` | ✅ Fixed（entitlements 修复 + 授权逻辑重写） |
| ~~高~~ | ~~任务拍照添加附件卡死~~ | `TaskDetailView.swift` / `TaskImagePicker.swift` | ✅ Fixed |
| ~~中~~ | ~~生活星图数据接入：周期回退范围截断 + 聚合依赖分页漏算 + 健康卡片占位~~ | `MemoryInsightContextBuilder.swift` / `MemoryGalleryViewModel.swift` | ✅ Fixed |
| ~~中~~ | ~~星图「更新」按钮只刷本地不调 AI，真正刷新 AI 洞察的入口藏在折叠区~~ | `MemoryGalleryViewModel.swift` / `MemoryConstellationCard.swift` / `MemoryInsightHeroCard.swift` | ✅ Fixed（统一入口 + AI 洞察每日 2 次配额） |
| ~~低~~ | ~~今日收支小组件点击跳记账页而非财务分析页~~ | `HoloWidgets.swift` / `HoloWidgetModels.swift` / `DeepLinkState.swift` | ✅ Fixed（深链改 `holo://finance/analysis`） |
| ~~中~~ | ~~财务分析日期选择不灵活 + 趋势图单天异常（24 小时空柱）+ 柱图与余额折线错位~~ | `CustomDateSheet.swift` / `DateRangeCalendar.swift` / `FinanceAggregation.swift` / `BarChartView.swift` | ✅ Fixed（范围月历 + 点两次完成 + 单天按天粒度 + X 轴 M/d 稀疏 + 柱叠加对齐） |
| ~~中~~ | ~~观点「编辑想法」页看不到 AI 归类标签~~ | `ThoughtEditorView.swift` | ✅ Fixed（只读回显 AI 标签，保存逻辑不变） |
| ~~中~~ | ~~习惯打卡误记无法撤销（计数类 +1 多打 / 测量类输错值后进度无法回退）~~ | `HabitCardView.swift` / `HabitRepository.swift` | ✅ Fixed（计数类 -1 + 测量类长按撤销今日最近一笔） |

---

## 🟡「今天」页重做后续（2026-12-06）

| 优先级 | 事项 | 说明 |
| --- | --- | --- |
| 中 | 记忆中心加「不再提醒的事」列表（可恢复） | 「别再提这类」写入的黑名单目前 App 内不可见不可撤销，纠错回执因此不承诺可在记忆库修改 |
| 中 | 真机观察判断短句出现频率与准确度 | 线上 v4 真模型 4/4 有 claims，真机真实数据下待观察；必要时再调 prompt |
| 低 | 日常方块补「本周 7 天小点」 | 需先给今日快照的习惯行补周数据 |
| 低 | 底部输入发送后自动发出（免二次点击） | 现有 `.chat(prefill:)` 只预填；需为 Today 来源加一条自动发送路径 |
| 低 | 底部加图片入口 | 需把对话页的图片识别记账流程抽成可复用入口 |
| 低 | 目标卡补趋势线/保持型色带 | 原型有、实现沿用目标模块现有进展 |

---

## 🟡 主线程治理后续（2026-12-06）

| 优先级 | 事项 | 说明 |
| --- | --- | --- |
| 高 | 第二批复测并对比三轮 | 用 `Time Profiler + SwiftUI` 同挂录制，`BuildScripts/perf_trace_report.py` 出表；第二批（来源失效合并/文字测量缓存/今天快照让路）装机未测 |
| 高 | SwiftUI 持续渲染治理 | 主线程约 25.8s/4 分钟是框架自身渲染：首页光球与月相、拨轮、`DailyKanbanEntryButton` 常驻动画、页面整树重算；先看 SwiftUI 视图更新统计定位最勤快的视图 |
| 中 | 其余实锤热点 | `HoloTodaySnapshotBuilder.build`（约 300~500ms）、`HealthView.refreshAll`（单次 197ms）、`CalendarState.ensureWeekMonthsLoaded`（约 370ms）、`HabitModuleViewModel.record`（仍约 300ms）、记忆库迁移 `migrateKnowledgeIfNeeded`、`MemorySignalDataAdapter` 在主线程取数 |
| 中 | 衍生工作统一调度器 | 现为各处自接闸门；后续收敛为统一队列（按 key 合并、优先级、预算），并加 DEBUG 主线程卡顿探针 |
| 低 | 日用包改 Release | 日用设备装的是 Debug（-Onone），本身比正式版慢数倍；评估日用改装 Release 对比体感 |

---

## ⏸️ 暂缓

| 优先级 | 事项 | 说明 |
| --- | --- | --- |
| 中 | 办公室 / Mac 端「对 Holo 说」打字快改 | 2026-12-12 东林拍板暂缓：打开原地语音浮层时点进文字框自动停录、回车直接原地修改，留待 1.2.3 后续迭代补齐 |

| 项目 | 说明 | 规划文档 |
| --- | --- | --- |
| 桌面小组件 - 习惯模块 | 需要 App Groups 共享数据 | `docs/_common/plans/桌面小组件规划.md` |

---

## 🟡 功能开发

| 模块 | 状态 | 说明 |
| --- | --- | --- |
| 习惯模块 | 🚧 进行中 | 打卡 + 图标系统 + 统计模块重构已完成；待验证真机体验 |
| 记账模块 | ✅ 已完成 | 交互优化（键盘震动 + 品牌色按压反馈）+ 深色模式适配 |
| 任务模块 | 🚧 进行中 | MVP + Phase 2 大部分完成 |
| 健康模块 | ✅ 已完成 | HealthKit 授权 + 数据读取 + Holo 风格导航与刷新 + 仪表盘 + 健康洞察 LLM 生成（iOS 全链路完成，后端 health_insight_generation 待部署 ECS） |
| AI 对话 | 🚧 Phase 1-5 进行中 | Phase 1-4 完成，多动作批处理+Prompt 版本管理已完成，Phase 5 能量系统独立迭代 |
| 全局可恢复 Agent | 🚧 Phase 1 核心完成 | N1 恢复链断点已闭合（HoloAgentScheduler 真正重启 runLoop，TDD RED→GREEN）；待 Phase 1 增强（CAS/优先级/清理）+ Phase 2-4 |
| AI 分析查询 | ✅ 已完成 | 通用分析框架：财务/习惯/任务/想法/跨模块五大领域，零历史消息，持久化分析卡片 |
| iCloud 同步 | 🚧 真机验证中 | CloudKit 私有数据库同步已配置，待双设备 E2E 验证 |
| 记忆长廊日历视图 | ✅ P1+P2+P3 完成 | 周历(列表/网格)+月历(热力/徽章)+模块筛选+待办维度+当天详情+观点呈现+健康保底。详情跳原模块/完整健康图层 待后续（方案见 `docs/_common/plans/2026-07-05-Holo记忆长廊日历视图（周历+月历）方案.md`） |
| 本周观察（首页胶囊） | ✅ 核心完成（Phase 0-3/5/6） | 首页胶囊统一入口 + MemoryInsight 分级（light3d/full7d）+ consent 最终防线 + 有效记录日 builder + ScheduleRanker 排序层；Phase 4 ChatView 展示区块 + Phase 6 Release 授权入口待东林决策（方案见 `docs/_common/plans/2026-07-07-Holo本周观察-最终实施方案.md`） |
| 记忆默认生效 | ✅ 已完成 | 普通记忆校验通过后自动采用免确认；仅敏感/身份/永久事实/假设/首次跨域保留确认；健康客观统计不再一刀切误拦；存量误拦记忆启动时自动重评估转正；个人页记忆回执胶囊（方案见 `docs/_common/plans/ADR-2026-07-16-记忆默认采用与敏感确认边界.md`） |
| 观点模块 | 🚧 进行中 | 标签统一识别（AI 平等复用用户认可标签）✅ 已完成并部署 ECS；标签/主题全局管理（长按重命名+删除+防再生）✅ 已完成；编辑器行内 # 标签与 @ 引用（结构化 Token + 多级标签 + 引用快照 + 阅读态渲染）✅ 已完成（方案见 `docs/thoughts/plans/2026-07-18-Holo观点编辑器行内标签与引用方案.md`）；独立标签管理页（搜索/批量）/ 7 领域大类 / 语义匹配（认同义标签）/ Topic 层级重构待立项 |

### 图标系统重构 待办

| 阶段 | 状态 | 说明 |
| --- | --- | --- |
| 阶段 1 占比统一 + 语义重选 | ✅ 已完成 | `CategoryIconBadge` 组件 + 16 个图标重选 + v4 迁移（方案见 `docs/_common/plans/图标系统重构方案.md`） |
| 阶段 2 习惯侧 + 收入侧 | ⏳ 待开发 | 习惯侧抽统一渲染组件、收入侧 25 个图标审计 |
| 牙齿保健 / 烟酒图标 | ⏳ 待开发 | SF Symbols 无 tooth/cigarette，产品侧后续处理（自绘 / SVG / 调整分类） |

### 任务模块 Phase 2 待办

| 功能 | 状态 | 说明 |
| --- | --- | --- |
| CheckItem + ChecklistView | ✅ | 检查清单可用 |
| RepeatRule + RepeatRuleView | ✅ | 重复规则设置可用 |
| 多时间点提醒 | ✅ | ReminderPicker 组件已集成 |
| 四象限视图 | ⏳ | 待实现 EisenhowerMatrixView |
| 搜索功能 | ✅ | TaskSearchView 已完成 |
| 任务日程冲突提示 | ✅ | P0/P1/P2 全链路完成（对话确认卡 + 手动新建/详情/计划时间段/延期轻提示 + 本地改期建议 + 重复任务保护） |
| 日历双向同步 | ⏳ | 待实现 |

### 记忆长廊 Phase 2 待办

| 功能 | 状态 | 说明 |
|------|------|------|
| 热力图 + 统计概览 + 观点接入 | ✅ 已完成 | `MemoryHeatmapView` + `MemoryStatsSummaryView` + Thought 已接入 |
| ~~fetchTasks() 谓词 bug~~ | ~~🔴 高~~ | ✅ Fixed：已补充 `deletedFlag == NO AND archived == NO` 过滤 |
| ~~里程碑触发日期修正~~ | ~~🔴 高~~ | ✅ Fixed：里程碑按实际达成日期标记，不再固定为"今天" |
| 节点时间线连接线 | 🟡 中 | 高亮/里程碑与左侧竖线缺少视觉连接 |
| 骨架屏 shimmer 动画 | 🟢 低 | 当前静态色块，需加闪烁动画 |
| 筛选切换过渡动画 | 🟢 低 | 设计稿要求渐隐渐显，当前直接替换 |

### 观点模块

状态：✅ Phase 5 搜索已完成，Phase 6 测试待开发

#### Phase 1: 数据层 ✅
- [x] Core Data 模型定义 (Thought, ThoughtTag, ThoughtReference)
- [x] NSManagedObject 子类生成
- [x] ThoughtRepository 仓储层实现

#### Phase 2: 列表视图层 ✅
- [x] ThoughtsView 根视图容器
- [x] ThoughtListView 主列表（下拉刷新、筛选）
- [x] ThoughtCardView 卡片组件
- [x] ThoughtFilterSheetView 筛选面板（心情、日期范围）
- [x] 首页入口集成 (fullScreenCover)

#### Phase 3: 编辑器层 ✅
- [x] ThoughtEditorView 主编辑器
- [x] MoodSelectorView 心情选择器
- [x] TagInputView 标签输入
- [x] ReferenceSelectorView 引用选择器

#### Phase 4: 详情页层 ✅
- [x] ThoughtDetailView 详情视图
- [x] ReferenceCardView 引用卡片
- [x] 引用关系展示（引用 + 反向链接）
- [x] 编辑功能集成

#### Phase 5: 搜索功能 ✅
- [x] ThoughtSearchBarView 搜索栏组件
- [x] 搜索结果高亮
- [ ] 搜索历史

#### Phase 6: 测试与优化 📋 待开发
- [ ] Repository 层单元测试
- [ ] UI 测试

---

## 📋 已规划待实施

### 纪念日模块

| 项目 | 规划文档 | 说明 |
|------|----------|------|
| 仪式感改版第一批（暗幕开场 + 年轮 + 首页纸本化 + 通知带话） | `docs/_common/plans/纪念日仪式感融合方案实施计划.md` | ✅ 已完成，待真机验证手感 |
| 周年称号（木婚等，仅恋爱/婚姻，约 17 行静态表） | 同上「后批」 | 需给 `Anniversary` 加字段（走 `propertyHistory` 登记 + 快照） |
| 首页倒数预热卡 / 小组件 / 海报照片款 / 锁屏 Live Activity | 同上「后批」 | 未开工 |
| 年轮清理钩子 + 新增文案登记 xcstrings | — | 纪念日物理清理与「清空全部数据」尚未连带删年轮；新增 `String(localized:)` 待补多语言表 |

### 习惯模块

| 项目 | 规划文档 | 说明 |
|------|----------|------|
| 统计模块重构 | `docs/habits/plans/2026-04-20-习惯统计模块重构设计.md` / `docs/habits/plans/2026-04-20-习惯统计模块重构实施计划.md` | ✅ 已完成：月度仪表板 + 周视图优先 + 单开展开月历 + 设置页 |

### 首页

| 项目 | 规划文档 | 说明 |
|------|----------|------|
| 扇形快捷创建菜单 | `docs/_common/plans/扇形快捷创建菜单方案.md` | 首页中央按钮向上滑动手势，扇形展开 4 个快捷创建选项（观点/Todo/习惯/记账），松手直达创建页面 |

### 跨模块 / 基础设施

| 项目 | 规划文档 | 说明 |
|------|----------|------|
| 里程碑自定义设置 | `docs/_common/plans/里程碑自定义设置.md` | MilestoneConfigManager 支持开关预设、调阈值、自定义里程碑类型，含设置页面 UI |

### AI 对话

| 项目 | 规划文档 | 说明 |
|------|----------|------|
| AI 对话能力扩展 | `docs/_common/plans/AI对话能力扩展方案.md` | Phase 1-4 已完成（14 意图+实体链接+路由重构+卡片化渲染），Phase 5 能量系统独立迭代 |
| HoloProfile 个人档案 | `docs/_common/plans/HoloProfile个人档案系统方案.md` | V1: 手动编辑+AI读取，Application Support 存储，8KB 上限，设置页入口。已通过 Eng Review |
| AI 灵活数据查询（第一阶段） | `docs/_common/plans/2026-06-02-HoloAI灵活数据查询与受控Planner方案.md` | 新增 flexible_data_query 意图 + 两段式受控 Planner + 财务域单点查询。已通过 Eng Review（12 issues 待修复）。第二阶段待办：(1) 多步组合查询（operation 改数组或引入 compoundOperation）(2) FlexibleQueryChatCard + 结果持久化 (3) NSPredicate 精确查询优化 |

### AI 智能洞察

#### 阶段 A：可用洞察（~2-3 天）

| 项目 | 说明 | 状态 |
|------|------|------|
| 重写洞察 Prompt v3 | 新增趋势分析指令（环比变化率）、异常与亮点检测、日报专用规则 | ✅ 已完成 |
| 扩展 `UserContextBuilder` 历史对比数据 | 新增 `UserRecentTrend`（本周支出、上周环比、习惯完成率、Top 分类、今日洞察） | ✅ 已完成 |
| 日报洞察生成链路 | `memoryDailyReview` 完整实现：Service 映射 + ContextBuilder 800 token 预算 + ViewModel 状态管理 | ✅ 已完成 |
| 首页洞察入口 | HomeScheduleService 新增 insight 模块，展示最新洞察标题，点击跳转记忆长廊 | ✅ 已完成 |
| 后台/通知扩展 | 后台+前台补偿增加日报自动生成；新增 `dailyAutoGenerationEnabled` 设置 | ✅ 已完成 |
| 旧路径清理 | 移除 `insightGeneration` prompt、旧 `InsightType` 5 个 case、`generateInsight()` 死代码 | ✅ 已完成 |

#### 阶段 B：智能洞察 ✅ 已完成

| 项目 | 说明 | 状态 |
|------|------|------|
| 异常检测引擎 | 消费突增检测、习惯断连预警、任务堆积告警、预算超支预警 | ✅ 已完成 |
| 主动触发机制 | 定时触发（每日/周/月自动生成洞察）+ 事件触发 + 异常触发（数据变更检测 + 快照哈希比对） | ✅ 已完成 |
| 洞察卡片 UI | HeroCard 6 状态管理 + 卡片组件（异常/跨域/数据可视化）+ 过时标记 | ✅ 已完成 |

#### 阶段 C：个性化洞察 ✅ 已完成

| 项目 | 说明 | 状态 |
|------|------|------|
| 跨域关联分析 | 6 种关联模式（习惯-财务/任务-财务/情绪-习惯/任务-习惯/情绪-消费/工作日-周末），CrossModuleCorrelator 规则引擎 | ✅ 已完成 |
| 洞察持久化与反馈循环 | Core Data 持久化 + 前期回顾 + Jaccard 去重 + 快照哈希缓存；反馈评分数据模型已就绪（UI 待集成） | ✅ 已完成 |

### 一个发现 × 记忆打通 + Plus 分层（2026-11-21 方案）

| 项目 | 说明 | 状态 |
|------|------|------|
| 后端额度回传（B1） | 撞墙与送达附带 quota（used/limit/tier/resetAt） | ✅ 已提交 `434aa6649`，已上产 |
| 后端点名看（B2） | focusFeatureIds 校验 + focus_missed 闸门 + prompt 双端同步 v3 | ✅ 已提交 `c3a63e651`，已上产 |
| 后端部署（B3） | 走 holo-backend-deploy，ECS 验证 prompt 含「用户点名（可选）」 | ✅ 11-22 13:35 部署完成，四项验证全过 |
| iOS 线（I1~I9） | 契约/本机短句/预告拼装/存储/服务层/撞墙卡/说明页/评审页接入/记忆中心文案 | ✅ I1~I8 完成（单测 49 条全绿 + 走查 S1~S6+S8 过 + 双轮复核零问题）；I9 前半（付费墙标题+权益表）已提交 `eb5b01b96`，C100~C104 记忆中心部分待并行线收口 MemoryCenter 后补 |
| 真机验收 | 付费墙时序/StoreKit 购买流、点名出新卡、「对，记住」回执、恢复日期到日 | ⏳ 待东林真机（清单见方案 07-实施记录.md） |

### 后端网关

| 优先级 | 项目 | 说明 | 状态 |
|--------|------|------|------|
| 高 | 真实 App Attest 校验 | 当前仅骨架，需实现完整挑战-应答流程 | 📋 待实施 |
| 中 | 萃取费用按领域统计 | 2026-11-27 降本后续：后端不记萃取正文，需 iOS `HoloPersonalContextDiagnostics` 按域累计调用数/prompt 字符数，判断记账、习惯这类结构化域能否改程序统计不走模型（方案 `docs/_common/plans/2026-11-27-记忆萃取降本与免费开放方案.md` P6） | 📋 待实施 |
| 低 | Plus 权益表补「补全全部历史记忆」 | 免费版萃取只读近 30 天、Plus 补萃全部历史（11-27 已上线逻辑），权益对比表尚未写这一条，文案待东林定 | 📋 待规划 |
| 高 | 域名 + HTTPS 生产化接入 | 购买/绑定域名；DNS 指向 ECS `123.56.104.9`；配置 `api.*` 代理 `/v1/`、`admin.*` 代理 `/admin/` 和 `/v1/admin/`；申请 HTTPS 证书；Admin 加强密码 + IP 白名单/Basic Auth；iOS 后端地址改为 `https://api.*`；完成后移除 `NSAllowsArbitraryLoads` 和 SSH tunnel 依赖 | 📋 待实施 |
| ~~中~~ | ~~持久化限流存储~~ | SQLite + fail-closed | ✅ 已完成 |
| ~~高~~ | ~~后端请求耗时日志~~ | 队列批量写入 SQLite + 控制台结构化输出 | ✅ 已完成 |
| ~~高~~ | ~~管理后台部署到 ECS~~ | Docker 127.0.0.1 绑定 + SSH tunnel + Nginx 仅代理 /v1/ | 🚧 代码已完成，待实际部署到 ECS |
| ~~高~~ | ~~Prompt 版本历史 + Diff + 回滚~~ | SQLite 版本历史 + diff 库行级 Diff + 管理后台 UI | ✅ 已完成 |
| ~~中~~ | ~~AI 调用日志关联 Prompt 版本~~ | ai_call_logs 表 prompt_type/prompt_version 字段 | ✅ 已完成 |
| ~~中~~ | ~~ASR 调用摘要日志~~ | ASR 路由接入 startAiCall/finishAiCall，管理后台 ASR 卡片 | ✅ 已完成 |
| ~~中~~ | ~~管理日志持久化~~ | adminLogStore SQLite + 内存热缓存双层架构 | ✅ 已完成 |

### HoloAI 优化 TODO

| 优先级 | 项目 | 说明 | 状态 |
|--------|------|------|------|
| ~~高~~ | ~~后端请求耗时日志~~ | 队列批量写入 + 控制台结构化输出 | ✅ 已完成 |
| 高 | 域名 + HTTPS 商用接入 | 见「后端网关 / 域名 + HTTPS 生产化接入」；目标是避免 `localhost:8787` 与 SSH tunnel 混淆，App 和后台统一走正式 HTTPS 域名 | 📋 待实施 |
| 高 | 深度报告改版后端部署 + 真机验收 | 2026-11-21 改版（组件 / 目标复盘 / 一屏分享）代码已提交，后端走 `holo-backend-deploy` 部署；验收：对话问目标是否绑定目标、三处组件显示、一屏分享图；核对线上 `HOLO_DEEP_REPORT_ENGINE` 灰度是否覆盖验收设备 | 📋 待实施 |
| 低 | 新引擎目标复盘补修正草案 | deep_report 引擎暂不产 goalAdjustmentDraft，目标详情「修正建议」在新引擎下缺席 | 📋 待规划 |
| 中 | 自定义分类同步到 AI 意图识别 | 用户新增一级/二级分类后，AI 的 LLM 意图识别 prompt 中的科目表是硬编码的，无法感知。需要设计同步机制让 AI 及时知晓分类调整 | 📋 待规划 |
| 中 | HoloProfile 扩展注入范围 | 当前 HoloProfile 仅在普通对话中注入，分析查询（`UserContext.empty`）和洞察生成均未使用。需扩展至分析查询和记忆洞察生成场景 | 📋 待规划 |

### 待办模块

| 项目 | 规划文档 | 说明 |
|------|----------|------|
| 图片附件 | `docs/todo/plans/TASK_IMAGE_ATTACHMENT_PLAN.md` | ✅ 已完成：每任务最多 9 张图，PhotosPicker + 相机，缩略图网格 + 全屏查看器 + 缩放 |

### 观点模块

| 项目 | 规划文档 | 说明 |
|------|----------|------|
| 观点编辑器改造 | `docs/chat/plans/04-观点编辑器体验优化方案.md` | 纯文本优先 + 智能辅助，替换当前富文本 MarkdownTextView，待确认 |
| 知识树 + 主题归并 | `docs/superpowers/specs/2026-06-23-thought-knowledge-tree-design.md` | 左侧知识树抽屉 + AI 标签池 + 用户确认的主题归并；spec 已定稿，实施计划拆 P1/P1.5/P2，待开工（`docs/thoughts/plans/2026-06-26-Holo观点知识树-实施方案.md`） |

### 记账模块

| 项目 | 规划文档 | 说明 |
|------|----------|------|
| 多账户功能 P1 | `docs/finance/plans/多账户功能产品方案.md` | P1: 账户转账 + 按账户筛选分析；P2: 多币种 + 信用卡额度管理 |
| 预算功能 | `docs/finance/plans/预算功能产品方案.md` | ✅ Phase 1+2 已完成（总预算 + 分类预算 + 首页卡片 + 预警 chips） |
| 预算首页展示 + 分类预算 | ~~待规划~~ ✅ 已完成 | 记账首页预算进度卡片 + 支持一级/二级分类设置预算 |
| 待确认分类判定规则重定义 | - | 当前仅精确/同义词匹配后才归类，模糊匹配全部走「待确认」，需重新定义匹配阈值和策略 |

---

## 🟢 优化项

| 项目 | 备注 |
| --- | --- |
| 大文件重构 Phase 1-2 | ✅ CoreDataStack→7文件、HabitRepository→2、FinanceRepository→5、TodoRepository→2、FinanceView→5、TaskListView→2、MemoryGalleryVM→2。Phase 3（AddTransactionSheet/AddTaskSheet/TaskDetailView）待处理 |
| 代码质量目标 | 单文件 <800 行，组件化复用，消除重复代码 |
| Swift 6 兼容性 | MainActor 隔离 (10 处) + retroactive (4 处) |
| 记账首页卡片 | 支出/收入卡片面积过大，需重新设计 |
| 审美大方向拍板 | 「去 AI 味」第一批已落地（2026-11-21）；待东林在年鉴 / 器物 / 数据艺术三方向中拍板（原型 `docs/design/2026-11-21-Holo审美方向-三方向原型.html`），及首页光球是否纳入改造 |
| 人生年鉴收尾 | ① 分享图「附一句自己的话」（想法选择器）待东林真机看过后定；② 热力图月份轴首列「8月 9月」标签挤在一起（既有问题）；③ 按方案第十一节验收清单真机验收（东林另行安排） |
| 去 AI 味收尾 | 其余 26 处 20–27pt 圆体数字是否改衬线待真机观感后定；Plus 权益对比表 `sparkles` 随 Plus 主题另议 |
| App 性能优化 | - |
| iPad 适配 | - |

---

## 🔵 基础设施

| 项目 | 时机 |
| --- | --- |
| iCloud 同步 | App 整体开发完成后 |

---

## ✅ 已完成

| 项目 | 完成日期 |
| --- | --- |
| 习惯统计模块重构（月度仪表板 + 周视图/月历双态 + 设置页） | 2026-04-21 |
| 习惯模块（打卡 + 统计 + 图标系统） | 2025-03-18 |
| 记账页面交互优化 | 2026-03-19 |
| 深色模式适配 | 2026-03-24 |
| 分类管理页面编辑按钮 + 返回手势修复 | 2026-03-26 |
| 分类管理页面重构为两级导航结构 | 2026-03-26 |
| 编辑自定义分类后返回误弹删除确认框修复 | 2026-03-27 |
| 分类系统扩展（人情分类 + 22 个图标） | 2026-03-28 |
| 记账页面左右滑动切换日期 | 2026-03-30 |
| 观点模块完整功能上线（数据层+列表+编辑器+详情页） | 2026-03-30 |
| 习惯统计模块多项修复（时间切换/图标/图表/布局） | 2026-03-30 |
| 记账键盘交互优化（选分类收起键盘+回车跳备注） | 2026-03-29 |
| 记账周视图视觉优化（无消费胶囊底色+日期对齐+边框修复） | 2026-03-30 |
| AI 对话模块完整功能上线（网络层+AI服务层+对话界面+意图路由） | 2026-04-04 |
| AI 对话能力扩展 Phase 1-3（14 意图+实体链接+路由重构+Prompt 重写） | 2026-04-12 |
| 全局手势返回（SwipeBackModifier 统一，覆盖 17 个页面） | 近期 |
| 震动反馈规范化（HapticManager 枚举，15 个文件迁移） | 近期 |
| 推送通知（TodoNotificationService + ReminderPicker + NotificationSettingsView） | 近期 |
| 三层叙事时间线（MemoryTimelineNode + HighlightDetector + MilestoneDetector） | 近期 |
| Prompt 本地编辑器（PromptEditorView + PromptEditorViewModel + PromptTestSheet） | 近期 |
| AI-Chat 卡片化渲染（6 种领域卡片：记账/任务/习惯打卡/心情/体重/通用） | 近期 |
| 统计图表分析（概览/详情/类别三 Tab，Swift Charts，时间范围选择器） | 近期 |
| 分期记账 + 全局搜索（分期字段 + FinanceSearchView + searchTransactions） | 近期 |
| 导入账单类别智能匹配（CategoryMatcherService + CategorySynonymMapping + 预览 UI） | 近期 |
| 自定义分类管理（CategoryManagementView + IconPickerGrid 88 图标 12 分组） | 近期 |
| SF Symbols 图标迁移 + 扩展（SVG→SF Symbols，88 个图标按 12 分组） | 近期 |
| AddTaskSheet 截止日期选择器修复（提取为独立 TaskDatePickerSheet） | 近期 |
| 记忆长廊空状态 CTA + 错误状态重试 UI | 近期 |
| 观点模块搜索功能（ThoughtSearchBarView + 搜索结果高亮） | 近期 |
| 多账户功能 P0（余额追踪 + 账户选择记账 + 管理 UI + 净资产 + 余额调整 + 系统分类保护） | 2026-04-18 |
| 记忆长廊热力图 + 统计概览 + 观点接入（MemoryHeatmapView + MemoryStatsSummaryView） | 近期 |
| 多账户 P0 Bug 修复（CategoryPicker 过滤系统分类 + TransactionRowView 显示账户名 + AccountPicker 余额显示/过滤归档 + 批量导入账户样式） | 2026-04-18 |
| AI Chat 多账户上下文感知（UserContextBuilder 账户摘要 + AI 可用账户上下文 + 确认文本显示账户名） | 2026-04-18 |
| MonthlySummaryCard UI 优化（垂直布局重设计 + "今日"标签 + 环比文案改为"较上月同期" + 移除环比箭头图标） | 2026-04-18 |
| AI Chat 多动作批处理（ConversationCoordinator + batch Core Data 扩展 + ChatViewModel 重构 + 批量解码修复） | 2026-04-19 |
| AI 任务创建增强（时间解析 + 带时间截止日期 + 优先级 + 自动 15 分钟提醒 + 任务卡片导航修复） | 2026-04-19 |
| Prompt 版本管理（自动回滚 + 重置/保存版本同步修复） | 2026-04-19 |
| 数字习惯快速打卡 bug 修复 + Holo One 可配置快速打卡功能部署 | 2026-04-19 |
| 图标库扩容与分组展示（88→171 图标，12 展示分组，CategoryIconCatalog + IconPickerGrid 重构） | 2026-04-19 |
| 预算功能 Phase 1（账户级总预算 + 进度追踪 + BudgetSettingsSheet + AccountDetailView 集成） | 2026-04-24 |
| 预算功能 Phase 2（分类预算 + 首页预算卡片 + 预警 chips + 分类/账户删除预算清理） | 2026-04-25 |
| HoloBackend 内部管理后台（登录、AI 日志、测试调用、Prompt 查看/编辑/保存/恢复默认） | 2026-05-16 |
| HoloBackend 功能增强（SQLite 持久化 + 请求耗时日志 + ASR 日志 + 日志持久化 + Prompt 版本历史/Diff/回滚 + 持久化限流 + 部署配置） | 2026-05-16 |
| 健康模块完整功能上线（HealthKit 授权修复 + 数据读取 + Holo 风格导航/刷新 + 仪表盘重构） | 2026-05-17 |
