# 复核 C — 回收站改动（习惯 / 纪念日 / 目标删除进回收站 + 恢复引擎重写）

- 复核对象：`修复记录-C-回收站.md` 所列改动的工作区差异（`git diff HEAD`，基于 d895f5fee）
- 复核方式：只读。读代码、对比 HEAD 版本、全库检索读取入口；没有构建、没有跑测试。
- 源码路径相对 `Holo/Holo APP/Holo/Holo/`（下称 SRC）。行号为复核时工作区位置。

---

## 一、结论

**可以装包验收，没有发现阻塞问题。** 有 3 处「应修」都不影响主流程（删 → 进回收站 → 整批恢复 → 到期清除），可以装包后并行修；另有 1 项必须由主会话在装包前补做（Mac 目标编译，见「没能核实」第 1 条）。

判断依据：

1. 恢复引擎对 HEAD 已支持的每一种恢复场景都保留了，整批恢复的语义只有两处有意的变化（随行跟根走、恢复时清旧标记），都核对过是对的。
2. 习惯改成软删后，全库 57 处习惯 / 打卡查询逐个看过，仍不过滤的 5 处里没有一处会让已删习惯重新出现在用户能看到的列表里。
3. 删除、恢复都是一次保存；新代码里没有「删了之后又去读它」的写法。
4. 新增测试的断言是带具体数字的（31 条、连续 30 天、排序号 7 等），实现写错会红。

---

## 二、问题清单

### C-1　应修｜回收站里的习惯仍然可以被「补卡」和「恢复暂停 / 归档」

**用户会遇到什么**：概率低，但一旦发生会有脏数据。习惯在回收站期间（比如另一台设备刚删掉它、本机的习惯详情页还开着），在详情页月历里补一天卡，会给一个已删除的习惯新添一条「活着」的打卡。这条打卡在日历、记忆长廊热力图里会显示成一条找不到归属习惯的记录；30 天后习惯被物理清除时它又被连带删掉。恢复暂停 / 归档则是「操作显示成功但看不到任何变化」，恢复后习惯带着被改过的状态回来。

**证据**：

- `SRC/Models/HabitRepository.swift:852-858` `retroactiveCheckIn(for:on:…)` 只检查 `retroactiveSupported(habit)`，没有 `habit.deletedAt == nil` 的闸；同文件 `:639`（打卡）、`:698`（数值）这批已经补了同样的闸，补卡这条漏了。
- `SRC/Models/HabitRepository.swift:489-492` `resumeHabitById`、`:569-572` `archiveHabitById`：`NSPredicate(format: "id == %@", habitId)`，没有排除软删；同批修的 `deleteHabitById`（`:559`）和 `unarchiveHabitById`（`InteractionRebuild.swift:252`）都加了 `AND deletedAt == nil`，这两条是同一族里漏掉的。

**推荐修法**：三处补同一句闸（`retroactiveCheckIn` 入口 `guard habit.deletedAt == nil`；两个按编号查找加 `AND deletedAt == nil`）。

### C-2　应修（低）｜删纪念日连带任务后，任务模块的内存列表没有主动重载

**用户会遇到什么**：在纪念日页选「删除纪念日及 N 条关联任务」后，直接读任务仓库内存列表的界面（AI 对话里的任务卡等）可能还显示这些任务，直到下一次刷新。删除目标那条路径没有这个问题。

**证据**：

- `SRC/Models/AnniversaryRepository.swift:304-314`：只发了 `.todoDataDidChange` 通知，没有调 `TodoRepository.shared.loadActiveTasks()` / `loadTrashedTasks()`。
- 对照 `SRC/Models/GoalRepository.swift:493-495` 删除目标时两样都做了。
- 是否真会残留取决于各界面是「收到通知自己重查」还是「直接读内存列表」，我没有逐个界面核实（见「没能核实」第 3 条）。HEAD 的旧路径（`AnniversaryTaskGenerator.softDelete`）也是只发通知，所以不算回归。

**推荐修法**：`softDeleteAnniversary` 保存成功后补两行 `loadActiveTasks()` / `loadTrashedTasks()`，与删除目标对齐。

### C-3　应修（低）｜同名冲突默认跳过后，提示是「已恢复 0 条」，旧打卡 30 天后会被清掉

**用户会遇到什么**：误删习惯「阅读」→ 重建了一个同名的「阅读」→ 到最近删除想找回旧记录 → 弹冲突页、默认跳过 → 提示「已恢复 0 条，跳过 1 条重复」。用户若没注意，旧习惯连同几年的打卡 30 天后被永久清除。勾「仍然恢复」则会得到两个同名习惯，历史不会合并。

**证据**：`SRC/Views/Settings/RecycleBinView.swift:383-385` 的提示拼法；`SRC/Services/RecycleBinRestoreEngine.swift:528-536` 习惯冲突 = 名字 + 类型。这是 HEAD 就有的冲突规则，不是本批引入，但本批让「单条删习惯」第一次走进这条规则，触达面变大。

**推荐修法**：不改引擎。建议在冲突页对「习惯」这一类补一句说明（跳过 = 旧记录将在到期后清除），或由东林拍板「同名时恢复后自动改名 / 合并」的口径。属于产品决策，不是代码缺陷。

### C-4　建议｜`restoreSingleObject` 与 `restoreBatch(moduleFilter:)` 在新模型下会「恢复 0 条」

**用户会遇到什么**：目前没有入口能触发（回收站页面只调用整批恢复，见 `RecycleBinView.swift:362、382`）。以后若有人按单条 / 按模块接入，恢复「目标批次里的专属习惯」或「单条打卡」会静默恢复 0 条——因为它们的根不在本次范围里。

**证据**：`RecycleBinRestoreEngine.swift:124-135`（单条判定：只认「以它为根」的随行，不认它的上级）、`:143-146`（`decision = decide(owner)`：根不在范围 → 随行不恢复）。HEAD 的单条恢复是「恢复它自己 + 联动父对象」。

**推荐修法**：在两个方法的文档注释里写明这个语义变化；或给单条入口加断言「该对象在批次里必须是根」。不阻塞。

### C-5　建议｜纪念日 / 目标删除保存失败时，内存里会留下「已删除」的半截状态

**证据**：`AnniversaryRepository.swift:284-310`、`GoalRepository.swift:444-492`：`try context.save()` 失败直接抛出，此前已写入的 `isSoftDeleted = true` / `deletedAt` 留在内存对象上，没有像 `HabitRepository.swift:531-538` 那样还原。HEAD 同样如此，不是回归；只是同批里习惯那条做了、另两条没做，口径不齐。

**推荐修法**：照 `deleteHabit` 的写法，失败时逐个 `clearDeletedMark()` + 还原旧标记。

### C-6　建议｜回收站里原有的「任务回收站旧标记」任务，会随纪念日整批恢复成正常任务

**证据**：`AnniversaryRepository.swift:318-322` 取关联任务只过滤 `deletedAt == nil`；任务模块的旧版回收站是 `deletedFlag == YES` 且没有 `deletedAt`（`TodoRepository.swift:156-158`）。这类任务会被一并打进批次，恢复时 `deletedFlag` 被清成 false（`RecycleBinRestoreEngine.swift:246`），从旧回收站直接回到进行中。HEAD 的旧路径同样不过滤，不是回归。

**推荐修法**：`aliveLinkedTasks` 加 `AND deletedFlag == NO`。

### C-7　建议（存量）｜恢复预检在主线程整批加载

**证据**：`RecycleBinRestoreEngine.swift:306-312` 用 `viewContext` 构造 `RecycleBinBatchContents`，批次内全部对象进内存；HEAD 也是在主线程全量取。本批让单条删习惯也产生批次，但习惯打卡通常一天一条，量级不大。「清空所有数据」那种大批次是存量问题。

**推荐修法**：预检改走后台上下文，只取冲突判定需要的字段。

---

## 三、逐项核对表

| # | 必查问题 | 结论 | 关键证据 |
|---|---|---|---|
| 1 | 恢复引擎重写的行为等价性 | **通过**。HEAD 的实体清单（财务 6 类、想法 3 类、任务 4 类、习惯 2 类、纪念日、目标 2 类、聊天、AI 报告、长期记忆、周计划、辅助实体）全部沿用；冲突检测仍是交易 / 任务 / 习惯 / 想法四类、其余直接可恢复；联动父对象在 HEAD 基础上多了「打卡按编号找习惯」「进度记录找目标」两条。 | `RecycleBinService.swift:62-100` 实体清单未改；`RecycleBinRestoreEngine.swift:507-549` 与 HEAD 的 switch 逐条对应；`:255-288` |
| 1b | 根 + 随行判定是否正确 | **正确**。随行 = 打卡→习惯、进度记录→目标、任务→目标（关系）或纪念日（来源编号）、习惯→目标；清单 / 文件夹不做根，所以「删清单」批次行为不变。上级不在本批次时对象自己是根。 | `:192-210` `ownerKey`；`:143-146` |
| 1c | 同名跳过会不会误伤用户新建的数据 | **不会覆盖新数据**：跳过的是回收站那条，新建的保留。但默认跳过后旧数据到期会被清（见 C-3）。 | `:328-330`；`RecycleBinView.swift:383` |
| 1d | 预检数字与实际恢复数是否一致 | **一致**。预检与执行用同一个 `RecycleBinRestoreDecision`，跳过名单由预检传给执行。测试里预检 31 = 实际 31、预检 0 = 实际 0。 | `:315-332`、`:346-353`；`CategoryOrphanRepairTests` |
| 2 | 清旧版软删标记的范围 | **不过宽，且四种实体全覆盖**。只对「本次判定要恢复的对象」清（`:220-223`）；仍在回收站的对象不动。全库只有 4 个实体有新旧两套标记：任务、任务标签（`deletedFlag`）、想法、纪念日（`isSoftDeleted`），`:244-252` 四个都在。联动恢复的父对象只有账户 / 分类 / 习惯 / 清单，都没有旧标记，所以 `restoreIfDeleted` 不清旧标记不构成遗漏。多设备：旧标记和 `deletedAt` 是同一行上的普通同步字段，一起同步。 | `:244-252`、`:258-263`；全库检索 `isSoftDeleted` / `deletedFlag` 定义 |
| 3 | 习惯软删读取入口是否漏网 | **主流程无漏网**；仍不过滤的 5 处见第四节，后果都不影响可见列表，其中 3 处并入 C-1。 | 第四节 |
| 4 | 目标删除连带 | **通过，选择语义不变**。双选弹窗没动，只改了确认文案；专属任务 / 习惯打软删标记后保留归属，手动关联的旧任务 / 习惯照旧解除关联（`sortedTasks` / `sortedHabits` 只列未删除的）；任务提醒在保存后取消；恢复时目标 + 进度 + 专属任务 / 习惯 + 打卡一起回来（测试 `restored == 4`）。 | `GoalRepository.swift:444-500`；`Goal+CoreDataProperties.swift:142-152`；`GoalUIRedesignTests` |
| 5 | 30 天清理 | **通过**。习惯与打卡同一 `deletedAt` 同一清除；纪念日清除时连带年轮（年轮按「被清除的纪念日编号」取，不会误删在用纪念日的年轮）；目标清除后的计划修订等孤儿行是存量（HEAD 的目标软删同样 30 天后被清）。 | `RecycleBinService.swift:461-462`、`:508-528` |
| 6 | `softDeleteWithBatch` 通用入口 | **通过**。批次号是随机 UUID；批次实体与业务实体在同一个 CloudKit 库，会同步到其他设备，另一台设备的最近删除里同样可见。保存失败时 `deleteHabit` 会删掉刚建的批次行，不留空批次。 | `RecycleBinBatch.swift:56-77`；`HabitRepository.swift:531-538`；`CoreDataStack.swift:112、727` |
| 7 | 保存原子性 / 读已删除对象 | **通过**。删习惯、删目标、删纪念日（含连带任务）各一次 `save()`；恢复一次 `save()`。清除时先把编号取出来再删对象。新代码没有「`context.delete` 之后读属性」的写法（本批已改成软删，删除路径上不再有 `context.delete` 业务对象）。 | `HabitRepository.swift:522-545`；`RecycleBinService.swift:485-505` |
| 8 | 性能 | **无明显恶化**。预检主线程全量加载是存量（C-7）；最近删除列表按「批次数 × 模块数 × 实体数」做计数查询，在后台上下文；单条删除增多后批次数会变多，量级可接受。 | `RecycleBinService.swift:315-353` |
| 9 | 测试是否真覆盖 | **基本可信**。断言带具体数字（31 / 30 / 7 / 0 / 1），实现写错会红。缺口：没有「习惯 + 打卡到期物理清除」用例（只有纪念日的）；没有「跨模块冲突」（目标批次里习惯重名被跳过）的用例；没有删除保存失败的用例。 | `CategoryOrphanRepairTests.swift`、`GoalUIRedesignTests.swift`、`HighlightDetectorBatchTests.swift` |

### 关于「B 批删清单依赖 C 批清旧标记」的核实

- 这段逻辑是对的：删清单时给任务打了 `deletedFlag = true`（`TodoRepository.swift:324`），恢复引擎对每个要恢复的任务清回 false（`RecycleBinRestoreEngine.swift:246`）。清单本体没有旧标记，不需要处理。
- 范围没有过宽：只清本次恢复的对象；同批次里被跳过（留在回收站）的任务不会被清。
- 全库再查一遍：带「新旧两套标记」的实体只有任务、任务标签、想法、纪念日四个，全部已覆盖。专注记录（`FocusSession`）是另一回事：它删除时写了一个随机批次号却没有批次行（`FocusSessionRepository.swift:70`），是存量、与本批无关。

---

## 四、仍不过滤软删的读取入口清单

全库 57 处习惯 / 打卡查询，以下 5 处不带 `deletedAt`：

| 位置 | 性质 | 用户可见后果 |
|---|---|---|
| `HabitRepository.swift:489-492` `resumeHabitById` | 按编号查找 | 回收站里的习惯可被「恢复暂停」，操作无效但显示成功（C-1） |
| `HabitRepository.swift:569-572` `archiveHabitById` | 按编号查找 | 同上，可被归档（C-1） |
| `HabitRepository.swift:852-858` `retroactiveCheckIn` | 写入入口 | 可给回收站里的习惯补卡，产生无主打卡（C-1） |
| `LifePlanRepository.swift:395-403` `deleteHabit` | 周计划「撤销确认」的物理删除 | 撤销刚创建的习惯；修复记录已说明不在范围 |
| `UnderstandingDataSource.swift:102`、`HoloLifeFeatureDataSource.swift:377` | 先取窗口内全部打卡再按在用习惯表过滤 | 结果正确；只是回收站里的打卡会占用「最多取 2000 / 2500 条」的名额，极端情况下挤掉几条旧记录 |

另有 3 处不过滤但无害：`validateStorageUnitChange`（注释写明有意包含回收站记录）、`HabitPauseWindowRepair`（修复窗口边界）、`GoalRepository.makeHabit`（算最大排序号）。

任务书点名的入口逐个结论：小组件快照与小组件意图（走 `getActiveHabits`，已过滤）、今天看板（`activeHabits`）、日历（`getRecords(from:to:)` 与 `CalendarEventProvider`）、记忆长廊（本批补齐）、周报 / 每日简报（`getRecords` / `DailySenseStateBuilder`）、AI 工具与 AI 对话（`matchHabit` 走内存列表）、提醒调度（`getActiveHabits`）、统计与成就（仓库方法 + 本批补齐）、导入导出（没有直接查习惯的代码）、`HabitDuplicateRepair`（按编号分组）、专注（`findHabit`）、Mac 目标视图（走仓库内存列表）——都没有漏网。

---

## 五、没能核实的点

1. **Mac 目标（HoloMac）编译**：修复记录自己写了「未做」。本批改的 `HabitRepository` / `GoalRepository` / `AnniversaryRepository` / `RecycleBinBatch` 是两端共用文件，iOS 编过对 Mac 没有证明力。装 Mac 包之前必须单独跑一次 HoloMac 构建。小组件目标方面，`RecycleBinBatch.swift` 本来就在小组件的编译清单里（`project.pbxproj:3299`），小组件没有调用删除习惯的入口，不会有运行时风险。
2. **另一台设备上的提醒**：删除时只在本机取消通知；另一台设备要靠它自己的重排机制。这是存量机制，我没有验证另一台设备会不会在同步后自动下线该纪念日 / 任务的提醒。
3. **C-2 是否真会残留**：没有逐个界面核实「收到任务变更通知后是重查还是读内存列表」。
4. **小组件进程里的数据模型是否包含批次实体**：没有调用路径，未追查。
5. **本地化**：新增文案的中文词条都在 `Localizable.xcstrings` 里查到了；英文译文是否齐全没有逐条看。
6. **测试结果**：修复记录里的「279 个用例 275 通过」是对方跑的，我按要求没有重跑。
7. **与他人的同文件改动**：`AnniversaryListView.swift` 里的深链定位、`ChatAgentLocalWriteAdapter+LifeRecords.swift` 里的想法改写、`Localizable.xcstrings` 的其他词条不属于本批，没有复核。
