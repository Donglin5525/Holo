# M01 — Core Data 栈、迁移、并发写入、回收站、导入导出 审计报告

- 审计日期：2026-12-22；基线：分支 `1.2.5`，读的是工作区当前内容
- 方式：纯只读代码审计（未跑构建/测试/模拟器，未碰 CloudKit）。凡写「代码确定」= 逐行读过实现；写「尚未验证」= 需要实测才能下结论
- 源码根（下称 SRC）：`Holo/Holo APP/Holo/Holo/`，路径均相对 SRC
- 本报告不涉及未提交的业务代码：`git status` 显示在途改动里没有 `CoreDataStack*.swift` / `RecycleBin*.swift` / `DataExport*` / `DataImport*` / `AccountDataDeletionService` / `AttachmentFileManager`；`ThoughtRepository+EditorCommit.swift` 有在途改动（属 M07），本报告未依赖它
- 所有结论均不需要后端发版（唯一跨端项见 X-01）

---

## 1. 数据生命周期地图（本模块）

### 1.1 库在哪、谁在开

| 库 | 位置 | 打开者 | 说明 |
|---|---|---|---|
| 主库 `HoloDataModel.sqlite` | iOS：App Group `group.com.tangyuxuan.holo-app`；Mac：`~/Library/Application Support/HoloStore`（`CoreDataStack.swift:752-770`） | 主 App（`NSPersistentCloudKitContainer`，`:96`）、小组件（普通 `NSPersistentContainer`，`HoloWidgets/HoloWidgetIntents.swift:27-49`） | 小组件进程先走同一个只读指纹预检，不一致就拒开（`HoloWidgetIntents.swift:41-51`） |
| 长期记忆主库 / 敏感库 | `HoloMemoryMain.sqlite` / `HoloSensitiveMemory.sqlite`（`HoloMemoryPersistenceController.swift:28-52`） | 仅主 App | 不镜像 CloudKit；迁移前自动快照，保留最新 2 份 / 14 天（`:100-104`） |
| 附件文件 | `Documents/Attachments/{所有者ID}/`（`AttachmentFileManager.swift:38-46`） | — | 仅本机，不同步；新附件图片本体已入库（见 §3-H） |

### 1.2 启动 → 打开库（`CoreDataStack.swift:348-380`）

1. 决定库位置：共享区有库用共享区；只有旧址（<1.0.3 的 Documents）有库则整体搬过去，失败留在旧址（`:780-805`）
2. 只读指纹预检 `evaluateStorePreload`（`:193-222`）：
   - 文件不存在 → 新库
   - 文件在但一张用户表都没有（建库半途被杀的空壳）→ 按新库（`:297-310`，12-10 事故后加）
   - 读不出模型指纹 → **拒开**
   - 指纹一致 / 纯加表 / 登记簿认得的旧形态 / SQLite 列级核验的纯增量 → 放行
   - 其余（删表、删列、改类型、旧版打开新版库）→ **拒开**
3. 放行且非一致 → 先用 SQLite 备份 API 做一致性快照到 `StoreUpgradeBackups/pre-upgrade-<UUID>/`，备份失败就停止装载（`:361-370`、`CoreDataStoreUpgrade.swift:420-472`）
4. `loadPersistentStores` → 成功后主线程配 viewContext（`automaticallyMergesChangesFromParent = true`、`NSMergeByPropertyObjectTrumpMergePolicy`，`:132-136`）→ 置就绪
5. 任何失败：原库原地保留，唤醒等待方，用户看到「存储暂时打不开」页（`StoreConflictRecoveryGate.swift:44-74`）

### 1.3 模型与升级簿

- 模型程序化建模，全进程唯一实例，每次启动重建一次（`CoreDataStack.swift:665-744`）
- 升级登记簿 `propertyHistory`（`CoreDataStoreUpgrade.swift:33-85`）14 批，最后一批「账户间转账与手续费关联」
- 三道机器闸门：`test_schemaTripwire_currentModelMatchesSnapshot`（改了结构不更新快照必红）、`test_registeredProperties_existAndAreAdditiveSafe`、`test_registeredShapes_matchRealHistoricalStores`（`HoloTests/Models/CoreDataStoreRecoveryTests.swift:379-436`）
- 登记漏了也不致命：11-26 起 SQLite 列级核验兜底（`CoreDataStoreUpgrade.swift:145-258`），纯加可选字段照样放行

### 1.4 写入路径

- 主线程：各 Repository 持 viewContext，改完 `try context.save()`
- 后台：`newBackgroundContext()`（显式 ObjectTrump，`:906-910`，88 处）或 `performBackgroundTask`（`:914-927`，30 余处）

### 1.5 删除路径（分三类，这是本模块问题的集中地）

| 类别 | 入口 | 能否恢复 |
|---|---|---|
| A. 软删 + 建批次 | 想法 `ThoughtRepository.swift:437-456`、任务 `TodoRepository.swift:610-632`、交易/账户/分类/目标（`makeSingleItemBatch` 共 7 处调用）、模块清空 `RecycleBinService.performClear` `:213-275` | 回收站 30 天内可自助恢复 |
| B. 软删但**不建批次** | 纪念日 `AnniversaryRepository.swift:282-291`、撤回导入 `FinanceRepository+Import.swift:899-908`、分类孤儿清理等内部路径 | **回收站看不到**，30 天后物理清理 |
| C. 硬删（立即级联） | 习惯 `HabitRepository.swift:518-541`、清单 `TodoRepository.swift:299-306`、文件夹 `:182-189`、聊天消息 `ChatMessageRepository.swift:1607-1651` | **不可恢复** |

### 1.6 回收站到期

- 启动时 `purgeExpired`（`RecycleBinService.swift:358-377`）物理删除所有 `deletedAt < 30 天前` 的软删对象（含 B 类），每 500 条存一次盘，再清附件文件、取消通知、删空批次（`:452-516`）

### 1.7 导出 / 导入

- 导出只有财务：CSV / JSON，实体仅交易 + 分类 + 账户（`DataExportService.swift:149-217`）
- 导入只有财务：账单 / CSV 流式导入，指纹 + 单号双层去重（`FinanceRepository+Import.swift:498-570`），支持按批撤回（`:873-940`）

### 1.8 账号删除

`AccountDataDeletionService.deleteAccountAndLocalData`（`:36-46`）：后台上下文删主库全部实体 → 删 3 个目录 → 删钥匙串 → 清 UserDefaults；云端删除靠 CloudKit 镜像异步导出；无等待、无确认。

---

## 2. 问题清单

### P1-01 「完整备份」只备了财务，其余 9 个模块没有任何导出手段

- **证据等级**：代码确定
- **严重程度**：P1（单一故障点：库坏了、拒开了、手机丢了，只能靠 iCloud 这一份）
- **用户会遇到什么**：设置里的「导出备份」名字像全量备份，实际只含交易、分类、账户。想法、任务、习惯打卡、目标、聊天、纪念日等全部不在里面。真出事时才发现备份救不回大多数内容。
- **触发条件**：任何需要恢复的场景（库拒开、Cloud 重拉失败、iCloud 账号出问题、换 Apple ID）
- **影响范围**：除财务外全部实体。未覆盖清单（按实体名）：Thought、ThoughtTag、ThoughtTopicLink、ThoughtAttachment、Topic、TodoTask、TodoList、TodoFolder、TodoTag、CheckItem、RepeatRule、TaskAttachment、Habit、HabitRecord、HabitFolder、Anniversary、AnniversaryRing、Goal、GoalMetricLog、GoalPlanRevisionMO、ChatMessage、MemoryInsight、LifePlanMO 系列、HoloMatter 系列、FocusSession、HoloMemory*、UserPreference、CategoryMapping/InductionRule、VisualAsset*、HoloTaskExecution*、GoalWorkshop*
- **代码位置**：`Services/DataExportService.swift:149-217`（`HoloBackup` 只有 transactions / categories / accounts 三个数组）；`generatePlainFile` `:243-262`。全库只有这一个导出服务（`grep "class .*Export.*Service"` 仅此一处命中）
- **附带丢失（财务内部也不完整）**：
  - 没有分类或账户的交易被静默跳过，不报错：`:109`（CSV `guard ... else { continue }`）、`:156`（JSON `compactMap`）
  - 交易字段未导出：`refundOfTransactionId`、`transferGroupId`、`transferFeeOfGroupId`、`installmentGroupId`（只导出「期次/总数」字符串）、`isReconciliationAdjustment`、`spendingProjectId`、`financeProjectId`
  - 回收站里的交易不导出（`:337-338`，合理但用户不知道）
- **根因**：导出服务是财务模块时期写的，后续 9 个模块加入后没有升格为全量备份
- **现有保护**：iCloud 镜像 + 升级前自动快照（`StoreUpgradeBackups`）。不够的原因：两者都依赖同一台设备 / 同一个 Apple ID，都不是用户能拿在手里的独立副本
- **推荐修复**：新增全量 JSON 导出（所有实体按 id + 关系 id 导出，版本化信封），并提供对应导入；财务 CSV 保留作为「给 Excel 看」的格式
- **回归测试**：导出 → 清空 → 导入 → 逐实体 count 与关键属性比对；无分类交易的导出不丢行
- **未提交代码 / 后端**：否 / 否

### P1-02 删除「清单 / 文件夹」会立刻连带删光里面所有任务，不进回收站

- **证据等级**：代码确定（模型级联 + 仓库硬删 + 调用方无拦截，三处都已读）
- **严重程度**：P1（不可逆，且连带范围用户看不见）
- **用户会遇到什么**：在任务详情或「归档管理」里删一个清单，这个清单下所有任务——包括已完成的历史、已归档的、甚至**已经躺在回收站里还没到 30 天的任务**——全部立刻永久消失，附件文件一并删除，回收站里也找不到。
- **触发条件**：`TaskDetailView.swift:1194`、`ArchiveManagementView.swift:314` 两个入口
- **影响范围**：`TodoList` → `TodoTask` 级联（`CoreDataStack+TodoEntities.swift:660`）→ `CheckItem`（`:700`）、`RepeatRule`（`:720`）、`TaskAttachment`（`:740`）再级联；`TodoFolder` → `TodoList` 级联（`:640`，目前主 App 无调用方，但 AI / 未来入口可达）
- **代码位置**：`Models/TodoRepository.swift:299-306`（`deleteList`）、`:182-189`（`deleteFolder`）、`:1165-1173`（收集任务 id 只为删附件）
- **根因**：任务本体走软删，任务容器走硬删，两条路线没对齐
- **现有保护**：仓库自测 `FullScreenCoverEdgeSwipeBackAuditTests.swift:382-383` 把 `deleteFolder` / `deleteList` 登记为「存量债·中高风险：级联删清单全部任务；待按软删路线迁移」——只登记未修。删附件的顺序是对的（先删库再删文件），但这不解决误删。
- **推荐修复**：`deleteList` 改为「清单 + 其下所有任务打同一批次软删标记」，回收站恢复时按「清单 → 任务」联动恢复；保留现有硬删作为「清空回收站」的最终步骤
- **回归测试**：删清单后回收站可见且可完整恢复（含已完成任务、原本在回收站的任务）；附件文件在恢复后仍可打开
- **未提交代码 / 后端**：否 / 否

### P2-01 习惯删除是硬删，没有回收站；AI 助手路径同样不可撤销

- **证据等级**：代码确定
- **严重程度**：P2（UI 有明示「无法恢复」，属已知设计；但对 3~5 年用户代价极高）
- **用户会遇到什么**：删一个习惯，几年的打卡记录立即消失。弹窗确实写了「删除后将无法恢复，包括所有记录数据」（`HabitTileView.swift:114`、`HabitRowLifecycleMenu.swift:179`），但和想法/任务「删了 30 天内可找回」的体感不一致；通过聊天让 AI 删习惯时不经过这个弹窗的强度提示（是否有撤销归 M09）
- **触发条件**：`HabitRowLifecycleMenu.swift:154`、`HabitTileView.swift:951`、`HabitTodayRecordSheet.swift:233`、`ChatAgentLocalWriteAdapter.swift:1126`、`ChatAgentLocalWriteAdapter+LifeRecords.swift:418`
- **代码位置**：`Models/HabitRepository.swift:518-541`；级联 `CoreDataStack+HabitEntities.swift:287`
- **根因**：`Habit` / `HabitRecord` 已声明 `deletedAt` / `deletedBatchId`（`SoftDeletableCore.swift:75-84`），但只有「模块清空」用到，单条删除没接
- **现有保护**：二次确认文案；「归档」可作为替代。不够的原因：模块清空同一个实体能进回收站，单条删除却不能，能力已在、只是没接
- **推荐修复**：`deleteHabit` 改软删 + 批次（记录跟随，恢复逻辑同模块清空）
- **回归测试**：删习惯 → 回收站可见 → 恢复后打卡记录完整
- **未提交代码 / 后端**：否 / 否

### P2-02 纪念日删除「软删但不建批次」，回收站里看不到、无法恢复，30 天后静默清除

- **证据等级**：代码确定
- **严重程度**：P2
- **用户会遇到什么**：删除一个纪念日，回收站里没有它，也没有任何「撤销」入口；30 天后系统自动彻底清除。用户以为既然是「软删」就能找回，实际找不到。
- **触发条件**：`AnniversaryListView.swift:410`、`AddAnniversarySheet.swift:866`、AI 路径 `ChatAgentLocalWriteAdapter.swift:1141`、`+LifeRecords.swift:876`
- **代码位置**：`Models/AnniversaryRepository.swift:282-291`（`markDeleted(batchId: nil)`）；回收站列表只按 `deletedBatchId` 统计（`RecycleBinService.swift:311-336`），`batchId == nil` 的对象不在任何批次里；全库无 `restoreAnniversary`
- **根因**：写法沿用旧版「单条软删、不可恢复」口径，没跟上 09-06「单条删除建批次」的拍板
- **现有保护**：无。附带：四个调用点都是 `try?` 吞错，保存失败时界面不提示（结果是没删成，不丢数据）
- **推荐修复**：改用 `RecycleBinService.makeSingleItemBatch(module: .anniversary, ...)`
- **回归测试**：删纪念日 → 回收站出现批次 → 恢复后提醒重新排上
- **未提交代码 / 后端**：否 / 否

### P2-03 「清空所有数据」并不清空所有：至少 20+ 个实体原样保留

- **证据等级**：代码确定
- **严重程度**：P2（不是丢数据，是「以为清干净了其实没有」，隐私 / 预期问题）
- **用户会遇到什么**：点了「清空所有数据」，「进行中的事」、专注记录、目标共创会话、任务分步推进记录、日程镜像、想法标签分配、分类学习记录、首页图标配置、小票明细等仍在库里，并且仍会同步到 iCloud。
- **代码位置**：`RecycleBinModule.globalClearModules` `RecycleBinService.swift:99-101`、`entityNames` `:58-85`、`allSoftDeletableEntityNames` `:519-534`
- **未覆盖实体**：HoloMatter / HoloMatterEvent / HoloMatterLink / HoloMatterOpenLoop、FocusSession、GoalWorkshopSessionMO、GoalPlanRevisionMO、GoalReviewLinkMO、HoloTaskExecutionRevision / Step / Receipt、TaskScheduleMirror、ThoughtTagAssignment、ThoughtReference、ThoughtTopicLink、ThoughtTagConvergenceRejection、TransactionAttachment / TransactionLineItem / TransactionReceiptMeta、CategoryMappingRecordEntity / CategoryInductionRuleEntity、HomeIconConfig、VisualAsset 三件、HabitDailyConfirmationMO、AnniversaryRing、UserPreference、UserAvatar
- **根因**：模块清单按「有回收站概念的模块」组织，后加的模块（Matter 11 月、Focus 12-04、Receipt 12-20）没登记
- **现有保护**：这些实体多数是 ID 外键跟随父对象，父对象软删后读路径会过滤；但这不等于「清空」
- **推荐修复**：要么把清单补全并各建回收站批次；要么把入口文案改为「清空主要数据」并列明保留项
- **回归测试**：`performClear(global)` 后逐实体 `count == 0`
- **未提交代码 / 后端**：否 / 否

### P2-04 删除账号后，本机仍留有多份完整旧库副本

- **证据等级**：代码确定（哪些目录真实存在属常识推断，未在真机核对文件）
- **严重程度**：P2（隐私：App Store 审核口径的「删除账号 = 删除数据」不成立）
- **用户会遇到什么**：点「删除账号与数据」后提示已删除 N 条对象，但手机里还躺着：每次升级前的全库快照、Cloud 重拉备份、历史冲突备份、<1.0.3 老用户旧址的全库副本、小组件共享区的 UserDefaults。这些都是含全部生活记录的完整数据库文件。
- **代码位置**：
  - `Services/AccountDataDeletionService.swift:71-93`：只删 `Application Support/Holo`、`Documents/Attachments`、`tmp/holo-voice-input`、`holo_import.csv`
  - 残留：`StoreUpgradeBackups/`（`CoreDataStoreUpgrade.swift:420-424`，且**全库无任何清理代码**）、`*.cloudrepull-backup-*`（`CoreDataStack.swift:494`）、`*.conflict-backup-*`（`:459`）、旧址 `Documents/HoloDataModel.sqlite`（`:798-800` 注释「旧文件原地保留」）
- **附带（跨模块，归 M10）**：`SettingsView.swift:1151` 注释写「Core Data → iCloud 同步删除」，但云端删除靠镜像异步导出，代码不等待、不确认；用户删完立刻卸载 App，删除可能没传到云端。主库 `deleteCoreDataObjects`（`:48-69`）一次 `save()` 删全部实体，失败则整体抛错，这一处是原子的，没问题
- **推荐修复**：删除流程末尾按后缀清 App Group 库目录与 Documents 旧址；云端删除等待 `NSPersistentCloudKitContainer` 导出完成或给出「请保持 App 打开直到同步完成」提示
- **回归测试**：删除后遍历 App Group / Documents / Application Support，断言无 `*.sqlite*` 残留
- **未提交代码 / 后端**：否 / 云端部分需与 M10 合并判断

### P2-05 库被「拒开」时，用户页面上没有任何把数据拿出来的出口

- **证据等级**：代码确定
- **严重程度**：P2（数据还在，但用户自己救不了）
- **用户会遇到什么**：升级后看到「存储暂时打不开」页，只有「重新尝试」和「复制信息」两个按钮。数据文件完好躺在 App Group 里，但用户无法导出、无法从「文件」App 访问，只能联系开发者。
- **何时拒开**（`CoreDataStack.swift:193-222`）：(a) 装了更新的包又退回旧包（旧版打开新版库，防降级，正确）；(b) `Z_METADATA` 读不出且库里已有表；(c) 出现删表 / 删列 / 改类型；(d) 升级前备份失败（磁盘满、小组件持锁）
- **能恢复吗**：(a) 升回新版即可；(d) 清空间后点「重新尝试」；(b)(c) 需要开发者拿 `StoreUpgradeBackups` 或文件救援
- **代码位置**：`Views/Components/StoreConflictRecoveryGate.swift:44-74`（失败页无导出入口）；旧版的「导出旧数据备份」只对历史标记生效（`:88-93`），拒开路径不写标记
- **现有保护**：原库原地保留、升级前快照、拒开原因可复制——防丢做得好，自救做得不够
- **推荐修复**：失败页增加「导出数据库文件」（分享 `.sqlite` 三件套 + `StoreUpgradeBackups` 最近一份）；配合 P1-01 的全量导出
- **未提交代码 / 后端**：否 / 否

### P2-06 聊天模块 23 处保存失败被静默吞掉，界面照常显示「成功」

- **证据等级**：代码确定（失败是否在真机发生属理论风险）
- **严重程度**：P2
- **用户会遇到什么**：编辑消息、删除消息、清空聊天后界面立刻变了，但如果那一刻存盘失败（磁盘满、验证错误），重启 App 后旧内容又回来了——或者反过来，刚写的内容不见了，没有任何提示。
- **代码位置**：`Data/Repositories/ChatMessageRepository.swift:2042-2056`（`save()` → `saveReportingSuccess()`，失败只打日志、不回滚、不抛）；调用点 23 处，含 `deleteMessage` `:1607-1614`、`deleteReportMessages` `:1617-1632`、`clearAllMessages` `:1636-1651`、`updateMessage` `:724-727`
- **反向验证**：只有 `:1033` 一处检查了返回值（云端签收场景），其余 22 处都不看
- **根因**：仓库统一用无返回值的 `save()`，UI 先改内存数组再存盘
- **推荐修复**：`save()` 失败时 `context.rollback()` 并回滚内存数组 + toast；或至少把返回值向上抛
- **回归测试**：注入保存失败（只读 store / 验证失败）后断言内存与库一致、有用户提示
- **未提交代码 / 后端**：否 / 否。全库 `try? …save()` 共 72 处、`try …save()` 340 处，本模块只核了聊天与回收站，其余分散在各模块（见 §5）

### P3-01 升级前快照永不清理，长期占用存储

- **证据等级**：代码确定
- **严重程度**：P3
- **用户遇到什么**：每次结构升级留一份完整库。正式用户一年几次不多；东林的日用设备天天装开发包，每次改结构都多一份。
- **代码位置**：`CoreDataStoreUpgrade.swift:420-472`；全库 `grep "StoreUpgradeBackups|pre-upgrade-"` 只有写入处，没有清理处（对比：敏感库的 `pruneMigrationSnapshots` 有「最新 2 份 / 14 天」策略，`HoloMemoryPersistenceController.swift:104`）
- **推荐修复**：复用敏感库的保留策略；P2-05 的导出入口可依赖「最近一份」
- **未提交代码 / 后端**：否 / 否

### P3-02 回收站「恢复预检」在主线程全量加载所有存活交易 / 任务 / 想法

- **证据等级**：代码确定（卡顿程度未实测）
- **严重程度**：P3（数万条时启动恢复预览会卡）
- **用户遇到什么**：点「恢复」弹预览时界面冻结数秒。
- **代码位置**：`Services/RecycleBinRestoreEngine.swift:282-314`（四个 `existing*` 方法 viewContext 全表 fetch 全部字段，只为算指纹）；`:269-273`（回收站对象也全量 fault 到主线程）
- **反向验证**：恢复执行本身在后台上下文（`:148-180`），没问题；只有预检在主线程
- **推荐修复**：预检改后台上下文 + `propertiesToFetch` 只取指纹所需列
- **未提交代码 / 后端**：否 / 否

### P3-03 小组件进程可绕过「升级前先备份」直接迁移共享库

- **证据等级**：理论风险
- **严重程度**：P3（迁移本身仍是安全的纯增量；丢的是快照这层保险）
- **触发条件**：用户更新 App 后还没打开主 App，先点了小组件 / 桌面刷新触发小组件运行。此时库是旧形态、模型是新形态，`storeFingerprintRejection` 判定「可安全升级」返回 nil（`CoreDataStack.swift:227-235`），小组件带自动迁移选项装载（`HoloWidgetIntents.swift:32-35`），迁移在没有备份、没有 CloudKit 的进程里完成。之后主 App 打开看到指纹一致，不再做快照。
- **反向验证**：小组件用的是同一个全量模型、同一套预检，10-26 的「乒乓迁移」事故已被 `HoloWidgetIntents.swift:41-51` 挡住——本条只是备份缺失，不是结构风险
- **推荐修复**：小组件预检改为「非 `.identical` 一律不装载」，把迁移权留给主 App
- **未提交代码 / 后端**：否 / 否

### P3-04 导入时分批保存失败后不停止，继续用已回滚的上下文处理后续行

- **证据等级**：理论风险（需制造中途保存失败）
- **严重程度**：P3
- **代码位置**：`Models/FinanceRepository+Import.swift:695-716`：`bgContext.save()` 抛错 → 记一条失败项、`saveSucceeded = false`、`rollback()`，但循环不中断；`categoryCache` / `accountCache` 里仍持有已被回滚的已插入对象（rollback 后它们不再是上下文中的有效插入对象），后续行继续挂到这些对象上，直到下一次 `preloadCaches` 重建（`:704-709` 只在成功分支调用）
- **用户遇到什么**：极端情况下该批次后续行全部保存失败，或产生指向无效分类的交易
- **现有保护**：`saveSucceeded = false` 会如实上报；最终保存失败也有记录（`:774-779`）
- **推荐修复**：分批保存失败即 `break`，把剩余行记为未导入
- **未提交代码 / 后端**：否 / 否

### P3-05 撤回导入 = 无批次软删，同样不进回收站

- **证据等级**：代码确定
- **严重程度**：P3（设计如此，注释写明「不可恢复」）
- **代码位置**：`FinanceRepository+Import.swift:899-908`：撤回时给该批交易打 `markDeleted(batchId: nil)`；同批自动建的分类 / 账户则**硬删**（`:916-936`，仅当无存活交易引用）
- **用户遇到什么**：撤回导入手滑点错，无法从回收站找回
- **说明**：归 M04 主责，这里只登记与回收站口径的关系

### P3-06 两处旧数据迁移：保存失败也打「已完成」标记

- **证据等级**：代码确定（后果仅是残留，不丢数据）
- **代码位置**：`RecycleBinService.swift:383-412`（`try? context.save()` `:406`，随后无条件 `set(true)` `:408`）；`Services/Migrations/SensitiveDebugDataMigration.swift:36-51`（这项是先 `do/catch` 再置标记，正确）
- **后果**：旧版软删标记（无 `deletedAt`）的想法 / 任务永远不被 30 天清理，也不显示在回收站——成为「既看不到也删不掉」的隐形残留
- **推荐修复**：保存成功后再置标记

### X-01（跨模块线索，供 M07 / M02 接手）ObjectTrump + 自动合并下的「后写覆盖」

- **证据等级**：理论风险，本模块未构造复现
- **机制**：viewContext 与所有后台上下文都是 `NSMergeByPropertyObjectTrumpMergePolicy`（`CoreDataStack.swift:134`、`:908`；`performBackgroundTask` 发的上下文由 `NSPersistentCloudKitContainer` 默认提供同策略与自动合并）。后台上下文里**有未保存改动**的对象不会被自动合并刷新；此时主线程改了同一对象的另一个属性并存盘，后台再存盘会把旧值整对象写回，主线程那次修改丢失且无任何报错
- **最可能撞车的对象**：想法（编辑器在 viewContext 自动保存 vs `ThoughtRepository+RichContent.swift:86, 197` 与 `ChatAgentLocalWriteAdapter` 的后台写入）、任务（主线程编辑 vs `RecycleBinRestoreEngine` / `TodoListEphemeralMigration` 后台写）
- **为什么本模块没定级**：需要逐个编辑器确认「是否有长时间停留在 viewContext 的未保存改动」，属 M07 范围；本模块只确认了策略配置与后台入口

### 尚未验证：旧想法附件只存文件、未回填入库

- `ThoughtAttachment.imageData` 是可选的（`CoreDataStack+ThoughtEntities.swift:869-883`），视图在 `imageData == nil` 时回退读本机文件（`Views/Thoughts/ThoughtAttachmentThumbnailView.swift:51-58`）。新附件走 `processRawImageData` 入库（`ThoughtRepository+Attachments.swift:26-64`），会同步。但 10-04 之前添加的附件若没有回填任务，则仍然只在本机文件里：换机、Cloud 重拉、卸载后图片全丢，库里只剩文件名
- 全库 `grep` 未找到回填任务（`backfillAttachment` / `legacyAttachment` 无命中），但可能有别的命名
- **需要做**：在装了旧数据的真机上查 `ThoughtAttachment` 中 `imageData == nil` 的行数

---

## 3. 已核实无问题的点（供交叉复审排除误报）

| 点 | 结论 | 位置 |
|---|---|---|
| 模型实例 | 全进程唯一（`sharedDataModel`），避免 134020 族 | `CoreDataStack.swift:661-669` |
| 拒开后数据 | 原库原地保留，绝不自动重建空库；失败是终态不永久挂起 | `:118-127`、`:143-155`、`:346-380` |
| 空壳库 | 仅当一张用户表都没有才按新库；有任何表照常校验 | `:297-310` |
| 指纹读取 | 优先读实时 WAL；普通只读失败且确认无待合并 WAL 才用 immutable；3 秒 busy 重试，不把小组件持锁误判为拒开 | `:281-344` |
| 升级簿抽查 | 12-20 购物小账为纯加表（`CoreDataStack+ReceiptLineItems.swift`）；实体文件最后一次改结构 12-11 与登记簿同提交（`b247d9919`）；模型快照 12-21 更新；工作区无实体文件在途改动 | `git log` |
| 登记漏填后果 | 仅「那批老库仍被拒」，11-26 起列级核验兜底，不会误放行删列 / 改类型 / 降级 | `CoreDataStoreUpgrade.swift:145-258` |
| 升级前备份 | 用 SQLite backup API（含 WAL 已提交事务），不是文件拷贝；备份失败拒绝升级 | `:420-472` |
| 10-26 乒乓事故 | 已根治：小组件同模型 + 同预检 + 不一致拒开 | `HoloWidgetIntents.swift:27-51` |
| Cloud 重拉 | 三件套备份不完整则挪回并中止；回滚失败如实报最严重态 | `CoreDataStack.swift:499-544` |
| 模块清空原子性 | 单后台上下文一次事务（每 500 条一存，中途被杀只会「部分打了标记」，不会丢数据，且可重入） | `RecycleBinService.swift:224-252`、`:560-578` |
| 到期清理幂等 | 谓词按 `deletedAt` 重算，中途被杀下次继续；附件在删库之后清（最坏留孤儿文件，不会断链） | `:461-516` |
| 恢复执行 | 后台上下文；子对象恢复联动同模块父对象（交易→账户/分类、打卡→习惯、任务→清单、二级分类→一级） | `RecycleBinRestoreEngine.swift:148-180`、`:224-253` |
| 想法/任务软删不删附件文件 | 文件留到物理清理那一步 | `ThoughtRepository.swift:437-456`、`TodoRepository.swift:610-632` |
| 硬删顺序 | 先删库再删文件（`permanentlyDeleteTask` `TodoRepository.swift:646-655`、`deleteAttachment` `TodoRepository+Attachments.swift:134-148`） | — |
| 新附件入库 | 想法、任务新附件图片本体存 CoreData（随 CloudKit 同步），文件只是缓存 | `ThoughtRepository+Attachments.swift:26-64`；`TaskAttachment` 有 `imageData` |
| 删除账号的主库部分 | 单事务，失败整体不删 | `AccountDataDeletionService.swift:48-69` |
| 导入去重 | 同源单号 + 指纹双层，默认跳过重复 | `FinanceRepository+Import.swift:498-570` |
| 线程纪律 | 未发现 `viewContext.perform`、`Task.detached` 内直取 viewContext 的写法（grep 全库零命中） | — |
| 死代码 | `batchInsert` 末尾条件写反（`if !hasChanges { try save() }`，`CoreDataStack.swift:1048-1051`）、`reset()` 含 `fatalError`（`:961-979`）——均无调用方，无影响；建议删除以免未来误用 | — |

---

## 4. 测试覆盖缺口清单

已覆盖：指纹预检 22 条、列级核验 5 条、Cloud 重拉原语、分类删除集成、小票附件导出。

缺口（按优先级）：

1. **回收站服务本身零直接测试**：`HoloTests` 中无 `performClear` / `restoreBatch` / `restoreSingleObject` / `purgeExpired` / `purgeBatch` 的直接用例（仅有 `TodayPlanServiceTests.swift:401` 用注释模拟）。缺：清空→恢复往返逐实体相等；跨批次父对象联动恢复；跳过冲突后的状态；30 天边界；中途被杀后重入
2. **硬删路径无「不应进回收站 / 应进回收站」的口径测试**：`deleteHabit`、`deleteList`、`deleteFolder`、`softDeleteAnniversary`（后者只在 `HabitTypeConversionTests.swift:229` 间接碰到 `deleteFolder`）
3. **全量导出**：P1-01 修复前无从测；现有 `DataExportReceiptsTests` 只测财务 + 小票
4. **账号删除残留**：无任何 `AccountDataDeletion` 测试（仅 `FullScreenCoverEdgeSwipeBackAuditTests` 文本命中）
5. **保存失败处理**：无「注入保存失败后内存与库一致、有提示」类用例（聊天 23 处、全库 72 处 `try? save`）
6. **「清空所有数据」完整性**：无逐实体 `count == 0` 断言
7. **并发丢失更新**（X-01）：无「后台脏对象 + 主线程改另一属性」的回归用例
8. **小组件打开旧形态库**（P3-03）：无「小组件遇非一致指纹不装载」用例
9. **升级快照清理**（P3-01）：现无清理代码，自然无测试

---

## 5. 没能查完的部分（如实列出）

1. **全库 72 处 `try? …save()`**：只核了聊天仓库与回收站两处；其余分散在任务、习惯、想法、目标等仓库，需各模块审计员各自核对「吞错后 UI 是否显示成功」
2. **X-01 并发覆盖**：未逐个编辑器确认 viewContext 是否长期持有未保存改动；未读 `ThoughtRepository+EditorCommit.swift`（有在途改动，归 M07）
3. **旧想法附件回填**（尚未验证项）：需真机查库或找到我没搜到的回填实现
4. **软删过滤的全量核对**：34 个软删实体的每一条 fetch 是否都带 `deletedAt == nil`，未逐条核对；漏一处 = 回收站里的东西仍在某页面可见，或 30 天清理后该页出现死对象。建议按实体 grep `fetchRequest()` 逐个过
5. **回收站 × CloudKit**：软删标记同步到其他设备后的可见性、物理删除的云端传播时序、「另一台设备仍在编辑被清空对象」的冲突——归 M02，本报告未展开
6. **恢复预检卡顿、导入失败续跑、小组件绕过备份**三条 P3 均为代码推断，未做实测
7. **`FinanceRepository+CategoryDeletion.swift`（700+ 行）**：分类 / 账户删除的连带软删与恢复逻辑只看了调用关系，未逐行审；有专门测试 `CategoryDeletionIntegrationTests`，归 M03
8. **`DataImportService.swift` 1117 行**：只读了去重与保存段；字段映射（Moze / 随手记模板）与日期解析未审，归 M04
9. **敏感记忆库（`HoloMemory*`）的回收站联动**：`clearSensitiveMemory` / `restoreSensitiveMemory` 读了，但其容器与主库的事务一致性未验证
10. **HoloMac**：`MacAppRootView.swift:107` 用同一套 `storeLoadError()` 门禁，未单独审 Mac 的库位置与账号删除残留（Mac 不碰 App Group，残留路径不同）
