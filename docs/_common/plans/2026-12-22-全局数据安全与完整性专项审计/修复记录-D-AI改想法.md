# 修复记录 D · AI 改想法（H-003）

> 2026-12-23 ｜ 对应审计：03 已确认问题清单 H-003、M09 P1-3、12 §6.1 ｜ 状态：代码与自动化测试已完成，待东林真机验收；**未提交、未推送**
> 源码路径前缀省略为 `Holo/`（= `Holo/Holo APP/Holo/Holo/`），测试路径前缀省略为 `HoloTests/`。

## 一句话结论

以前让 HoloAI「把某条想法改成……」，它不问是哪条、不要你确认，直接整篇覆盖，原文找不回。现在：**搜到多条先让你选是哪条；只有一条也要先征得你同意才改；改之前把原文存进回收站，30 天内可以找回。**

## 改了什么（你会感受到的变化）

| 场景 | 以前 | 现在 |
|---|---|---|
| 说「把关于装修的想法改成……」，库里有 3 条都提到装修 | 直接改最新的（或任意一条标签同名的），不问 | 不动任何数据，AI 列出这几条的首行让你说是哪条 |
| 只搜到 1 条 | 直接整篇覆盖，没有任何提示 | AI 先告诉你「要把『周会纪要』这条改成……吗？」，你回复确认后才改 |
| 改完想反悔 | 原文已丢，找不回 | 「设置 → 回收站」里有一条「AI 修改前的想法 · 周会纪要」，点恢复就能找回原文（作为一条独立想法） |
| AI 回复完不知道改了哪条 | 只有一句「已更新这条想法」 | 聊天里多一条可点的回执「修改想法 · 原文在回收站」，点开直达这条想法 |
| AI 同一轮里自问自答、没等你回复就自己带上「已确认」再改一次 | 会执行 | 拦下，不改 |
| 归档 / 删除 / 从想法提取任务时搜到多条 | 也是直接挑第一条 | 同样先问是哪条；删除在没定下来是哪条之前不会弹删除确认卡 |
| 想法带「不参与 AI」的标签 | AI 查不到它，但改 / 删 / 归档却能按关键词撞上并操作它 | AI 改 / 删 / 归档 / 提取这条路同样看不到它，和查询口径一致 |
| 想法里有排版（加粗、清单等结构化内容）被 AI 改写正文 | 列表显示新正文，但点开编辑器还是旧内容（两套事实） | 旧排版一并清掉，正文是唯一事实；旧排版随原文进了回收站 |

## 为什么这么定

**1. 分级：从绿灯改黄灯，不改红灯。**
删除想法是红灯（最重的一档，有专门的红色确认卡）。改想法是「覆盖写」，比删除轻一档——因为原文会留底、可以找回，不是不可逆。项目里黄灯的既定含义就是「不悄悄改，先等用户确认」，所以对号入座是黄灯。审计 06 方案 0-6 也是这个口径。

**2. 命中多条：复用现成的「追问」机制。**
任务模块早有一套「精确 → 包含 → 多条就追问」的定位规则，想法模块这次照同一套做，并按想法的特点分三层收窄：**首行正好等于关键词 → 正文包含关键词 → 只有标签同名**。正文有命中时，就不再去看那些「只是标签同名」的想法，避免改错对象。

**3. 留旧值：把「修改前的原文」存进回收站，原想法的身份证不变。**
任务书里不推荐的是「把旧想法删进回收站 + 用新内容另建一条」——那样这条想法就换了身份证，由它转出的任务、想法之间的引用都会指到已经删掉的那条上。这次反过来做：**新内容写在原想法上（身份证不变、所有链接照旧），另存一条「修改前的原文」直接放进回收站**。回收站的存储、30 天保留、列表展示、恢复、过期清理全是现成的，不用新增数据表；另存与改写在同一次写库里完成，不会出现「旧的没存住、新的已经改了」。审计 03 / 06 / 07 三份文档的验收口径都是「旧内容可在回收站找到」，与这里一致。

## 改动明细（文件:行号）

| 文件 | 位置 | 改了什么 |
|---|---|---|
| `Holo/Data/Repositories/ThoughtRepository.swift` | 432-519 | 新增 AI 改写专用入口 `updateKeepingPreviousVersionInRecycleBin`：先把现状复制成一条独立记录并软删进回收站（带独立批次，摘要「AI 修改前的想法 · 首行」），再覆盖原想法；改正文时一并清掉旧的结构化内容。副本保留原创建时间与用户自己的标签，不带 AI 自动标签。 |
| `Holo/Services/AI/ChatAgent/ChatAgentLocalWriteAdapter+LifeRecords.swift` | 65-66 | 想法域四个动作（修改 / 归档 / 删除 / 提取任务）统一走新入口 `handleThoughtWrite` |
| 同上 | 695-716 | 新增 `handleThoughtWrite`：想法域写操作统一入口，仓库可注入（生产用主库，测试用内存库） |
| 同上 | 718-793 | `handleUpdateNote` 重写：命中多条 → 追问；没说要改什么 → 追问；未确认 → 返回黄灯确认请求（写明改哪一条、改成什么），不落库；带 `confirmed` 才执行，成功后挂一条可点回执 |
| 同上 | 796-888 | 归档 / 删除 / 提取任务改用三态定位：命中多条先问，不挑第一条 |
| 同上 | 1022-1100 | 新增想法域定位 `matchSingleThought`（首行等于 → 正文包含 → 仅标签同名，三层；只认 AI 可见的想法）、摘要 `thoughtSnippet`、追问 `noteTargetAmbiguous` |
| `Holo/Services/AI/ChatAgent/ChatAgentLocalToolDispatcher.swift` | 30、140-146、158-205 | 新增「改想法同轮确认闸」：同一轮对话里已经发出过确认请求之后，再带 `confirmed` 的改想法调用不执行（同一轮里等不到用户回复） |
| `Holo/Localizable.xcstrings` | 词条「AI 修改前的想法 · %@」（当前在第 9451 行附近，该文件别的线也在改，行号会漂移） | 定点插入回收站批次摘要词条（英文：Thought before AI edit · %@，占位符各 1 个、顺序一致） |
| `HoloTests/Services/AI/ChatAgent/ChatAgentContractTests.swift` | 2652-2668、2464-2476 | 既有端到端用例里的「改想法」步骤改为「先请求确认 → 新一轮确认后改写」；清理步骤补上回收站副本与批次 |
| 同上 | 2912-3196 | 新增测试类 `ChatAgentNoteUpdateSafetyTests`（10 个用例） |

没有改：`ChatAgentLocalWriteAdapter.swift`、`IntentRouter.swift`、`ChatViewModel.swift`（他人有未提交改动）、`ThoughtRepository+EditorCommit.swift`、pbxproj、后端。未新增源码文件，未新增数据表或字段。

> **看 diff 时注意**：`ChatAgentLocalWriteAdapter+LifeRecords.swift` 里另有一处改动**不是本任务做的**——第 581 行附近「删除确认 · 目标」的 `consequenceNote` 文案（补了「30 天内可在『设置 → 最近删除』恢复」），是并行的回收站 / 目标那条线改的，与本任务的想法域改动不重叠，本任务没有动它。

## 测试

**新增测试类** `ChatAgentNoteUpdateSafetyTests`（在既有文件 `HoloTests/Services/AI/ChatAgent/ChatAgentContractTests.swift` 内，内存库，不碰真实数据），共 10 个用例：

| 用例 | 验证什么 |
|---|---|
| `testUpdateNoteWithMultipleHitsAsksWhichOneAndLeavesBothUntouched` | 命中两条 → 返回追问 + 两条首行，两条都没被改，回收站无记录 |
| `testUpdateNoteWaitsForConfirmationThenKeepsPreviousVersionInRecycleBin` | 命中一条 → 返回黄灯确认请求（带目标首行与变更内容），库未变；确认后正文已更新、原想法 id 不变；回收站出现一条带批次的原文副本；清掉软删标记（= 恢复）后旧正文作为独立想法回到列表 |
| `testUpdateNotePrefersBodyHitOverTagOnlyHit` | 一条正文含关键词、另一条只是标签同名 → 定位到正文那条 |
| `testUpdateNotePrefersExactFirstLineMatch` | 两条正文都含关键词，但只有一条首行正好等于关键词 → 直接定位，不算歧义 |
| `testUpdateNoteNeverTargetsThoughtsHiddenFromAI` | 带「不参与 AI」标签的想法：不定位、内容不回传给模型、不被改 |
| `testConfirmedUpdateNoteIsRejectedWithinSameTurn` | 同一轮里模型自己带 confirmed 再调 → 拦下、库不变；新一轮（用户已回复）带 confirmed → 正常执行 |
| `testUpdateNoteWithoutAnyChangeAsksWhatToChange` | 只给关键词没说改什么 → 追问，不动库 |
| `testUpdateNoteClearsStaleStructuredContentAndKeepsItInRecycledCopy` | 有结构化内容的想法改写后：原想法结构化内容清空；旧结构化内容在回收站副本里 |
| `testArchiveAndDeleteNoteWithMultipleHitsAskInsteadOfPickingFirst` | 归档 / 删除命中多条 → 先问；删除不弹删除卡；两条都还在 |
| `testPreviousVersionCopyKeepsCreatedAtAndUserTagsButNotAutoTags` | 仓库层：副本保留创建时间、带用户标签、不带 AI 自动标签；只改心情时不动正文与结构化内容 |

**改动的既有用例**：`ChatAgentEndToEndRegressionTests.testLifeRecordsFullLifecycleAcrossHabitsGoalsNotesAnniversariesAndWeight`（真实栈端到端）里的改想法步骤同步为两步确认。

> 注意：`ChatAgentContractTests` 里源码上能看到 37 个 `test` 方法，但其中 6 个从 12-19 起就没被执行过（写在了测试替身结构体里，详见「测试结果」一节的「顺带发现的一个既有问题」），所以实际能跑的是 31 个。

## 测试结果

全部走 `BuildScripts/holo_build.py`（无头模拟器 iPhone 17，Debug）。构建与测试过程中别的会话的文件出现过编译错误，均按约定等 2 分钟重试、没有去改。

| 项 | 命令 | 结果 |
|---|---|---|
| 主工程构建 | `holo_build.py build` | **真绿**：`** BUILD SUCCEEDED **`，零编译错误；本任务改动的三个源码文件无新增警告 |
| 新增回归类 `ChatAgentNoteUpdateSafetyTests`（10 个用例） | `holo_build.py test` | **10 / 10 通过** |
| 既有端到端回归类 `ChatAgentEndToEndRegressionTests`（8 个用例，含本次改动的改想法步骤） | `holo_build.py test` | **8 / 8 通过**（含 `testLifeRecordsFullLifecycle…` 的「先请求确认 → 新一轮确认后改写」） |
| 既有契约测试类 `ChatAgentContractTests` | `holo_build.py test` | **31 / 31 通过**（该类实际能被执行的用例就是 31 个，原因见下） |

三个类合计 **49 个用例，49 通过、0 失败、0 跳过**，`** TEST SUCCEEDED **`。数字以测试结果包（`.xcresult`）为准：`totalTestCount 49 / passed 49 / failed 0 / skipped 0`。

**构建脚本正式判定：真绿**（`Executed 49 tests，失败 0`，`** TEST SUCCEEDED **`，零编译错误，exit 0，「用例数符合预期」）。重跑生成的结果包同样为 `totalTestCount 49 / passed 49 / failed 0 / skipped 0`；重跑时编译的是当时磁盘上的最新代码（含其他线在此期间的改动），三个类仍全部通过。

补充说明：第一遍构建脚本曾判「实际 49 ≠ 预期 55」，原因是我把下面那 6 个从未执行过的方法也算进了预期数；按正确预期数 49 重跑后即为上面的真绿。

没跑的：全量 `HoloTests`、界面测试（`HoloUITests`）、真机。本任务没有改界面，按规范归档前仍需由装包闸门统一过一遍。

### 顺带发现的一个既有问题（不在本任务范围，没有修，请主 Agent 知悉）

`ChatAgentContractTests.swift` 里有 **6 个测试方法从 12 月 19 日起就没被执行过**：
`testBuildManageLifeRecordsFieldsMapsLogMetricTargetHintAndUnit`、`testStickUnitAliasesConvertOneToOneWithoutMixingOtherDimensions`、`testAIExecutionItemDidExecuteRequiresPersistedEntityForLogMetricValue`、`testWriteAdapterNeverClaimsAppliedWhenNumericLogTargetMissingOrValueUnverified`、`testNumericHabitEndToEndCheckInLogMetricAndConfirmationFlow`、`testWriteToolDispatcherMarksClarificationNotFoundAndErrorAsFailedTrace`。

- **原因**：测试类 `ChatAgentContractTests` 在第 1485 行就结束了；第 1487–1912 行是一个给测试用的「假数据替身」`private struct StubLifeDataProvider`。这 6 个方法（第 1674–1874 行）被写在了这个替身的身体里，成了替身的普通方法，而不是测试类的方法。测试运行器只认测试类里的方法，所以它们从来没被当成考题发出去——好比 6 张考卷被夹进了别的文件夹，一直没人批改。
- **来源**：提交 `08400cddd`（12-19，「系统性修复自由对话写入校验、工具描述、多轮历史与状态误标」）加入时就放错了位置；本任务对该文件的改动全部在第 2461 行之后，与此无关。
- **为什么要紧**：这 6 个测的是「数值型习惯打卡 / 单位换算 / 写操作不虚报成功 / 澄清与未找到要标成未完成」这些写入护栏——都是 12-19 那次修复专门配的回归测试，但一直是「看着有、其实没跑」的状态。
- **为什么没顺手修**：它们测的是习惯 / 任务 / 财务的写入校验，是并行同事正在改的范围；而且从未运行过的代码挪出来后未必能通过，需要单独处理。
- **怎么修**：把这 6 个方法从 `StubLifeDataProvider`（第 1912 行的 `}` 之前）挪到测试类里（第 1485 行的 `}` 之前），然后跑一遍看哪些需要跟着修。建议交给对应的同事或单开一个小任务。

## 没做的与原因

**1. 带按钮的「修改确认卡」没做——现在的确认是对话式的。**
现在 AI 是用文字向你确认（「要把『周会纪要』这条改成……吗？」），你回复确认后才改；聊天里没有一张带「确认 / 取消」按钮的卡片。原因：要做这张卡必须改 4 个不在本任务负责范围内的文件，其中 `ChatAgentLocalWriteAdapter.swift` 是他人有未提交改动的禁改文件——确认卡的「点按钮后执行」入口就在这个文件里（`executeConfirmedDangerAction`，约 1096 行），绕不开。需要的改动清单（供决策）：
- `ChatAgentInteractiveCardModels.swift`：确认卡载荷加「修改想法」这一类，并增加一个字段携带新内容
- `Views/Chat/Cards/ChatDangerConfirmCard.swift`：按钮文案「确认修改」、眉条改黄色、完成后显示「已修改 · 原文在回收站」
- `ChatAgentLocalWriteAdapter.swift` `executeConfirmedDangerAction`：加修改想法的执行分支
- `ChatAgentRuntime.swift`、`ChatViewModel+ChatAgent.swift`、`MessageBubbleView.swift`：若做成独立的新卡片而非复用删除卡，这三处也要各加一个事件 / 落盘 / 渲染入口

**2. H-057（删除类动作的二次确认只靠模型传 `confirmed`）没修，只给「改想法」加了半道闸。**
核对结论：客户端目前**没有**「是否真的弹过卡」的现成事实可查。确认卡确实存在消息里（带 pending / confirmed / cancelled 状态），但分发器拿不到消息仓库；且确认流程天然跨两轮对话（用户确认是下一条消息），分发器每个回合都是新实例、没有记忆。要让删除类也核对，需要把「已签发的确认卡」做成跨回合可查的事实，并同步改掉各域「同一个实例串起请求确认 → 确认」的既有契约测试——波及任务 / 财务 / 习惯 / 目标 / 纪念日 / 专注 / 记忆全部红灯域，其中多个是并行同事在改的范围。所以按任务书「否则不做，写进报告」处理。
本次给「改想法」加的是另一道更小的闸：**同一轮对话里用户没有机会回复，所以本轮一旦发出过确认请求，之后再带 confirmed 的改想法调用一律拦下**。它能挡住「AI 没等你回复就自己再调一次」；挡不住「新一轮对话首次调用就自带 confirmed」——那属于 H-057 的范畴，需要上面说的跨回合事实才能根治。

**3. 工具参数说明没有同步。**
模型看到的 `confirmed` 参数说明目前只写了「删除时传 true」（客户端 `ChatAgentModels.swift:404`、后端 `HoloBackend/src/prompts/chatAgentTools.js:568`）。现在靠工具返回里的文字指令让模型在用户确认后带上 `confirmed`。建议后续把两端的参数说明补上「改想法确认后传 true」，并同步契约测试。客户端那一行不在本任务负责范围；后端那一行需要发版。

**4. 真正的「想法历史版本」没做。**
现在的做法只保留「最近一次 AI 修改之前」的那一版，30 天后随回收站清理，恢复出来是一条独立想法（不是把原想法回滚）。要支持「查看这条想法的所有历史版本、一键回到任意一版」，需要新增数据表并登记升级簿，涉及 CloudKit 开发库红线，需要东林单独拍板，审计也建议与想法编辑线合并评估。

## 需要东林知道的口径变化（请过目）

1. **回收站里会多出一类条目**「AI 修改前的想法 · 某某」。恢复它 = 多出一条旧内容的想法，当前那条（新内容）不受影响。
2. **标了「不参与 AI」的想法，AI 对话里改 / 归档 / 删除 / 提取都会回「未找到」**，需要到想法列表里手动操作。这是让写入口与查询口径一致（以前查不到却能改，本身不合理）；候选首行会回传给模型，不过滤就等于把私密想法的内容交给了 AI。
3. **归档 / 删除 / 提取任务命中多条时也会先问**。这顺带覆盖了审计 H-133 在想法域的落点（其他模块的多条命中仍保持原状）。
4. AI 改写正文后，这条想法的排版（加粗 / 清单等）会被清成纯文本。

## 真机验收（约 30 秒）

前提：`chatAgentV1` 开关开启。先在想法里手写两条都含「装修」的想法（例如「装修预算先按五万来估」「装修工期排到三月之后」）。

1. 对 AI 说「把关于装修的想法改成全部作废」→ AI 应反问是哪条，**两条想法都没变**。
2. 回答其中一条的首行 → AI 应先确认「要把『装修预算先按五万来估』改成全部作废吗？」；**先别回复，去想法列表看一眼**——这条想法应该还是原样。
3. 回复「确认」→ 想法已改；聊天里出现一条「修改想法 · 原文在回收站」的可点回执，点开直达这条想法。
4. 打开「设置 → 回收站」→ 看到「AI 修改前的想法 · 装修预算先按五万来估」；点恢复 → 列表里多出一条原文的想法，改过的那条保持新内容。

## 是否需要后端发版

本次改动**不需要后端发版**（纯客户端；未新增 / 修改任何端点或请求响应字段）。上面第 3 点的建议若要落地，才需要改后端的工具参数说明并发版。
