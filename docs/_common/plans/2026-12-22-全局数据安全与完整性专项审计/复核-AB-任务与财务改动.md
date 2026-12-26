# 复核 — A（财务）/ B（任务）两批未提交改动

- 日期：2026-12-23　复核方式：只读（读 `git diff HEAD`、读现状源码、读 HEAD 版对照）。未改业务代码，未跑构建与测试。
- 源码根（下称 SRC）：`Holo/Holo APP/Holo/Holo/`，行号为当前工作区行号。
- 混有其他会话改动的 5 个文件（`TodoCompletionCore.swift`、`TaskDetailView.swift`、`HoloWidgetIntents.swift`、`IntentRouter.swift`、`Localizable.xcstrings`）只核对了与本批相关的片段。

---

## 1. 结论

**可以装包验收，没有阻塞项。** 有 **4 处应修**（都不丢数据，但其中 1 处会让周期账单少记一笔、1 处是小组件新引入的副作用），建议在正式发版前修掉；另有 8 条建议与 6 个待验证点。

两批改动的主干核对下来是成立的：

- 任务：全部完成入口都只走统一入口，没有发现任何入口会重复生成下一期；子任务与主任务同一次保存；删清单不再硬删。
- 财务：补账点、退款连带、账户重名、锚定加月、导入取整、当天提醒、分期口径，实际实现与修复记录一致。

**一条提交时的硬性提醒**：B 批「删清单进回收站」要恢复正常显示，依赖 C 批（回收站会话）一处**同样未提交**的改动（见问题 5）。两批必须一起提交，不能只提 B。

---

## 2. 问题清单

### 应修

**问题 1 · 小组件上「取消完成」会删掉下一期，但不取消它的提醒**
- 严重程度：应修（本批新引入）
- 用户会遇到什么：在桌面小组件上把一条已完成的重复任务勾回去，App 里那条「下一期」被收回（正确），但下一期已经排好的提醒没人取消。到了时间提醒照响，点进去提示任务不存在。
- 证据：
  - `SRC/HoloWidgets/HoloWidgetIntents.swift:236` —— 小组件只调一行，返回值直接丢弃：
    ```swift
    try TodoCompletionCore.toggle(task, in: context, sourceSurface: "widget")
    HoloWidgetHabitTodoSnapshotWriter.refreshTodoSnapshot(context: context)
    ```
  - `SRC/Holo/Models/TodoCompletionCore.swift:58-65` —— `uncomplete` 明确把「被删下一期的 id」交出去「供调用方取消其提醒」，App 内 `TodoRepository.swift:723-737` 接了，小组件没接：
    ```swift
    let removedNextID = try reclaimNextOccurrence(of: task, in: context)
    ...
    return removedNextID
    ```
  - 小组件文件内检索不到任何取消提醒调用。
- 说明：小组件「完成」时不给下一期排提醒是 H-027 的已知缺口；但「取消完成会删任务却留着提醒」是本次把收回逻辑下沉到 Core 之后才出现的。
- 推荐修法：小组件拿到 `toggle` 之外的返回值（或直接调 `uncomplete` 取 `removedNextID`），在扩展进程里按任务 id 前缀移除待发通知（`UNUserNotificationCenter` 小组件进程可用）；强提醒登记在主 App 沙盒，小组件写不到，可在主 App 下次启动时对「强提醒开着但任务不存在」的登记做一次清理。

**问题 2 · 周期账单把开始日往后调、且新开始日不在原来的日子上时，新开始日那一期会漏记**
- 严重程度：应修（本批引入的回归；修复记录的验收步骤因为新旧开始日同一天，碰不到）
- 用户会遇到什么：房租原来每月 1 号，今天 6 月 20 日，改成每月 15 号。保存后之前 6 笔进了回收站（有确认框，这一步对），但 6 月 15 日这一期（已经到期）不会被记出来，要等到 7 月 15 日才出现第一笔。修复前的版本会正常补出 6 月 15 日这一笔。
- 证据：`SRC/Holo/Models/FinanceRepository.swift:1739-1751`
  ```swift
  let watermark = fullReplayProjectIDs.contains(project.id)
      ? anchor
      : (project.nextOccurrenceDate.map { max($0, anchor) } ?? anchor)
  ...
  var index = frequency.firstIndex(onOrAfter: scansFrom, anchor: anchor, calendar: calendar)
  ```
  `nextOccurrenceDate` 是按**旧开始日**算出的「下一个未到期日」（例中 7/1），补账起点被它挡住，新节奏上 6/15 这一期落在起点之前，被跳过。
- 推荐修法：开始日发生变化时（不论提前还是往后），补账点直接用新开始日（`watermark = anchor`）。同一节奏上已有流水的期次本来就被 `hasOccurrence` 挡住，不会重复；修复记录里「往后调不重放历史」的效果不受影响。

**问题 3 · 「已发生几期」把回收站里的账单也算进去**
- 严重程度：应修（本批把「直接抹掉」改成「进回收站」后，这个旧缺口从偶发变成每次改开始日都会出现）
- 用户会遇到什么：改完开始日后，项目详情的进度仍显示「已发生 6 期」，实际账上 0 笔；有总期数的分期型项目，剩余期数和到期提醒也会按错的数字算。
- 证据：`SRC/Holo/Models/FinanceRepository.swift:1778-1780`
  ```swift
  occurredCountRequest.predicate = NSPredicate(
      format: "spendingProjectId == %@ AND date <= %@",
      project.id as CVarArg, now as NSDate
  )
  ```
  没有 `deletedAt == nil`。而同一次同步里第 1 步刚把这些行打上软删标记（`:1733`）。
- 推荐修法：谓词补 `AND deletedAt == nil`。

**问题 4 · B 批依赖 C 批一处未提交改动，需一起提交**
- 严重程度：应修（提交层面）
- 用户会遇到什么：如果只提交 B 不提交 C——从回收站恢复「删清单」那一批后，清单回来了，但任务在 AI 上下文、通知设置页、每日简报等按旧字段 `deletedFlag` 过滤的地方仍然「看不见」。B 的修复记录自己也点了这个缺口。
- 证据：
  - `SRC/Holo/Models/TodoRepository.swift:323-327`（B 批）：删清单时给任务打 `deletedFlag = true` + `markDeleted(batchId:)`。
  - `SRC/Holo/Services/RecycleBinRestoreEngine.swift:223、244-247`（C 批，HEAD 版本里没有这段）：
    ```swift
    resetLegacyDeletedFlag(of: object)
    ...
    case let task as TodoTask: task.deletedFlag = false
    ```
- 推荐修法：B、C 同批提交；提交说明里注明依赖关系。

### 建议

**问题 5 · 「删文件夹」仍会把里面所有东西永久删光，包括已进回收站的**
- 用户会遇到什么：目前界面上没有调用它的入口（全库检索 `deleteFolder` 只有定义），所以暂时碰不到；但以后谁接上这个入口，就会重演 H-006，而且连回收站里等着恢复的清单和任务一起抹掉。
- 证据：`SRC/Holo/Models/TodoRepository.swift:193-201`
  ```swift
  func deleteFolder(_ folder: TodoFolder) throws {
      let taskIds = collectTaskIdsInFolder(folder)
      context.delete(folder)
  ```
  关系 `TodoFolder → TodoList`、`TodoList → TodoTask` 都是级联物理删除：`SRC/Holo/Models/CoreDataStack+TodoEntities.swift:640、660`（`deleteRule = .cascadeDeleteRule`）。
- 推荐修法：与 `deleteList` 同口径改成整批软删；或在方法上标注禁用并让闸门拦。

**问题 6 · 「对清单本体 `context.delete(list)`」的保证只靠约定**
- 用户会遇到什么：没有机制保证。`TodoList.tasks` 的级联删除规则没改（`CoreDataStack+TodoEntities.swift:660`），以后任何人对清单调用 `context.delete` 仍会硬删光其下任务。
- 现状核对：当前全库对 `TodoList` 的物理删除只剩回收站 30 天清理（`RecycleBinService.purgeObjects`，`SRC/Holo/Services/RecycleBinService.swift:507-528`）。清理顺序是先 `TodoTask` 后 `TodoList`，同批任务已删完再删清单，级联不会误伤——**现在是对的**。
- 推荐修法：在开发规范的「踩坑速查」加一条；或加一个守门脚本规则，禁止除回收站清理外对 `TodoList` 调 `context.delete`。

**问题 7 · 「绝对提醒」原样带到下一期，是个不会响的死提醒**
- 用户会遇到什么：重复任务上设了「某个具体时刻提醒」，完成一次后下一期的提醒列表里还挂着这个提醒，但时刻还是上一期的（已过去），不会响，也改不了含义。
- 证据：`SRC/Holo/Models/TodoCompletionCore.swift:142` `reminders: task.remindersSet,`（整份复制，不区分相对/绝对）；`TaskReminder.isAbsolute` 定义在 `SRC/Holo/Models/TodoTaskModels.swift:85-88`。
- 推荐修法：需要东林定口径——(a) 绝对提醒随截止日平移同样的天数，或 (b) 不带到下一期。改一处（`makeNextOccurrence`）即可。

**问题 8 · 逾期落「今天或之后」：带钟点的任务下一期一出生就是逾期**
- 用户会遇到什么：「每天 9:00」逾期后今天下午完成，下一期落在今天 9:00，马上显示为逾期，还得再完成一次才到明天。
- 证据：`SRC/Holo/Models/RepeatRule+CoreDataProperties.swift:92-109`，判定是 `next >= todayStart`（只比「今天的零点」）。
- 说明：修复记录已如实标注并说这与修复前连点 N 次后的终点一致，没有引入新状态。但这是产品口径，建议东林明确：今天的钟点已过是否顺延到明天。

**问题 9 · 「重复 N 次」的三个存量副作用**
- 用户会遇到什么：
  1. 任务上显示的「每天，重复 30 次」会随完成变成「29 次」「28 次」——数字含义变成了「还会重复多少次」。
  2. 存量月度任务以前存了次数但从不递减：设了「重复 12 次」、已用 8 个月的，更新后还会再出现 12 期。
  3. 历史上通过 AI / 导入建任务时传过次数的非月度规则，以前不生效，现在突然生效。
- 证据：`SRC/Holo/Models/TodoCompletionCore.swift:97、201`；`SRC/Holo/Models/RepeatRule+CoreDataProperties.swift:82-91`（`if untilCount == 1 { return nil }`，对所有调用 `nextDueDate` 的地方生效）；`SRC/Holo/Views/Tasks/TaskDetailView.swift:173` 回填 `Int(rule.untilCount)`。
- 推荐修法：文案改成「还剩 N 次」之类的口径由东林定；第 3 点建议对 `untilCount` 做一次只读盘点确认影响面。

**问题 10 · 开始日之前的账单进回收站时的两个边角**
- 用户会遇到什么：
  1. 那笔账单如果名下有退款，退款不会跟着走（这笔修复对「用户手动删除」做了连带，对「系统移除」没做），会留下孤儿退款继续冲减分类支出。
  2. 从回收站把这批恢复后，下次打开 App 同步会立刻再把它移回回收站（规则没变，账单仍在开始日之前）。
- 证据：`SRC/Holo/Models/FinanceRepository.swift:1727-1733` 只对原账单 `markDeleted`，未查 `getRefunds(for:)`；对比手动删除路径 `:526-534` 有连带。
- 推荐修法：第 1 点复用 `:526` 的连带逻辑；第 2 点在恢复确认文案里提示。

**问题 11 · 账单到期提醒的「下一期」在存量漂移数据上可能跳过一期**
- 用户会遇到什么：升级后第一次排提醒时，如果项目存的「下次到期日」还是旧算法漂出来的日子（如 3/28 而不是 3/31），第二条提醒会直接排到 4/30，3/31 那期没有提醒。等下一次同步把到期日纠正后恢复正常。
- 证据：`SRC/Holo/Services/BillDueReminderScheduler.swift:198-208` `firstIndex(onOrAfter: firstDue, anchor: project.startDate)`。逻辑上成立，但未实际跑过——标待验证。

**问题 12 · AI 助手「新建账户」撞名现在会直接失败**
- 用户会遇到什么：以前让 AI「建一个现金账户」而账上已有「现金」时，会悄悄建出第二个、下次启动再被合并；现在会返回一句失败提示，AI 不会自动改用已有账户。
- 证据：`SRC/Holo/Services/AI/ChatAgent/ChatAgentLocalWriteAdapter+Finance.swift:623`（直接 `addAccount`，前面没有按名查已有账户）；`SRC/Holo/Models/FinanceRepository+Accounts.swift:110` 抛 `duplicateName`。
- 推荐修法：AI 入口先按名找同类型在用账户，找到就复用。

**问题 13 · 转账手续费进回收站后单独恢复会变成孤儿**
- 用户会遇到什么：编辑转账把手续费去掉，2 元进回收站；之后只恢复这一条，它仍带着原转账组标记，成为一笔对不上转账的手续费。
- 证据：`SRC/Holo/Models/FinanceRepository+Accounts.swift:775-785`。
- 推荐修法：恢复时若 `transferGroupId` 指向的转账已不在，按「随行数据」处理。

### 已核对无问题的（不展开）

- 「读已删除托管对象」写法：收回下一期时 id 在 `context.delete` 之前取出（`TodoCompletionCore.swift:198-203`）；删清单只软删不物理删（`TodoRepository.swift:312-339`）；缩期分期用预先捕获的 id（`TransactionSaveHandler.swift:160`）；账户重复合并先改挂交易再删（`Account+CoreDataProperties.swift:221-224`）。未发现新增的「删后读」。
- 强提醒开关库注入点：`TodoRepository.swift:76-77、91-96`，默认值仍是 `.shared`，没有调试入口，只是一个带默认值的构造参数；不算防御性代码。
- 共享源码（`TodoCompletionCore`、`RepeatRule+CoreDataProperties`、`SkipOccurrence` 扩展）只 import Foundation / CoreData，没有 UIKit 符号。

---

## 3. 逐项核对表

### A · 任务

| 必查项 | 结论 |
|---|---|
| A1 判断是否只走统一入口 | **通过。** 全库 18 处完成/取消调用全部落到 `TodoRepository.completeTask / toggleTaskCompletion / uncompleteTask / completeRepeatingTask` 或小组件的 `TodoCompletionCore.toggle`；没有任何调用方自己再生成一次下一期。`TaskCardView:508`、`TodoNotificationService:453` 留有冗余判断但无害。绕过统一入口直接写 `completed = true` 的只有截图造数器（`HoloAppStoreScreenshotSeeder`），不影响用户。 |
| A2 取消完成收回下一期 · 已改过/已完成/已删 | **通过。** 下一期被完成、改备注、改期、加子任务、删除、归档时都不收回（`TodoCompletionCore.swift:184-224`，五条件 + 唯一性）。旧的那条变成不带规则的普通任务，符合修复记录描述。 |
| A2 · 并发与多设备 | **基本通过，两点待验证。** 判定用的两个时间戳（上一期完成时刻、下一期创建时刻）是同一设备同一次落库写的，同步后关系不变。但：(a) 若同步出现「同 id 副本行」（工程里已有 `DuplicateRowFilter` 处理此现象），候选会变成 2 条，`untouched.count == 1` 不成立 → 不收回，退回修复前状态（安全失败，不丢数据）；(b) 完成与取消完成之间若有任务改了时区，重算落点会不同 → 同样安全失败。 |
| A2 · 全部取消 / 批量 | **不适用。** 没有批量完成/批量取消完成的入口；三个单条取消入口（`toggleTaskCompletion`、`uncompleteTask`、小组件）共用同一套落库与副作用。 |
| A3 子任务创建与父任务同一 save | **通过。** `makeNextOccurrence` 只建对象不保存，`completeRepeating` 末尾一次 `context.save()`（`TodoCompletionCore.swift:92-104`）。 |
| A3 标签/目标/强提醒/智能提醒继承的副作用 | **通过。** 标签、目标只是关系赋值；强提醒接力只写本机开关库（`TodoRepository.swift:739-745`）；智能提醒只复制开关与配置字段，不在生成时排期。下一期的普通提醒由 `rescheduleRemindersIfNeeded(for: next)` 正常排。 |
| A3 绝对提醒是否随截止日平移 | **未平移，原样复制。** 实现是「原样带走」，修复记录写「需要东林确认」属实。见问题 7。 |
| A4 逾期落今天或之后 · 时区/全天/钟点 | **通过。** 以设备当前日历的「今天零点」为界；全天任务存的也是零点，落到今天；带钟点任务今天的钟点已过则下一期出生即逾期（见问题 8）。 |
| A4 结束日期边界 | **有一处口径待定。** 比较是 `nextDate > untilDate`（精确到秒）。结束日若存的是当天零点，则「结束日当天带钟点」的那一期会被判为越界。月度两类以前算出来是零点（正好相等、算在内），本批修了钟点之后变成越界——即月度任务在结束日当天的那期现在会少一期，与其他重复类型一致了。是否应按「日」比较，建议东林定（见待验证 3）。 |
| A4 重复 N 次计数 / 与跳过复用点重复递减 | **通过。** 完成路径递减一次（`TodoCompletionCore.swift:97`），跳过路径递减一次（`+SkipOccurrence.swift:31`），两条路径互不调用；仓库层 `skipCurrentOccurrence` 不再递减。收回时加回一次（`:201`）。 |
| A5 清单本体如何隐藏/恢复 | **通过。** 清单打 `deletedAt` + 批次号，留在库里；读取方统一在 `allActiveLists()` / `unfiledLists` / `listsInFolders` 按 `deletedAt == nil` 过滤（`TodoRepository.swift:49-69`）；事项模块与语音的按名/按 id 查找也都过滤了已删清单。 |
| A5 清单下已在回收站的任务 | **通过。** `listTasksNotInRecycleBin` 只取 `deletedAt == nil` 的，已在回收站的保持原批次不动；确认框数量口径一致。 |
| A5 提醒取消是否覆盖子任务 | **通过。** 按「任务UUID-」前缀移除，子任务等待提醒的标识也是同一前缀（`TodoNotificationService.swift:377、404-414`）；强提醒闹铃同样按任务 id 取消。 |
| A5 关系 delete rule 是否仍会级联硬删 | **规则未改，当前安全。** 见问题 5、6。 |
| A5 恢复后 UI 可见性 | **通过，但依赖 C 批。** 见问题 4。另：`TaskDetailView.findList(byId:)`（`:1163-1167`）直接读 `folder.listsArray` 没过滤已删清单，但它的入参来自任务自身的清单，任务活着清单必然活着，实际不会露出已删清单。 |
| A6 注入点与钩子 | **通过。** 生产行为不变；不是调试入口；没有多余判空/兜底。 |
| A7 小组件与 App 行为一致 | **基本一致，一处差异（问题 1）。** 完成路径两边同一入口；取消完成路径小组件少了「取消被删下一期的提醒」。另：小组件完成的下一期不接力强提醒、不排提醒，属 H-027 已知。 |

### B · 财务

| 必查项 | 结论 |
|---|---|
| B1 确认框数量 N | **算对，但含义比字面宽。** `postedOccurrenceCount(of:before:)`（`FinanceRepository.swift:1799-1806`）与同步第 1 步谓词完全一致（`spendingProjectId == id AND date < 新开始日 AND deletedAt == nil`）。N 包含挂在这个项目下的**所有**流水，含用户手动添加的非自动账单。唯一调用方是编辑页，已接确认框。 |
| B1 软删后被 30 天清理会不会复活 | **不会。** 记忆 = `project.nextOccurrenceDate`，补账只从这个时间点往后扫；被移除的账单日期都在新开始日之前，远早于补账点。物理清理后也不会重放。 |
| B1 多设备 / 换机重装 / 重新拉取 | **成立，有一个多设备边角。** `nextOccurrenceDate` 是 `SpendingProject` 的普通字段（`CoreDataStack+FinanceEntities.swift:701`），随 iCloud 同步，不存本机，重装不丢。新设备只拉到项目还没拉到流水时，补账点在未来、不会抢跑。边角：A 设备补出的账单被用户删掉、B 设备还没同步到删除就打开 App，B 会再补一笔（审计 M04-05，本批未处理，修复记录已写明）。 |
| B2 删除原消费连带退款 · 恢复 | **通过。** 同一个批次号，整批恢复时一起回来（`FinanceRepository.swift:526-534`）。 |
| B2 退款关联多笔原消费 / 跨账户 | **不适用。** 一笔退款只指向一笔原消费（`refundOfTransactionId` 单值）；一笔原消费名下多笔退款已全部覆盖（循环 `markDeleted`）。跨账户无特殊处理，也无需特殊处理。 |
| B2 改类型拒绝的提示 | **通过。** 抛 `typeChangeWithRefunds`，保存失败提示会原样显示（`TransactionSaveHandler.swift:528`）。校验放在所有修改之前（`FinanceRepository.swift:422-430`），不会留半截。 |
| B3 区分种子行 / 用户自建行的依据 | **成立，实际靠的是「图标」。** 种子行图标非空（如 `"dollarsign"`），用户在添加账户页建的账户图标恒为空串（`Account+CoreDataProperties.swift:21-28` 默认 `icon: String = ""`；`AddAccountSheet` 不选图标）。名称 / 颜色两项单独看会撞（现金默认色与种子色相同），所以这个区分**依赖「添加账户页永远不开放选图标」**——以后若加图标选择，需同步改判定。 |
| B3 存量数据会不会不再清理 | **不会卡死。** 已存在的两份「原封未动」种子行下次启动照常合并；其中一份被用户用过（设过余额/备注等）的，从此作为两个账户并存，用户可手动改名或删除其一（删账户要求其下无交易）。过去被误合并后重建的都是用户行，保留。 |
| B3 重名校验是否误拦 | **三种情况核对：** 归档账户改名——只在目标名字已被「同类型在用账户」占用时拦，合理；不同币种——账户模型无币种字段，不适用；不同类型同名——放行。另：把归档账户「取消归档」时若名字已被占用，不拦，会出现两个在用同名账户，按新口径这是允许的。 |
| B4 锚定加月与统计页 / 扣款日一致性 | **一致。** 三处都用「锚点 + N 个周期」一次算出：预算 `BudgetRepository.swift:386-437`、账单 `SpendingProjectAmountPolicy.swift:48-88`、到期提醒 `BillDueReminderScheduler.swift:198-208`。2 月取当月最后一天，3 月回到原日。 |
| B4 历史预算周期边界是否改变 | **起始日 ≤ 28 号的预算：完全不变。** 起始日 29/30/31 号（或 2/29）的预算：从第一个小月起，历史各期边界都会变（例：以前 2/28~3/28，现在 2/28~3/31）。这是修复目的，但用户翻历史月份会看到区间变了；严格预算的「上期结转」也按新边界算。见待验证 4。 |
| B5 导入取整是否回写历史 | **不会。** 只改了导入时的解析函数 `cleanAmount`，没有任何迁移或回写；已导入的长尾金额原样保留（修复记录已写明）。 |
| B5 多币种 / 大额 | **无影响。** 纯字符串→Decimal 精确构造；原先能过的格式里只有十六进制写法（`0x10`）现在会被拒，账单里不会出现。 |
| B6 当天提醒不清 · 已还款/已删除残留 | **不残留。** 排程是「清旧 + 重排」，账户与项目列表每次重新取（删除的账户/项目不在列表里）。信用卡没有「已还款」状态，提醒按还款日周期排，与修复前一致。 |
| B6 重复排程去重 | **通过。** 每条请求标识固定为「前缀 + 项目/账户 id + 期序号」，先移除同前缀旧请求再排。 |
| B7 存量分期（含手续费）编辑总价 | **总价正确，有一个老问题。** 保存逻辑没变（仍是「金额框 × 期数」），只修了预览。含手续费的存量分期：金额框回填的是「本金 + 手续费」，手续费框回填 0，总价恰好不变；但用户若再填一次手续费，会被算两遍——这是「手续费无法从存储恢复」的老问题（`TransactionStateManager.swift:33` 注释已写明），本批让预览如实显示了出来。 |
| B7 缩期 / 扩期边界 | **通过。** 缩期多余行降级软删、用预先捕获的 id 找回被编辑的那笔（`FinanceRepository.swift:790-793`、`TransactionSaveHandler.swift:160`）；扩期补新行。末期的除不尽余数会被金额框带回去，只改备注保存也会让总价差一两分——老问题，未因本批变坏。 |
| B8 保存原子性与读已删除对象 | **通过。** 见第 2 节「已核对无问题的」。 |

---

## 4. 没能核实的点

1. **小组件扩展进程能否移除主 App 排的通知**（问题 1 的修法可行性）：未验证小组件进程对 `UNUserNotificationCenter` 的可见范围，需实机确认。
2. **多设备下收回下一期的判定**（A2）：CloudKit 出现「同 id 副本行」时是否会命中 2 条候选，只做了代码推理，未跑双设备场景。
3. **重复结束日按秒比较**（A4）：结束日在日期选择器里存的是零点还是当天末，没有追到 `TaskDatePickerSheet` 的赋值处；月度任务「结束日当天那一期」现在是否被截掉，需要实测一次。
4. **严格预算结转是否持久化按期的结转值**：如果结转值是按旧边界算好后存起来的，起始日 29–31 号的用户升级后，上期结转数字可能与新边界对不上（`BudgetRepository.swift:446` 的用法未展开读）。
5. **账单到期提醒在存量漂移数据上的第二期**（问题 11）：逻辑推理成立，未跑。
6. **修复记录 A 的「测试结果」一节是空的（写着「待填」）**：财务批没有可核对的测试运行记录，本次复核也没有跑。装包验收前应由执行方补上。
7. **Mac 目标**：只核对了共享源码无 UIKit 符号，没有核对 Mac 目标是否编译 `TodoRepository`（其依赖 `StrongReminderStore`、`RecycleBinService`）；B 批记录称 Mac 构建为绿，未复核日志。
