# M02 — CloudKit 同步、多设备冲突、删除传播、重复修复 审计报告

- 审计日期：2026-12-22；只读审计，未改任何业务代码，未跑构建/测试/模拟器
- 基线：分支 `1.2.5` 工作区当前内容（含其他会话未提交改动）
- 源码根（下文路径均相对此）：`Holo/Holo APP/Holo/`
- 证据等级口径：**已复现**（本次未做任何真机/模拟器复现，故无此项）｜**代码确定**（读实现即可下结论）｜**理论风险**（机制上成立，但是否在真机发生取决于未验证的条件）｜**尚未验证**
- 重要说明：`NSPersistentCloudKitContainer` 的冲突/删除/账号切换语义是苹果框架行为，本次只能按公开资料与社区共识描述，**没有在真机上验证**，相关条目一律降级标注。

---

## 1. 同步架构与生命周期地图

### 1.1 容器与开关

| 项 | 事实 | 位置 |
|---|---|---|
| 容器 | 单一 `NSPersistentCloudKitContainer(name: "HoloDataModel")`，容器 ID `iCloud.com.tangyuxuan.Holo` | `Holo/Models/CoreDataStack.swift:94-115` |
| 开关 | 模拟器一律降级为普通 `NSPersistentContainer`（无同步）；Debug 包看描述文件是否含 CloudKit 与容器 ID | `Holo/Services/Sync/ICloudSyncStatusService.swift:53-98` |
| 环境 | 开发签名连 Development，正式渠道连 Production，两库互不可见 | 同上 `:24-51` |
| 历史 | 开了 `NSPersistentHistoryTrackingKey` 与 `NSPersistentStoreRemoteChangeNotificationPostOptionKey`；**全仓没有任何历史清理（deleteHistory）代码** | `CoreDataStack.swift:108-109` |
| 配置 | 没有建任何 model configuration，**主库全部实体都走默认配置，即全部进同步** | `CoreDataStack.swift:696-744` |
| 唯一约束 | 全仓 **没有一处 `uniquenessConstraints`**（CloudKit 不允许），唯一性完全靠业务层的 `id`（UUID）属性 + 各读路径自行去重 | grep 全仓为空；红线 `quality-redlines.md:32` 明确要求 `uniquingKeysWith` |
| 合并策略 | viewContext 与 `newBackgroundContext()` 为 `NSMergeByPropertyObjectTrumpMergePolicy`，自动合并父上下文变更 | `CoreDataStack.swift:133-134, 906-910` |

### 1.2 哪些数据同步、哪些不同步

| 数据 | 是否同步 | 依据 |
|---|---|---|
| 主库全部实体（交易/账户/分类/预算/任务/习惯/想法/对话/目标/纪念日/专注/回收站批次/贴纸/购物明细…，UUID 主键实体 38 个 + 若干无 id 实体） | ✅ 同步 | 默认配置即全量；`GlobalDuplicateRepair.swift:38-43` |
| 任务/想法附件**图片本体** | ✅ 同步（二进制存在 Core Data 行里） | `CoreDataStack+TodoEntities.swift`（TaskAttachment 含 binary）、`TodoRepository+Attachments.swift:24` |
| 旧版文件式附件（`Documents/Attachments/{taskId}/`，仅历史数据） | ❌ 不同步 | `Services/AttachmentFileManager.swift:37-46`；`AttachmentGalleryView.swift:77` 注释「优先从 CoreData 二进制加载（新附件）」 |
| 用户头像 | ✅ 同步（external binary） | `CoreDataStack+UserAvatarEntity.swift:34` |
| HoloMemory（AI 记忆）主容器与敏感容器 | ❌ 独立的普通 `NSPersistentContainer`，不上云 | `HoloMemoryPersistenceController.swift:33-46, 83`（注释：不设置 cloudKitContainerOptions）——UI 有说明「健康相关记忆只保存在本机」 |
| UserDefaults 类数据（种子语言、各类迁移标记、同步状态时间、想法标签 emoji、分类归纳样本、本机向量库） | ❌ 不同步 | `ThoughtTagEmojiStore.swift:8`、`CategoryLearnedMapping.swift:11`、`HoloContextEmbeddingStore.swift:10` 等注释自述 |

结论：换机/重装后，**主库业务数据可回，AI 记忆库、旧版文件附件、本机偏好不会回**。AI 记忆的「仅本机」在设置页有文案；旧版文件附件与偏好不同步没有面向用户的说明（尚未逐页核对，见 §5）。

### 1.3 多设备生命周期

1. **启动**：`prepareIfNeeded` → 后台建容器 → 打开前只读「指纹预检」（实体集合/版本哈希不一致就拒开，原库保留）→ 增量升级先做一致性备份 → 加载 → viewContext 配置（`CoreDataStack.swift:91-140, 193-222, 348-380`）。
2. **种子**：各仓库 `setup()` 时按「本地为空」判断新用户并铺默认数据（账户 `Account+CoreDataProperties.swift:68-96`、分类 `Category+CoreDataProperties.swift:516-556`、首页图标、欢迎笔记）。
3. **同步事件**：`ICloudSyncStatusService` 监听 `eventChangedNotification`，按 upload/download 两向分别记成功时间与错误（持久化到 UserDefaults）；`CloudImportRelay` 只认主容器「import 成功结束」并防抖广播 `holoCloudDataDidSync` 让各模块重拉。
4. **远端变更后的自修复**：`FinanceRepository` 监听 `NSPersistentStoreRemoteChange`，防抖 3s 后在后台 context 跑一整轮 `runRepairPass`（`FinanceRepository.swift:83-104, 180-290`），顺序为：`SeedRevivalRepair` → `CategoryOrphanRepair` → `CategoryParentRepairService` → 财务/习惯/想法三个手写副本修复 → `GlobalDuplicateRepair`。启动时强制跑一轮，冷却 60s，单工作者。
5. **小组件**：扩展进程用普通 `NSPersistentContainer` 直接读写 App Group 同一个库文件（带历史跟踪、先过指纹预检），**CloudKit 镜像只由主 App 进程驱动**（`HoloWidgets/HoloWidgetIntents.swift:4-50`）。
6. **Mac**：不碰 App Group，私有目录独立本地库，靠 CloudKit 同步（`CoreDataStack.swift:752-770`）。
7. **兜底通路**：设置页「从 iCloud 重新拉取全部数据」= 备份本机三件套 → 重建空库 → 框架自动全量导入（`CoreDataStack.swift:492-594`、`CloudRepullService.swift`）。

### 1.4 唯一性与删除传播靠什么

- **唯一性**：没有数据库约束。两条「同 id 不同行」被视为「同步副本」，由副本修复引擎在**内容完全一致**时合并（保留 recordName 排序最小的一行，双端确定性），内容不一致则只计数不动（`GlobalDuplicateRepair.swift:94-115`）。
- **删除**：绝大多数域用**软删除**（`deletedAt`/`deletedBatchId`，`SoftDeletableCore.swift:32-40`），即删除是一条普通字段修改，随记录一起同步；回收站「彻底删除」、副本修复、误种清理、账户合并是**硬删除**（`context.delete`），由框架把删除传到云端。
- **墓碑**：只有贴纸体系有显式墓碑实体 `VisualAssetTombstone`；其余实体靠软删字段或框架自带的删除传播，没有应用层 tombstone。
- **冲突仲裁**：应用层**没有**任何基于 `updatedAt` 的比较或字段级合并（仅 `UserPreferenceRepository` 等少数「键值对」场景按 `updatedAt` 取最新，`UserPreferenceRepository.swift:62-70`）。实体级冲突全部交给框架。

---

## 2. 问题清单

### M02-01 同类型同名的两个账户，下次启动被自动合并成一个（无提示、不可撤销）

- **证据等级**：代码确定（未真机复现）
- **严重程度**：P1
- **用户会遇到什么**：用户可以建两个都叫「现金」的现金账户、两张都叫「信用卡」的信用卡、或把旧账户归档后新建一个同名的。**下一次启动 App**，较晚创建的那个账户消失，它的流水被挪到较早的那个账户名下；被并掉账户的备注、信用额度、账单日、归档状态、默认标记、排序都没了。没有任何提示，也没有撤销入口。
- **触发条件**：存在两个「未进回收站、type 相同、name 相同」的账户，然后重启 App（或 iCloud 把另一台设备建的账户同步过来后重启）。**归档账户不在排除条件里**。
- **影响范围**：财务账户域；连带交易归属、预算与支出项目的 `accountId`。
- **代码位置**：
  - 合并逻辑 `Holo/Models/Account+CoreDataProperties.swift:199-245`（分组键 = type + name；保留 createdAt 最早；直接 `context.delete`）
  - 调用点 `Holo/Models/FinanceRepository.swift:354`（`seedDefaultData()` 开头，每次启动执行）
  - 新建账户无重名校验 `Holo/Models/FinanceRepository+Accounts.swift:79-118`
- **根因**：该函数是为「重装后种子账户与 iCloud 回流的旧账户并存」写的善后，但它没有区分「种子行」和「用户自己建的行」，用「同名即重复」一刀切。
- **现有保护及为何不够**：`SeedRevivalRepair` 对默认账户的清理是保守的（要求未编辑、无引用、默认名、非默认账户，`SeedRevivalRepair.swift:70-86`），但它在 `repairDuplicateAccounts` **之后**才跑，同名行早已被并掉。没有测试覆盖该函数（全仓 grep 仅此一处调用）。
- **验证证据**：代码阅读；UI 层无重名拦截（`Views/Finance` 下仅标签编辑器有 `.duplicateName`）。
- **推荐修复**：把合并条件收窄到「可证明是种子行」的账户（createdAt ≥ 种子时刻、未编辑、无交易/预算/项目引用、名称在默认名单内），其余同名账户一律不动；或者给种子行加固定 UUID/来源标记，让回流时按 id 走通用副本合并。归档账户必须排除。无需后端发版，无 CloudKit schema 变更。
- **应补回归测试**：(a) 用户自建两个同名同类型账户 → 启动后两行都在；(b) 归档「现金」+ 新建「现金」→ 都在；(c) 种子账户 + 回流的旧账户（含交易）→ 仍能正确合并并改挂。
- **未提交代码/后端**：不涉及未提交改动；无需后端发版。

### M02-02 重装/新设备首启会重新铺一整套默认分类（随机新 UUID），且之后不清理，并会同步到其他设备

- **证据等级**：代码确定（铺种行为）；用户可见结果未真机复现
- **严重程度**：P2
- **用户会遇到什么**：新买一台 iPad 或卸载重装，打开 App 时本地是空的，Holo 立刻把它当新用户，铺满整套默认分类。几分钟后 iCloud 把老数据带回来，结果是：每个默认分类出现两份（名字相同、身份不同）；**用户以前删掉的默认分类又出现了**；改过名/图标的分类会同时存在新旧两版。这些新铺的分类随后被上传，**其他设备上也会多出一套**。
- **触发条件**：任何「本地空库 + CloudKit 可用」的首启，且 iCloud 导入晚于种子落地（常态）。
- **影响范围**：财务分类域；分类选择器、统计分析的饼图层级、AI 记账候选。
- **代码位置**：
  - 分类 `create` 每次生成新 `UUID()`：`Holo/Models/Category+CoreDataProperties.swift:35-56`（第 47 行）
  - 种子只看「本地有没有二级分类」：同文件 `:516-545`
  - 种子入口注释明示不再按名清理：`FinanceRepository.swift:352-353`「不按名称删除不同 UUID 的分类」
  - 清理器明确跳过分类：`Holo/Services/Sync/SeedRevivalRepair.swift:88-90`「分类没有可证明来源的时间字段，不能自动按名称清理」
- **根因**：种子判定只看「本地为空」，不等首次 iCloud 导入；而按名自动删除曾被定性为危险（根 `CHANGELOG.md:995`「继续阻止…危险的按名称自动删除」）后撤掉，留下了空档。
- **现有保护及为何不够**：账户与欢迎笔记有 `SeedRevivalRepair` 兜底，分类没有；副本修复引擎只处理「同 id」，对新 UUID 的种子行无效。文档口径已不一致：根 `CHANGELOG.md:4252` 仍写着验收项「删一个默认分类 → 卸载重装 → 被删的不再回来」，与当前代码不符。
- **推荐修复**（二选一，均需东林拍板）：
  1. 种子延后：账号可用且从未完成过下载（`isInitialSyncPending` 已有现成判定，`ICloudSyncStatusService.swift:220-235`）时，不铺种子，只给空态提示；等首次 import 成功或超时（例如 10 分钟）再铺。
  2. 种子身份固化：默认分类改用「按名称+层级推导的固定 UUID」（v5 版 UUID 可由名称确定），这样回流的是同 id 行，直接走现有副本合并；用户删过的默认分类因为云端没有该行、本地种子行随后……仍会留下，所以方案 2 需配合「有老用户铁证时清理无引用的默认分类」。
  无论哪种，都不要恢复「按名称自动删除」。
- **应补回归测试**：(a) 空库首启 → 模拟 import 带回已删除部分默认分类的老库 → 最终分类清单与老库一致；(b) 新设备首启期间记的账在回流后归属正确。
- **未提交代码/后端**：不涉及；无需后端发版。

### M02-03 「从 iCloud 重新拉取」的备份只有一份，关掉结果页后就再也恢复不了，下次进入会被直接销毁

- **证据等级**：代码确定
- **严重程度**：P2
- **用户会遇到什么**：确认弹窗写的是「开始前会自动备份本机数据，完成后可一键恢复」。但用户点了「完成」离开结果页后，这份备份就没有任何入口能找回；下次再点「重新拉取」，一进入页面**立刻开始新一轮拉取**，旧备份在备份新库之前就被删除。如果本机当时还有**没上传成功的改动**（离线记的账、小组件打的卡、iCloud 满了导致的上传失败），这些改动只存在于那份备份里，随着第二次拉取永久丢失。
- **触发条件**：做过两次重新拉取；或做过一次后关闭页面，之后想反悔。
- **影响范围**：主库全部实体。
- **代码位置**：
  - 只保留一份、且「先删旧再备新」：`CoreDataStack.swift:510-511, 587-594`
  - 页面 `.idle` 态内容为空，入口 `.task` 无条件调用 `start()`：`Holo/Views/Settings/CloudRepullView.swift:56-60`；`Holo/Views/Settings/SettingsICloudSyncSection.swift:322-327, 334-337`
  - `start()` 对 `.idle` 直接放行：`CloudRepullService.swift:104-110`
  - 无前置检查：未检查账号状态、上传方向是否有未解除错误、是否有待上传改动
- **根因**：`CloudRepullService.dismiss()` 的注释写的是「备份保留，仍可从入口再次进入时提示可恢复」，但入口侧的「提示可恢复」没有实现。
- **现有保护及为何不够**：备份三件套完整性校验与失败回滚做得扎实（`CoreDataStack.swift:511-516, 572-585`）；但备份的生命周期管理缺失。
- **推荐修复**：
  1. 入口先看 `CloudRepullService.shared.backupFiles` 非空 → 显示「上次拉取前的备份仍在，恢复 / 丢弃并重新拉取」；
  2. 旧备份改为「新备份成功后再删」，或保留最近两份；
  3. 开始前检查：`lastErrorDirection == "export"` 或账号非 available 时阻止并说明原因；
  4. 确认弹窗如实写明「尚未上传到 iCloud 的改动不会出现在拉取结果里」。
- **应补回归测试**：(a) 完成后 dismiss → 再次进入不自动 start，而是提示可恢复；(b) 第二次拉取失败时第一次的备份仍在；(c) 上传方向有错误时拒绝启动。
- **未提交代码/后端**：不涉及；无需后端发版。

### M02-04 「拉取完成」的判定可能提前，报告里的数字偏小

- **证据等级**：理论风险
- **严重程度**：P3
- **用户会遇到什么**：数据量大时，系统会分好几轮下发。Holo 只要看到**一轮**下载成功、且连续 9 秒（3 次 × 3 秒）数量不变，就宣布「拉取完成」并给出前后对照。此时后续轮次还在路上，用户看到「交易 1,200（拉取前 4,800）」会以为丢了数据，点「恢复备份」反而中断了正常导入。
- **触发条件**：数万条记录的全量导入；或弱网下轮次间隔超过 9 秒。
- **代码位置**：`CloudRepullService.swift:75-88`（任一 import 成功即置 `importCompleted`，且未按容器过滤，HoloMemory 等其他容器的同名通知也会命中）、`:162-199`
- **现有保护**：超时 10 分钟如实报「已收到的数据保留」；数据本身不会丢，只是报告时点与文案误导。
- **推荐修复**：以「import 事件结束后连续 N 秒无新 import 事件且计数稳定」为准；观察者加容器过滤（与 `CloudImportRelay` 同款）；报告页加一句「数量仍可能继续增加」。
- **应补回归测试**：两轮 import 之间间隔 > 9s 的序列不会被判稳；非主容器事件不计入。
- **未提交代码/后端**：不涉及；无需后端发版。

### M02-05 同一条记录「一台设备删、另一台离线改」的结果完全由苹果框架决定，应用没有任何仲裁

- **证据等级**：理论风险（框架语义未真机验证）
- **严重程度**：P2
- **用户会遇到什么**：典型场景——iPhone 上把一条想法/一个任务/一笔账删了（进回收站），iPad 当时没网、正在编辑同一条，iPad 联网后：要么这条**从回收站里回来了**（删除被撤销），要么 iPad 上刚改的内容**被抹掉**。两个结果都是「整条记录谁后上传谁赢」，不是「改的保留、删除的也保留」。
- **触发条件**：两台设备对同一记录在同步前分别做删除与编辑。
- **代码位置**：无应用层冲突处理；`CoreDataStack.swift:111-115` 仅配置了容器选项。
- **根因**：`NSPersistentCloudKitContainer` 是「记录级」冲突（整条 CKRecord），不是字段级。软删除把删除变成了字段修改，避免了「硬删除被离线修改复活成僵尸记录」这一类最糟情况，但软删与编辑仍会互相覆盖。
- **现有保护及为何够/不够**：软删除是有效的前置防护（值得保留）；对硬删除路径（回收站彻底删除、账户合并、副本修复、偏好重复行清理）没有防护。
- **推荐修复**：
  1. 先做一次真机验证（两台设备离线交叉操作 6 个核心域：想法/任务/交易/习惯/纪念日/目标），把实际结果记入踩坑速查表；
  2. 若确认存在「编辑覆盖删除」：回收站保留期内不硬删，恢复入口里加「这条在另一台设备上被修改过」的提示；
  3. 高价值域（想法正文）考虑在保存时把 `updatedAt` 与编辑开始时快照比对，发现远端已更新就提示而不是静默覆盖。
- **应补回归测试**：无法在模拟器覆盖（模拟器无 CloudKit）；应建立「真机双设备回归清单」作为发版闸门之一。
- **未提交代码/后端**：不涉及；无需后端发版。

### M02-06 iCloud 退出登录 / 切换账号时没有任何应用层处理

- **证据等级**：尚未验证（框架行为）+ 代码确定（应用无处理）
- **严重程度**：P2
- **用户会遇到什么**：用户换了 Apple ID 或临时退出 iCloud。Holo 只在设置页把状态显示成「未登录 iCloud」，没有全局限度的提示，也不会在退出前提醒「本机有数据尚未备份」。切换账号后本机库里的旧账号数据是被框架清掉还是保留，**本次无法从代码确认**。
- **触发条件**：系统设置里退出或切换 iCloud 账号。
- **代码位置**：全仓只有 `HoloBackendAIProvider.swift:1032-1037` 监听了 `.CKAccountChanged`，用途是刷新后端鉴权头，与数据无关；`ICloudSyncStatusService` 不监听账号变化，只在打开设置/启动时查一次。
- **现有保护**：升级前一致性备份、重拉备份等是文件级备份，不覆盖此场景。
- **推荐修复**：监听 `CKAccountChanged`，账号变为「不可用/变更」时：(a) 首页顶部给一条常驻提示「iCloud 未登录，数据只保存在本机」；(b) 提供一键「导出全量备份」；(c) 真机验证框架在换账号时对本库的处理并记录。
- **应补回归测试**：状态机纯函数测试（账号变化 → 提示状态），加真机清单。
- **未提交代码/后端**：不涉及；无需后端发版。

### M02-07 孤儿分类修复会把「另一台设备刚删掉的父分类」自动复活

- **证据等级**：代码确定（行为）+ 理论风险（多设备触发路径）
- **严重程度**：P2
- **用户会遇到什么**：iPhone 上删除一个一级分类（连同其下二级分类进回收站）。iPad 收到同步时如果**先收到父分类的删除、后收到子分类的删除**，Holo 的自动修复会看到「活着的子分类 + 已删的父分类」，判定为异常并**把父分类恢复**、再上传。结果是 iPhone 上那个父分类又回来了，子分类却已删除。
- **触发条件**：远端变更防抖 3s 后恰好处于「父已到、子未到」的窗口；分类父子关系是 `parentId` 普通字段（非 Core Data 关系），框架不保证顺序。
- **代码位置**：`Holo/Services/Sync/CategoryOrphanRepair.swift:50-60`；触发链 `FinanceRepository.swift:96-104, 183-193`
- **现有保护及为何不够**：同 id 多行时优先取活行（`:41-48`）是对的，但不覆盖「子分类行尚未到达」的情形；修复不看 `updatedAt`，也不区分「回收站部分恢复」与「远端删除中途」。
- **推荐修复**：修复条件加「父分类 `deletedAt` 距今超过一个宽限期（如 10 分钟）」或「该子分类本身也在回收站批次里」；仅在用户显式执行「回收站部分恢复」后主动联动恢复父级，而不是每轮扫描都做。
- **应补回归测试**：父软删 + 子未删且 `deletedAt` 很新 → 不恢复；`deletedAt` 很旧 → 恢复；回收站恢复子 → 联动恢复父。
- **未提交代码/后端**：不涉及；无需后端发版。

### M02-08 每次远端变更都触发「全库全字段加载」的副本扫描，且同步历史永不清理

- **证据等级**：代码确定（成本机制）；对 3~5 年数据量的实际影响尚未验证
- **严重程度**：P2（长期）/ 当前 P3
- **用户会遇到什么**：数据越多，同步期间 App 越容易发烫、卡顿、被系统杀后台（杀后台=同步中断、要等下次打开）。不会直接丢数据，但会拉长「改动上传到 iCloud」的时间窗，间接放大 M02-03、M02-09 的风险。
- **触发条件**：任何远端变更（本地保存也会发 `NSPersistentStoreRemoteChange`），冷却 60s。
- **代码位置**：
  - 全表 `returnsObjectsAsFaults = false` 逐实体取全量：`GlobalDuplicateRepair.swift:83-85`（38 个实体），财务/习惯/想法三个手写修复器同样全量
  - 触发与冷却：`FinanceRepository.swift:118-161`
  - 历史无清理：全仓无 `deleteHistory`
- **现有保护**：单工作者门禁、60s 冷却、后台 context、按域精准通知，都做得对；但扫描本身是 O(全库)。
- **推荐修复**：
  1. 改用 `NSFetchRequest` 的 `propertiesToFetch` + 按 `id` 分组计数（`NSFetchRequest.resultType = .dictionaryResultType` + `propertiesToGroupBy`）先找出重复 id，再只加载重复组；
  2. 用 `NSPersistentHistoryChangeRequest` 只处理自上次 token 以来变化的实体；
  3. 增加持久化历史清理（保留最近 N 天，并保存各消费者的 token）——需先盘点 `ThoughtSemanticChangeFeed`、`HoloKnowledgeInvalidationService` 等历史消费者。
- **应补回归测试**：10 万行量级下扫描耗时/峰值内存基准；清理历史后各消费者仍能拿到增量。
- **未提交代码/后端**：不涉及；无需后端发版。

### M02-09 小组件/快捷指令的改动在主 App 没运行时不会上传

- **证据等级**：代码确定（机制）
- **严重程度**：P3
- **用户会遇到什么**：在桌面小组件上打卡、勾待办，数据立刻写进了本机共享库，但**只有主 App 被打开后**才会开始上传。如果用户几天没打开 App，这期间换机/丢手机/重装，这些打卡与勾选不会回来；另一台设备也看不到。
- **触发条件**：主 App 进程未运行或长期未被打开。
- **代码位置**：`HoloWidgets/HoloWidgetIntents.swift:4-50`（注释自述「CloudKit 镜像仍由主 App 进程驱动；这里只开普通容器」）
- **现有保护**：共享库 + 历史跟踪保证主 App 一启动就能补传；无丢失本地数据的路径。
- **推荐修复**：接受为设计约束并在小组件说明里写明；如要改善，可在主 App 进入后台时申请一小段后台任务让框架完成一轮导出（需评估耗电）。
- **应补回归测试**：主 App 冷启动后能拾取扩展进程写入的变更（可用同一进程内两容器模拟）。
- **未提交代码/后端**：不涉及；无需后端发版。

### M02-10 没有 CloudKit 模型兼容性自动闸门：一个不兼容的新实体会让全量用户停同步

- **证据等级**：代码确定（闸门缺失）；后果为理论风险
- **严重程度**：P2（发版风险）
- **用户会遇到什么**：未来某个版本新增一张表，只要有一项 CloudKit 不支持的写法（无默认值的非可选属性、无 inverse 的关系、不支持的字段类型等），上线后所有用户的 iCloud 同步在 setup 阶段整体失败，表现为「数据不再更新到其他设备」，且没有任何提示。
- **触发条件**：新增/修改实体且未在真机 Development 验证。
- **代码位置**：`validateCloudKitSchemaDryRun()` 仅 DEBUG 且无人调用 `CoreDataStack.swift:940-948`；显式上报仅开发期环境变量触发 `CloudKitSchemaInitializer.swift:39-51`；`HoloTests` 中无 dryRun 测试；`CloudKitSchemaStartupStandaloneTests` 只测「不回主线程」。
- **现有保护**：发版前真机推 Development 的人工流程；指纹预检只保护本地迁移，不保护 schema 兼容。
- **推荐修复**：在发版 playbook 固化一条「新增/修改实体必须真机跑一次 `initializeCloudKitSchema(.dryRun)` 并留档」，并把它写进 `quality-redlines.md` §9 清单；可加一个「只在真机 Debug 构建执行」的预检入口。
- **应补回归测试**：真机 dryRun 步骤（不能进模拟器单测）。
- **未提交代码/后端**：不涉及；无需后端发版。

---

## 3. 已核实无问题的点

- **共享库迁移乒乓**（2026-10-26 事故）：打开前只读指纹预检拒绝未知差异、升级前一致性备份、小组件进程同样走预检且绝不迁移——三层到位（`CoreDataStack.swift:161-222, 346-380`；`HoloWidgetIntents.swift:23-50`）。
- **副本修复引擎的合并规则**：只合并「id 相同且内容全等」的组；保留项按云端 recordName 排序（双端确定性，不会互删）；子行先改挂再删副本；附件文件从不删；每实体独立 save 可回滚；幂等（合并后组内只剩一行）。不会把用户故意建的两条「内容不同」的记录误合并（`GlobalDuplicateRepair.swift:87-160`）。
- **同步错误呈现**：iCloud 满逐层拆包识别、上传/下载错误分开挂、错误持久化重启不丢、手动同步以真实事件为准不以「已递交」冒充成功（`CloudKitSyncErrorAnalyzer.swift`、`ICloudSyncStatusService.swift:430-558`）。
- **`CloudImportRelay`** 只认主容器、只认成功结束、事件 ID 去重、合并窗口有上限，不会因 HoloMemory 容器事件触发全模块重拉。
- **重拉备份的完整性**：三件套没挪干净就整体回滚并抛错，绝不在中间态重建空库（`CoreDataStack.swift:511-516`）。
- **重装误种的账户与欢迎笔记**：`SeedRevivalRepair` 以「createdAt 早于种子时刻」为铁证，只清未编辑、无引用的行，分类按设计不清（见 M02-02）。
- **偏好/首页图标/分类学习**：已从 UserDefaults 迁入同步实体；键值对多行按 `updatedAt` 取最新并清重（`UserPreferenceRepository.swift:62-116`）。
- **无唯一约束**是 CloudKit 的硬性要求，红线已要求读路径 `uniquingKeysWith`，设计与红线一致。
- **Mac 端**独立库，不受 App Group 跨进程迁移影响。
- **配额超限、操作被取消**区分正确：取消不记错、不算失败。

## 4. 测试覆盖缺口清单

现有相关测试：`ICloudSyncStatusServiceTests`、`CloudKitRuntimeAvailabilityTests`、`CloudRepullServiceTests`、`CategoryOrphanRepairTests`、`WelcomeNoteSeedTests`、`HoloSyncSchedulingTests`、四个 `*DuplicateRepairStandaloneTests`、`StoreRelocationStandaloneTests`、`CloudKitSchemaStartupStandaloneTests`。

| 缺口 | 说明 |
|---|---|
| 多设备冲突 | **零覆盖**。所有测试都是单容器；没有任何「两个 store 互相倒入」的模拟。建议建一个双 `NSPersistentContainer`（内存库）+ 手工「导出/导入行」的测试夹具，至少覆盖：A 删 B 改、A 改字段 1 B 改字段 2、双方离线新建同 id、一方硬删一方软删 |
| `Account.repairDuplicateAccounts` | **无任何测试**（M02-01） |
| 分类种子回流 | `WelcomeNoteSeedTests` 覆盖欢迎笔记；分类「新设备首启铺种 + 回流」无测试（M02-02） |
| 重拉备份生命周期 | `CloudRepullServiceTests` 只测纯函数；dismiss 后再进入、第二次拉取、旧备份保留无测试（M02-03） |
| 完成判定 | `importStreamStabilized` 只测单轮；多轮间隔未测（M02-04） |
| 账号变更 | `CKAccountChanged` → 数据层行为无测试（M02-06） |
| 孤儿修复时序 | 现有测试只测「活子死父 → 恢复」，没有「远端删除中途」的反例（M02-07） |
| 大数据量 | 副本扫描、历史表增长无基准测试（M02-08） |
| schema 兼容 | 无 dryRun；发版清单无强制步骤（M02-10） |
| 非主容器事件过滤 | `CloudRepullService` 的观察者未过滤容器，无测试 |

## 5. 没能查完的部分（如实列出）

1. **框架冲突/删除/账号切换的真实语义**未在真机验证，M02-05、M02-06 的用户可见结果是基于公开资料与社区共识的推断。
2. **CloudKit 模型兼容性**未逐实体枚举（约 60+ 实体）：无 inverse 的关系、非可选属性缺默认值、`defaultValue` 依赖时间等，只确认了「没有唯一约束」这一项。
3. **`DataImportService` / `FinanceRepository+Import` 的导入合并**（是否按时间戳整体取舍、是否覆盖较新数据）未读，属 M01/M04 交叉。
4. **回收站「彻底删除」「清空批次」**的硬删除路径与 `RecycleBinRestoreEngine` 的冲突预检实现未逐行读（根 CHANGELOG 称有「内容撞车预检」，未核实代码）。
5. **pbxproj 目标成员关系**：新增实体文件是否同时进了 Holo / HoloWidgets / HoloMac 三个目标未核对（缺了会导致小组件拒开，属安全失败，但仍需核对）。
6. **HoloMemory 两容器**、**对话消息（ChatMessage）**大字段同步对配额的影响未查。
7. **旧版文件附件**在新设备上的实际呈现（占位图/报错/静默空白）未查；用户是否被告知「附件不同步」未逐页核对。
8. **`CategoryLearningStore`、`ThoughtSemanticChangeFeed`、`HoloKnowledgeInvalidationService`** 对持久化历史的依赖细节未读，历史清理方案需先补这块。
9. **change token 过期**：框架会自动全量重导，应用侧会因此触发多轮副本扫描与模块重拉，性能影响未量化。
10. 所有结论均未运行任何测试或构建验证。
