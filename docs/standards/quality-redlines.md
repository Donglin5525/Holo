# 质量红线：不允许把「会闪退的包」递到东林手上

> **本文档是硬闸门，不是建议。** 由根目录 `AGENTS.md` 的「必读」指针与本索引（INDEX.md）共同引用；动代码前必读，交付前对照。
> 2026-09-17 由「点击 HoloAI 即闪退」事故设立（根因：ChatView 巨型视图树结构类型嵌套过深，SwiftUI 元数据实例化 + AttributeGraph 递归超出主线程栈，SIGSEGV 栈溢出，真机 4 份 .ips 同签名实锤）。
> 2026-09-23 第三次发作（语音按钮一点即崩，1.0.8 b29，工作区在途 +217 行内联代码把 ChatView 堆回 1993 行），随案增设 §6 ChatView 限重红线。
> 2026-10-22 第四次发作（真机点 HoloAI 即崩，三连崩同签名；三修终绿后 0925/1007/1017 三轮视觉与文案改动累积 +107 行把 ChatView 推到 1946 行，且三轮交付均未跑真机门禁）。随案收口：①行数闸门自动化（Holo target 构建 phase「ChatView Weight Guard」，超线即构建失败，含东林本人 Xcode 直跑通道）；②ChatMessageListPane/ChatSheet 拆独立文件、pageTabContent 巨帧拆构造帧（makeListActions/reportPane 范本：只拆帧不加 View 层）。
> 2026-10-24 第五次发作（真机点设置必崩三连，SettingsView 1740 行单 struct 内联，登录态 iCloud 区块深分支爆栈；与 10-19 未定位案并案）。随案推广：全库 View 闸门「View Weight Guard」上线（§6），高危存量拆分启动（任务详情页/任务列表页随案，想法编辑器/列表挂账待在途线收口）。
> 2026-12-10 iOS 17 启动即崩事故（用户 iPhone 15 Pro Max / iOS 17.5.1 反馈下载后闪退；1.1.7 起每个发版都带病，iOS 17 用户一打开 0.3 秒 SIGSEGV，且崩溃版会留下半截空库文件、让升级到修复版的用户停在「存储打不开」）。根因=工程编译设置 `SWIFT_APPROACHABLE_CONCURRENCY` 里的 `NonisolatedNonsendingByDefault` 让 App 调用一个 iOS 17 运行库里不存在的函数；工程声明最低支持 iOS 17，但全部闸门只在 iOS 26 模拟器上跑过，「支持 iOS 17」从未被验证。随案增设 §10 最低支持系统冷启动红线 + §3 陷阱 11。
> 2026-11-12 每周回顾带病上架事故（非闪退类生产事故：页面永久加载态+渲染伪影随 1.1.7(52) 上架，首个周四推送起用户点入即白屏；根因=发版前 43 分钟塞入 UI 结构改动，配的验证全是不会打开界面的测试，五大入口走查跑在改动之前）。随案增设：§8 归档窗口重跑红线 + View Weight Guard 规则 5「TupleView 劫持修饰链」构建闸门。

## 1. 交付前入口冒烟（硬闸门）
- 凡是要给东林真机装包验收的构建，**装包前必须先在模拟器完成五大入口走查**：今日/看板、HoloAI（进页 + 停留 3 秒覆盖异步初始化 + 发一条消息）、想法、任务、财务/设置。
- 走查由 ios-qa 子 agent 在无头模拟器执行，带回**文字结论**（是否崩溃、界面是否正常），不许只回截图路径。
- 任一入口崩溃 → 禁止交付，修复后重新过闸门。

## 2. 闪退诊断纪律：日志先行
- 任何闪退，第一步拿崩溃日志，**拿真实堆栈再动手**：
  - 真机：`~/Library/Python/3.11/bin/pymobiledevice3 crash pull --udid 00008150-000142E83A82401C <目录>`（东林 iPhone 17 Pro 的 USB UDID）
  - 模拟器：`~/Library/Logs/DiagnosticReports/` 最新 `Holo-*.ips`
- 拿 .ips 后先符号化定位（`xcrun atos` + 按 UUID 匹配的构建产物），再改代码；禁止凭印象改。
- 同一问题连续两轮没修好 → 停下跑 `self-check` skill（既有规则，此处重申）。
- **「修好了」的声明必须以「与复现环境同源的门禁」为准**：复现只在真机的问题，真机门禁（如 AICrashDeviceReproUITests）没跑绿之前，禁止向东林宣称修复完成（2026-09-17 事故：模拟器天然测不出、拿模拟器绿灯当判据，导致两轮假修复）。

## 3. 已知崩溃陷阱清单（改代码前对照，实锤新坑后追加）
1. **巨型 body 视图树**（2026-09-17 实锤）：单个 View 的 body/计算属性内联整棵复杂子树（消息列表/输入栏/长修饰符链），结构类型嵌套数十层 → 真机主线程栈溢出。规约：复杂子树拆独立 `struct`（struct 是类型边界，计算属性不是）；ChatView 的 `ChatContentColumn` / `ChatMessageListPane` 两道边界**禁止内联回计算属性**；新增长修饰符链大界面时同步评估拆分。
2. 非可选 `@NSManaged` UUID 跨线程 / 对象失效后访问 → Task 块内先做值快照（Thought.id / Attachment.id / reconcile 多案实锤）。
3. **CoreData 对象删除后 UI 仍在 ForEach 渲染**（2026-11-16 主题删除真机崩溃定谳：`.ips` 堆栈 = `ForEachState.update → key path getter for Topic.id → UUID._unconditionallyBridgeFromObjectiveC`；@State 数组持托管对象 + 通知/手动 reload 存在时序窗口，删除落库后 body 重算即读到死对象）。**根治件已上线（2026-11-16，build 58 起）**：`Utils/ManagedObjectRenderSafety.swift` 提供 `.isRenderable` / `.renderable`，全库 29 处渲染托管对象数组的 ForEach 已统一挂过滤。**规约：今后任何 ForEach 直接渲染 NSManagedObject 数组（Topic/Thought/Habit/Goal/Account/Transaction/TodoList 等），数据源一律 `xxx.renderable`；新页面照此执行，属项目标准防线，不是可选项。**
4. 新增 Codable 持久化字段必须 `var` + 默认值或 Optional（`let` 带默认值不参与解码，恒 nil）。
5. 容错枚举必须显式手写 `init(from:)` / `encode(to:)`（编译器合成会盖掉协议扩展默认实现）。
6. 带 sheetDismissGuard 的视图禁止 push（今日看板闪退前科）。
7. 入口链路（ChatView 及其 .task 初始化路径）禁止 `.first!` / `try!` / `as!`；取应用目录用 `URL.applicationSupportDirectory`（非可选），不要 `urls(for:).first!`。
8. id 聚合字典禁用 `uniqueKeysWithValues`，必须 `uniquingKeysWith`（iCloud 副本天然重复 id）。
9. 大布局 / 环境键迁移类改动（双栏、侧栏、宽度语义切换）必须在 iPad 尺寸 + 竖横屏走查（防 watchdog 型假死被系统杀）。
10. **真机栈预算型崩溃**（2026-09-17 两轮 + 2026-09-23 三次发作、三轮修复实锤）：SwiftUI 巨树在真机 1MB 主线程栈溢出，但模拟器（Mac 进程 8MB 栈）**永远复现不了——模拟器绿灯对此类问题无证明力**。判据=真机：`HoloUITests/AICrashDeviceReproUITests` 是真机门禁，含入口用例与语音按钮二级交互用例；聊天/入口链路改动必须两个用例都真机跑绿才允许交付。历次拆出的结构体边界——`ChatContentColumn` / `ChatMessageListPane` / `ChatNavBar` / `ChatPageTabBar` / `ChatMemoryNoticeBar` / `ChatUnconfiguredView` / `ChatTaskEditSheet` / `ChatMatterStatusStack`——**一律禁止内联回 ChatView 计算属性**。崩溃帧形态：`closure/method in ChatView.xxx +数千字节`、`outlined init with copy of ChatView`、`___chkstk_darwin` 即此病。
    **三条三修实锤教训（2026-09-23，两轮假修复换来的，禁止再踩）**：
    a. **struct 边界不是免费的**：每经过一层 struct 边界，AttributeGraph 多下钻一层（约 12 帧 × 8KB ≈ 100KB 栈）。拆分只用于**叶子子件封顶单帧**；用嵌套容器 struct（ChatMainColumn→ChatPageTabContainer 方案）给链路「加层」会让原本能活的入口链直接爆栈。
    b. **方法帧同样叠加**：把巨型构造表达式挪进 ChatView 的方法（makeChatPane/makeMessagePaneActions 方案）不构成边界，崩溃帧原样落在方法上。
    c. **逃逸闭包捕获 View struct 的 self = outlined init with copy 整份复制该 struct**；应捕获浅值（先取 `$state` Binding 到局部变量再进闭包）。ChatView.internalLogAction 即此修法。
11. **编译设置让 App 依赖「最低支持系统里不存在的系统函数」**（2026-12-10 iOS 17 启动即崩定谳：lldb 抓到 `EXC_BAD_ACCESS address=0x0`，返回地址落在 `type metadata accessor for nonisolated(nonsending) () async -> ()`、紧跟 `bl swift_getExtendedFunctionTypeMetadata`；`nm -m` 显示该符号是弱引用，老系统上解析为空、启动时无保护调用）。编译器的可用性检查只管**源码里写了的调用**，管不到它自己为语言特性生成的运行时调用——这类问题编译零警告、iOS 26 模拟器全绿。**规约：凡动 Swift 语言特性类开关（`SWIFT_APPROACHABLE_CONCURRENCY`、`SWIFT_DEFAULT_ACTOR_ISOLATION`、`SWIFT_UPCOMING_FEATURE_*`、`OTHER_SWIFT_FLAGS` 里的 `-enable-upcoming-feature`、`SWIFT_VERSION`）或升级 Xcode 工具链，必须：① `nm -m <产物>/Holo.app/Holo | grep "weak external"` 看有没有新增弱引用的系统函数；② 按 §10 在最低支持系统上冷启动。** 已知对照：`NonisolatedNonsendingByDefault` 单独就会引入该依赖，`SWIFT_DEFAULT_ACTOR_ISOLATION = MainActor` 与平易并发里其余四项不会；五项开着之后再 `-disable-upcoming-feature` 关不掉，必须关总开关再手工打开清白的四项（现状即此写法，勿改回）。

## 4. 装包唯一性与干净组装
- 给设备装包前记录构建产物路径与时间戳；排查东林手机上的问题时**先核对包身份**（.ips 里的构建号 + 构建产物 UUID 匹配），防多会话 / 旧目录装错包（有前科）。
- **给东林的验收包必须从干净检出组装**（git worktree 干净检出 HEAD + 只放本次改动文件，方法论见 memory `parallel-workspace-verify-worktree`）；禁止把主工作区多会话叠加态直接打包上机——2026-09-23 事故的直接诱因即未提交在途 +217 行随包上机，任何会话都没有完整验证过叠加态。

- **东林的日用设备（iPhone + Mac）恒装最新开发包**：真机 / 线上行为与预期不符时，先拿证据——线上台账与探针、App 侧日志、构建号与包身份；**禁止把「可能没装新包 / 没更新」列为候选解释**，除非构建号或日志证据确实指向它（2026-10-12、11-06、11-09 三次因这个猜测被东林纠正）。判别铁律：`.ips` 顶部元数据 `modelCode` 以 `Mac` 开头 = 模拟器的崩溃记录，不能当手机装机证据；真机 `.ips` 的 `modelCode` 是 `iPhone18,x` 这类。（2026-11-26 由记忆档入册）

## 5. 与「少写防御性代码」的边界
闸门设在**交付流程与陷阱清单**，不在代码里到处 `try?` / 判空。只有确有边界的收口（如 `URL.applicationSupportDirectory` 替代 `.first!`、`if let` 拆包）才动代码；禁止为想象中的异常堆兜底。

## 6. View 限重红线（ChatView 专节 2026-09-23 增；2026-10-24 随设置页第五次发作推广为全库闸门）
- **第五次发作（2026-10-24）病在设置页**：SettingsView 1740 行单 struct 内联，登录态 iCloud 区块深分支把真机主线程栈推爆（.ips 实锤 `closure in SettingsView.iCloudSyncSection.getter` 元数据实例化递归），三连崩必现；与 10-19 未定位案同案同真凶。**模拟器对此类无证明力的第二层原因**：登录/数据态才渲染的深分支（isInitialSyncPending 等）在干净模拟器上根本不展开——冒烟必须考虑状态分支覆盖。修法=拆 `SettingsICloudSyncSection` 独立 struct（范本文件）。
- **全库行数闸门「View Weight Guard」（2026-10-24 上线）**：Holo target 构建脚本 phase，每次构建扫描 `Holo/Views/**/*.swift`——单文件 >2000 行或首个 View struct 内联 >1400 行直接构建失败（安全基线：ChatView 拆后 1399 行存活）。白名单=挂账制（ThoughtEditorView/ThoughtListView 在途待拆、HomeView 首页冻结待批准、MarkdownTextView 非 SwiftUI 树），脚本真源 `BuildScripts/view_weight_guard.py`；含 fail-closed 自检（文件数异常=闸门失效按失败算）。**改闸门脚本后必须双向实测**（真的会拦 + 正常会放），ChatView 闸门两次假闸门教训在前。
- ChatView 专节历史（警戒 1800 行 + phase 自动化 + 两坑实录）：
  - 警戒线 1800 行（`wc -l Holo/Views/Chat/ChatView.swift`，1022 修复后 1394 行）：超过即禁止再往里加任何代码，先把存量拆出去。闸门 phase「ChatView Weight Guard」每次构建检查，超线构建失败。**闸门验证纪律：改闸门脚本后必须调低阈值实测一次「真的会拦」再交付**——本 phase 两次假闸门实锤：①shellScript 内嵌 `$( )` 会被 Xcode 宏展开整体吃掉（须用反引号）；②Xcode 脚本沙箱默认禁止读未在 inputPaths 申报的文件（`wc` 静默产出空、检查静默通过）。两坑都已根治在现有配置里，勿「简化」回去。
  - **新增界面块一律建独立 struct 文件**（放对应 Views 子目录，工程为文件系统同步型、自动进 target），通过参数/闭包注入依赖，`@State` 单一数据源留在宿主（section 专属的可随迁）；禁止以「只加两行」「临时先放这」为由内联回宿主。**但只拆「叶子子件」——禁止新增中间容器层去包裹既有结构**（陷阱 10 三修教训 a：每层边界吃约 100KB 真机栈预算）。
  - **大块构造拆独立构造帧**（1022 随案新增，与上一条互补）：计算属性/方法内部的巨型构造表达式（十几个捕获 self 的闭包、巨型参数列表）会撑大单帧栈——`makeListActions()` / `reportPane` 是范本：构造挪进独立 getter/方法帧，只拆帧、不加 View 层、类型零变化。**注意与陷阱 10b 的边界**：b 禁止的是「整坨挪进一个方法」（帧照样大）；拆帧必须是分而治之，每帧变小。
  - 判定原则回第一性：struct 是叶子上的帧边界（栈帧到此封顶），计算属性/方法都不是；但层数本身也是预算敌人——**「叶子拆出去、层级不增加」是唯一安全方向**。
  - ChatView 有改动（哪怕一行）的包，交付前必须真机门禁两用例（入口 + 语音按钮）跑绿——见陷阱 10。**0925/1007/1017 三轮交付全部跳过了这一步，第四次发作即其账单。**

## 7. 数据沙箱隔离红线（2026-09-25 增，随饼图混层事故设立）

**原则：回收站（软删态）里的东西不能影响线上的内容——看不见的数据必须对活数据视图零影响，如同沙箱隔离。**

- 软删/回收站/同步副本/悬空引用这类「暂时不可见但未销毁」的数据态，**不得泄漏进任何活数据视图**（统计、列表、徽章、提醒、额度）。2026-09-25 实锤案例：回收站部分恢复不联动父级 →「活二级+死一级」孤儿 → 统计聚合让二级冒充一级混入饼图。
- **三侧同时盘查**，动软删、回收站、同步副本机制时缺一不可：
  1. **删除侧**：删父级容器（分组/清单/账户）时，子级与挂靠数据的去向必须显式处置（迁移或同批软删），禁止留半删状态；
  2. **恢复侧**：恢复任何子对象时，其同模块父链必须联动恢复（`RecycleBinRestoreEngine.restoreLinkedParents` 的 switch 分支表就是联动清单，**新增可软删实体必须同步加分支**）；
  3. **读路径**：所有「按 id 找关联对象」的查询（聚合、归组、去重、徽章计算），必须假设关联对象可能临时不在（在回收站/同步未达/悬空），并明确选一种语义：归入未分类桶、跳过并留日志，或触发自愈——**禁止静默让子级冒充父级**。
- 存量脏数据靠自愈修复链（`FinanceRepository.runRepairPass`）拉回正常态，不在读路径各自打补丁；读路径只负责「不留痕不放过」（日志暴露）。
- 新增「可软删实体」或「按 UUID 挂父引用的实体」时，自检三问：删父时子去哪了？恢复子时父跟不跟？读路径找不到父时账算谁的？三问答不下来不许合入。

## 8. 归档窗口重跑红线（2026-11-12 随每周回顾 1.1.7 带病上架设立）

**原则：跑过闸门之后进来的每一行 UI 代码，都必须在归档前被「打开对应页面看过一眼」——闸门只对它见过的代码有效。**

- 事故实录：11-08 23:28「发版前拍板」改动把每周回顾页的 `.task` 挂到了渲染为空的板块上（页面永久加载态，模拟器一开 100% 必现），该改动只配了选题测试 12/12 + 后端 732/732——**全部不会打开界面**；43 分钟后即打 1.1.7(52) 归档包上架。五大入口走查跑在该改动之前，闸门从未见过这行代码。
- **归档窗口规则（硬闸门）**：归档前 24 小时窗口内凡改过 `Holo/Views/**` 的提交，对应页面必须在**归档前**重跑开页冒烟（模拟器进入页面 + AX 探针/判读确认内容真的出现）；跑不过、或来不及跑的改动**不许上这班车**，随下版走。改动页清单不靠自觉，机械导出：
  `git diff --name-only <上个发版标记>..HEAD -- 'Holo/Holo APP/Holo/Holo/Views'`
- **验证配型规则**：改了界面结构/加载链路的代码，配的验证必须**打开界面**（冒烟/走查/判读）。模型选择、后端、纯函数单测对「视图接线」类缺陷零拦截力——2026-11-12 的 8/8 单测全绿与页面永久白屏同时为真。
- **机器闸门（同日上线）**：View Weight Guard 新增规则 5——body 内出现「第 2+ 顶层视图（TupleView）+ 其后跟点修饰」签名直接构建失败。TupleView 劫持修饰链编译器零警告，review 也难肉眼盯住，只有构建闸门必拦；改闸门脚本后必须双向实测（§6 纪律，本次已测：原 bug 精确命中 + 全库 440 文件零误报 + 合法写法三用例全放行）。

## 9. 机器守门清单（2026-11-16 随删主题闪退根治设立；东林拍板「反复犯的坑全部按此思路做」）

**原则：文档红线是软约束，靠自觉必失效；构建/提交层的机器闸门才是硬保证。每道守门上线前必须三连自验（现状绿 → 注入违例被拦 → 复绿），防假闸门。**

| 守门 | 拦什么 | 形态 | 挂载点 |
|---|---|---|---|
| View Weight Guard | 巨型视图树（真机栈溢出）+ TupleView 劫持修饰链 | 构建相位脚本 | `BuildScripts/view_weight_guard.py` |
| ForEach ManagedObject Guard | ForEach 渲染已删托管对象 + **单对象详情页/弹层/编辑页/工作台/管理页读已删对象 `.id`** + **包装 struct/class 持有托管对象并用动态 `var id` 读 `.id`** + **ForEach 深层 keypath `id: \.prop.id` 未过滤存活对象**（删除后闪退族，§3.3） | 构建相位脚本 + pre-commit | `BuildScripts/foreach_managed_object_guard.py`（2026-12-05 起扫描范围含 `HoloMac/`；2026-12-16 随 1.2.2 线上 TaskDetailView SIGTRAP 扩充规则 2；2026-12-26 随删除账户 `AccountRowItem.id` 真机 SIGTRAP 扩充规则 3 套壳动态 ID 与规则 4 深层 keypath 拦截，并接入 `pre_commit_guard.py` 双卡死） |
| Guards: Test Mount + Banned API | 新测试文件未挂 pbxproj（静默不跑）；**独立脚本式套件没有执行入口（不在自动生成的桥接里，挂了也只编译不执行）**；uniqueKeysWithValues 新增；入口 `.first!`/`try!`/`as!` | 构建相位脚本×2 | `BuildScripts/test_mount_guard.py` + `banned_api_guard.py`（存量基线：`test_mount_baseline.json`/`banned_api_baseline.json`；2026-11-24 两份基线均已收缩为空，此后零容忍。2026-12-05 起 Banned API 的 R1 范围含 `HoloMac/`，R2 的入口链路另含 Mac 启动链与想法工作台；整份只在 DEBUG 编入的自检 / 走查工具不在 R2 范围） |
| Pre-Commit Guard + Coupling Guard | xcstrings 全量重写/词条骤减、CHANGELOG 整覆盖、pbxproj 大规模删除；**模块耦合新增**（非界面层依赖功能界面/数据层依赖服务/功能界面互引/视图直连数据库栈/界面层单例，只减不增） | git hook（三宿主共用）；耦合闸门在有 `.swift` 改动时随钩子执行（约 2 秒，不进构建相位） | `BuildScripts/pre_commit_guard.py` + `coupling_guard.py` + `coupling_baseline.json`（规则与例外写法见开发规范 §17）；放行=`--no-verify` 且提交说明写明原因（耦合闸门不许这样绕） |
| holo_build.py | 构建假成功（管道吃 exit code/缺成功标记）；测试假绿（0 用例/计数不符）；**多会话并发构建抢核、每个任务新开产物目录导致每次全量重编** | 统一包装，**以后跑构建/测试一律走它** | `BuildScripts/holo_build.py`（build/test 模式，test 支持 `--expect N` 计数比对；2026-11-24 增设构建秩序：全机排队锁、低优先级运行、产物目录按工程路径固定复用、`ls`/`gc` 回收闲置目录；同日修正用例计数——Xcode 26.3 起控制台用例行换了格式，旧正则一条都认不出，每次测试都被误判成「执行 0 个用例」） |
| pbxproj_surgery.py | 手改工程文件翻车（锚点空转/ID 撞号/plutil 过但 Xcode 读不了） | 手术工具，**pbxproj 手术一律走它**（备份/断言/lint/-list 四连，失败自动回滚） | `BuildScripts/pbxproj_surgery.py`（`replace` / `insert` / `mount`——`mount --file 路径` 把测试文件四处登记一次到位，`--all-unmounted` 一次挂齐） |
| 后端 purpose 完整性 | 新增对话类 LLM purpose 忘配 reasoningEffort（4 次实锤） | 后端测试 | `HoloBackend/tests/configPurposeCompleteness.test.js` |
| 归档冒烟清单导出 | §8 的「清单不靠自觉」固化 | 发版前跑一次 | `BuildScripts/archive_smoke_list.py` |
| Aesthetic Guard | 圆体数字 / `sparkles` / 旧白卡 / 裸阴影 / 裸系统灰 / 未去灰底 `Form`·`List` / `Toggle` 刷翻转文字色 tint（深色下开关看不出开关） | 构建相位脚本 + pre-commit | `BuildScripts/aesthetic_guard.py`（存量基线 `aesthetic_guard_baseline.json`，只减不增；2026-11-24 设立，12-03 增系统灰两条，12-04 增 R7 `toggleInkTint`；2026-12-05 起扫描范围含 `HoloMac/`——R8 浮空确认菜单对 Mac 豁免（macOS 的 `.confirmationDialog` 是系统原生警示表单，属桌面惯例），`.listStyle(.sidebar)` 原生边栏视为已处理） |
| Swipe Back Guard | **多级页左缘右滑返回铁律（2026-12-18 东林拍板）**：R1 禁在 `NavigationStack` 外部挂返回手势；R2 禁在包裹非模态 `NavigationStack` 或自带栈子视图的外层容器上挂 `.swipeBackToDismiss`；R3 隐藏导航栏的推入页必挂返回手势；R4 `ignoreNavigationStack` 接管页再推子页必显式门控 `isEnabled:`（`SwipeBackNavigationYield` 同步沿真父子链对非栈顶页自动让位） | 构建相位脚本 + pre-commit | `BuildScripts/swipe_back_guard.py`（`run_build_guards.py` + `pre_commit_guard.py`，fail-closed；R1 存量白名单仅 `Views/Health/HealthView.swift` 1 处显式门控；R2/R3/R4 零白名单） |

**Mac 版附注（2026-12-05 随 Mac 版整治设立）**：`HoloMac` target 不挂任何构建相位守门——它源码的守门靠 iOS 构建相位（脚本扫的是磁盘上的文件）与 pre-commit 覆盖，但**编译本身要单独跑**：`holo_build.py build --scheme HoloMac --dest 'platform=macOS'`。iOS 构建全绿、模拟器闸门全过，对 Mac 目标**零证明力**（Mac 目标把 `Holo/` 整个文件夹编进去，共用源码里任何 UIKit 专有写法都会让 Mac 编不过；历史上多次只编 iOS 漏到东林手上）。改了 Mac 会编进来的代码，收口前必须：① 单独跑一次 Mac 构建；② 改到界面的，在 Mac 上实际打开走一遍。Mac 窗口被别的窗口完全盖住或屏幕锁定时，系统不出画面、辅助功能树也读不到窗口内容——调试构建可用 `--args --snapshot`（`HoloMac/Debug/MacDebugWindowSnapshot.swift`：窗口铺满屏幕可用区、离屏落盘到沙盒临时目录、`debug.navCommand` 导航与视图树 dump）；**离屏画面对延伸到标题栏下方的滚动区不可靠**（画成空白），此时以视图树 dump 的尺寸为准，并在能实拍时补拍。

**Mac 日用入口与日用库（2026-12-05 Mac 版拒开实报设立）**：东林从「应用程序」启动的 `/Applications/HoloMac.app` 是他的**日用入口**，日用库在 `~/Library/Containers/com.tangyuxuan.holo-app.mac/Data/Library/Application Support/HoloStore/`（所有 HoloMac 构建同 Bundle ID → 同一个库，不论从哪个 worktree 构建、带不带未提交改动）。新构建只落在产物目录，**不会自动更新这个入口**：凡给 Mac 出包，必须把验证过的包 `ditto` 到 `/Applications/HoloMac.app`（旧包挪进 `~/Library/Application Support/HoloRepairBackups/`，不删）。库跟着「最后一次打开它的最新模型」走：在途线未提交的模型改动（12-05 专注线 `FocusSession`）一旦打开过日用库，库即升级，此后不含该模型文件的任何 Mac 包（干净主线构建、`/Applications` 旧包）打开都会被指纹门禁拒开——**拒开是保护、原库不动**，但 Mac 恢复页唯一的「从 iCloud 重新拉取」按钮是给库损坏场景的，**版本落后时不要点**（旧模型重拉新结构数据有风险）；该线须在作战板挂账直到提交，出新包后重新同步入口。东林报「Mac 打不开」的排查口令：`ps` 看进程路径是不是 `/Applications/HoloMac.app`、包的构建时间与其认不认识新表（`strings -a HoloMac.debug.dylib | grep -c <实体名>`）、`/usr/bin/log show --predicate 'subsystem == "com.holo.app" AND category == "CoreDataRecovery"'` 看拒开记录。注意「根治」分层：10-26 根治的是「打不开时不丢数据」，11-05 根治的是「升级不被误拦」，入口同步此前无人处理。**让东林在 Xcode 里 Run 之前先核实两件事**（12-05 15:29 二次实报：他按指引 Run 被签名拦下）：① Xcode 登录着 Apple 账号——`defaults read com.apple.dt.Xcode DVTDeveloperAccountManagerAppleIDLists` 的列表非空，Xcode 日志报 `No Accounts` 即为空；② 在途改动没有给 entitlements 加新能力（加了就必须联网重新签发描述文件 = 必须有账号，没有绕法）。两条任一不满足，就别写「你 Run 一次试试」这种指引。

**新增长守门规矩**：新守门脚本必须带 fail-closed（读不到文件/数量异常=失败）、存量用基线/白名单挂账制（不塞代码）、上线三连自验；守门自身 bug 也要修（holo_build 首版 summary 重复计数 bug 即上线当天被抓修——守门也需要被验证）。

## 10. 最低支持系统冷启动红线（2026-12-10 随 iOS 17 启动即崩设立）

**原则：工程里写的「最低支持 iOS 17」只是一个数字；它为真的唯一证据，是那个版本的系统上真的把 App 打开过。**

- 事故实录：全部构建闸门、单测、界面走查、发版走查都只在本机唯一的 iOS 26 模拟器上跑；1.1.7 起的发版在 iOS 17 上启动 0.3 秒即崩，无人知晓（实跑复现的是 1.2.1；1.1.7–1.2.0 各发版分支带同一编译设置，按此推断同样受影响，未逐版实跑）。产品埋点对此完全失明——崩在启动的用户一条事件都传不上来，后台「近 8 天 73 次使用全部正常收场」与「iOS 17 用户 100% 打不开」同时为真（旁证是后台自始至终没有一台 iOS 17/18 设备连上来）。
- **发版闸门（硬闸门）**：归档前，用**要归档的那份代码**出的包，在**最低支持系统**的模拟器上做一次全新安装冷启动——进程 30 秒后仍存活、首屏（新手引导或首页）真的出现。跑不过不许归档。当前最低支持：iOS/iPadOS 17.0、HoloMac macOS 14.0（以 `project.pbxproj` 的 `*_DEPLOYMENT_TARGET` 为准，调高最低系统时本闸门的靶子随之调高）。
- **两条路都要测**：①全新安装；②**覆盖安装**——先装旧版打开一次，再覆盖装修复版。②不是可选项：本次修复版在全新安装下是好的，但崩溃版留下的半截空库文件会让覆盖安装停在「存储打不开」，只测①会把这种问题直接放上线。
- **操作口径**（无头模拟器，全程不开窗口；专用机，不用共用的验证机）：

```bash
# 运行时只需装一次（约 7–9G）；版本号取最低支持系统，17.5 对应 iOS 17.5
xcodebuild -downloadPlatform iOS -buildVersion 17.5
xcrun simctl list runtimes | grep iOS   # 取运行时编号，如 com.apple.CoreSimulator.SimRuntime.iOS-17-5
xcrun simctl create "Holo-iOS175-15ProMax" com.apple.CoreSimulator.SimDeviceType.iPhone-15-Pro-Max com.apple.CoreSimulator.SimRuntime.iOS-17-5
xcrun simctl boot <UDID>     # 冷启动 20–30 秒
cd "Holo/Holo APP/Holo" && python3 BuildScripts/holo_build.py build --config Release   # 走统一包装，不手跑 xcodebuild
xcrun simctl install <UDID> /tmp/holo_dd/<目录>/Build/Products/Release-iphonesimulator/Holo.app
xcrun simctl launch <UDID> com.holo.Holo && sleep 30 && ps -axo pid,etime,command | grep "Holo.app/Holo$" | grep -v grep
xcrun simctl io <UDID> screenshot /tmp/holo-sim/min-os.png   # 截图后判读首屏
```

- **崩了怎么取证**：老系统模拟器不一定落 `.ips`。先看系统日志里的退出信号——`xcrun simctl spawn <UDID> log show --last 5m --predicate 'process == "runningboardd"' | grep -E "exited|termination reported"`；要调用栈则 `xcrun simctl launch --wait-for-debugger <UDID> com.holo.Holo`（完整参数名、放在 UDID 之前）后 `lldb -b -o "process attach --pid <PID>" -o continue -k "register read lr" -k "image lookup -a \$lr"`——跳空地址型崩溃打不出 `bt`，靠返回地址 `lr` 定位。日志含中文时 `log show` 会输出 `\M-x` 转义，别在转码上耗时间，直接回源码找提示文案。
- **触发条件（比发版更频繁）**：动 §3 陷阱 11 列的编译/语言特性开关、升级 Xcode、调高或声称调低 `*_DEPLOYMENT_TARGET`、改 App 启动链与数据库装载（`CoreDataStack` / `HoloApp.init`）时，合入前就在最低支持系统上冷启动一次。
- **范围边界**：本闸门只证明「最低系统能启动」，不替代 §1 五大入口走查、§8 归档窗口重跑与真机门禁；模拟器绿灯对真机问题仍无证明力（§3 陷阱 10）。iOS 17 与 26 之间还有 18、19、25 等版本，本闸门按「最低 + 常用」两点覆盖，不承诺逐版本。
- **现状如实说明**：本闸门目前是**流程闸门**，靠发版清单执行，尚未做成 §9 那样的机器守门（机器化需要常驻最低系统运行时与专用机，待立项）。

---

*最后更新：2026-12-18（§9 增 `Swipe Back Guard` 多级页右滑返回四条铁律，构建相位 + pre-commit 双卡死）；上一次：2026-12-10（§10 最低支持系统冷启动红线 + §3 陷阱 11「编译设置引入对新系统函数的依赖」，随 iOS 17 启动即崩事故设立）；上一次：2026-12-05（§9 三个守门的扫描范围扩到 `HoloMac/`，并增「Mac 版附注」：Mac 目标单独构建与实跑、`--snapshot` 走查手段与离屏画面的局限，随 Mac 版整治设立；同日增「Mac 日用入口与日用库」：出包必须同步 `/Applications/HoloMac.app`、在途模型改动升级日用库后的挂账与禁点重拉、排查口令，由东林实报「Mac 又打不开」设立——入口是 10-30 旧包）；上一次：2026-12-04（§9 补 Aesthetic Guard 行并新增 R7 `toggleInkTint`：Toggle 禁刷翻转文字/墨色 tint，随深色模式开关撞色实报设立）；上一次：2026-11-26（§4 增「东林日用设备恒装最新开发包：排查先拿证据，禁拿『没装新包』当解释」，由记忆档入册）；更早：2026-11-24（技术优化一轮：§9 增 Coupling Guard 耦合只减不增、Test Mount 增「独立脚本式套件必须有测试类」规则、holo_build 增构建秩序、pbxproj_surgery 增 mount；历史：1116 删主题真机闪退根治随案：§3.3 renderable 防线 + §9 机器守门清单（ForEach Guard/TestMount/BannedAPI/pre-commit/holo_build/pbxproj 手术/后端 purpose/归档清单八件）；1112 §8 归档窗口重跑 + Weight Guard 规则 5；1024 §6 推广全库；1022 §6 ChatView；0925 §7；0923 §6）*
