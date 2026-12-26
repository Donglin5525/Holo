# 修复记录 A — 财务（2026-12-23）

- 执行：A 路（财务）。未提交、未推送、未 stash、未 checkout。
- 独立复核：结论「可装包，无阻塞」；复核挑出的 2 处新问题已修，见第 10 节。最终测试结果见文末「测试结果」（27 个类、392 条通过）。
- 源码根（下文路径相对此）：`Holo/Holo APP/Holo/`；行号为修复后的工作区行号。
- 构建/测试：全部走 `BuildScripts/holo_build.py`（未另开产物目录、未直接跑 xcodebuild）。
- 未改任何 CoreData 实体属性，不涉及升级簿；不涉及后端发版；未碰 CloudKit。
- 每个问题的格式：发生了什么（产品语言）→ 改了什么 → 测试 → 没做的与原因 → 30 秒真机验收。

> 范围说明：除任务书列出的文件外，另改了 3 个文件，均为任务条目本身要求、且改动极小：
> `Views/Finance/FinanceLedgerView.swift`、`Views/AddTransactionSheet.swift`（H-009 的删除确认文案，各 1 行）；
> `HoloTests/Support/FullScreenCoverEdgeSwipeBackAuditTests.swift`（物理删除登记表清理 1 条已迁移完的条目）。
> 这三个文件开工时都没有他人的未提交改动。

---

## 1. H-004 + H-016 后半（P1）周期账单把开始日往后调，已入账的账单被永久删除

**发生了什么**：「房租」从 1 月 1 日开始、已自动记了 1~6 月 6 笔。把开始日改到 3 月 1 日保存，1、2 月两笔**直接从数据库抹掉**，不进回收站、确认框只字不提。同理，把一笔自动流水手动改到开始日之前，下次同步也会被抹掉。

**改了什么**
- `Models/FinanceRepository.swift:1724-1743`（`syncRecurringProjects` 第 1 步）：开始日之前的流水由 `context.delete` 改为**带批次号软删**（`markDeleted(batchId:)`），回收站里可见、可整批恢复；只处理还在账上的行，已在回收站的不再重复处理（旧逻辑连回收站里的行也一并物理清除）。
- `Models/FinanceRepository.swift:1807-1812`（新增 `postedOccurrenceCount(of:before:)`）：算出新开始日之前有几笔已入账。
- `Views/Finance/SpendingProjectEditorSheets.swift:392-393, 494-502, 507-534`：编辑页点「保存」先预检；会移除账单时弹确认「将移除 N 笔已入账账单，可在回收站恢复」，点「继续保存」才落库。
- 开始日后调之后「新节奏的第一期会不会当场入账」见第 10 节（独立复核后追加）。

**测试**（`HoloTests/Services/SubscriptionDueReminderTests.swift`，内存库）
- `testRecurringSync_movingStartDateLater_movesPostedBillsToRecycleBin`（probe2 场景 A）
- `testRecurringSync_billMovedBeforeStartDate_isSoftDeletedNotDestroyed`（H-016 后半）
- `testRecurringEdit_startDateMovedEarlierThenLater`（走真实的编辑入口）

---

## 2. H-015 / H-016 前半 / H-017（P2）补账从开始日全量重放

**发生了什么**：补账每次都从「开始日」重走到今天，靠「那一期有没有一行账」当记忆。于是：月频改周频会在过去两年里按周补出 100 多笔；手动改过日期的流水原位置再长一笔；用户删掉的期次在回收站 30 天清理后「复活」。

**改了什么（没有给实体加属性）**
- 补账改成**从「补账点」到今天**，补账点直接复用现有字段 `nextOccurrenceDate`（它本来就是「上次补账结束时算出的第一个未到期日」）。它之前的每一期都已处理过——要么已入账、要么是用户手动删的——不再重放。`Models/FinanceRepository.swift:1689-1801`。
- 三个例外按原有语义保留：① 新建项目从开始日起补（补账点 = 开始日）；② 「仅提醒」切到「自动记账」时从开始日全量补（此前从没记过账）`:1881-1888`；③ 编辑把开始日**往前提**时，只补新开辟出来的那一段 `[新开始日, 旧开始日)`，中间已处理过的月份不重复 `:1916-1958`。
- 为什么成立：一笔自动流水能存在，说明上次补账至少跑到了它的日期，补账点必然在它之后；之后任何一次补账都不会再回头扫它，行被物理清理也不会复活。

**行为变化（请知悉）**
- 改频率 / 改金额：只影响补账点之后的期次，历史不动（与编辑页注释「已发生流水保持为历史事实」一致；旧行为是按新频率回填整段历史）。
- 把一笔自动流水改到别的月份：原位置不再长出一笔。
- 把开始日**往后调**：新开始日之前的旧账进回收站，新节奏上已经到期的期次当场补上（细节见第 10 节）。

**没做到的（需要加属性才能根治，本次不做）**
- **分期型项目（有总期数）中途改周期**：总期数上限按「从开始日数第几期」判定，改周期后期次序号会跳到很大，剩余期次**不会自动入账**（提醒照常）。旧行为在这种情况下同样不对——会把剩余期次一次性补到过去几个月。要正确支持需要给 `SpendingProject` 加「规则生效日」字段，让新规则从生效日重新起算期序。
- **多台设备各补一次账出现重复**（审计 M04-05）：需要给流水加「期次键」字段，不在本批。

**测试**（`SubscriptionDueReminderTests.swift`）
- `testRecurringSync_frequencyChange_doesNotBackfillHistory`（场景 B）
- `testRecurringSync_billMovedToAnotherDay_doesNotRegrowAtOriginalSlot`（场景 D）
- `testRecurringSync_deletedBill_staysDeletedAfterRecycleBinPurge`（场景 C）
- `testRecurringSync_installmentStopsAtTotalPeriods`、`testRecurringToggle_enablingAutoGenerate_backfillsFromStartDate`
- `testRecurringSync_secondRunChangesNothingAndPostsNoNotification`（幂等：第二次补账零变更、不广播）

---

## 3. H-009 + H-095（P1）删除有退款的原消费，退款不跟着走；改类型不检查退款

**发生了什么**：一笔 500 的消费退了 200 + 100。删掉这笔消费，两笔退款留在账上，这个分类的支出从此被多减 300。另外，把有退款的消费改成「收入」，退款照样按支出负冲。

**改了什么**
- `Models/FinanceRepository.swift:517-539`（`deleteTransaction`）：原消费进回收站时，名下**全部退款同批次软删**——回收站里整批一起恢复。退款笔自己被删仍只解除关联，不碰原消费。
- `Models/FinanceRepository.swift:541-552`（新增 `transactionDeletionConfirmMessage(for:)`）：删除确认文案；有退款时为「删除后会移入回收站，30 天内可恢复。将同时移除 N 笔关联退款。」
- `Views/Finance/FinanceLedgerView.swift:945`、`Views/AddTransactionSheet.swift:401`：两处确认框接入上面的文案（各 1 行）。
- `Models/FinanceRepository.swift:421-429, 1428`（H-095）：原消费名下有退款时改收支类型直接拒绝，报「这笔账有 N 笔关联退款，不能修改收支类型」；校验放在所有修改之前，不会留下改了一半的数据。`Views/AddTransaction/TransactionSaveHandler.swift:528`：保存失败提示如实显示这句话。
- 文案：`Localizable.xcstrings` 定点插入 1 个新键（含英文）。

**没做的与原因**
- **历史上已经成了孤儿的退款**（原消费在本次修复前已被删/已被 30 天清除）仍在账上负冲。处理它们是产品决定（保留 / 剔除），需要单独做一次清理，本次不动。
- AI 聊天 / 语音删除的确认卡文案没提退款（文件不在本路范围）；行为上退款会一起进回收站。

**测试**（`HoloTests/Models/FinanceReconciliationTests.swift`）
- `test_deleteOriginal_softDeletesLinkedRefundsInSameBatch`（替换了原先固化旧行为的 `test_refund_originalDeleted_danglingStillReducesOwnCategory`）
- `test_transactionDeletionConfirmMessage_countsLinkedRefunds`
- `test_originalEdit_typeChangeWithRefunds_rejected`

---

## 4. H-008（P1）同名同类型账户被静默合并

**发生了什么**：归档一个「现金」再新建一个「现金」，或者就是想建两个同名账户，下次打开 App 两个变一个，没有任何提示。

**改了什么**
- `Models/Account+CoreDataProperties.swift:199-248`（`repairDuplicateAccounts`）：合并规则收窄为**只合并「比同名账户晚出现、且原封未动的默认账户」**。
  - 账户实体没有「是否种子」字段。能可靠认出种子行的，是种子落库时写入的四元组（名称/类型/图标/颜色）：用户在添加账户页建的账户图标恒为空串，导入自动建的账户用的是调色板默认色，都不会撞车。
  - 四元组之外，只要用户在上面留过东西（期初余额、备注、账单日、还款日、额度、对账、归档），就当成自己的账户，不再合并。
  - 同组里最早的那一行（保留行）永远不动；不满足条件的行一律不动。
- `Models/FinanceRepository+Accounts.swift:78-92, 110, 157-163` + `Models/FinanceRepository.swift:1465`：新建 / 改名账户加**重名校验**（同类型 + 同名 + 未删除 + 未归档），命中抛 `AccountError.duplicateName`「已有同类型的同名账户，请换一个名称」。已归档的同名账户不占名字。添加账户页现有的失败提示会直接显示这句话，未改 `AccountListView` / `AccountDetailView`。

**没做的与原因**：历史上已被误合并的账户无法自动找回（被删那行的期初余额等已丢），受影响用户极少。

**测试**（`FinanceReconciliationTests.swift` 末尾两个新测试类）
- `AccountDuplicateRepairTests`：`test_repair_keepsTwoUserCreatedAccountsWithTheSameName`、`test_repair_keepsArchivedSeedAndLaterUserAccountWithTheSameName`、`test_repair_keepsSeedAndLaterUserAccountWithTheSameName`、`test_repair_keepsSeedAccountTheUserAdopted`、`test_repair_mergesLaterUntouchedSeedRowIntoEarliestAccount`、`test_repair_mergesTwoUntouchedSeedRows_keepingTheEarliest`
- `AccountNameValidationTests`：`test_addAccount_rejectsDuplicateNameWithinSameType`、`test_addAccount_allowsNameOfArchivedAccount`、`test_updateAccount_renameToInUseNameRejected`

---

## 5. H-020（P2）开始日 / 起始日 29–31 号时，周期账单扣款日和预算「月」永久漂到 28 号

**发生了什么**：每月 31 号的周期账单，2 月记 28 号是对的，但 3 月之后一直记在 28 号。预算月同理，从 3 月起与统计页的月对不上。

**改了什么**
- `Models/SpendingProjectAmountPolicy.swift:48-88`：新增 `occurrenceDate(anchor:index:)`——每一期都从开始日一次算出（月/季/年 = 开始日 + N 个周期，短板月落到当月最后一天），不再拿上一期接着加；`firstIndex(onOrAfter:)` 找到不早于某天的第一期。补账、仅提醒模式、到期提醒全部改用它。
- `Models/BudgetRepository.swift:386-437`：预算周期改为从起始日按「第 N 期」重建；`previousPeriodRange` 与当前周期同锚点，衔接处恒相等。
- `Services/BillDueReminderScheduler.swift:198-208`：第二期提醒从项目开始日锚定算出。

**测试**
- `HoloTests/Models/BudgetRepositoryTests.swift`（probe1）：`test_periodRange_monthlyStartOn31st_staysAnchoredToEndOfMonth`、`test_periodRange_monthlyStartOn29thAnd30th_capsOnlyInShortMonths`、`test_periodRange_yearlyStartOnLeapDay_returnsToLeapDay`、`test_periodRange_weekly_advancesBySevenDays`、`test_previousPeriodRange_joinsCurrentRangeAndStaysAnchored`、`test_previousPeriodRange_isNilWhileInFirstPeriod`
- `SubscriptionDueReminderTests.swift`（probe2 场景 E 等）：`testOccurrenceDates_stayAnchoredToStartDate`、`testFirstIndexOnOrAfter_returnsGridSlotForOnAndOffGridDates`、`testRecurringSync_monthEndStart_doesNotDriftTo28th`、`testRecurringSync_reminderOnly_monthEndStart_nextDueStaysOnMonthEnd`、`testMakeRequests_secondPeriodIsAnchoredToStartDate`

**请知悉**：老用户已经记在 28 号的历史账单不会被动改写（它们是历史事实）；从升级后的下一期起回到月底。

---

## 6. H-018（P2）导入金额带看不见的长尾小数

**发生了什么**：导入的 19.99 实际存成 19.98999999999999488。对它全额退款会被拒（只能退 19.98），和手动记的 19.99 也认不出是同一笔。

**改了什么**：`Services/DataImportService.swift:577-637, 713-746`——金额从清洗后的字符串精确构造（`Decimal(string:)`）。合法性仍由 Double 判定（「12.3.4」这类残缺串 Decimal 会静默截成 12.3，Double 才会拒绝），所以解析失败的行为没变。

**没做的与原因**：**已导入的历史数据没有迁移**（库里带长尾的旧金额仍在）。回写金额会牵动导入指纹、去重和「是否被编辑过」的判断，需要单独做一次迁移，本次不动。

**测试**（`FinanceReconciliationTests.swift`，probe5）
- `test_importAmount_parsedExactlyWithoutBinaryTail`、`test_importedAmount_supportsFullRefund`

---

## 7. H-021（P2）当天该发的还款 / 到期提醒，打开 App 时被清掉

**发生了什么**：设了「提前 1 天、早上 9:00 提醒」，提醒日当天 8 点打开 Holo，9 点那条没了。

**改了什么**：`Services/CreditCardDueReminderScheduler.swift:169-178`、`Services/BillDueReminderScheduler.swift:210-219`——是否排某条提醒，由「提醒时刻是否还没到」决定，而不是「提醒日是不是从明天起」。时刻已过的不追发（不变）。

**测试**
- `HoloTests/Services/CreditCardDueReminderSchedulerTests.swift`：`test_reminderDayIsToday_beforeFireTime_isKept`、`test_reminderDayIsToday_withLeadDays_beforeFireTime_isKept`；原 `test_reminderDayIsToday_notResent` 改名为 `test_reminderDayIsToday_afterFireTime_notResent`（断言不变，语义说清楚）
- `SubscriptionDueReminderTests.swift`：`testMakeRequests_keepsTodayReminderBeforeItsFireTime`

---

## 8. H-013（P2）编辑分期时金额框是「每期」，预览却按「总额」算

**发生了什么**：12 期 × 500 的分期改成 18 期，预览写每期 27.78，实际存成每期 500、总价 9000。预览和结果对不上。

**改了什么**：统一为「编辑态金额框 = 每期」。`Views/AddTransaction/TransactionInfoInputArea.swift:11-49`（新增纯函数 `InstallmentAmountSemantics`）`:485-500`（预览改用它）；`TransactionSaveHandler.swift:141-148, 347-354`（保存改用它，落库数值与之前相同）；`TransactionStateManager.swift:30-31`（注明口径）。新建态仍是「金额框 = 总额」，不变。

**测试**（`HoloTests/Models/InstallmentAccessPolicyTests.swift`）
- `test_editingInstallment_amountBoxMeansPerPeriod_forPreviewAndSave`、`test_creatingInstallment_amountBoxMeansTotal`、`test_updateInstallmentGroup_editingUsesPerPeriodTimesPeriods`

---

## 9. H-029（P2）编辑转账把手续费清零，手续费被物理删除

**改了什么**：`Models/FinanceRepository+Accounts.swift:774-785`（`updateTransfer`）——手续费改为带批次软删进回收站，与删除交易同口径。

**测试**（`FinanceReconciliationTests.swift` 的 `FinanceTransferTests`）：`test_updateTransfer_removingFee_softDeletesFeeIntoRecycleBin`

---

## 10. 独立复核后的两处追加修复（2026-12-23）

独立复核结论「可装包，无阻塞」，同时挑出 2 处应修的新问题，已修并补测试。

### 10.1 开始日后调到另一个日子时，新节奏的第一期漏记

**发生了什么**：订阅每月 1 号扣款，已记 1~6 月。6 月 20 日把开始日改到 6 月 15 号——旧账进了回收站，但 6 月 15 号这一期（今天已到期）没有入账，要等到 7 月 15 号才出现。

**原因有两半**
1. 补账点沿用了旧节奏算出的「下次到期」（7 月 1 号），把 6/15 挡在了前面；
2. 「这一期有没有账」是按整个自然月查重的，且回收站里的行也算「已有」——刚被移走的 6/1 还在替 6/15 占位。只改第 1 半不够，两半一起才真正解决。

**改了什么**
- `Models/FinanceRepository.swift:1951-1958`（`updateRecurringProject`）：开始日往后调时，补账点直接用新开始日。
- `Models/FinanceRepository.swift:1815-1845`（`hasOccurrence`）：查重只认不早于当前开始日的流水——它们已经不属于现在的节奏，不能再占位。同一期仍有旧账在账上的（如 6 月已有 6/1）照旧不重复；用户此前手动删过的期次也不会借机复活。
- `Models/FinanceRepository.swift:1929`：`updateRecurringProject` 增加 `now` 参数（默认当前时间），供测试注入固定时钟；唯一调用方（编辑页）不受影响。

**请知悉**：周频项目把开始日改到另一个星期几时，新节奏从新开始日起按新的星期几入账，旧节奏里晚于新开始日的那几笔仍留在账上（它们是真实付过钱的账）。月频 / 季频 / 年频不会出现这种情况（同一个窗口只记一笔）。

### 10.2 「已发生几期」把回收站里的账单也算进去

**发生了什么**：开始日后调之后，被移进回收站的账单仍被算作「已发生」，进度和「已还 N / M 期」偏大；用户手动删掉的期次同理。

**改了什么**
- `Models/FinanceRepository.swift:1784-1789`：只数仍在账上的流水。
- 连带修改 `Models/FinanceRepository.swift:1526-1536`（`hasRemainingOccurrences`）：有总期数的项目，「还有没有剩余」改为按**期序**判断（下一期的期序是否还没到总期数），不再按已入账行数。否则删掉一期后行数变少，计划会被当成「还没结束」，多排一条永远不会入账的到期提醒。

**测试**（`HoloTests/Services/SubscriptionDueReminderTests.swift:465-560`）
- `testRecurringEdit_startDateMovedToAnotherDayOfMonth_booksTheNewFirstPeriod`（复核员点名场景：1 号改 15 号、今天 20 号）
- `testRecurringEdit_startDateMovedToEarlierMonthOnAnotherDay_neitherMissesNorDuplicates`
- `testRecurringEdit_startDateMovedLater_doesNotReviveBillTheUserDeleted`
- `testRecurringSync_progressCount_excludesBillsInRecycleBin`
- `testRecurringSync_installmentWithDeletedPeriod_endsWhenItsPeriodsAreUsedUp`

---

## 没做的

- **H-019**（有购物小账的月份跨月退款在饼图里被吞）：这是统计口径的产品决定（「退款按到账期冲原消费分类」），不是单纯改代码，没动。
- 上面各节列的遗留项：分期型改周期的剩余期次、多设备重复补账、历史孤儿退款、已导入长尾金额迁移、AI 删除确认卡文案。

## 需要东林真机验收的 30 秒步骤

1. **周期账单改开始日**：新建订阅「测试房租」、开始日选 3 个月前的 1 号、自动记账。回到列表确认有 4 笔 → 编辑，把开始日往后调 2 个月 → 应弹「将移除 N 笔已入账账单，可在回收站恢复」→ 继续 → 列表只剩后 2 笔；设置 → 回收站里能看到被移除的账单并可恢复。
   - **换日子再试一次**（复核补测的场景）：把开始日改到**本月 15 号**（请在当月 15 号之后操作）→ 确认移除后，列表里应当场出现**本月 15 号**这一笔，下一期在次月 15 号（不应等到次月才出现）。
2. **删有退款的消费**：找一笔有退款记录的消费（或先记一笔再记退款）→ 在账本里左滑删除 → 确认框应写「将同时移除 1 笔关联退款」→ 确认后退款也消失；回收站恢复后两笔一起回来。
3. **同名账户**：账户页把「现金」归档 → 新建一个也叫「现金」的现金账户 → 杀掉 App 重开 → 两个都在。再试着直接建第二个同名账户 → 应提示「已有同类型的同名账户」。
4. **分期编辑**：建一个 12 期、每期 500 的分期 → 编辑其中一期，期数改 18 → 弹窗里「每期金额」应显示 500、「实际总支出」9000（不是 27.78）。
5. **当天提醒**：给一张信用卡开「当天、9:00」还款提醒；在提醒日 8 点打开 App 再关掉 → 9 点提醒仍然响。
6. **月末预算 / 周期账单**：月预算起始日选 31 号 → 翻到 3、4 月，预算区间应是 2/28~3/31、3/31~4/30；月频周期账单开始日选 31 号 → 各期扣款日应为 1/31、2/28、3/31、4/30。
7. **转账手续费**：建一笔带 2 元手续费的转账 → 编辑把手续费改成 0 → 回收站里能看到那 2 元。
8. **导入全额退款**：导入任意一笔 19.99 的账单 → 对它记退款 19.99 → 能存上（不再提示超过原金额）。

## 测试结果（2026-12-23 20:35，独立复核两处追加修复之后的最终代码）

构建：App 目标 `holo_build.py build` 真绿。测试全部走 `holo_build.py test --only <类>`，iPhone 17 模拟器无头、4 个并行 worker。

### 直接相关（9 项修复各自的用例所在类）

| 测试类 | 执行 / 失败 |
|---|---|
| `SubscriptionDueReminderTests`（周期补账、锚定、提醒） | 27 / 0 |
| `BudgetRepositoryTests` | 27 / 0 |
| `FinanceReconciliationTests`（退款删除、改类型、导入金额） | 26 / 0 |
| `FinanceTransferTests` | 5 / 0 |
| `InstallmentAccessPolicyTests` | 13 / 0 |
| `CreditCardDueReminderSchedulerTests` | 13 / 0 |
| `AccountDuplicateRepairTests` | 6 / 0 |
| `AccountNameValidationTests` | 3 / 0 |
| `RefundSemanticsTests` | 2 / 0 |

小计 122 条，0 失败。（`SubscriptionDueReminderTests` 脚本显示 26，是控制台并行输出把一行的开头截断导致少计一条；已逐条核对 27 个用例全部执行且通过。）

### 回归（受改动影响的类）

| 测试类 | 执行 / 失败 |
|---|---|
| `CategoryDeletionIntegrationTests` | 24 / 0 |
| `StatisticsScopeTests` | 27 / 0 |
| `GoalEvaluationSnapshotBuilderTests` | 40 / 0 |
| `FinanceProjectRepositoryTests` | 28 / 0 |
| `TransactionLineItemTests` | 9 / 0 |
| `ReceiptAttachmentTests` | 8 / 0 |
| `ReceiptBookingKernelTests` | 59 / 0（首轮并行下 3 条偶发失败，单独重跑未复现） |
| `ReceiptReviewMergeTests` | 5 / 0 |
| `DataExportReceiptsTests` | 7 / 0 |
| `BudgetCarryoverNotificationServiceTests` | 9 / 0 |
| `FinanceBillImportMatrixTests` | 1 / 0 |
| `InstallmentImportTests` | 1 / 0 |
| `ChatAgentContractTests` | 31 / 0 |
| `ChatMessageRepositoryCacheRecoveryTests` | 7 / 0 |
| `MemoryInsightContextBuilderPeriodRangeTests` | 4 / 0 |
| `MemoryInsightHealthSignalTests` | 8 / 0 |
| `StandaloneExecutableBridgeTests/test_005_FinanceYearBasisTests` | 1 / 0 |
| `StandaloneExecutableBridgeTests/test_064_HoloProjectToolTests` | 1 / 0 |

小计 270 条，0 失败。**合计 27 个类、392 条通过。**

### 失败但与本路无关（已记录，未修）

1. **`SuanTangFeiNiuCategoryReproTests.testSuanTangFeiNiuRoutesToDiningMealSlot`**：测试宿主崩溃（signal abrt）。归因实验：把 HEAD（`d895f5fee`）只读导出到 `/tmp` 副本，分别以「HEAD + 仅本路 21 个文件」和「纯 HEAD」构建并运行，**两次都同样崩溃** → HEAD 上的既有问题，与本路改动无关。该用例走 AI 记账路由并在测试宿主的真实库上执行，属 AI 线。附带收获：「HEAD + 仅本路改动」上三个核心类全部通过，说明本路改动集不依赖其他会话的在途改动。
2. **`FullScreenCoverEdgeSwipeBackAuditTests.testAllFullScreenCoverPagesProvideEdgeSwipeBack`**：其他线新增的 4 个全屏页未登记（`ChatVisionFullImageViewer`、`HabitModuleContainer`、`ThoughtTextScannerView`、`VisualCameraCapture`）+ 1 条过期豁免（`HoloPlusPaywallView`）。该项只扫描源码，复核修复未涉及。
3. **`PhysicalDeleteAuditTests.testAllPhysicalDeletesAreRegisteredOrSoftDeleted`**：5 处未登记的物理删除——`AnniversaryRing.swift` L119/L142 与 `TransactionLineItemRepository.swift` L327/L333 所在文件没有任何未提交改动（HEAD 旧债），`TodoCompletionCore.swift` L202 是任务线的在途改动。本路是净减少两处物理删除（周期补账、转账手续费），我改的登记表没有引发任何报错。

### 没跑的

- `MozeMergeRehearsalTests`：依赖桌面上的 CSV 文件；导入金额精度已由 `FinanceBillImportMatrixTests` 覆盖。
- UI 测试（HoloUITests）：本批未改界面结构，未跑；界面改动的验收见上面的真机步骤。

### 测试过程中踩到的两处「测试自身」问题（已修，留给后来人）

1. `async` 测试函数末尾释放 MainActor / Core Data 对象，会踩中模拟器测试宿主的系统层重复释放（测试进程直接崩、报告为 0 秒失败）。按项目既有惯例用 `CoreDataTestSupport.retain(...)` 延长到进程结束。
2. 被物理删除并保存过的托管对象不能再读属性（非空类型读到空值会触发运行时陷阱）；要断言「删没删掉」，必须在删除前把 id 取好。

### 归因实验留下的临时目录

`/tmp/holo_head_A`（HEAD 源码副本，103M）、`/tmp/holo_dd/4cd8b1ff3606`（其构建产物，5.3G）。重启自动清空；需要立刻回收可直接删这两个目录（我按「不删整个目录」的约定没有动）。工作区没有因此产生任何改动。
