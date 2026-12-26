# M09 · HoloAI 写入/撤销 + 云任务回放/积分 审计报告

- 审计日期：2026-12-22；基线：分支 `1.2.5`，HEAD `c64e58504`；读的是**工作区当前内容**
- 方式：只读代码审计（未跑构建/测试/模拟器，未联网，未查线上数据）。所有「发生率」均未验证，只判断「代码上这条路存不存在」
- 路径缩写：`SRC` = `Holo/Holo APP/Holo/Holo/`；`BE` = `HoloBackend/src/`
- 证据等级：已复现｜代码确定｜理论风险｜尚未验证（本报告无「已复现」项，因约束不允许跑代码）

---

## 1. 两条生命周期地图

### 1.1 本地写意图（HoloAI 让 App 直接改本地数据）

新通道（服务端开关 `chatAgentV1`，**生产是否开启未验证**）：

```
用户发一句话
 └ ChatViewModel.sendMessage                                   SRC/Views/Chat/ChatViewModel.swift:1366
    ├ LocalIntentFastPath 命中 → 走老轨道确认卡（短句护栏：≤28 字/无多动作词/修改删除词全屏蔽）
    └ 未命中且 chatAgentV1 开 → runChatAgentTurn               SRC/Views/Chat/ChatViewModel+ChatAgent.swift:52
        ├ 本轮生成 1 个 usageActionId（一次对话只扣 1 次聊天额度）        :72
        └ ChatAgentRuntime.runTurn（最多 3 轮工具往返）        SRC/Services/AI/ChatAgent/ChatAgentRuntime.swift:188
            毆 云端一轮流式 → 模型下发 0..N 个工具调用（parallel_tool_calls=true）
            ⚙ 同轮并发执行全部工具（TaskGroup）                         :290-307
            │   读工具 → 只查库
            │   写工具 → ChatAgentLocalWriteAdapter.handle           SRC/Services/AI/ChatAgent/ChatAgentLocalWriteAdapter.swift:34
            │       ├ 绿灯：直接落库（记账/建任务/打卡/改账单/改习惯/改想法…）
            │       ├ 黄灯：批量修改 → 回「等用户确认」+ 候选卡，不落库
            │       └ 红灯：删除 → 模型未传 confirmed 时回确认卡；传了 confirmed=true 才删
            │           （用户在确认卡上点「确认删除」走另一条执行器 executeConfirmedDangerAction :1096）
            └ 逐个把工具结果回给模型 → 下一轮 → 模型给最终人话
        成功：finalizeMessage 把 writtenActions 写成执行批次 + 卡片           ChatViewModel+ChatAgent.swift:304
        失败/取消：persistInterruptedStreamingMessage → 「处理中断 / 已停止生成」 ChatViewModel.swift:2115-2162, 2466-2474
用户点「重试」→ retryMessage：删掉失败气泡，原话重发                      ChatViewModel.swift:2581
```

老轨道确认卡（多动作批量）：

```
Coordinator 解析出 N 个动作 → 落成 N 张「待确认」卡（同一条消息）
用户逐张确认 / 全部确认 → confirming 中间态落盘 → IntentRouter.route 落库 → 回写 confirmed
交易：来源键与交易同一次 save（重启可对账）                      ChatViewModel.swift:3526-3546
任务：先建任务，再单独补来源标记（第二次 save）                    ChatViewModel.swift:3108-3124
预算/纪念日：无来源标记                                             ChatViewModel.swift:3730-3829
杀 App 重启：reconcileInterruptedConfirmations 把卡在 confirming 的卡对账   SRC/Data/Repositories/ChatMessageRepository.swift:1535
```

### 1.2 云端异步任务（深度分析 / 周期回放 / 规划 / 回放摘要）

```
iOS                                                                 后端
start ───────────────────────────────────────────────────────────▶ 建任务行（uploading，7 天有效期）  BE/app.js:2607
登记到 UserDefaults(holo.cloudAnalysis.activeTasks)                           （按 device_id 归属，无 user 列）
打包快照 PUT /snapshot ──────────────────────────────────────────▶ 密文落库 → queued → 触发执行器      BE/app.js:2730
                                                                            执行器：原子领取（queued→running 只成功一次，带租约/代次）
                                                                            预订用户额度 reserveUserQuota                      BE/agent/cloudAnalysisExecutor.js:1221
                                                                            调模型 → 校验输出
                                                                            成功：结果落库 + 额度提交 同一事务 commitResult     :1280
                                                                            失败：释放额度 finalizeFailure                     :1355
轮询 GET /cloud/:id（2s→5s）◀──────────────────────────────────── completed + result（领取不删结果）     BE/app.js:2787
  ├ 深度分析：finalizeCloudResult 写消息 → 反查「cloud-任务ID」血统确认已落盘
  ├ 周期回放：periodReplayFinalizer → 解析 → 落档案 + 落卡 → 回读确认        SRC/Services/AI/Insight/HoloPeriodReplayCoordinator.swift:126
  └ 未确认写盘：不签收，任务保留，等回前台/冷启动重领
POST /ack（outcome=persisted/discarded）──────────────────────────▶ 首次 ack 才销毁结果密文（重放无副作用）  BE/app.js:2830
ack 丢失：客户端把 pendingAck 持久化，下次只补签收、不重复落卡
DELETE /cloud/:id（用户停止，离线时先存后补发）────────────────────▶ 整行删除；执行器下一轮前发现已删 → 释放额度  BE/app.js:2880
7 天无人处理：服务端 purgeExpired；客户端 GET 404 → 落「结果已不可用」
```

---

## 2. 问题清单

### P1-1 · AI 已经把数据写进去了，气泡却显示「失败/已停止」，点重试就重复创建并再扣一次额度

- **证据等级**：代码确定（触发条件明确；线上频率未验证；前提是 `chatAgentV1` 开关开启）
- **严重程度**：P1
- **用户会遇到什么**：对 HoloAI 说「帮我记一笔 35 元午餐，再建个明天买猫砂的待办」。AI 先把账单和待办都建好了，正要组织最后一句话时网络抖了一下（或者等太久点了停止）。气泡显示「处理中断 / 已停止生成」，没有任何卡片。用户以为没记上，点了重试——账单和待办各多出一份，聊天额度又扣了一次。
- **触发条件**：第 1 轮工具已落库后，第 2 轮及以后的云端请求失败（断网、超时、服务端 5xx、额度错误）或用户点停止。
- **影响范围**：所有经 ChatAgent 新通道执行的写动作（记账、建任务、打卡、改账单、改习惯、改想法、转账…）。老轨道确认卡不受影响（它是先确认后执行，且交易有来源键幂等）。
- **代码位置**：
  - `SRC/Services/AI/ChatAgent/ChatAgentRuntime.swift:208-350`（工具执行后继续请求下一轮，下一轮抛错直接向上冒泡）
  - `SRC/Views/Chat/ChatViewModel+ChatAgent.swift:72`（每轮对话新 usageActionId）、`:87-177`（已落库动作只存在函数局部 `turnState`）、`:304-314`（只有成功路径才 finalize）
  - `SRC/Views/Chat/ChatViewModel.swift:2115-2162`（catch：落「处理中断」）、`:2466-2474`（停止：落「已停止生成」）、`:2393-2424`（中断持久化时 `executionBatchJSON: nil`）、`:2581-2605`（重试 = 删气泡 + 原话重发）
  - `SRC/Services/AI/HoloBackendAIProvider.swift:882-922`（传输层无重试，任何网络错误都抛）
  - `SRC/Services/AI/IntentRouter.swift:251-268, 2063-2068`（记账幂等只认 `aiSourceMessageId/ItemId`，新通道 `buildManageFinanceFields` 不注入这两个键：`SRC/Services/AI/ChatAgent/ChatAgentLocalWriteAdapter+Finance.swift:781-826`）
- **根因**：「写了多少」这个事实只活在内存里的 `turnState`，失败路径没有把它落盘；重试又没有请求级幂等键，客户端与后端都把重试当成全新的一次对话。后端额度侧同理：新 turn = 新 usageActionId = 新的一笔（`BE/app.js:4068-4076`）。
- **现有保护机制及为何不够**：
  - 「反假装落库」守门（`ChatAgentRuntime.swift:226-257`）只防「没调工具却嘴上说记了」，管不到「调了工具、后面断了」。
  - 历史构造器（`ChatViewModel+ChatAgent.swift:322-412`）会把「已落库」的历史告诉模型，但失败消息没有 `chatAgentWriteApplied` 标记，重试时模型不知道刚才已经记过。
  - 交易的来源键幂等（§24.4）设计得对，但只给确认卡路径用了。
- **推荐修复**（治本，不打补丁）：
  1. 工具落库成功的那一刻就把「已写入动作」增量持久化到这条 AI 消息（而不是等整轮结束）；失败/停止收尾时照常带上执行批次和卡片，文案改为「已记录 X 项，但回复中断了」。
  2. 给每次 turn 的每个写工具调用注入来源键（`usageActionId + toolCall.id`），沿用交易已有的 `aiSourceMessageId/aiSourceItemId` 机制并扩展到任务/习惯/想法；`retryMessage` 复用原 turn 的键，命中即返回既有实体。
  3. 失败 turn 的重试不再新建 usageActionId（或后端对「同 turn 已提交、结果未完整送达」给一次宽限），避免「写成功 + 回复失败」被扣两次。
- **应补的回归测试**：第 1 轮写工具成功、第 2 轮传输抛错 → 断言消息带执行批次/卡片、实体 ID 已持久化；同输入重试 → 断言账单/任务数量不增加、ack 次数；用户在第 2 轮点停止 → 同上。
- **是否涉及未提交代码/后端发版**：`ChatViewModel.swift` 有他人未提交改动（中断原因埋点，与本问题无关）；修复需 iOS 发版；若做第 3 点需后端发版。

---

### P1-2 · AI 删除习惯：确认卡承诺「30 天内可在回收站恢复」，实际是彻底删除，几年打卡记录一起消失

- **证据等级**：代码确定
- **严重程度**：P1（数据不可恢复；与 M06 交叉）
- **用户会遇到什么**：对 HoloAI 说「把跑步这个习惯删了」，弹出红色确认卡，写着「删除习惯会移除其打卡追踪视图，可在 30 天内回收站恢复」。点确认后，习惯和它下面所有打卡记录被直接物理删除，回收站里找不到，恢复不了。
- **触发条件**：经 HoloAI 删除习惯，两条路径都中：(a) 在确认卡上点「确认删除」；(b) 模型在第二次工具调用里带 `confirmed: true`。
- **影响范围**：习惯及其全部 HabitRecord（级联删除）。手动长按删除走同一仓库函数（`SRC/Views/Habits/HabitTileView.swift:951`、`SRC/Views/Habits/Components/HabitRowLifecycleMenu.swift:154`），是否同样硬删属 M06 范围，这里只确认 AI 入口的承诺与行为不符。
- **代码位置**：
  - 承诺文案：`SRC/Services/AI/ChatAgent/ChatAgentLocalWriteAdapter+LifeRecords.swift:402`
  - 卡片确认执行器 → `deleteHabitById`：`SRC/Services/AI/ChatAgent/ChatAgentLocalWriteAdapter.swift:1123-1127`
  - 模型二次确认执行 → `deleteHabit`：`ChatAgentLocalWriteAdapter+LifeRecords.swift:418`
  - 两个函数都是 `context.delete(habit)`：`SRC/Models/HabitRepository.swift:518-526, 529-543`
  - 级联规则：`SRC/Models/CoreDataStack+HabitEntities.swift:287`（`cascadeDeleteRule`）
  - 单条软删批次工具存在，但调用方只有财务/待办/目标/想法：`SRC/Services/RecycleBinService.swift:282-297`；调用点 `FinanceRepository.swift:500,1007`、`TodoRepository.swift:613`、`GoalRepository.swift:449`、`ThoughtRepository.swift:444`——没有 Habit
- **根因**：Habit 实体已有 `deletedAt/deletedBatchId` 软删列（`CoreDataStack+HabitEntities.swift:342`），但仓库删除入口没有接软删，仍然物理删除；AI 卡片文案按其他模块的口径写，未核对习惯的真实行为。
- **现有保护机制及为何不够**：红灯确认卡只保证「用户点过确认」，不保证「确认后的后果与文案一致」。
- **推荐修复**：`HabitRepository.deleteHabit/deleteHabitById` 改为与其他模块同构的单条软删（`makeSingleItemBatch(module: .habit)` + `markDeleted`），三个调用方零改动即生效；补一条契约测试「删除习惯后回收站可见、可恢复、HabitRecord 同批」。改之前先确认 30 天物理清理对 Habit/HabitRecord 的覆盖（`RecycleBinService.swift:439-446` 按模块实体名清理，Habit 已在 `entityNames` 里，预期可用，**未实跑**）。
- **应补的回归测试**：AI 卡片确认删除 → 回收站出现该习惯与记录数一致；模型 `confirmed:true` 路径同样；恢复后连续天数统计不变。
- **是否涉及未提交代码/后端发版**：不涉及未提交代码；需 iOS 发版；涉及 CoreData 写入行为变化但不改模型，无需升级簿；CloudKit 侧软删后仍同步「deletedAt 标记」而非物理删除，对另一台设备的表现需 M02 一并确认。

---

### P1-3 · AI 改想法正文：不问是哪一条、不要确认、整篇覆盖、没有历史版本——改错了找不回

- **证据等级**：代码确定（是否被模型频繁触发未验证）
- **严重程度**：P1（与 M07 交叉）
- **用户会遇到什么**：说「把关于项目复盘的那条想法改成……」。如果库里有 3 条想法都含「项目复盘」，AI 直接改**最新的那一条**（或任意一条标签名匹配的），正文被整段替换，没有确认、没有提示改了哪条、没有旧版本可找回。
- **触发条件**：模型调用 `manage_life_records(action: "update_note")`，且关键词命中多条，或模型提炼的关键词与用户本意有偏差。
- **影响范围**：想法正文、心情、标签。
- **代码位置**：
  - 执行：`SRC/Services/AI/ChatAgent/ChatAgentLocalWriteAdapter+LifeRecords.swift:698-722`（绿灯直接执行，无歧义判断、无确认、无预览）
  - 定位：`ChatAgentLocalWriteAdapter+LifeRecords.swift:938-952`（`matchThought` = 搜索结果第一条；搜索按 `content CONTAINS[cd]` **或标签名包含**，按创建时间倒序：`SRC/Data/Repositories/ThoughtRepository.swift:205-230`）
  - 覆盖写：`ThoughtRepository.swift:330-365`（`previousContent` 只用来比对哈希，不保留）
  - 工具参数说明只写「修改…想法时的关键词」，没有要求模型给出足够唯一的定位：`SRC/Services/AI/ChatAgent/ChatAgentModels.swift:377`
- **根因**：任务域有 `matchSingleTask` 的「精确→包含→歧义则追问」三态（`ChatAgentLocalWriteAdapter.swift:655-690`），想法域没有复用这套，直接取第一条；且编辑类动作被归为绿灯。
- **现有保护机制及为何不够**：想法编辑器自身的自动保存/恢复属 M07；从 AI 入口进来的覆盖写不经过编辑器，没有任何旧值快照。
- **推荐修复**：
  1. `update_note`（以及 `archive_note`、`delete_note`、`extract_tasks_from_note`）改用三态匹配：多条命中 → 回 `needs_clarification` 带候选摘要；未命中 → 不写。
  2. `update_note` 升级为黄灯：展示「将把这条想法从 A 改为 B」的确认卡后再写。
  3. `ThoughtRepository.update(content:)` 在覆盖前保留一份旧正文（版本历史或至少上一版），供「撤销上次 AI 修改」使用——这一条与 M07 合并评估。
- **应补的回归测试**：两条想法含同一关键词 → `update_note` 返回 `needs_clarification` 且库内无变化；标签名命中但正文不含 → 不应被当作目标；确认后旧正文可取回。
- **是否涉及未提交代码/后端发版**：不涉及未提交代码；需 iOS 发版；若做第 3 点需给 Thought 实体加字段，**必须登记升级簿**（见项目 AGENTS.md「CloudKit 开发库红线」）。

---

### P2-1 · 红灯「二次确认」只靠模型自觉传 `confirmed=true`，客户端不核对之前是否真的弹过卡

- **证据等级**：理论风险（代码上确定没有绑定；是否发生过未验证）
- **严重程度**：P2
- **用户会遇到什么**：极少数情况下（模型误判、或用户话里带「确认删除」字样），AI 第一次调用就自带「已确认」，删除直接执行，不弹确认卡。任务/账单/想法/纪念日/目标还能去回收站找回（30 天）；**习惯是硬删**（见 P1-2），「彻底遗忘记忆」按文案是不可撤销。
- **触发条件**：模型在首个工具调用里传 `confirmed: true`（参数说明写了「首次删除勿传 true」，但只是提示词约束）。
- **代码位置**：`SRC/Services/AI/ChatAgent/ChatAgentLocalWriteAdapter.swift:111-115`（任务）、`+Finance.swift:281-284`（账单）、`+LifeRecords.swift:397, 580, 752, 854`（习惯/目标/想法/纪念日）、`+FocusAndContext.swift:283-300`（遗忘记忆）；分发器 `ChatAgentLocalToolDispatcher.swift:104-147` 与运行时 `ChatAgentRuntime.swift` 均无「本轮此前确实产出过 dangerConfirm」的核对。
- **现有保护机制及为何不够**：测试 `testWriteAdapterChecksBeforeGatingAndBlocksRedDelete` 只覆盖「不传 confirmed 必拦截」。
- **推荐修复**：把「确认」从模型参数改成客户端事实——运行时维护本轮已签发的 danger 卡集合（按 实体ID+动作），`confirmed` 参数只有命中集合才生效；更干净的做法是删除类一律不开放 `confirmed` 参数，只保留卡片按钮执行器这一条路（当前卡片路径已存在且幂等）。
- **应补的回归测试**：首轮直接传 `confirmed:true` → 仍返回确认卡且库内无变化。
- **是否涉及未提交代码/后端发版**：不涉及；需 iOS 发版。

---

### P2-2 · 一句话多个写动作：不是「全成或全不成」，且相当一部分成功动作在聊天里不留任何记录

- **证据等级**：代码确定
- **严重程度**：P2
- **用户会遇到什么**：
  - (a) 说「记 35 午餐、建待办、给跑步打卡」，第 3 个失败时前两个已经写进去了；界面没有逐项成败清单，只能看 AI 最后一段话怎么说。
  - (b) 说「把昨天咖啡那笔改成 50 元、招行卡、餐饮类」，如果「招行卡」没匹配上账户，金额照改、账户静默不动，回执只说「金额改为 ¥50」——用户以为都改了。
  - (c) 改账单/延期/归档/改习惯/暂停习惯这类动作成功后，气泡里**没有卡片、没有可点的实体**（只有 AI 口述），日后想找「AI 刚才改了哪条」没有依据。
  - (d) 纪念日的进阶属性（提醒天数/置顶/备注）保存失败时错误被吞掉，仍回报「已保存」。
- **触发条件**：同轮多个工具调用；或字段值在本地匹配不到；或二次保存失败。
- **代码位置**：
  - 并发执行、无事务边界：`SRC/Services/AI/ChatAgent/ChatAgentRuntime.swift:290-307`
  - 改账单字段未匹配即静默跳过：`ChatAgentLocalWriteAdapter+Finance.swift:227-251`；回执只列成功的项 `:259-262`
  - `applied()` 默认不带卡片/实体：`ChatAgentLocalWriteAdapter.swift:1035-1057`；不带 receipt 的调用例如 `+Finance.swift:259, 321, 362`、`ChatAgentLocalWriteAdapter.swift:479, 517, 547, 573, 621-637`
  - 只有 `writtenAction` 才进执行批次：`ChatViewModel+ChatAgent.swift:243-270`；`chatAgentWriteApplied` 只是一个布尔标记 `:287-289`
  - 吞错：`ChatAgentLocalWriteAdapter+LifeRecords.swift:835`（`catch {}`）；`ChatAgentLocalWriteAdapter.swift:371-372, 390, 459`、`+Finance.swift:65`（`try?`）
- **现有保护机制及为何不够**：每个工具结果都以结构化 JSON 回给模型（`persisted: true/false`），「告诉用户」完全依赖模型转述；UI 层没有逐项回执。
- **推荐修复**：
  1. 统一回执：所有 `applied()` 都产出 `actionReceipt`（已存在的回执条组件），让每条成功动作在气泡里有实体/跳转；并在工具结果里带上 `skipped_fields`，要求模型如实转述。
  2. 字段匹配失败 = 整个动作不改，回 `needs_clarification`（「没找到账户招行卡，要不要用默认账户？」），不做「改一半」。
  3. 同轮多个写工具改为串行执行 + 汇总回执（原子跨多个 CoreData 保存代价高，不建议做真事务；但串行能保证「第 N 个失败时前 N-1 个的回执已确定」）。
  4. 去掉写路径上的 `try?`/空 `catch`，失败如实回 `error`。
- **应补的回归测试**：三写一败 → 执行批次含 2 成功 1 失败且 UI 可见；字段未匹配 → 不写并追问；进阶属性保存抛错 → 回执为失败。
- **是否涉及未提交代码/后端发版**：`ChatAgentLocalWriteAdapter.swift` 有他人未提交改动（强提醒追问，无关）；需 iOS 发版。

---

### P2-3 · 任务确认卡：来源标记是「第二次保存」且失败静默；失败回写用的是旧快照；纪念日/预算没有对账分支

- **证据等级**：代码确定（需精确时机，窗口很小）
- **严重程度**：P2（任务重复创建）/ P3（纪念日重复创建）
- **用户会遇到什么**：点「确认创建任务」的瞬间 App 被杀（或来源标记那次保存失败），重开后卡片又变回「待确认」。再点一次，同一任务出现两份。
- **代码位置**：
  - 任务先建、来源后补：`SRC/Views/Chat/ChatViewModel.swift:3056-3064`（route 建任务）→ `:3118-3124`（`markTaskAISource`）；`SRC/Models/TodoRepository.swift:976-981`（`try? context.save()`，失败无感）
  - 对账找不到来源就回到待确认：`SRC/Data/Repositories/ChatMessageRepository.swift:1566-1587`
  - `confirmPendingTask` 的 catch 用入口快照 `batch`/`pendingIndex` 写回（成功路径与交易路径都已改成「重读最新」）：`ChatViewModel.swift:3065-3100`；批量确认把同一个旧快照传给每张卡：`SRC/Views/Chat/ChatViewModel+BatchSlimActions.swift:15-33`
  - 预算/纪念日确认无来源标记：`ChatViewModel.swift:3762-3817`；对账只认交易与任务；`handleCreateAnniversary` 无去重：`SRC/Services/AI/IntentRouter.swift:1667-1698`
- **现有保护机制及为何不够**：交易侧已做成「交易 + 来源键同一次 save」（`IntentRouter.swift:306-319`），任务侧注释写着「与交易侧同构」但实际是两次保存。`TodoRepository.createContextPlanTask` 已有「来源键幂等」实现（`TodoRepository.swift:983-992`），确认卡路径没有用上。
- **推荐修复**：任务确认走 `createTask(... aiSourceMessageId:itemId:)` 同一次 save（参照 `createContextPlanTask`），确认前先按来源键查重；`confirmPendingTask` 的 catch 改用 `writeExecutionCardError`；纪念日同构处理；对账函数补纪念日分支。预算本身是「有则更新」（`IntentRouter.swift:580-594`），重复确认无副作用，可不改。
- **应补的回归测试**：route 成功后、来源标记前模拟中断 → 重启对账应识别为已创建；批量确认两张卡第二张抛错 → 第一张仍为 confirmed。
- **是否涉及未提交代码/后端发版**：不涉及；需 iOS 发版；不改模型。

---

### P2-4 · 周期回放：聊天卡片显示成功、云端副本已销毁，但报告档案可能没写进去

- **证据等级**：代码确定（写盘失败的发生率未验证）
- **严重程度**：P2
- **用户会遇到什么**：用户主动生成的回放，气泡里有卡，但「报告」页签里没有这份；同周期再次点生成时不会复用旧结果，而是重新上云、再扣一次洞察额度（免费用户每周只有 1 次）。
- **触发条件**：`persistCloudInsight` 返回 false（`saveGenerating`/`saveReady` 抛错，或恢复场景下 `snapshotHash` 缺失）。
- **代码位置**：`SRC/Services/AI/Insight/HoloPeriodReplayCoordinator.swift:197`（`_ = persistCloudInsight(...)` 返回值被丢弃）→ `:205-206` 仍回 `.persisted` → `SRC/Services/AI/Agent/Cloud/HoloCloudAnalysisService.swift:625-626` ack → 服务端销毁结果（`BE/agent/cloudAnalysisTaskStore.js:533-535`）。对照：静默路径正确使用了返回值 `HoloPeriodReplayCoordinator.swift:161-171`。
- **现有保护机制及为何不够**：`.persisted` 的语义在深度分析路径是「反查消息库确认报告已落盘」（`HoloCloudAnalysisService.swift:632-658, 671-673`）；回放路径只回读了聊天消息里的结果 JSON，没有回读档案。
- **推荐修复**：明确「回放已保存」= 卡片 + 档案两者都落盘；档案失败时不 ack，走现有「保留任务待重领」分支（`HoloCloudAnalysisService.swift:658-667` 已有该分支与文案）。`saveGenerating` 每次都新建一行（`SRC/Data/Repositories/MemoryInsightRepository.swift:133-158`，只清 failed），重领前需按 (周期, snapshotHash) 复用或替换，否则重领会留下两份档案。
- **应补的回归测试**：档案写入抛错 → 不 ack、任务保留；重领成功 → 档案仅 1 行、卡片 1 张。
- **是否涉及未提交代码/后端发版**：不涉及；需 iOS 发版。

---

### P2-5 · 回放「合格」的标准两端不一致：云端判合格并扣了额度，手机端判不合格

- **证据等级**：理论风险（路径代码确定；12-21 排查后两端提示词已同步，线上发生率未验证）
- **严重程度**：P2
- **用户会遇到什么**：
  - 手动生成的回放：气泡显示「没有生成完整，点继续生成」，但额度已经扣了；点继续 = 再扣一次。
  - 后台自动回放：静默失败，什么都没有，额度照扣。
  - 本地直连轨道（`/v1/thoughts/insight`）：把解析失败当「可恢复」最多连试 3 次，每次云端通过校验就各扣一次，最后仍可能失败。
- **代码位置**：
  - 云端自述「只轻校验，完整 schema 以 iOS 解析器为真相源」：`BE/agent/cloudAnalysisExecutor.js:1398`；校验点 `:1479`，通过即 `commitResult` `:1518`
  - 手机端严格解析失败：用户路径 `HoloPeriodReplayCoordinator.swift:207-219`（失败卡 + `.discarded`）；静默路径 `:172-177`（`.discarded`）
  - 本地轨道重试：`HoloPeriodReplayCoordinator.swift:731-763, 924-951`（`MemoryInsightParseFailure` 列为可恢复，`maxAttempts = 3`）
- **现有保护机制及为何不够**：B1/B2 修的是「云端自己这关」（健康卡、90 秒预算、一次修复），让云端校验更接近手机端；但两套校验器仍是两份实现，且流式直连已在服务端缓冲校验（13-回放额度修复，已上线 813f59731）而**云端任务路径与手机端之间没有共享同一份判定**。
- **推荐修复**：把「完整 schema 校验」的权威放一处——要么云端任务路径复用直连路径已验证的同一套校验（含 iOS 解析器规则的对拍夹具 `replay-delivery-fixture-drift.test.js` 已有基础），要么手机端解析失败时不上报 `discarded` 而是保留原文并提示「已生成但格式异常，请联系反馈」并退还额度（需后端提供「客户端解析失败」的退还回执）。本地轨道对 `invalidSchema` 不应重试（重试不改变随机性之外的任何条件却会重复扣费）。
- **应补的回归测试**：云端判合格 + iOS 判不合格的夹具（双端黄金 JSON）→ 断言只扣一次且用户可见原因；本地轨道 `invalidSchema` 不重试。
- **是否涉及未提交代码/后端发版**：需 iOS + 后端双侧改动；后端需发版。

---

### P3-1 · 记账金额不校验正负/零；日期解析失败静默记成「今天」

- **证据等级**：代码确定
- **严重程度**：P3（需模型输出异常金额或异常日期）
- **用户会遇到什么**：AI 把「退款 50」误判成支出 -50，或给出 0 元账单，会被原样写入（负数支出会让余额反向增加）；模型给的日期格式手机端不认识时，账单悄悄落在今天，而不是追问。
- **代码位置**：`SRC/Services/AI/IntentRouter.swift:228-233`（只做 `Decimal(string:)`，无 `> 0` 判断）；`SRC/Models/FinanceRepository.swift:374-419`（`addTransaction` 不校验）；`SRC/Services/AI/TransactionDateResolver.swift:10-24`（解析不到回落到当前时间）；`ChatAgentLocalWriteAdapter+Finance.swift:93, 149`（转账/退款日期解析失败回落 `Date()`）。对照：转账/退款/改账单/预算都有 `> 0` 校验（`+Finance.swift:74, 128, 212`；`IntentRouter.swift:541-543`）。
- **推荐修复**：记账入口统一 `amount > 0 && amount 是有限数`；日期字段「有值但解析失败」返回追问而不是回落今天。
- **应补的回归测试**：`amount = "-50" / "0" / "abc"` → 拒绝；日期「上周五吧」解析失败 → 追问。
- **是否涉及未提交代码/后端发版**：`IntentRouter.swift` 有他人未提交改动（内容与本条无关，未逐行核对）；需 iOS 发版。

### P3-2 · 习惯/目标/想法/纪念日按关键词「取第一条命中」，多条命中时不追问

- **证据等级**：代码确定
- **严重程度**：P3
- **用户会遇到什么**：有「跑步」和「跑步拉伸」两个习惯时说「跑步打卡 3」，改/打卡/补卡的可能是另一个；目标同理；「从目标 X 解绑任务 Y」取第一个标题包含 Y 的任务，不管它是否真的挂在这个目标上。
- **代码位置**：`ChatAgentLocalWriteAdapter+LifeRecords.swift:918-935`（matchHabit/matchGoal：精确→包含→第一条）、`:850-851, 897-898`（纪念日）、`:623`（解绑取第一条）；`ChatAgentLocalWriteAdapter.swift:655-690` 是任务域已有的三态匹配，可复用。
- **推荐修复**：四个域统一复用三态匹配（`matched / ambiguous / notFound`）。
- **是否涉及未提交代码/后端发版**：不涉及；需 iOS 发版。

### P3-3 · 取消打卡用「打上再撤回」探测状态

- **证据等级**：代码确定
- **严重程度**：P3
- **用户会遇到什么**：说「取消今天跑步打卡」而今天其实没打过：系统先打一次卡再撤销，连击统计、通知、埋点各被触发一轮。
- **代码位置**：`ChatAgentLocalWriteAdapter+LifeRecords.swift:489-496`
- **推荐修复**：先读今日记录状态再决定是否切换。

### P3-4 · 同一动作跨轮重复调用不去重

- **证据等级**：理论风险
- **严重程度**：P3
- **说明**：运行时只在「同一轮」按「工具名+参数」去重（`ChatAgentRuntime.swift:265, 417-428`），跨轮只按 `toolCall.id` 缓存（`:295-296`）。模型在下一轮换个 id 重发同样的创建调用会再执行一次。与 P1-1 的来源键幂等一并解决。

### P3-5 · 云任务只认「这台设备」

- **证据等级**：代码确定（属设计现状，非缺陷）
- **说明**：任务登记在本机 UserDefaults（`HoloCloudAnalysisService.swift:108, 153-226`），服务端五条路由全部按 `device_id` 校验（`BE/app.js:2735, 2792, 2835, 2885`）。因此：多设备**不会**重复消费同一结果（已核实）；代价是换机、重装、清数据后，7 天内在途任务的结果无法再领取，且服务端行要等 7 天才清。账号切换后同一设备仍能取到前一账号留在该设备的任务结果——鉴权模型属 M10，**未验证**是否构成问题。

### P3-6 · 回执补发只在「回前台/冷启动/点通知」时触发

- **证据等级**：代码确定
- **严重程度**：P3（无数据风险）
- **说明**：`poll()` 遇到 `pendingAck` 只尝试一次 ack 就退出（`HoloCloudAnalysisService.swift:499-502, 676-695`），用户停在前台且网络时好时坏时不会自动重试；后果只是服务端结果多留到 7 天过期，不影响用户。

---

## 3. 已核实无问题的点

| 核对项 | 结论 | 依据 |
|---|---|---|
| 云任务原子领取、重复执行 | queued→running 只成功一次，带租约与领取代次；旧执行者迟到写不进终态 | `BE/agent/cloudAnalysisTaskStore.js:66-71, 95-101, 103-112`；`tests/cloud-task-scheduler.test.js` |
| 结果落库与额度提交原子性 | 同一短事务，崩溃不会「有结果没扣费」或反之 | `BE/agent/cloudAnalysisExecutor.js:1280-1309` |
| 失败/取消/过期释放额度 | 失败释放；用户取消（行被删）下一轮前停止并释放；过期 `abandon` | `cloudAnalysisExecutor.js:1260-1273, 1355-1387`；`tests/cloud-analysis-executor.test.js:839, 873` |
| 预留在执行途中被清理 | `commitChecked` 更新 0 行 → 按原身份补结算；额度不够则回滚结果、不推送成功 | `cloudAnalysisExecutor.js:1316-1336`；`quotaActionLedgerStore.js:547-560` |
| 回执丢失 | 客户端把 `pendingAck` 持久化，重领只补签收不重复落卡；服务端 `consumeResult` 只首次生效，重放回执不改结论 | `HoloCloudAnalysisService.swift:676-695`；`BE/app.js:2838-2846`；`tests/CloudTaskDeliveryTests.swift:254` |
| 重复拉取结果 | GET 不删结果；多领一次只多一条 `fetched` 事件 | `BE/app.js:2814-2819`；`cloudAnalysisTaskStore.js:528-535` |
| 多设备拉同一任务 | 按设备隔离，跨设备 404 | `BE/app.js:2735, 2792, 2835, 2885`；`tests/cloud-analysis-task.test.js:82` |
| 等待超时误删结果（12-10 事故） | 超时只停高频查询，不 DELETE | `HoloCloudAnalysisService.swift:716-733`；`CloudTaskDeliveryTests.swift:202` |
| 周期回放 B1/B2（健康卡、90 秒预算、一次修复） | 在途修复已在工作区代码中 | `cloudAnalysisExecutor.js:1449-1509` |
| 直连流式 insight 先校验再交付再提交 | 已上线（813f59731） | `BE/app.js:1367-1376, 3633+`；`docs/_common/plans/2026-12-21-.../13-回放额度修复与生产发布.md` |
| 聊天额度：一次对话多轮只扣一次 | 同 turn 复用 usageActionId；同 actionId 10 分钟内重复 reserve 返回 duplicate 不再扣 | `ChatViewModel+ChatAgent.swift:72`；`BE/app.js:1182-1241`；`quotaActionLedgerStore.js:16-24, 339-356` |
| 流式中断结算 | 流式失败/审核拦截均释放预留 | `BE/app.js:1335, 1372-1375` |
| 保留期清理误删任务/账本 | 清理目标只有请求日志、调用日志、业务事件、产品事件、崩溃、遥测、后台成本；云任务仅按 7 天有效期清 | `BE/app.js:573-596`；`BE/db/logRetention.js` |
| 红灯首调必拦截 | 未传 confirmed 时任务/账单/习惯/目标/想法/纪念日/遗忘记忆均返回确认卡 | `ChatAgentLocalWriteAdapter.swift:111-135` 等；`ChatAgentContractTests.swift:171, 2048, 2173, 2436` |
| 0 工具却口头称「已记录」 | 自动纠偏一轮；历史毒样本剔除 | `ChatAgentRuntime.swift:226-257`；`ChatViewModel+ChatAgent.swift:390-398` |
| 工具轮上限、同轮重复调用去重 | 最多 3 轮；同轮同名同参只留一条 | `ChatAgentRuntime.swift:168, 265, 417-428` |
| 预算重复确认 | 有则更新，不产生重复预算 | `SRC/Services/AI/IntentRouter.swift:580-594` |
| 交易确认卡被杀重启对账 | 来源键与交易同一次 save；confirming 中间态落盘 | `IntentRouter.swift:306-319`；`ChatViewModel.swift:3517-3531`；`ChatMessageRepository.swift:1551-1564` |
| 03-D 预算一致性的客户端配套 | 03-D 是后台内部成本预算（微单位），不涉及会员积分，无客户端配套项 | `docs/_common/plans/2026-12-21-.../04-D-预算一致性.md` |
| 本地快路径与云端分歧 | 快路径护栏保守（≤28 字、无多动作词、修改/删除/否定词全部回退云端）；未发现会「写错模块」的通路 | `SRC/Services/AI/LocalIntentFastPath.swift:141-176` |

---

## 4. 测试覆盖缺口清单

iOS（`HoloTests/Services/AI/ChatAgent/ChatAgentContractTests.swift`、`Services/AI/Agent/CloudTaskDeliveryTests.swift`、`Models/HoloPeriodReplayDeliveryTests.swift`）

1. 写工具已落库 → 后续轮次传输抛错 / 用户停止：消息状态、执行批次、重试后的实体数量与扣费次数（P1-1）
2. 跨轮同参不同 id 的重复写工具调用（P3-4）
3. `update_note` / `update_habit` / `retroactive_check_in` / `unlink_from_goal` 多条命中的歧义处理（P1-3、P3-2）
4. 删除习惯后回收站可见可恢复（P1-2）
5. 首轮直接带 `confirmed: true`（P2-1）
6. 同轮多写动作部分失败的回执与执行批次（P2-2）
7. `update_transaction` 字段未匹配 → 不写并追问（P2-2）
8. 记账金额 `<= 0` / 非数值 / 日期解析失败（P3-1）
9. `confirmPendingTask`：route 成功后来源标记前中断 → 重启对账；catch 回写不回滚兄弟卡（P2-3）
10. `reconcileInterruptedConfirmations` 对预算/纪念日卡的行为（P2-3）
11. `finalizeCloudReplay` 档案写入失败 → 不 ack；重领不产生重复档案行（P2-4）
12. 云端合格 + iOS 解析失败的双端夹具（P2-5）
13. 现有 `testReplayUnconfirmedWriteKeepsTaskUntilRealSave` 只覆盖「finalizer 返回 nil」，不覆盖「档案失败但卡片成功」

后端（`HoloBackend/tests`）

14. 云端 `checkInsightOutput` 与 iOS `MemoryInsightResponseParser` 的黄金样本对拍（目前只有 `replay-delivery-fixture-drift.test.js` 的漂移检测，范围未核实）
15. 「客户端回执 outcome=discarded 且原因为解析失败」时的额度处理口径（当前无此语义）
16. 「同 turn 已提交、后续轮次失败」的额度宽限（当前每次 retry 都是新 actionId，属预期行为但无测试钉住）
17. 设备归属与账号归属不一致时（同设备切换账号）云任务结果的可取性（鉴权口径，未验证）

---

## 5. 未能查完的部分（如实列出）

1. **直连 insight 轨道**（`MemoryInsightService.swift`，`c64e58504` 改了 `MemoryInsightResponseParser`）：流式扣费点、断流结算、`forceRefresh` 重试是否每次都扣，未逐行读。
2. **`ChatAgentLocalWriteAdapter+FocusAndContext.swift`**：只读了记忆治理段；专注控制与「事情（Matter）」生命周期未审。
3. **`+Finance.swift:408-595`**（订阅/分期/大件/专项财务项目管理）与 **`+LifeRecords.swift:141-385`**（新建/更新/暂停/恢复/归档习惯的参数校验）未逐行读；`manage_account` 的账单日/还款日范围校验依赖仓库层，未核实。
4. **`HoloReplayDigestService`**（回放摘要归纳后台任务）、**context_plan 云规划**的领取/ack/保存回执，未审（12-21 证据里提到「一份摘要已回执、无保存事件」，未定位原因）。
5. **发现（discovery）与想法整理（organize / semanticRelate / categoryBrief）**的后端结算与客户端回放未审；只抽查了 `thought_organize_operations` 按 `operation_id` 查询无主体条件——数据由请求体自带、不按库内内容返回，判断无越权读取，但未做完整核对。
6. **老轨道 `ConversationCoordinator` 的多动作批量执行**：只读了确认卡路径， Coordinator 内部「立即执行」类动作的失败回滚未读。
7. **`LocalIntentFastPath` 与云端的分类口径**（快路径用本地学习映射、云端用四级匹配）未逐条比对同一句话的结果。
8. **HoloMac 目标**是否与新通道共用同一套写适配器与中断收尾，未核实（注释称共享核心）。
9. **所有线上发生率**：未查生产数据库与日志；`chatAgentV1` 在生产是否开启未验证——P1-1、P2-1、P2-2、P3-x 的实际影响面取决于此。
10. **`FocusSession` 单条删除**是否进入回收站（`FocusSessionRepository.delete` 写 `deletedAt`，但恢复引擎是否覆盖未核实）。
11. **CloudKit 侧**：AI 写入后的跨设备同步冲突、另一台设备已同步后的「撤销」表现，属 M02，未审。
