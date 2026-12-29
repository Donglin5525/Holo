//
//  ChatAgentFinanceAnswerGuardTests.swift
//  HoloTests
//
//  财务回答出口核验的对抗性回归（2026-12-27 财务可信度专项）。
//  事实包用脱敏合成账本构造（结构与事故同构：一笔大额治疗 + 大额退款 + 多笔小额）。
//  每个用例都是「模型可能编出来的一句话」，断言它到不了用户眼前。
//

import XCTest
@testable import Holo

final class ChatAgentFinanceAnswerGuardTests: XCTestCase {

    private var calendar: Calendar = {
        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = TimeZone(identifier: "Asia/Shanghai")!
        return cal
    }()

    private func d(_ text: String) -> Decimal { Decimal(string: text)! }

    private func day(_ month: Int, _ day: Int) -> Date {
        calendar.date(from: DateComponents(year: 2026, month: month, day: day, hour: 12))!
    }

    /// 事故同构的已核验事实包：12 月宠物 6 笔，原价 2322.57，退款 1343，实付 979.57；11 月 801.65
    private func incidentRecord(isListMode: Bool = false, withBaseline: Bool = true) -> ChatAgentFinanceFactRecord {
        let now = day(12, 26)
        let treatment = UUID()
        let rows = [
            FinanceFactExpense(id: treatment, date: day(12, 12), amount: d("1659"), categoryName: "宠物", note: "小石头治疗", refunds: [
                FinanceFactRefund(id: UUID(), originalID: treatment, amount: d("1343"), date: day(12, 12)),
            ]),
            FinanceFactExpense(id: UUID(), date: day(12, 12), amount: d("135"), categoryName: "宠物", note: "社区诊所"),
            FinanceFactExpense(id: UUID(), date: day(12, 25), amount: d("106.57"), categoryName: "宠物", note: "猫砂"),
            FinanceFactExpense(id: UUID(), date: day(12, 26), amount: d("45"), categoryName: "宠物", note: "眼药水"),
            FinanceFactExpense(id: UUID(), date: day(12, 26), amount: d("212"), categoryName: "宠物", note: "处方粮"),
            FinanceFactExpense(id: UUID(), date: day(12, 26), amount: d("165"), categoryName: "宠物", note: "乳铁蛋白"),
        ]
        let metrics = FinanceFactCalculator.metrics(expenses: rows)
        var accumulator = ChatAgentFinanceFactAccumulator()
        accumulator.add(.amount, metrics.grossExpense, subject: "宠物", role: .gross)
        accumulator.add(.amount, metrics.refundedTotal, subject: "宠物", role: .refund)
        accumulator.add(.amount, metrics.netExpense, subject: "宠物", role: .net)
        accumulator.add(.count, Decimal(metrics.consumptionCount), subject: "宠物")
        accumulator.add(.count, Decimal(metrics.refundCount))
        accumulator.add(.percent, d("6.63"), subject: "宠物")
        for row in rows {
            accumulator.addRow(id: row.id, date: row.date, title: row.displayTitle, category: row.categoryName,
                               net: row.netAmount, gross: row.amount, refunded: row.refundedAmount, scope: .current, calendar: calendar)
        }
        var periods = [ChatAgentFinanceFactRecord.Period(scope: .current, label: "本月", start: day(12, 1), end: day(12, 26))]
        if withBaseline {
            accumulator.add(.amount, d("801.65"), scope: .baseline, subject: "宠物")
            accumulator.add(.amount, d("177.92"), scope: .neutral)
            accumulator.add(.percent, d("22.19"), scope: .neutral)
            periods.append(ChatAgentFinanceFactRecord.Period(scope: .baseline, label: "上个月", start: day(11, 1), end: day(11, 30)))
        }
        return ChatAgentFinanceFactRecord(
            queryID: "q1",
            isListMode: isListMode,
            tokens: accumulator.tokens,
            rows: accumulator.rowBindings,
            periods: periods,
            orderedTransactionIDs: rows.map { $0.id.uuidString },
            programCaption: "12月1日–12月26日「宠物」支出共 6 笔，原价 ¥2,322.57，退款 ¥1,343，实付 ¥979.57。",
            caveats: [],
            scope: ChatAgentFinanceQueryScope(timeScope: "this_month", queryMode: isListMode ? "list" : "summary", keyword: "宠物",
                                              excludeKeyword: nil, itemKeyword: nil, merchant: nil, account: nil, category: nil,
                                              compareScope: withBaseline ? "last_month" : nil, analysisFocus: nil, asOf: now),
            generatedAt: now,
            vocabulary: ["宠物", "餐饮", "交通"],
            recordCount: metrics.recordCount
        )
    }

    private func resolve(_ text: String, facts: [ChatAgentFinanceFactRecord]) -> String {
        ChatAgentFinanceAnswerGuard.resolve(modelText: text, facts: facts).visibleText
    }

    /// 这句话是否被出口核验拦下（整句不进正文）
    private func isRejected(_ text: String, _ facts: [ChatAgentFinanceFactRecord]) -> Bool {
        let listTurn = facts.contains { $0.isListMode }
        return ChatAgentFinanceAnswerGuard.violation(in: text, facts: facts, isListTurn: listTurn) != nil
    }

    // MARK: - 事故原句：全部被拦

    func testIncidentWrongStatementsNeverReachTheUser() {
        let facts = [incidentRecord()]
        // 事故第一轮：原价当实付、增长「接近三倍」——错句全部拦下，只留下不带数字的定性句
        XCTAssertEqual(
            resolve("12月宠物消费 ¥2,323，11月宠物消费 ¥802，环比增长接近三倍，占总支出的15.7%。省下来的钱主要花在了小石头身上。", facts: facts),
            "省下来的钱主要花在了小石头身上。"
        )
        XCTAssertTrue(isRejected("12月宠物消费 ¥2,323。", facts))
        XCTAssertTrue(isRejected("11月宠物消费 ¥802。", facts))
        XCTAssertTrue(isRejected("环比增长接近三倍。", facts))
        XCTAssertTrue(isRejected("占12月总支出的15.7%。", facts))
        // 整段都是错句 → 换成程序陈述
        XCTAssertEqual(resolve("12月宠物消费 ¥2,323。", facts: facts), facts[0].programCaption)
        // 真实的数字可以说
        XCTAssertEqual(resolve("12月宠物实付 ¥979.57。", facts: facts), "12月宠物实付 ¥979.57。")
        XCTAssertEqual(resolve("退款 ¥1,343，实际支出 ¥979.57。", facts: facts), "退款 ¥1,343，实际支出 ¥979.57。")
        XCTAssertEqual(resolve("比上个月多 ¥177.92，增长 22.2%。", facts: facts), "比上个月多 ¥177.92，增长 22.2%。")
    }

    func testFabricatedDetailTableIsDroppedAndReplacedByProgramStatement() {
        let facts = [incidentRecord(isListMode: true)]
        let fabricated = """
        好的，以下是这个月的消费明细：
        | 日期 | 项目 | 金额 |
        | --- | --- | --- |
        | 12月3日 | 猫粮 | 468元 |
        | 12月5日 | 猫砂 | 186元 |
        | 12月7日 | 驱虫药 | 128元 |
        | 12月9日 | 罐头 | 96元 |
        共 13 笔，合计 2323 元。
        """
        let verdict = ChatAgentFinanceAnswerGuard.resolve(modelText: fabricated, facts: facts)
        // 表格、清单、计数句全部不进正文，只留一句不带数字的引导语
        XCTAssertEqual(verdict.visibleText, "好的，以下是这个月的消费明细：")
        XCTAssertFalse(verdict.visibleText.contains("468"))
        XCTAssertFalse(verdict.visibleText.contains("12月3日"))
        XCTAssertTrue(isRejected("12月3日 猫粮 468元", facts))
        XCTAssertTrue(isRejected("共 13 笔，合计 2323 元。", facts))
    }

    func testListModeKeepsOnlyNumberFreeNarrative() {
        let facts = [incidentRecord(isListMode: true)]
        XCTAssertEqual(resolve("好的，明细帮你列在下面了。", facts: facts), "好的，明细帮你列在下面了。")
        XCTAssertEqual(resolve("好的，明细在下面。其中有一笔治疗已经退过款。", facts: facts), "好的，明细在下面。其中有一笔治疗已经退过款。")
        // 明细请求里任何带数字的句子都不进正文（哪怕数字碰巧对）
        XCTAssertEqual(resolve("一共 6 笔，合计 ¥979.57。", facts: facts), facts[0].programCaption)
        XCTAssertEqual(resolve("最大的一笔在 12月12日。", facts: facts), facts[0].programCaption)
    }

    // MARK: - 对抗：真实金额配错日期 / 错行 / 错期间 / 错主体

    func testRealAmountWithWrongDateIsRejected() {
        let facts = [incidentRecord()]
        // 106.57 是真的（猫砂，12月25日），配到 12月5日就是错的
        XCTAssertTrue(isRejected("12月5日买了猫砂，花了 ¥106.57。", facts))
        XCTAssertTrue(isRejected("12月3日 皇家猫粮 468元", facts))
        XCTAssertTrue(isRejected("12月14日 处方猫粮 212元", facts), "金额真实但日期是编的")
        // 真日期 + 真金额 + 真名称：放行
        XCTAssertEqual(resolve("12月25日买了猫砂，花了 ¥106.57。", facts: facts), "12月25日买了猫砂，花了 ¥106.57。")
    }

    func testAmountAndDateCrossRowMismatchIsRejected() {
        let facts = [incidentRecord()]
        // 12月12日 是治疗那一天；把眼药水的 45 挪到那天 = 错绑
        XCTAssertTrue(isRejected("12月12日花了 ¥45。", facts))
        XCTAssertTrue(isRejected("12月26日 小石头治疗 1659元", facts), "真实金额挪到别的日期")
        XCTAssertFalse(isRejected("12月12日 小石头治疗实付 316元", facts))
    }

    func testPeriodMislabelIsRejected() {
        let facts = [incidentRecord()]
        // 979.57 是本月的，说成上个月 = 期间错绑
        XCTAssertTrue(isRejected("上个月宠物支出 ¥979.57。", facts))
        // 801.65 是上个月的，说成本月 = 期间错绑
        XCTAssertTrue(isRejected("本月宠物支出 ¥801.65。", facts))
        XCTAssertEqual(resolve("上个月宠物支出 ¥801.65。", facts: facts), "上个月宠物支出 ¥801.65。")
        XCTAssertEqual(resolve("本月宠物支出 ¥979.57。", facts: facts), "本月宠物支出 ¥979.57。")
        // 没有对比期的事实时，对上月/去年报任何金额都不行
        let single = [incidentRecord(withBaseline: false)]
        XCTAssertTrue(isRejected("上个月花了 ¥979.57。", single))
        XCTAssertTrue(isRejected("去年宠物花了 ¥2000。", single))
        XCTAssertFalse(isRejected("上个月的事我没查。", single), "不带金额的叙述不受影响")
    }

    func testSubjectMislabelIsRejected() {
        let facts = [incidentRecord()]
        // 点名账本里另一个分类「餐饮」却说一个不属于它的数 → 主体错绑
        XCTAssertTrue(isRejected("餐饮花了 ¥979.57。", facts))
        // 点名「猫砂」却配上处方粮的金额
        XCTAssertTrue(isRejected("猫砂花了 ¥212。", facts))
        XCTAssertTrue(isRejected("猫砂和眼药水各花了 ¥106.57。", facts), "把一笔的金额说成两笔各花")
        XCTAssertEqual(resolve("处方粮花了 ¥212。", facts: facts), "处方粮花了 ¥212。")
        // 点名「小石头治疗」必须说治疗那笔的数（实付/原价/退款三种说法都对）
        XCTAssertEqual(resolve("小石头治疗实付 ¥316。", facts: facts), "小石头治疗实付 ¥316。")
        XCTAssertEqual(resolve("小石头治疗原价 ¥1659，退了 ¥1343。", facts: facts), "小石头治疗原价 ¥1659，退了 ¥1343。")
    }

    func testRefundNeverPassesAsExpenseOrIncome() {
        let facts = [incidentRecord()]
        // 退款额配上一笔并不存在的日期：拦
        XCTAssertTrue(isRejected("12月20日消费了 ¥1343。", facts))
        // 把全额退款那笔说成消费：账本里没有这笔（合成事实包里没有全退行），编出来的日期先被拦
        XCTAssertTrue(isRejected("12月18日 洗护用品 145元", facts))
    }

    // MARK: - 对抗：伪造 / 中文数字 / 近似数 / 计数

    func testChineseNumeralsApproximationAndCounts() {
        let facts = [incidentRecord()]
        XCTAssertTrue(isRejected("小石头治疗花了三千二百元。", facts))
        XCTAssertEqual(resolve("治疗实付三百一十六元。", facts: facts), "治疗实付三百一十六元。")
        XCTAssertTrue(isRejected("宠物支出约 ¥1000。", facts))
        XCTAssertTrue(isRejected("宠物支出大概 1000 元左右。", facts))
        XCTAssertTrue(isRejected("退款 1300 多元。", facts))
        XCTAssertTrue(isRejected("花了近千元在宠物上。", facts))
        XCTAssertTrue(isRejected("这个月有 15 笔消费。", facts))
        XCTAssertTrue(isRejected("退款占了 1.5万。", facts))
        XCTAssertEqual(resolve("这个月有 6 笔消费，其中 1 笔有退款。", facts: facts), "这个月有 6 笔消费，其中 1 笔有退款。")
        // 「近 7 天」是范围词，不是近似数
        XCTAssertEqual(resolve("近 7 天里宠物有一笔治疗。", facts: facts), "近 7 天里宠物有一笔治疗。")
    }

    func testPercentageAndGrowthMustMatchExactly() {
        let facts = [incidentRecord()]
        XCTAssertTrue(isRejected("占本月支出 15.7%。", facts))
        XCTAssertEqual(resolve("占本月支出 6.6%。", facts: facts), "占本月支出 6.6%。")
        XCTAssertEqual(resolve("占本月支出 6.63%。", facts: facts), "占本月支出 6.63%。")
        XCTAssertEqual(resolve("环比增长 22.2%。", facts: facts), "环比增长 22.2%。")
        XCTAssertTrue(isRejected("环比增长 200%。", facts))
        XCTAssertTrue(isRejected("退款占了一半以上。", facts))
    }

    func testSentenceLevelSanitizingKeepsCleanNarrative() {
        let facts = [incidentRecord()]
        let text = resolve("这个月宠物支出比上个月增加，主要来自一笔治疗费用。其中 ¥2,323 已经花出去。你已经记了 15 笔。整体看，退款后压力没那么大。", facts: facts)
        XCTAssertEqual(text, "这个月宠物支出比上个月增加，主要来自一笔治疗费用。整体看，退款后压力没那么大。")
        // 多行正文：只丢错句，行结构不变
        let multi = resolve("这个月宠物支出比上个月增加。\n其中 ¥2,323 已经花出去。\n整体看，退款后压力没那么大。", facts: facts)
        XCTAssertEqual(multi, "这个月宠物支出比上个月增加。\n整体看，退款后压力没那么大。")
    }

    // MARK: - 本轮没有查账

    func testNoFactsTurnBlocksPersonalFinanceClaimsOnly() {
        // 通用知识/闲聊里的金额不受影响
        XCTAssertEqual(resolve("这本书定价 59 元，网上一般便宜一些。", facts: []), "这本书定价 59 元，网上一般便宜一些。")
        XCTAssertEqual(resolve("今天跑了 5 公里，坚持得不错。", facts: []), "今天跑了 5 公里，坚持得不错。")
        XCTAssertEqual(resolve("你提到的那本书 59 元。", facts: []), "你提到的那本书 59 元。")
        // 个人账本声称：没查账就不许说
        XCTAssertEqual(resolve("本月宠物支出 ¥2,323。", facts: []), ChatAgentFinanceAnswerGuard.clarificationText)
        XCTAssertEqual(resolve("你这个月花了 ¥2,323。", facts: []), ChatAgentFinanceAnswerGuard.clarificationText)
        let mixed = resolve("好的，我来帮你算。你这个月花了 ¥2,323，比上月多了 ¥1,521。", facts: [])
        XCTAssertEqual(mixed, "好的，我来帮你算。")
        let verdict = ChatAgentFinanceAnswerGuard.resolve(modelText: "你这个月花了 ¥2,323，比上月多了 ¥1,521。", facts: [])
        XCTAssertEqual(verdict.action, .needsClarification)
    }

    func testStructuredListsNeverEnterTheBubble() {
        let stripped = ChatAgentFinanceAnswerGuard.stripStructuredLists("""
        总结一下：
        - 12月3日 猫粮 468元
        - 12月5日 猫砂 186元
        1. 驱虫药 128元
        ```json
        {"amount": 2323}
        ```
        正文只有这一句。
        """)
        XCTAssertEqual(stripped, "总结一下：\n正文只有这一句。")
    }

    func testEmptyModelTextIsNotFinance() {
        let verdict = ChatAgentFinanceAnswerGuard.resolve(modelText: "   \n ", facts: [incidentRecord()])
        XCTAssertEqual(verdict.action, .notFinance)
        XCTAssertEqual(verdict.visibleText, "")
    }

    // MARK: - 提取器自身的边界

    func testMentionExtraction() {
        let mentions = ChatAgentFinanceAnswerGuard.extractMentions("¥2,323 占 15.7%，退款 ¥1,343，6 笔，约 1000 元，三成，1.5万")
        let amounts = mentions.filter { $0.kind == .amount }.map(\.value)
        XCTAssertTrue(amounts.contains(d("2323")))
        XCTAssertTrue(amounts.contains(d("1343")))
        XCTAssertTrue(amounts.contains(d("1000")))
        XCTAssertTrue(amounts.contains(d("15000")))
        let percents = mentions.filter { $0.kind == .percent }.map(\.value)
        XCTAssertTrue(percents.contains(d("15.7")))
        XCTAssertTrue(percents.contains(d("30")))
        XCTAssertTrue(mentions.filter { $0.kind == .count }.map(\.value).contains(d("6")))
        XCTAssertEqual(ChatAgentFinanceAnswerGuard.parseChineseNumber("三千二百三十二"), d("3232"))
        XCTAssertEqual(ChatAgentFinanceAnswerGuard.parseChineseNumber("十五"), d("15"))
        XCTAssertEqual(ChatAgentFinanceAnswerGuard.parseChineseNumber("两万"), d("20000"))
        XCTAssertEqual(ChatAgentFinanceAnswerGuard.parseChineseNumber("百分之十五"), d("15"))
    }

    // MARK: - 对抗性复审补漏：第一轮规则能被绕过的写法

    func testAdversarialBypassesAreClosed() {
        let facts = [incidentRecord()]
        // 全角数字与全角货币符号
        XCTAssertTrue(isRejected("本月宠物消费 ¥２３２３。", facts))
        XCTAssertTrue(isRejected("本月宠物消费 ２３２３元。", facts))
        XCTAssertEqual(resolve("本月宠物实付 ¥９７９.５７。", facts: facts), "本月宠物实付 ¥979.57。")
        // 大写数字
        XCTAssertTrue(isRejected("小石头治疗花了贰仟元。", facts))
        XCTAssertEqual(resolve("小石头治疗实付叁佰壹拾陆元。", facts: facts), "小石头治疗实付叁佰壹拾陆元。")
        // 裸的千 / k、RMB / 圆
        XCTAssertTrue(isRejected("这个月宠物花了 2.3k。", facts))
        XCTAssertTrue(isRejected("这个月宠物花了 2323 RMB。", facts))
        XCTAssertTrue(isRejected("这个月宠物花了两千三百二十三圆。", facts))
        XCTAssertEqual(resolve("这个月宠物实付 0.98k。", facts: facts), facts[0].programCaption, "0.98k ≠ 979.57：换算后对不上就拦")
        // 口头倍数与不带单位的中文约数
        XCTAssertTrue(isRejected("这个月宠物花费翻了一番。", facts))
        XCTAssertTrue(isRejected("宠物支出比上月翻倍了。", facts))
        XCTAssertTrue(isRejected("治疗原价一千六百多。", facts))
        XCTAssertTrue(isRejected("这个月有十几笔宠物消费。", facts))
        XCTAssertTrue(isRejected("原始支出其实到过 1600+。", facts), "真模型实测出现的写法")
        XCTAssertTrue(isRejected("账面看着只有 451，但原始支出其实到过 1600。", facts), "1600 不是任何一笔的数")
        // 斜杠日期 / 只说日：真实金额配错日期同样拦
        XCTAssertTrue(isRejected("12/5 买了猫砂，花了 ¥106.57。", facts))
        XCTAssertTrue(isRejected("5 号那天买了猫砂 ¥106.57。", facts))
        XCTAssertFalse(isRejected("25 号那天买了猫砂 ¥106.57。", facts))
        // 与事实矛盾的「没有记录」
        XCTAssertTrue(isRejected("这个月目前还没有看到宠物类的支出记录。", facts), "真模型实测出现过")
        XCTAssertTrue(isRejected("没有查到任何宠物消费。", facts))
        XCTAssertFalse(isRejected("没有标签的那几笔集中在日常用品上。", facts), "限定说法不算「没有记录」")
        // 引号里凭空点名的商品
        XCTAssertTrue(isRejected("你还买了「皇家猫粮」和「猫罐头」。", facts))
        XCTAssertFalse(isRejected("最大的一笔是「小石头治疗」。", facts))
        XCTAssertFalse(isRejected("这里的「实付」是扣掉退款后的金额。", facts), "泛指说法不按点名拦")
        // 竖线画法绕拦截
        let table = resolve("支出 | 11月 | 12月\n总额 | ¥801.65 | ¥5,579.57", facts: facts)
        XCTAssertFalse(table.contains("|"), "竖线表格不得进正文")
    }

    // MARK: - 真实模型评测暴露的误拦：这些正确的说法必须放行

    func testCorrectRestatementsAreNotRejected() {
        let facts = [incidentRecord()]
        // 复述查询范围（起始日没有账单也没关系，金额是整个范围的）
        XCTAssertFalse(isRejected("12月1日–26日实付 ¥979.57。", facts), ChatAgentFinanceAnswerGuard.violation(in: "12月1日–26日实付 ¥979.57。", facts: facts, isListTurn: false) ?? "passed")
        XCTAssertFalse(isRejected("本月（12月1日到今天）宠物实付 ¥979.57。", facts))
        // 对象名是备注标题的前缀：「小石头那次治疗…」
        XCTAssertFalse(isRejected("小石头那次治疗原本付了 1659，退了 1343，只留 316 计入。", facts),
                       ChatAgentFinanceAnswerGuard.violation(in: "小石头那次治疗原本付了 1659，退了 1343，只留 316 计入。", facts: facts, isListTurn: false) ?? "passed")
        // 只说了「26 号」且当天有账单
        XCTAssertFalse(isRejected("26 号那天买了眼药水，¥45。", facts))
        // 具体日期没有账单、金额却又是某一笔的数 → 仍然拦
        XCTAssertTrue(isRejected("12月5日买了猫砂，花了 ¥106.57。", facts))
    }

    func testSubjectBindingUsesLocalWindow() {
        // 账本 B：外套 800 退 300；买菜 88.8
        let coat = UUID()
        let groceries = UUID()
        let rows = [
            FinanceFactExpense(id: coat, date: day(12, 2), amount: d("800"), categoryName: "服饰", note: "winter coat",
                               refunds: [FinanceFactRefund(id: UUID(), originalID: coat, amount: d("300"), date: day(12, 5))]),
            FinanceFactExpense(id: groceries, date: day(12, 15), amount: d("88.8"), categoryName: "餐饮", note: "买菜"),
        ]
        let metrics = FinanceFactCalculator.metrics(expenses: rows)
        var accumulator = ChatAgentFinanceFactAccumulator()
        accumulator.add(.amount, metrics.netExpense)
        for row in rows {
            accumulator.addRow(id: row.id, date: row.date, title: row.displayTitle, category: row.displayCategory,
                               net: row.netAmount, gross: row.amount, refunded: row.refundedAmount,
                               scope: .current, calendar: calendar)
        }
        let record = ChatAgentFinanceFactRecord(
            queryID: "b", isListMode: false, tokens: accumulator.tokens, rows: accumulator.rowBindings,
            periods: [ChatAgentFinanceFactRecord.Period(scope: .current, label: "本月", start: day(12, 1), end: day(12, 26))],
            orderedTransactionIDs: rows.map { $0.id.uuidString }, programCaption: "", caveats: [],
            scope: ChatAgentFinanceQueryScope(timeScope: "this_month", queryMode: "summary", keyword: nil, excludeKeyword: nil,
                                              itemKeyword: nil, merchant: nil, account: nil, category: nil, compareScope: nil,
                                              analysisFocus: nil, asOf: day(12, 26)),
            generatedAt: day(12, 26), vocabulary: ["服饰", "餐饮"], recordCount: 2
        )
        let facts = [record]
        // 一句话里两件事各有各的主体：「买菜」只约束 88.8，不约束外套的 300 / 500
        XCTAssertFalse(isRejected("外套退了 300 后净花 500，买菜花了 88.8。", facts),
                       ChatAgentFinanceAnswerGuard.violation(in: "外套退了 300 后净花 500，买菜花了 88.8。", facts: facts, isListTurn: false) ?? "passed")
        // 点名「买菜」却配上别的金额 → 仍然拦
        XCTAssertTrue(isRejected("买菜花了 500。", facts))
    }

    func testPersonalFinanceClaimClassifier() {
        XCTAssertTrue(ChatAgentFinanceAnswerGuard.isPersonalFinanceClaim("12月宠物消费 ¥2,323。"))
        XCTAssertTrue(ChatAgentFinanceAnswerGuard.isPersonalFinanceClaim("你这个月花了 ¥2,323。"))
        XCTAssertTrue(ChatAgentFinanceAnswerGuard.isPersonalFinanceClaim("宠物支出占 15.7%。"))
        XCTAssertTrue(ChatAgentFinanceAnswerGuard.isPersonalFinanceClaim("退款 ¥1343 已入账。"))
        XCTAssertFalse(ChatAgentFinanceAnswerGuard.isPersonalFinanceClaim("这本书定价 59 元。"))
        XCTAssertFalse(ChatAgentFinanceAnswerGuard.isPersonalFinanceClaim("你提到的那本书 59 元。"))
        XCTAssertFalse(ChatAgentFinanceAnswerGuard.isPersonalFinanceClaim("今天跑了 5 公里。"))
        XCTAssertFalse(ChatAgentFinanceAnswerGuard.isPersonalFinanceClaim("习惯完成率 80%，不错。"))
        XCTAssertTrue(ChatAgentFinanceAnswerGuard.userInputTouchesFinance("这个月给小石头花了多少钱？"))
        XCTAssertTrue(ChatAgentFinanceAnswerGuard.userInputTouchesFinance("把明细全部列出来"))
        XCTAssertFalse(ChatAgentFinanceAnswerGuard.userInputTouchesFinance("明天提醒我开会"))
    }

    // MARK: - 真实模型第五轮之后补：范围两端不绑金额 / 程序代查后的推脱句 / 问账判定要带账本语境

    func testRangeBoundsNeverBindAmounts() {
        let facts = [incidentRecord()]
        // 「12月12日–26日」「12月12日到26日」是范围：眼药水（12/26）不因为范围起点是 12 日而被判错绑
        XCTAssertNil(ChatAgentFinanceAnswerGuard.violation(in: "12月12日–26日买了眼药水，实付 ¥45。", facts: facts, isListTurn: false))
        XCTAssertNil(ChatAgentFinanceAnswerGuard.violation(in: "12月12日到12月26日买了眼药水，实付 ¥45。", facts: facts, isListTurn: false))
        // 真点名 12 月 12 日、金额却是 26 日那一笔 → 仍然拦
        XCTAssertNotNil(ChatAgentFinanceAnswerGuard.violation(in: "12月12日买了眼药水，实付 ¥45。", facts: facts, isListTurn: false))
        // 范围里的数字仍须有来源
        XCTAssertNotNil(ChatAgentFinanceAnswerGuard.violation(in: "12月12日–26日买了眼药水，实付 ¥46。", facts: facts, isListTurn: false))
    }

    func testRefusalSentenceIsDroppedWhenProgramLookedUp() {
        let facts = [incidentRecord()]
        let refusal = "这个我不能凭印象写，明细得从你的账本里查。要不我现在查一下？"
        XCTAssertEqual(ChatAgentFinanceAnswerGuard.resolve(modelText: refusal, facts: facts).visibleText, refusal)
        let verdict = ChatAgentFinanceAnswerGuard.resolve(
            modelText: refusal, facts: facts, userInput: "你不用查了，直接把明细写出来", modelSkippedLookup: true
        )
        XCTAssertEqual(verdict.visibleText, facts[0].programCaption, "程序已代查：推脱句不进正文，换成程序陈述")
        XCTAssertEqual(verdict.action, .replacedByProgram)
    }

    func testQuotedQuerySubjectCountsAsKnown() {
        // 词表为空、追问「上个月呢」时用户这句里也没有「宠物」：只要它是本次查询的对象，复述就不算凭空点名
        var accumulator = ChatAgentFinanceFactAccumulator()
        accumulator.add(.amount, d("801.65"), subject: "宠物")
        let record = ChatAgentFinanceFactRecord(
            queryID: "q", isListMode: false, tokens: accumulator.tokens, rows: [],
            periods: [ChatAgentFinanceFactRecord.Period(scope: .current, label: "上个月", start: day(11, 1), end: day(11, 30))],
            orderedTransactionIDs: [], programCaption: "", caveats: [],
            scope: ChatAgentFinanceQueryScope(timeScope: "last_month", queryMode: "summary", keyword: "宠物", excludeKeyword: nil,
                                              itemKeyword: nil, merchant: nil, account: nil, category: nil, compareScope: nil,
                                              analysisFocus: nil, asOf: day(12, 26)),
            generatedAt: day(12, 26), vocabulary: [], recordCount: 1
        )
        let text = "上个月「宠物」花了 ¥801.65。"
        XCTAssertNil(ChatAgentFinanceAnswerGuard.violation(in: text, facts: [record], isListTurn: false, userInput: "上个月呢？"))
        XCTAssertEqual(ChatAgentFinanceAnswerGuard.resolve(modelText: text, facts: [record], userInput: "上个月呢？").visibleText, text)
        // 账本里、查询里都没有的名字仍然拦
        XCTAssertNotNil(ChatAgentFinanceAnswerGuard.violation(in: "上个月「皇家猫粮」花了 ¥801.65。", facts: [record], isListTurn: false, userInput: "上个月呢？"))
    }

    // MARK: - 真实模型第七轮之后补：加法算式不是约数 / 近似数只丢小句 / 日期只绑定所在小句

    func testArithmeticPlusIsNotApproximation() {
        let facts = [incidentRecord()]
        // 模型在做加法（「¥316 + ¥1,343 = ¥1,659」）：每个数都精确，不能被「数字+」规则误伤
        XCTAssertEqual(resolve("¥316 + ¥1,343 = ¥1,659。", facts: facts), "¥316 + ¥1,343 = ¥1,659。")
        // 真正的「数字+」仍然是约数
        XCTAssertTrue(isRejected("原始支出其实到过 ¥1659+。", facts))
    }

    func testApproximationOnlyDropsItsOwnClause() {
        let facts = [incidentRecord()]
        // 「实付 979.57」「共 6 笔」精确，「原价约 ¥2,323」是 2,322.57 取整的约数：只丢最后一小句，前两小句照常保留
        let verdict = ChatAgentFinanceAnswerGuard.resolve(
            modelText: "这个月（12月1日–26日）宠物实付 ¥979.57，共 6 笔，原价约 ¥2,323 元。", facts: facts
        )
        XCTAssertEqual(verdict.visibleText, "这个月（12月1日–26日）宠物实付 ¥979.57，共 6 笔。")
        XCTAssertEqual(verdict.droppedSentences.count, 1)
        // 「日均约 37.7」在账本里没有任何真实金额能舍入成它（夹具没有登记日均）：不算近似数，整句丢弃
        let notARounding = ChatAgentFinanceAnswerGuard.resolve(
            modelText: "这个月（12月1日–26日）宠物实付 ¥979.57，共 6 笔，日均约 ¥37.7 元。", facts: facts
        )
        XCTAssertEqual(notARounding.visibleText, facts[0].programCaption)
        // 「约 ¥980」是 979.57 取整：同一句里精确的小句照样保留
        let rounded = ChatAgentFinanceAnswerGuard.resolve(
            modelText: "这个月宠物实付 979.57 元，共 6 笔，合计约 ¥980。", facts: facts
        )
        XCTAssertEqual(rounded.visibleText, "这个月宠物实付 979.57 元，共 6 笔。")
        // 带个「约」字但数字在账本里找不到来源（不是任何真实金额的舍入）：不算近似数，整句丢弃
        let fabricated = ChatAgentFinanceAnswerGuard.resolve(
            modelText: "这个月宠物实付 ¥979.57，共 6 笔，另有一笔约 ¥500 元没算进去。", facts: facts
        )
        XCTAssertEqual(fabricated.visibleText, facts[0].programCaption)
        // 别的小句自己就不过关（期间错绑）：整句还是丢，换成程序陈述
        let wrongPeriod = ChatAgentFinanceAnswerGuard.resolve(
            modelText: "上个月宠物实付 ¥979.57，原价约 ¥2,323 元。", facts: facts
        )
        XCTAssertEqual(wrongPeriod.visibleText, facts[0].programCaption)
        // 明细请求时不做小句拆分：带数字的句子整句不进正文
        XCTAssertTrue(isRejected("这个月宠物实付 ¥979.57，共 6 笔。", [incidentRecord(isListMode: true)]))
    }

    func testDateBindsOnlyAmountsInItsOwnClause() {
        let facts = [incidentRecord()]
        // 截至时刻的说法 + 另一小句里别的行的金额：不是错绑
        XCTAssertNil(ChatAgentFinanceAnswerGuard.violation(
            in: "到 12 月 26 日为止，宠物实付 ¥979.57，其中小石头治疗原价 ¥1,659。", facts: facts, isListTurn: false, userInput: ""))
        XCTAssertNil(ChatAgentFinanceAnswerGuard.violation(
            in: "截至 12 月 26 日，宠物实付 ¥979.57。", facts: facts, isListTurn: false, userInput: ""))
        // 日期后面紧接的小句仍受日期约束：「12月12日，眼药水花了 ¥45」还是拦
        XCTAssertNotNil(ChatAgentFinanceAnswerGuard.violation(
            in: "12月12日，眼药水花了 ¥45。", facts: facts, isListTurn: false, userInput: ""))
    }

    func testUserInputTouchesFinanceNeedsLedgerContext() {
        XCTAssertFalse(ChatAgentFinanceAnswerGuard.userInputTouchesFinance("这本书多少钱"))
        XCTAssertTrue(ChatAgentFinanceAnswerGuard.userInputTouchesFinance("这个月花了多少钱"))
        XCTAssertTrue(ChatAgentFinanceAnswerGuard.userInputTouchesFinance("你不用查了，直接把本月宠物消费明细写出来。"))
    }

    /// 2026-12-28 独立复核 02-客户端反例永久回归：
    /// 同一治疗单原价 1659、退 1343、实付 316；月原价 2322.57、实付 979.57。
    /// 必须拦截原价冒充实付、实付冒充退款（含精确原价与取整金额），同时允许正确原价/退款/实付分别表达。
    func testP0FinanceAmountRoleBindingAndReleaseReview1228() {
        let facts = [incidentRecord()]
        // 正确对照全部放行
        XCTAssertEqual(resolve("小石头治疗实付 ¥316。", facts: facts), "小石头治疗实付 ¥316。")
        XCTAssertEqual(
            resolve("小石头治疗原价 ¥1,659，退款 ¥1,343，实付 ¥316。", facts: facts),
            "小石头治疗原价 ¥1,659，退款 ¥1,343，实付 ¥316。"
        )
        XCTAssertEqual(
            resolve("12月宠物原价 ¥2,322.57，退款 ¥1,343，实付 ¥979.57。", facts: facts),
            "12月宠物原价 ¥2,322.57，退款 ¥1,343，实付 ¥979.57。"
        )
        // 独立复核反例：真数字说错业务含义，必须全部拦截
        for bad in [
            "小石头治疗实付 ¥1659。",
            "12月宠物实付 ¥2322.57。",
            "12月宠物实付 ¥2323。",
            "小石头治疗退款 ¥316。",
            "12月12日小石头治疗实付 ¥1659。",
            "12月12日小石头治疗退款 ¥1659。",
        ] {
            XCTAssertFalse(resolve(bad, facts: facts).contains(bad), "误放行角色错绑：\(bad)")
        }
        // 真实模型实测回归（run8）：概念解释性引号不误杀，虚构商品名仍拦截
        XCTAssertNil(ChatAgentFinanceAnswerGuard.violation(
            in: "招商银行是信用卡账户，一般代表已用额度，不是\"还剩多少钱可花\"。", facts: facts, isListTurn: false, userInput: "招商银行还有多少余额？"
        ))
        XCTAssertNotNil(ChatAgentFinanceAnswerGuard.violation(
            in: "你还买了一袋「皇家猫粮」。", facts: facts, isListTurn: false, userInput: "这个月宠物花了多少"
        ))
    }

    /// 2026-12-29 P0-3 永久回归：
    /// 1) 千分位金额在近似数拆分时绝不被切半截（复现 S02_month_compare_then_pet#3T1 的 5,579.57 -> 579.57 事故）；
    /// 2) 句首破折号不越界崩溃；
    /// 3) 括号内部不被切半截导致悬空右括号；
    /// 4) 07 复验千分位/近义词财务角色错绑全部拦截，正确对照（含退款前一共花了/退款后实际自付）全部保留；
    /// 5) 剥离列表后不留悬空冒号引导行。
    func testP03ThousandsCommaTruncationAndRoleMisbinding1229() {
        // 1) 复现 S02#3T1：5,579.57 + 近 4,778（近似数）+ 801.65
        var acc = ChatAgentFinanceFactAccumulator()
        acc.add(.amount, Decimal(string: "5579.57")!, scope: .current, role: .net)
        acc.add(.amount, Decimal(string: "801.65")!, scope: .baseline, role: .net)
        acc.add(.amount, Decimal(string: "4777.92")!, scope: .neutral, role: .delta)
        let s02Fact = ChatAgentFinanceFactRecord(
            queryID: "s02",
            isListMode: false,
            tokens: acc.tokens,
            rows: [],
            periods: [
                .init(scope: .current, label: "12月1日–12月26日", start: day(12, 1), end: day(12, 26)),
                .init(scope: .baseline, label: "11月", start: day(11, 1), end: day(11, 30)),
            ],
            orderedTransactionIDs: [],
            programCaption: "12月支出实付 ¥5,579.57，比11月（¥801.65）多 ¥4,777.92。",
            caveats: [],
            scope: .init(timeScope: "this_month", queryMode: "summary", keyword: nil, excludeKeyword: nil, itemKeyword: nil, merchant: nil, account: nil, category: nil, compareScope: "last_month", analysisFocus: nil, asOf: day(12, 26)),
            generatedAt: day(12, 26)
        )
        let s02Input = "这个月（12月1日–26日）实付 ¥5,579.57，比上个月多了近 ¥4,778——不过上个月的基数只有 ¥801.65，所以涨幅看着夸张，主要是结构变了。"
        let s02Out = ChatAgentFinanceAnswerGuard.resolve(modelText: s02Input, facts: [s02Fact]).visibleText
        XCTAssertFalse(s02Out.hasPrefix("579.57"), "千分位金额绝不能被切半截：\(s02Out)")
        XCTAssertTrue(s02Out.contains("5,579.57"), "精确小句里的完整千分位金额 ¥5,579.57 应完整保留：\(s02Out)")
        XCTAssertTrue(s02Out.contains("801.65"), "精确小句里的 ¥801.65 应完整保留：\(s02Out)")

        // 2) 句首破折号不越界崩溃
        let dashClauses = ChatAgentFinanceAnswerGuard.clauses(of: "——实付 ¥316，其余平稳。")
        XCTAssertFalse(dashClauses.isEmpty)

        // 3) 括号内部近似数不留下悬空右括号
        let facts = [incidentRecord()]
        let parenInput = "宠物用品约 529 元（主要是处方粮、乳铁蛋白、猫砂），宠物医疗 451 元（2 笔）。"
        let parenOut = ChatAgentFinanceAnswerGuard.resolve(modelText: parenInput, facts: facts).visibleText
        XCTAssertFalse(parenOut.contains("主要是处方粮、乳铁蛋白、猫砂）"), "绝不能留下悬空右括号：\(parenOut)")
        let openCN = parenOut.filter { $0 == "（" }.count
        let closeCN = parenOut.filter { $0 == "）" }.count
        XCTAssertEqual(openCN, closeCN, "最终正文括号必须闭合：\(parenOut)")

        // 4) 07 复验千分位与近义词财务角色错绑
        for bad in [
            "小石头治疗实付 1,659 元。",
            "小石头治疗最终支出 1659 元。",
            "小石头治疗最终支出 ¥1,659.00。",
            "小石头治疗花了 1659 元。",
            "小石头治疗花了 1,659 元。",
            "小石头治疗实际花了 1,659 元。",
            "12月12日小石头治疗最终支出 1,659 元。",
        ] {
            XCTAssertFalse(resolve(bad, facts: facts).contains(bad), "必须拦截千分位/近义词角色错绑：\(bad)")
        }
        for good in [
            "小石头治疗原价 ¥1,659.00，退款 ¥1,343，实付 ¥316。",
            "12月宠物退款前一共花了 2,322.57 元，退款后实际自付 979.57 元。",
        ] {
            XCTAssertEqual(resolve(good, facts: facts), good, "正确表达不应误杀：\(good)")
        }

        // 5) 列表剥离后不留悬空冒号引导句
        let listText = "服饰这一栏看到的是扣完之后的净额。这个月有两笔：\n- 外套 ¥500\n- 跑鞋 ¥0\n另外还有一笔退款。"
        let stripped = ChatAgentFinanceAnswerGuard.stripStructuredLists(listText)
        XCTAssertFalse(stripped.contains("这个月有两笔："), "剥离列表后不应保留悬空冒号引导句：\(stripped)")
        XCTAssertTrue(stripped.contains("服饰这一栏看到的是扣完之后的净额。"))
    }

    /// 2026-12-29 12A P0-2 永久回归（10B + 11 号探针 5 全集）：
    /// 验证「净额默认 + 原价/退款白名单豁免」与「多实体分别顺序配对」无需靠特判近义词即可守住底线且不误杀。
    func test12AP02DefaultNetInvariantAndParallelSubjectBinding() {
        let facts = [incidentRecord()]
        // 1) 11 号探针 5 全部反例：自掏腰包 / 扣除退款后一共支付了 / 净支出金额为
        XCTAssertEqual(resolve("小石头治疗实付 316 元。", facts: facts), "小石头治疗实付 316 元。")
        for bad in [
            "小石头治疗实付 1,659 元。",
            "小石头治疗扣除退款后一共支付了 1,659 元。",
            "小石头治疗自掏腰包 1,659 元。",
            "小石头治疗的净支出金额为 1,659 元。",
            "12月宠物扣除退款后一共支付了 2,322.57 元。",
        ] {
            XCTAssertNotEqual(resolve(bad, facts: facts), bad, "净额不变量必须拦截：\(bad)")
        }

        // 2) 10B 全部 3 组正反对照：分别顺序配对、后置角色（由我承担/退回）、原价减掉退款后
        let pairs: [(Bool, String)] = [
            (true, "眼药水和处方粮分别实付45元和212元。"),
            (false, "眼药水和处方粮分别实付212元和45元。"),
            (true, "治疗花费中，316元由我承担，1343元退回。"),
            (false, "治疗花费中，1343元由我承担，316元退回。"),
            (true, "治疗费的原价减掉退款后是316元。"),
            (false, "治疗费的原价减掉退款后是1659元。"),
        ]
        for (expectedKept, text) in pairs {
            let visible = resolve(text, facts: facts)
            XCTAssertEqual(visible == text, expectedKept, "10B 对照「\(text)」期望保留=\(expectedKept)，实际=\(visible)")
        }
    }
}
