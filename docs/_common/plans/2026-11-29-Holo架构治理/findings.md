# Holo 架构现状与边界地图

这份地图基于 `cb00a06db` 的提交树。业务定义以 [项目说明](../../../../README.md)、[AI 能力全景](../../AI能力全景(A+B+C).md)、[规范中心](../../../standards/INDEX.md) 和运行代码为准。现状中的依赖风险与计划中的目标边界分开记录在[决策](decisions.md)与[任务池](task_plan.md)。

## 运行面和依赖方向

```mermaid
flowchart TD
  IOS["iPhone / iPad · HoloApp"] --> UI["功能视图与页面状态"]
  MAC["Mac · HoloMacApp"] --> Shared["选入 macOS target 的共用 Swift 代码"]
  UI --> Service["领域服务与 Repository"]
  Shared --> Service
  Widget["WidgetKit / App Intents"] --> AppGroup["App Group 共享库及快照"]
  Service --> AppGroup
  AppGroup --> Local
  Service --> Local["Core Data + 本地派生存储"]
  Local <--> CloudKit
  Service <--> System["HealthKit / EventKit / StoreKit / 系统通知"]
  Service --> Gateway["Hono · server.js → createApp"]
  Gateway --> Domains["鉴权、订阅及额度、想法、发现、Agent、内容治理"]
  Domains --> Provider["大模型 / ASR / 审核 / APNs"]
  Domains --> SQLite["数据库、迁移与幂等作业"]
  Web["官网 · main.jsx → App.jsx"] --> Content["landing/content.js · 宣传与合规链接"]
```

| 运行面 | 入口与真实边界 | 基线文件量 |
| --- | --- | --- |
| iPhone/iPad | `HoloApp.swift`、`ContentView.swift`，SwiftUI 目标 `Holo`。目录是逻辑边界，核心代码仍共用 Swift 编译模块 | 1,502 个主 App 目录的 Swift 文件 |
| Mac | `HoloMac/HoloMacApp.swift`，Xcode target 的同步组和排除清单权威 | 25 个 Mac 专用 Swift 文件，主 App 同步组中 1,493 个 Swift 文件通过成员筛选 |
| 小组件 | `HoloWidgets`，检查实际 target 成员及 App Group | 127 项 Swift 编译源，其中 8 个专用文件 |
| 后端 | `HoloBackend/src/server.js` 初始化 SQLite 后动态导入 `app.js`，启动 Hono；运行契约、错误、模型、部署以代码和 `deploy/` 为准 | 93 个生产 JS 文件、82 个测试源码文件 |
| 官网 | `index.html → src/main.jsx → src/App.jsx → src/landing/content.js`，Vite 构建 | 根 `src/` 共 10 个 JS/JSX 文件 |
| 工程工具 | Xcode 项目、`BuildScripts/`、根 `scripts/`、独立会议技能与本地 vendored packages | 438 个单测目录 Swift 文件，其中编译相位有 403 项 Swift；UI 测试目录和编译相位均为 38 项。另有 200 个 Vendor Swift 文件 |

以上用 Git 跟踪文件统计，编译相位和同步组依据 pbxproj 的 Sources 与成员排除清单。Swift 条件编译决定实际参与各平台的符号。基线有 6,644 个被 Git 跟踪的文件，包含设计、评测和历史产物。

## 核心状态与写入所有权

| 业务状态 | 现有权威与主要入口 | 派生、同步或边界 |
| --- | --- | --- |
| 任务与日程 | `TodoRepository` / Core Data，`ScheduleStore` / EventKit | 今日、通知及个人情境消费任务；小组件走 `TodoCompletionCore` 写共享库。系统日历权限与本地任务分属不同写入方 |
| 习惯及累计记录 | `HabitRepository` / Core Data；小组件通过 `HoloWidgetDataStore` 在 App Group 库复用 `HabitRepository.toggleCheckIn` | 今日、热力与目标进度消费同一记录；历史倍率与缓存读写要兼容 |
| 财务 | `FinanceRepository`、`FinanceProjectRepository` / Core Data | 分类、账户、关联项目、导入修复、回收站和统计具有不同职责 |
| 想法 | `ThoughtRepository`、`TopicRepository` / Core Data | `ThoughtSemanticStore` 管本机派生语义索引；后端只做指定模型处理和预算 |
| 健康 | `HealthRepository` / HealthKit，健康洞察由生成服务与本地缓存持有 | HealthKit 权限和真实设备数据决定可见范围 |
| 目标 | `GoalRepository` / Core Data，进度源由目标关系选择 | 手填、习惯、财务、健康等来源保留各自业务含义 |
| 聊天和个人记忆 | `ChatMessageRepository`、记忆存储和迁移服务；证据来自各领域 Repository | 历史文件、近期情境、记忆确认、观察证据和 UI 投影分属不同生命周期 |
| 偏好、外观、导航 | `UserPreferenceRepository`、各能力设置、应用根与 `DeepLinkState` | 视觉 token 在 `DesignSystem.swift`、资产颜色及既有编辑底座；页面持有临时交互状态 |
| 同步、导入、恢复 | `CoreDataStack.makeDataModel()`、`CoreDataStoreUpgrade`、对应域 Repository | CloudKit 开发容器含日用数据；Widget 写入前校验库指纹，由宿主处理迁移。App Group、导入备份与软删是实际兼容边界 |
| 网关配置和模型 | `config.js` 支配路由、默认值、开关和限额；`server.js` 读取启动环境 | 容器环境与运营配置当前值需发布侧核验；测试覆盖目的路由完整性 |
| Prompt | `defaultPrompts.json` 是代码默认；SQLite 持有已管理版本；`promptRegistry.js` 负责历史及兼容 JSON | iOS `PromptManager.swift` 为明确的离线/向后兼容；SQLite 与兼容 JSON 的写一致性需审计 |
| 服务端额度、会话与订阅 | `auth/`、`subscription/`、`usage/`、`db/migrations.js` | SQLite 台账、后台费用、商店交易、设备/用户会话分开建模；身份与权限需端到端验证 |
| 发现、云分析与观测 | `discovery/`、`agent/` 保存运行状态；`admin/` 和 `middleware/requestLogger.js` 持有后台日志入口 | 旧接口、重放与重试各自依赖持久字段和 TTL；日志内容裁剪依 purpose 和隐私契约 |

## 依赖扫描

- Swift 源码按目录为 `Views 520`、`Services 586`、`Models 279`、`Data 13`、`Components 61`、`Utils 30`、`Modifiers 4`、`AppIntents 6`、`Preview 1`、根文件 2。既有 `coupling_guard.py` 识别了 A/B/C/D/E 规则的 183/245/331/84/7 处存量。它用路径和类型标记检查五类方向，Swift 单模块内完整符号依赖和强连通分量仍待生成。
- 规则 C 的[有向边基线](../../../../Holo/Holo%20APP/Holo/BuildScripts/coupling_baseline.json)含 20 个功能组、112 对方向，首批保持原有 331 个引用。文本图中 18 个组互相可达，只能作为结构筛查。抽查确认了 Chat 与想法的语音界面是实际双向引用，`Phase`、`Kind` 等同名嵌套声明会制造假边。拆分前逐条查真实声明、符号和调用方。
- 后端用 Acorn 读取 93 个 JS 文件的顶层 ESM 声明。静态文件图无循环。单独确认 `server.js` 的动态 `import("./app.js")`，后续动态调用、注入接口及运行期状态单独核实。
- 后端主要边包括 `app.js → 各域与横切基础设施`、`admin → prompts / time`、`agent → config / prompts / usage / agentResponseValidator`、`discovery → prompts / usage / errors`、`thoughts → prompts / usage / errors`、`middleware → time`。auth、providers、subscription、usage 复用 `errors.js`。目录组织与调用扫描均无法替代 HTTP 中间件顺序及进程级状态检查。
- Web 入口直接依赖 `landing/content.js`、React、图标与全局样式。基线的七个 `src/components/` 演示文件没有正式入口，已通过构建对拍确认并删除；官网入口、合规静态页及构建保留。
- 提交树内未发现 `.github/workflows/`，当前约束主要由 Xcode 构建相位、本地 Git hook、项目测试和发布脚本执行。仓库外的自动化状态待核。

## 重复实现、技术方案与偏离

| 概念 | 已观察事实 | 治理方向 |
| --- | --- | --- |
| UI 视觉规范 | `DesignSystem.swift`、资产色和 `HoloEditorialPrimitives` 是现有归并点，旧白卡和裸样式仍有冻结基线 | 按实际调用逐页迁移，保持东林已拍板的界面结构和设备表现 |
| 领域纯逻辑 | 一部分与 SwiftUI 类同层、一部分在 Models/Services，Repository 两个目录并存 | 先确定同概念的写入者与消费者，逐批移除反向调用 |
| 跨端响应 | 七份想法脉络 JSON 在后端普通测试中被重写，Swift 同时消费它们 | 让普通测试对拍，刷新变成独立显式操作 |
| 想法模型调用 | 六条服务复制取消合并，五条委托给整理 schema 解析 JSON，计费计算重复，整理服务额外把 token 归整为非负整数 | 同语义规则归一，保持各业务请求、响应、预算和分阶段策略 |
| 发现哈希 | `discoveryCanonicalJson.js` 与旧选题路由各有序列化；旧版候选把缺省字段留为 `undefined`，直接替换会改变或拒绝历史幂等哈希 | 等效对拍和历史调用证据齐全后再处理，保留真实兼容边界 |
| 健康洞察日期键 | 上下文与缓存各自定义同一公历短日期格式；证据 ID 还用紧凑形式 | 收敛格式实现，保留缓存键、证据 ID 和 JSON 口径 |
| 状态访问 | SwiftUI 本地状态、Observable、单例、通知、Core Data 订阅和持久化共存 | 收束同一状态写入口，针对跨 owner 的隐式通知建立可验证契约 |
| 重试和幂等 | 后端聊天费用重放、Agent 步骤、发现阶段任务、想法 operationId 有各自实现 | 先比较重试是否可能重复扣费、触发回放或改变状态，再决定哪些机制可合并 |
| 配置与 Prompt | 同时有代码默认、环境覆盖、SQLite 与老 JSON 兼容；测试碰到源码路径 | 先隔离测试副作用，再单独审查持久化和降级退出条件 |
| 日志与权限 | 网关有 HTTP 日志、模型调用日志、运营观察和业务性能台账，App 有本机日志；Apple 用户、设备会话、App Attest、后台管理员分别检查 | 建立统一事件归属和合适的隐私边界，保持按角色和操作的真实区别 |
| 测试和构建 | 测试目标手工挂载加自动桥接，部分独立套件有历史跳过；Git 钩子以宿主安装为前提 | 用现有统一入口验证覆盖，优先移除测试写源码和依赖路径的隐式前置条件 |

## 仍需取证

Swift 类型图、实际 target 成员与运行态写入图需要逐层验证。核心依赖、动态调用方、在历史版本里仍在用的接口、测试宿主安装情况与 Mac/真机行为未形成可放行的完整证据。每批把所处领域对应的证据补齐，再调整本图。
