# M07 — 想法编辑 / 自动保存 / 附件 / AI 整理 / 引用 / 删除 审计报告

- 审计日期：2026-12-22　审计方式：只读代码审计（未构建、未跑测试、未碰 CloudKit、未调 AI）
- 源码根（下文省略为 `SRC/`）：`Holo/Holo APP/Holo/Holo/`；Mac 侧为 `Holo/Holo APP/Holo/HoloMac/`
- 行号以工作区当前内容为准（含其他会话未提交改动：`ThoughtRepository+EditorCommit.swift`、`ThoughtEditorView.swift`、`MarkdownTextView.swift` 等）
- 与兄弟模块的边界：跨设备冲突仲裁、持久化历史、副本修复归 M02；回收站批次/过期清理的通用机制归 M01。本报告只写想法域特有的部分，重叠处标注引用。

---

## 1. 数据生命周期地图（本模块）

```
新建
  └ ThoughtEditorView（iOS：fullScreenCover；iPad 宽屏：右栏内联；Mac：MacThoughtEditorView）
      ├ 输入 → @State content（内存字符串）
      ├ 800ms 防抖 → 恢复快照 ThoughtEditorRecoveryStore（本机 Application Support，不上云）
      ├ 2s 防抖 → persistContent → ThoughtRepository.commitEditorContent（单笔 context.save）
      │     新建：预分配 newSessionThoughtId，createIfMissing=true
      │     已有：createIfMissing=false（实体不存在/已软删 → 抛 notFound，页面留原地可重试）
      ├ 保存成功且无暂存图 → 清本会话恢复快照
      └ 退出（完成/返回/右滑/onDisappear 兜底）→ 再 persist 一次 + 通知列表刷新
图片
  选图 → 渐进加载 → 未落库：staged 文件落盘进暂存条 / 已落库：直接 addAttachment
  → AttachmentFileManager.processRawImageData（长边 2048、JPEG 0.8；缩略图 300）
  → ThoughtAttachment.imageData / thumbnailData（二进制存在 Core Data 行内）→ 随 NSPersistentCloudKitContainer 同步
  注：代码里的 Documents/Attachments/<thoughtId>/ 文件路径对本域是「死路径」，没有任何写入方（见 §3）
AI 处理（V2 自动整理 / V3 语义管线）
  定稿/编辑中登记（ThoughtEditingSessionRegistry）→ ThoughtOrganizationQueue → organizeThought
  → 上传前：软删/排除标签/超长/过短 拦截 → markIndexRequested（正文 hash + operationId）
  → 后端返回 → quote 逐字复核 → applyThoughtIndexV2Result（事务内二次校验正文 hash、未软删）
  → 只写 ThoughtTagAssignment / Topic 关系，从不写 content（全库 content 写入方仅 3 处：create / update / commitEditorContent）
删除
  所有入口（列表滑动、编辑器「…」、Mac、聊天助手 danger 确认卡）→ ThoughtRepository.delete = 软删 + 单条批次
  → 回收站 30 天 → 启动维护 purgeExpired 物理删除（context.delete，CloudKit 镜像删除）
  → 恢复 = clearDeletedMark（关系未断，附件随之回来）
```

---

## 2. 问题清单

### M07-01 编辑器打开期间不感知远端更新，会把另一台设备改好的正文整篇覆盖回旧版

- **证据等级**：代码确定（覆盖机制由代码直接可证；未做双机复现）
- **严重程度**：P1
- **用户实际会遇到什么**：iPad 宽屏右栏常驻开着一条想法（或者 iPhone 上编辑器开着去干了别的），这时在 Mac / 另一台设备上把这条想法改了。等回到这台设备，哪怕一个字没改只是点「完成」/切到别的想法，那条想法就被打回改之前的旧内容，另一台设备的修改凭空消失，回收站里也没有（因为它不是删除，是「编辑」）。
- **触发条件**：编辑器打开（content 已从库读入 @State）→ 其间 CloudKit 导入同一条想法的新版本 → 本地发生任意一次 persistContent（自动保存、点完成、切卡片、退到后台）。不需要「同时编辑」，只要「开着的时候另一边改了」。
- **影响范围**：`content`、`richContentJSON`、行内标签、引用关系，全部按编辑器里的旧快照整篇写回。
- **代码位置**：
  - 载入只发生一次：`SRC/Views/Thoughts/ThoughtEditorView.swift:2447-2507`（loadEditingData，onAppear 时读 thought.content 存进 @State）
  - 保存时没有任何「库里的版本是否比我打开时新」的判断：`SRC/Data/Repositories/ThoughtRepository+EditorCommit.swift:62-125`（只比较 `thought.content != content`，不相等即写）
  - 退出沿兜底保存无条件执行：`ThoughtEditorView.swift:611`（onDisappear → persistContent(notifyDataChange: true)）
  - Mac 同模式：`HoloMac/Editor/MacThoughtEditorView.swift:970-1099`、`:275`
- **根因**：编辑器把正文复制进 @State 后就与库断开，viewContext 里托管对象被远端导入刷新了，但 @State 字符串不会跟着变；commitEditorContent 把「不相等」一律当成「用户改了」。
- **现有保护机制及为何不够**：
  - `commitEditorContent` 的「无变化跳过」只在本地字符串与库里完全一致时生效——恰恰是被远端改过才不相等，所以保护在这个场景下必然失效。
  - `NSMergeByPropertyObjectTrumpMergePolicy`（`CoreDataStack.swift:134`）只解决同一进程内 context 之间的写冲突，不解决「陈旧内存快照 vs 新库值」。
  - M02 已指出应用层没有基于 `updatedAt` 的仲裁（M02 §2 第 136-144 行），本条是它在想法编辑器上的具体落点，且比 M02 描述的「两台同时编辑」更宽——**只读不写的查看也会触发覆盖**。
- **验证证据**：代码阅读。未复现（受只读审计约束）。
- **推荐修复**（从根治出发，不打补丁）：
  1. 编辑器打开时记下 `loadedUpdatedAt`（或正文 hash）作为基线；`commitEditorContent` 新增可选参数 `expectedBaseUpdatedAt`，事务内发现 `thought.updatedAt > 基线且 thought.content != 打开时快照` → 不写，返回「冲突」。
  2. 冲突时 UI 二选一：保留我的修改（把我的正文另存为新想法 + 原文保留）或放弃我的修改（重新载入）。
  3. 退出沿（onDisappear）在 `content == 打开时快照` 时直接跳过 persist，不做任何写入——这一条单独就能堵住「只看不改也覆盖」的大头。
- **应补的回归测试**：
  - 打开编辑器后，用另一个 context 改 content 并 save+merge，再 commitEditorContent(未修改的旧内容) → 断言库中仍为新内容。
  - 同上但编辑器有修改 → 断言返回冲突且库未被静默覆盖。
- **未提交代码 / 后端发版**：修复落在 `ThoughtRepository+EditorCommit.swift`（该文件当前有其他会话未提交改动，需协调）与两处编辑器；纯客户端，不需后端发版。涉及给 Thought 加字段的话需登记升级簿（建议先用现有 updatedAt，零 schema 改动）。

---

### M07-02 已归档想法在 iOS 上点开是一张「空白页」，且写不进去

- **证据等级**：代码确定
- **严重程度**：P2（不丢数据，但用户会以为「内容没了」）
- **用户实际会遇到什么**：进「已归档」列表，点任意一条（iPad 宽屏下甚至是进列表就自动选中第一条），右边/弹出的编辑器是一片空白，标题写着「编辑想法」。用户的第一反应是「这条想法被清空了」。此时打字也存不进去，一直提示「未保存，请重试」。实际内容还在库里，点「恢复」（取消归档）后能正常看到。
- **触发条件**：iOS/iPadOS 打开已归档想法。
- **影响范围**：只影响观感与可用性，不破坏数据。
- **代码位置**：
  - 列表不区分归档态就把 id 交给编辑器：`SRC/Views/Thoughts/ThoughtListView.swift:1678-1690`（卡片点击）、`:520-531`（宽屏自动选中首条，归档视图同样走这里）
  - 编辑器载入用的 `fetchById` 过滤了归档：`SRC/Data/Repositories/ThoughtRepository.swift:162-167`（`isArchived == NO`）
  - 载入失败静默返回，页面留空：`ThoughtEditorView.swift:2461-2463`
  - 保存时同样 fetchById 取不到 → notFound：`ThoughtRepository+EditorCommit.swift:62-74`
- **根因**：`fetchById` 把「归档」与「删除」同等过滤，但编辑器把它当成唯一的取数口。Mac 侧编辑器用了 `fetchById ?? fetchByIdInternal`（`MacThoughtEditorView.swift:221-222`、`:1480`）能读出内容，但保存仍走 fetchById → 同样存不进去；Mac 工作台似乎对归档行做了只读门控（`MacThoughtsWorkspaceView.swift:263/402/675`，未逐行核实）。
- **现有保护机制及为何不够**：防复活（已软删不重建）对归档不适用——归档想法 `deletedAt == nil`，走到 `createIfMissing: false → notFound`，数据不会出错，只是体验断崖。
- **推荐修复**：二选一，不要两头都做一半——
  - A（推荐，符合「归档=收起来」的心智）：归档视图卡片点击只读展示或直接提示「已归档，恢复后可编辑」，不进编辑器；宽屏自动选中在归档视图下不自动选。
  - B：编辑器支持读写归档想法（内部取数统一改用 `fetchByIdInternal` + `deletedAt == nil` 判断，保存不受 isArchived 影响）。
- **应补的回归测试**：归档想法 → 编辑器 loadEditingData → 断言 content 与库一致；编辑并 commit → 断言成功且 isArchived 保持 true。
- **未提交代码 / 后端发版**：纯客户端，不需后端发版。

---

### M07-03 清空已有想法的全部正文后无法找回（代码注释声称可找回，实际不行）

- **证据等级**：代码确定
- **严重程度**：P2
- **用户实际会遇到什么**：编辑一条老想法时全选删除（或误触），停 2 秒自动保存成功。之后没有任何入口能拿回原文：回收站里没有（这不是「删除想法」而是「编辑」），恢复草稿里也没有。当前编辑器没关时可以摇一摇撤销；一旦关掉就彻底没了。
- **触发条件**：对已有想法清空正文并等自动保存（或点完成）。
- **影响范围**：正文、结构化内容（格式/标签 token/引用 token）一并清空；附件、手动标签、主题归属保留。
- **代码位置**：
  - 空正文按合法编辑落库：`ThoughtEditorView.swift:852-884`；注释 `:855` 写「清空前的内容已先行写入本机恢复日志可找回」
  - 恢复快照对已有想法无条件覆盖写（包括空内容）：`ThoughtEditorView.swift:1185-1206`（guard `hasContent || editingThoughtId != nil`），由 `:628-648` onChange 触发
  - 保存成功后清恢复记录：`:1210-1216`
  - Mac 同模式：`MacThoughtEditorView.swift:975-999`
- **根因**：恢复日志的设计目标是「未提交内容不丢」，它在每次成功提交后就被清掉，所以库里已有的内容从来不在恢复日志里；清空动作 800ms 后又会用空内容覆盖快照。注释描述的保护并不存在。Thought 实体没有任何版本/历史字段（`CoreDataStack+ThoughtEntities.swift:31-36`）。
- **现有保护机制及为何不够**：UITextView 撤销只在当前会话有效；CloudKit 没有向用户开放的历史版本；全量导出是手工动作。
- **推荐修复**（按成本从低到高，建议至少做 1）：
  1. 清空快照不覆盖：`writeRecoverySnapshot` 在「内容为空且基线非空」时跳过写入，保留清空前的最后一份非空快照——并把「成功提交后清恢复记录」改成「提交内容非空才清」。
  2. 「清空正文」视为一次破坏性编辑：已有想法正文从非空变空时，提交前把旧正文另存一条软删记录进回收站（复用单条批次机制），用户可在 30 天内恢复。
  3. 长期：给 Thought 加轻量版本表（保留最近 N 版），才能覆盖「改坏」而不只是「清空」。
- **应补的回归测试**：已有想法 content 非空 → 置空 → 跑恢复快照 → 断言磁盘上仍能读到非空快照（当前会失败）。
- **未提交代码 / 后端发版**：方案 1、2 纯客户端；方案 2 不加字段。不需后端发版。

---

### M07-04 附件图片本体以二进制内联在 Core Data 行里且未开外部存储，单图逼近 iCloud 单条记录上限的风险未验证

- **证据等级**：尚未验证（存储形态为代码确定；是否触发 iCloud 拒绝同步需要实测或查 CloudKit Console）
- **严重程度**：P1（若成立）/ P3（若不成立）
- **用户实际会遇到什么**：如果成立——某些细节丰富的大照片（长边 2048、质量 0.8 的 JPEG 常见 0.6–1.5 MB）在换机/重装/另一台设备上**只剩缩略图或干脆没有**，且没有任何提示；原设备上看起来一切正常。
- **触发条件**：附件压缩后的 JPEG 体积超过 iCloud 单条记录上限（CloudKit 非资产字段合计 1 MB）。
- **影响范围**：跨设备附件可见性；本地不受影响。
- **代码位置**：
  - `ThoughtAttachment.imageData / thumbnailData` 为普通 binary，未设 `allowsExternalBinaryDataStorage`：`SRC/Models/CoreDataStack+ThoughtEntities.swift:883-892`
  - 压缩只有像素与质量参数，没有「压到多少字节以下」的循环：`SRC/Services/AttachmentFileManager.swift:88-112`（processRawImageData）、`:247-266`（compressImage）
  - 相册取图目标 2048px：`SRC/Services/PhotoLibraryImageLoader.swift:39`
  - 工程内对该设计的两种互相矛盾的说法：`CoreDataStack+FinanceEntities.swift:770-772` 称「自动映射 CKAsset 同步，刻意不开外部存储」；`ThoughtRepository.swift:120-121` 称「附件行内联着原图大二进制（全 App 未开外部存储）」
- **根因**：设计决策依据的是一条未经核实的框架行为假设。据我掌握的资料，NSPersistentCloudKitContainer 只对开了外部存储的二进制属性走 CKAsset，否则作为普通字节内联在记录里；但我无法在只读审计中证实，故标「尚未验证」。
- **现有保护机制及为何不够**：无体积守门、无同步失败面向用户的提示（`Services/Sync/ICloudSyncStatusService.swift` 未见对 `limitExceeded` 的专门处理）。
- **验证方法**（建议 M02 或东林做，10 分钟内）：
  1. CloudKit Console → Development 环境 → Record Type `CD_thoughtAttachment`，看 `CD_imageData` 的 Field Type 是 `BYTES` 还是 `ASSET`（只看不改，不触碰红线）。
  2. 或在本机库上统计 `SELECT MAX(LENGTH(ZIMAGEDATA)) FROM ZTHOUGHTATTACHMENT`，看最大值是否已超 1,000,000 字节。
- **推荐修复**：验证为真则——`processRawImageData` 增加字节上限（循环降质量直到 ≤ 900 KB，与工程内 `FeedbackImageCompressor ≤1MB` 的做法一致）；或评估给附件二进制开外部存储（属于模型属性变更，需走升级簿 + 云端 Schema 增量，风险更高，不作为首选）。
- **应补的回归测试**：高细节 2048px 合成图 → processRawImageData → 断言 `imageData.count <= 上限`。
- **未提交代码 / 后端发版**：纯客户端，不需后端发版；开外部存储的方案需要 CloudKit Schema 演进评估。

---

### M07-05 全局删除标签是硬删除，不进回收站

- **证据等级**：代码确定
- **严重程度**：P2
- **用户实际会遇到什么**：在标签管理里删除一个自己建的标签（比如误删「#家人」），所有想法上的这个标签瞬间消失，回收站里没有，无法恢复。想法正文本身不受影响；正文里手打的 `#家人` 字样还在，但只有以后重新打开那条想法并保存时才会被重新识别为标签。
- **触发条件**：标签管理 → 删除（`ThoughtOrganizationService.deleteTagEverywhere`）。
- **影响范围**：该标签实体 + 全部 ThoughtTagAssignment（含用户手动/行内/已确认 AI 的来源，cascade 删除）+ 与主题的关联。AI 自动打的标签与用户认可的标签一起没。
- **代码位置**：`SRC/Data/Repositories/ThoughtRepository+TagManagement.swift:41-79`（`context.delete(tag)`）；入口 `SRC/Services/AI/ThoughtOrganizationService.swift:293-304`
- **根因**：ThoughtTag 虽然有软删字段、也被列入想法模块的回收站实体清单（`RecycleBinService.swift:63-64`），但单条删除标签的路径没有用软删，直接物理删除。
- **现有保护机制及为何不够**：删除后写「拒绝偏好」只是防 AI 再生成，不是恢复手段；`deleteTag(_:)`（`ThoughtRepository.swift:792-807`）只对「没有想法在用」的标签放行，而全局删除绕过了它。
- **推荐修复**：`deleteTagGlobally` 改为 `markDeleted(batchId:)` + 单条批次（与想法单删同一条链路，30 天可恢复）；`fetchTagIndexSnapshots`/候选池已按 `deletedAt == nil` 过滤，读路径无需大改。
- **应补的回归测试**：全局删除带 manual assignment 的标签 → 断言 tag.deletedAt != nil、assignment 仍在、回收站可恢复且想法标签关系完整回来。
- **未提交代码 / 后端发版**：纯客户端，不需后端发版。

---

### M07-06 宽屏双栏下切卡片会静默丢掉「还在加载」的图片

- **证据等级**：代码确定（路径确定）/ 触发概率低
- **严重程度**：P3
- **用户实际会遇到什么**：iPad 横屏右栏编辑一条想法，从相册选了一张 iCloud 照片（还在下载），马上点左侧另一条想法。那张照片没有进任何一条想法，也没有提示。
- **触发条件**：图片处于 `inFlightImages`（系统还没给出成品帧）时编辑器被换掉。
- **影响范围**：最多 9 张在途图；已落暂存条或已落库的图不受影响（暂存图在 onDisappear 的 persist 之后仍会补传）。
- **代码位置**：取消任务 `ThoughtEditorView.swift:584-590`；成品回调遇取消直接丢弃 `:2559-2560`（`guard !Task.isCancelled`）
- **根因**：`finishEditing` 有「等图片加载完再收口」的逻辑（`:1051-1080`），但宽屏直接切 `selectedThoughtId` 走的是视图重建 → onDisappear，不经过 finishEditing。
- **现有保护机制及为何不够**：iPhone 全屏 cover 没有这条路径（返回/右滑都走 finishEditing），所以 iPhone 不受影响；只有宽屏内联形态会。
- **推荐修复**：宽屏切卡片前统一走 `finishEditing()` 语义（或在 `.id(thoughtId)` 重建前拦截），不要让 onDisappear 成为唯一收口。
- **应补的回归测试**：SaveCoordinator 层难以覆盖；建议 XCUITest 在 iPad 横屏模拟器上选图后立刻切卡片，断言 toast 或图片归属。
- **未提交代码 / 后端发版**：纯客户端。

---

### M07-07 Mac 侧退出路径比 iOS 少两道保险（⌘Q 不保存、自动保存失败静默）

- **证据等级**：代码确定（丢失量小）/ 理论风险
- **严重程度**：P3
- **用户实际会遇到什么**：
  1. Mac 上打字不到 2 秒就 ⌘Q，最后几个字没进库（下次打开那条想法会弹「检测到未保存内容」横幅，但需要用户主动点恢复；从未落库的新想法则要再点一次「新建」才看得到横幅）。
  2. Mac 自动保存失败不打扰用户（只有退出时才显示「保存失败」），iOS 是 toast + 失败条 + 禁止退出。
  3. Mac 删除想法时先清恢复草稿再执行软删，若软删失败，未保存修改的草稿已经没了。
  4. Mac 就地卡片按 Esc「取消」不会回滚 2 秒前已自动保存进去的那部分修改。
- **代码位置**：`HoloMac/Editor/MacThoughtEditorView.swift:946-951`（自动保存失败不提示）、`:1055-1059`、`:1163-1173`（先清草稿后删）、`:470-475`（cancelCompactEdit）；全工程无 `applicationWillTerminate` 处理（grep 无命中）
- **根因**：Mac 编辑器是 2026-12-21 iOS「C1/C2 保存可信」改造之前的版本，没有接入 `ThoughtEditorSaveCoordinator`、`ThoughtEditingSessionRegistry`、scenePhase 保存。
- **现有保护机制及为何不够**：800ms 恢复快照仍在，所以不是「丢」，是「要用户自己发现并点恢复」。
- **推荐修复**：Mac 编辑器接入同一个 `ThoughtEditorSaveCoordinator`（它本来就是纯 Foundation、跨平台设计），把 ⌘Q 映射到 finishEditing；删除顺序改为「先删成功再清草稿」。
- **应补的回归测试**：复用 `ThoughtEditorCommitTests` 的 saveCoordinator 用例，对 Mac persist 路径做同等断言。
- **未提交代码 / 后端发版**：纯客户端。

---

### M07-08 「正文」与「结构化内容」是两个字段，跨设备字段级合并可能产生互相矛盾的半套数据

- **证据等级**：理论风险（依赖 CloudKit 字段级合并行为，未复现）
- **严重程度**：P2（若发生）/ 待定
- **用户实际会遇到什么**：两台设备各改同一条想法的不同部分（或一台改正文、另一台只改样式触发保存），合并后这条想法的「纯文本」是 A 的、「富文本结构」是 B 的。列表卡片显示 A 的文字，点进编辑器却显示 B 的文字；再保存一次，B 的文字成为最终版。
- **触发条件**：两台设备对同一想法的 `content` 与 `richContentJSON` 分别产生修改并先后同步。
- **代码位置**：两个字段分别比较、分别写：`ThoughtRepository+EditorCommit.swift:76-82`；编辑器载入时富文本优先：`ThoughtEditorView.swift:2470-2471`、`:1464`（initialRichJSON）
- **根因**：同一份内容的两种表示没有放在同一个原子字段里，也没有版本号把它们绑在一起。
- **现有保护机制及为何不够**：M02 描述的是记录级仲裁；无论哪种仲裁，都不保证这两个字段来自同一台设备。
- **推荐修复**：保存时若 `contentChanged || richChanged` 则**同时**写两个字段（即使其中一个看起来没变），让它们始终成对；长期考虑单一事实源（只存结构化 JSON，纯文本派生）。
- **应补的回归测试**：commit 时只改 content → 断言 richContentJSON 同步被重写为与 content 配套的版本。
- **未提交代码 / 后端发版**：纯客户端。

---

### M07-09 语音「智能总结」用 AI 改写替换口述原文，原话只能在本会话内换回

- **证据等级**：代码确定（设计如此）
- **严重程度**：P3（产品口径问题，非缺陷；此处只记录数据面事实）
- **用户实际会遇到什么**：开着「语音智能总结」说一段话，进编辑器的是 AI 润色版。编辑器上方的提示条可以点「换回原话」；但如果没点、直接保存并关掉（或 App 被杀），原话就再也不存在了。
- **代码位置**：`SRC/Views/Thoughts/ThoughtVoiceSummaryProcessor.swift:31-52`；原话保留在内存：`MarkdownTextView.swift:2548-2559`
- **现有保护机制及为何不够**：换回入口依赖内存中的 `originalToRestore`，不落盘。
- **推荐修复**：若要保原话，可在替换时把原话写入恢复日志（已有 800ms 快照通道，成本极低）；是否要做属产品决策，不属本审计提异议范围。
- **未提交代码 / 后端发版**：不涉及。

---

### M07-10 恢复草稿的三个盲区（覆盖面有限）

- **证据等级**：代码确定
- **严重程度**：P3
- **用户实际会遇到什么**：
  1. 崩溃/被杀时正在编辑一条**已有**想法，未保存的尾巴只在你**下次恰好再打开这条想法**时以横幅出现；不打开就永远不知道有东西没存上。
  2. 从未落库的新想法连续两次被杀，会有两份孤儿草稿，但每次新建只显示最新一份，旧的一份要等最新的被恢复或丢弃后才轮到。
  3. 恢复草稿永不过期、无总量上限；`allDrafts()` 每次全目录读取。
- **代码位置**：`ThoughtEditorView.swift:2449-2456`（孤儿只取 first）、`:2496-2503`（已有想法只在打开时查）；`SRC/Services/Thoughts/ThoughtEditorRecoveryStore.swift:77-86`、`:124-127`
- **现有保护机制及为何不够**：设计上就是「本机、被动、按需」，没有全局「你有 N 条未保存内容」入口。
- **推荐修复**：想法列表顶部做一个「未保存内容」聚合入口（读 `allDrafts()` 中 `updatedAt > 对应想法 updatedAt` 或 thoughtId 为空的记录）；孤儿草稿横幅支持逐条翻看。
- **未提交代码 / 后端发版**：纯客户端。

---

### M07-11 同名主题在启动时自动合并，保留哪一条由未排序的 fetch 顺序决定

- **证据等级**：理论风险（触发需要两台设备各建一个同名主题且尚未同步）
- **严重程度**：P3
- **用户实际会遇到什么**：两台设备离线时各自让 AI 归出一个同名主题（或一台手建、一台 AI 建），同步后 App 启动自动合并，留下来的那条可能是 AI 建的，你手动写的主题说明/排序丢了。想法本身与归属不丢。
- **代码位置**：`SRC/Data/Repositories/TopicRepository.swift:346-371`（mergeDuplicateTopics，fetch 无 sortDescriptors）
- **根因**：keeper 取「fetch 结果里先出现的」，而无排序的 SQLite fetch 顺序不保证稳定。
- **现有保护机制及为何不够**：合并保留了 classification 状态与想法归属（`:339-343`），但主题定义、候选簇指纹等跟随 keeper。
- **推荐修复**：keeper 选择加确定性排序（status 优先级 → createdAt 最早 → id），并把被合并者的 categoryDefinition 带到 keeper（若 keeper 为空）。
- **未提交代码 / 后端发版**：纯客户端。

---

## 3. 已核实无问题的点（简要）

| 关注点 | 结论 | 依据 |
|---|---|---|
| 已软删想法被迟到的自动保存/图片回调「复活」 | 已堵住（未提交改动） | `ThoughtRepository+EditorCommit.swift:65-68`；用例 `test_softDeletedThought_doesNotResurrectEvenWithCreateIfMissingTrue` |
| 保存原子性 | 正文/富文本/行内标签/引用同一笔 `context.save()`；无变化不写 updatedAt | `+EditorCommit.swift:92-114` |
| 新建会话重复记录 | 草稿 ID 在首次落库前固定，重试复用 | `ThoughtEditorView.swift:912-916` |
| 过时回执覆盖新编辑 | editRevision 严格比对 | `ThoughtEditorSaveCoordinator.swift:285-329`；3 个 saveCoordinator 用例 |
| 保存失败时退出 | iOS：失败留页 + 失败条 + `interactiveDismissDisabled`；fullScreenCover 不可下滑关闭；返回/右滑/完成统一走 finishEditing | `ThoughtEditorView.swift:407-414`、`:1038-1122` |
| 退到后台 | 立即 persist + 写恢复快照（组字中除外） | `:567-575` |
| 组字（拼音）期间 | 不落库、不写快照，组字结束补跑 | `:781-810` |
| 进程被杀 | 800ms 恢复快照（tmp+rename 原子写）；staged 图先落盘再进暂存条；图片在途时不清恢复记录 | `ThoughtEditorRecoveryStore.swift:56-66`、`ThoughtEditorView.swift:1210-1216`、`:2578-2584` |
| 图片转正期间父想法被删 | 回来后重新解析 objectID，不写已删对象 | `ThoughtRepository+Attachments.swift:22-38` |
| AI 整理改坏原文 | 结构上不可能：全库写 `thought.content` 的只有 create / update / commitEditorContent（另有诊断种子） | 全库 grep `.content = ` |
| AI 结果迟到（正文已改） | 事务内双校验 `indexRequestedHash` 与当前正文 hash，不一致丢弃并回 pending | `ThoughtRepository+IndexV2.swift:131-138`、`ThoughtOrganizationService.swift:194-199` |
| AI 结果迟到（想法已删） | 上传前拦截 + 落库前 `deletedAt` 校验 | `ThoughtOrganizationService.swift:63-69`、`+IndexV2.swift:132` |
| AI 返回协议错位 | schemaVersion + operationId 校验，失败标 failed 不重试 | `ThoughtOrganizationService.swift:151-156` |
| 幂等键 | 每次逻辑任务一个 `indexOperationID`，同版本已完成不重跑（hash + engineVersion） | `:88-99`、`:114-122` |
| 「本地保存失败导致重复消费」 | 保存失败会重试并换新 operationId，结果是多花一次配额，不会重复写标签 | `:178-193`（预算口径见 CHANGELOG「想法预算和模型调用可靠性」，不属本模块） |
| AI 返回 quote 校验 | UTF-16 范围逐字复核，失败的单条丢弃不整体失败；名称 ≤32 字且不含 `/` | `:207-241` |
| 超长正文送 AI | 本地 `isTooLarge` 直接 skipped，不截断后假装读懂 | `:82-86` |
| 编辑中不入队 | iOS 编辑会话登记，语义管线不消费中间版本 | `ThoughtSemanticChangeFeed.swift:310/340`、`ThoughtEditingSessionRegistry` |
| 引用目标被删 | 引用行保留 + 插入时快照（`snapshot` ≤120 字）供展示；目标物理删除时 cascade 清引用行 | `CoreDataStack+ThoughtEntities.swift:564-575`、`SuggestionPanelViewModel.swift:185` |
| 主题删除 | 想法/标签不动，只断关系、删 Topic；AI 归类任务回来时 `fetchThoughtById` 失败即抛错不落库 | `TopicRepository.swift:293-320`、`:526` |
| 空预设主题自动清理 | 仅「创建超 7 天且零想法（含归档）」的预设主题 | `TopicRepository.swift:373-397` |
| 所有删除入口都走回收站 | 列表/编辑器/Mac/聊天助手 danger 确认卡 → `ThoughtRepository.delete`（软删 + 单条批次，30 天）；`hardDelete`/`deleteAllThoughtData` 无调用方（死代码） | `ThoughtRepository.swift:438-454`；grep 调用点 |
| 小组件 / 快捷指令删想法 | 不存在该路径（Widgets/Intents 无 ThoughtRepository 删除调用） | grep |
| 永久删除后附件 | 附件二进制随 Thought cascade 删除并镜像到云端；磁盘文件本就未写入 | `RecycleBinService.swift:483-495`、`:503-505` |
| 回收站恢复 | 关系未断，附件/标签/引用原样回来；内容撞车默认跳过可强制恢复 | `RecycleBinRestoreEngine.swift:114-128`、`:141-193` |
| 孤儿文件 | 附件不走磁盘文件，无孤儿可能；staged 文件 7 天对账清理；`clear(sessionId:)` 不级联删 staged（恢复接管场景保图） | `ThoughtEditorRecoveryStore.swift:68-74`、`:107-120` |
| 图片降采样 | 长边 2048 / JPEG 0.8 / 缩略图 300：**不保留原始分辨率与原格式**（设计如此，东林 11-04 对扫描文字拍板可弃原图；附件原图同理未见异议，此处只记录事实） | `AttachmentFileManager.swift:92-93` |
| 列表读附件不拖原图 | 缩略图走投影查询，不 fire 附件整行 | `ThoughtRepository.swift:126-157` |
| 按字截断 | `prefix(n)` 均为 Swift Character 级（grapheme 安全），未见 `utf16.prefix` / `NSString.substring` 直切 | grep 无命中 |
| 控制字符 / 转义 | richContentJSON 经 JSONEncoder；content 原样存字符串 | — |
| 数千篇性能 | 列表 fetch 不预取 attachments；搜索 `CONTAINS[cd]` 全表扫（数千篇量级可接受，未实测） | `ThoughtRepository.swift:120-122`、`:205-233` |
| 「sheet 回填时机」同模式调用点 | 编辑器内 sheet 均用闭包回执（样式选择、主题选择、语音 onDismiss 读取 pending 值、token 菜单先关 sheet 再 async 推进）；未发现「读取 sheet 关闭后的陈旧 @State」模式 | `ThoughtEditorView.swift:423-433`、`:442-457`、`:525`、`:2235-2242` |

---

## 4. 测试覆盖缺口清单

现有：`HoloTests/Services/Thoughts/ThoughtEditorCommitTests.swift`（12 例 commit + 9 例 saveCoordinator）、`ThoughtEditorRecoveryTests.swift`（7 例）、`ThoughtAttachmentProjectionTests`、`ThoughtEditingSessionRegistryTests`、`ThoughtTopicConsistencyTests`。

| # | 缺口 | 对应问题 | 建议用例 |
|---|---|---|---|
| 1 | 远端更新后编辑器保存 | M07-01 | 打开后另 context 改 content 并 merge → commit 旧内容 → 断言库未被覆盖 / 返回冲突 |
| 2 | 打开未修改 + 远端更新 + 退出 | M07-01 | onDisappear 路径不产生任何写入 |
| 3 | 归档想法的编辑器载入与保存 | M07-02 | 见 M07-02 |
| 4 | 清空正文后的可找回性 | M07-03 | 恢复快照不被空内容覆盖；或回收站出现旧正文 |
| 5 | 正文/富文本成对写入 | M07-08 | 只改 content 时 richContentJSON 同步重写 |
| 6 | 全局删除标签走软删 | M07-05 | 见 M07-05 |
| 7 | 附件字节上限 | M07-04 | 见 M07-04 |
| 8 | 附件 × 回收站往返 | — | 带图想法软删 → purge 前恢复 → 断言 attachments 数量与 imageData 不变；purge 后断言附件行消失 |
| 9 | `addAttachment` 父想法中途被软删 | 已有守卫无测试 | 处理期间软删父想法 → 断言抛 `parentDeleted` 且无孤儿附件行 |
| 10 | `applyThoughtIndexV2Result` 的三条守卫 | 已有实现无直接测试 | 想法软删 / hash 不一致 / requestedHash 被覆盖 → 均返回 false 且零写入 |
| 11 | `organizeThought` 落库失败后的重试 | — | 模拟 save 抛错 → 断言状态回 pending 且不产生半套 assignment |
| 12 | `restoreBatch` 对 `single` 批次 | — | 单条删除 → restoreSingleObject → 断言 deletedAt == nil、批次自动消失 |
| 13 | 引用目标软删后编辑器保存 | — | 目标软删 → commit（references 含该目标）→ 断言引用行不被静默删光 |
| 14 | Mac 编辑器保存路径 | M07-07 | 与 iOS 同等的失败/放弃/删除顺序断言 |

---

## 5. 没能查完的部分（如实列出）

1. **M07-04 的核心事实未验证**：`CD_thoughtAttachment.CD_imageData` 在 CloudKit 里是 BYTES 还是 ASSET。这是本模块唯一可能到 P1 的未决项，需要看 CloudKit Console（只读）或本机库统计。
2. **M07-08 依赖的 CloudKit 合并粒度**（字段级 vs 记录级）未验证；M02 报告记为记录级，若为记录级则 M07-08 不成立、但 M07-01 在两台同时编辑时会变成「整条谁后谁赢」。
3. **V3 语义管线**（`Services/AI/SemanticV3/` 约 9000 行，含 `ThoughtSemanticStore` 1723 行、`ThoughtTopicVerifier` 768 行）只做了「是否写 content」的 grep 级确认（不写），未逐函数审阅其 Topic/Link 写入的迟到与幂等处理。`ThoughtTopicLinkProjection` 461 行未读。
4. **`ThoughtTagConvergenceJob`**（522 行，标签收敛任务）未读，其「任务回来时标签已被删」的处理未审。
5. **后端 `HoloBackend/src/thoughts/`** 未读：operationId 幂等、预算扣减与回执时序归后端模块；本报告只确认了客户端侧的落库校验。
6. **`MarkdownTextView.swift`**（4626 行，含大量未提交改动）未读：节点 → content/richJSON 的序列化保真（颜色、粗体、任务标记、语音替换区间）是否有丢格式的情况未审；`RichContentSerializer` 284 行未读。
7. **ThoughtKnowledgeTreeView / TopicDetailView / ThoughtRelatedSection / ThoughtShareCard** 未读，仅假设它们只读。
8. **性能**（第 9 问）未实测：数千篇下列表首帧、搜索、主题页、`currentThoughtObject` 每次 body 求值都做一次 fetch（`ThoughtEditorView.swift:2323-2326`，纯性能问题）。
9. **两份背景执行包**（`2026-12-21-后端深度排查与执行包/01-A-想法关联.md`、`04-云任务与AI质量治理.md`）未读，仅凭 CHANGELOG 条目了解「想法整理防空转」「预算和模型调用可靠性」的结论。
10. **iPad 横屏实际布局下 `isWideLayout` 的阈值与 fullScreenCover/右栏的切换时机**未核实，M07-06 的触发面取决于此。
11. 未运行任何测试或构建（受只读约束）；所有「代码确定」结论均来自阅读，行号可能因其他会话的未提交改动漂移。
