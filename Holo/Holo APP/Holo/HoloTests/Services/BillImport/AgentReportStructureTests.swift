import Foundation

#if HOLO_XCTEST_BRIDGE
import XCTest
#if canImport(UIKit)
import UIKit
#endif
@testable import Holo

/// v27 研报式报告结构解析回归（云端 claimID 引用式 → 渲染层文本式）
final class AgentReportStructureTests: XCTestCase {
    typealias Client = HoloCloudAnalysisClient.StatusResponse.CloudResult
    typealias Rendered = HoloRenderedReportStructure

    private func cloud(_ json: String) -> Client.CloudReportStructure? {
        let data = Data(json.utf8)
        return try? JSONDecoder().decode(Client.self, from: data).reportStructure
    }

    private let claimsJSON = #"""
    {"claims":[
      {"id":"c1","displayText":"总支出较上一可比期明显上升，结余空间收窄","type":"change"},
      {"id":"c2","displayText":"7 月起支出跳上台阶","type":"change"},
      {"id":"c3","displayText":"固定支出与车贷同源，不暂停会双记","type":"risk"}
    ]}
    """#

    private var claims: [Client.CloudClaim] {
        guard let decoded = try? JSONDecoder().decode(Client.self, from: Data(claimsJSON.utf8)), let list = decoded.claims else { return [] }
        return list
    }

    func testResolveClaimTextsAndFigureNumbering() throws {
        let structure = try XCTUnwrap(cloud(#"""
        {"reportStructure":{
          "sections":[
            {"no":"一","title":"收支总览","kicker":"两头受挤的半年",
             "paragraphClaimIDs":["c1","c2"],
             "chartHint":{"kind":"trend","dataset":"finance.transactions","caption":"图 1｜月度支出·7月起跳上台阶"},
             "notice":null},
            {"no":"二","title":"风险","kicker":null,"paragraphClaimIDs":["c9"],
             "chartHint":null,"notice":{"bodyClaimID":"c3","window":"截止 2026-10-20"}}
          ],
          "conclusionItems":[{"claimID":"c2","sub":"回看下月账单"}],
          "disclosureNotes":["· 口径：排除对账调整"]}
        }
        """#))
        let rendered = try XCTUnwrap(HoloCloudAnalysisService.renderedReportStructure(from: structure, claims: claims))
        XCTAssertEqual(rendered.sections.count, 1, "死引用段（c9 不在 claims）应整节丢弃")
        let sec = rendered.sections[0]
        XCTAssertEqual(sec.paragraphs.count, 2)
        XCTAssertTrue(sec.paragraphs[0].contains("结余空间收窄"), "段落正文=claim 的 displayText")
        XCTAssertEqual(sec.chartHint?.kind, "trend")
        XCTAssertEqual(sec.kicker, "两头受挤的半年")
        XCTAssertTrue(rendered.conclusionItems.isEmpty || rendered.conclusionItems[0].text.contains("跳上台阶"))
        XCTAssertEqual(rendered.disclosureNotes.count, 1)
    }

    func testNoticeResolvesBodyAndWindow() throws {
        let structure = try XCTUnwrap(cloud(#"""
        {"reportStructure":{
          "sections":[{"no":"一","title":"风险","kicker":null,"paragraphClaimIDs":["c3"],
            "chartHint":null,"notice":{"bodyClaimID":"c3","window":"截止 2026-10-20（还剩 2 天）"}}],
          "conclusionItems":[],"disclosureNotes":[]}}
        """#))
        let rendered = try XCTUnwrap(HoloCloudAnalysisService.renderedReportStructure(from: structure, claims: claims))
        XCTAssertEqual(rendered.sections[0].noticeBody, "固定支出与车贷同源，不暂停会双记")
        XCTAssertEqual(rendered.sections[0].noticeWindow, "截止 2026-10-20（还剩 2 天）")
    }

    func testEmptyCaptionGetsFigureNumberAndMissingStructureReturnsNil() throws {
        let structure = try XCTUnwrap(cloud(#"""
        {"reportStructure":{
          "sections":[
            {"no":"一","title":"A","kicker":null,"paragraphClaimIDs":["c1"],
             "chartHint":{"kind":"trend","dataset":"finance.transactions","caption":""},"notice":null},
            {"no":"二","title":"B","kicker":null,"paragraphClaimIDs":["c2"],
             "chartHint":{"kind":"trend","dataset":"health.sleep","caption":""},"notice":null}
          ],"conclusionItems":[],"disclosureNotes":[]}}
        """#))
        let rendered = try XCTUnwrap(HoloCloudAnalysisService.renderedReportStructure(from: structure, claims: claims))
        XCTAssertEqual(rendered.sections[0].chartHint?.caption, "图 1")
        XCTAssertEqual(rendered.sections[1].chartHint?.caption, "图 2", "图注缺省时按出现顺序编号")
        XCTAssertNil(HoloCloudAnalysisService.renderedReportStructure(from: nil, claims: claims))
        // 全部段落死引用 → nil（详情页回退原版式）
        let dead = try XCTUnwrap(cloud(#"{"reportStructure":{"sections":[{"no":"一","title":"X","kicker":null,"paragraphClaimIDs":["zz"],"chartHint":null,"notice":null}],"conclusionItems":[],"disclosureNotes":[]}}"#))
        XCTAssertNil(HoloCloudAnalysisService.renderedReportStructure(from: dead, claims: claims))
    }

    func testEmphasizedParagraphBoldsOnlyShortLeadSentence() {
        // 短首句（≤28 字）+ 后面还有话：首句作主题句加粗，粗细边界落在第一个句号后
        let attr = AgentDeepReportView.emphasizedParagraph("吃得少了，但每顿贵了。总额几乎没变。")
        XCTAssertEqual(attr.runs.count, 2, "短首句加粗应在第一个句号处形成字重边界")
        let firstRunLength = attr.runs.first.map { run in
            attr[run.range].characters.count
        }
        XCTAssertEqual(firstRunLength, 11, "首句「吃得少了，但每顿贵了。」=10字+逗号+句号=11字符")
        // 单句段：不加粗（避免整段加粗）
        let single = AgentDeepReportView.emphasizedParagraph("短句无标号")
        XCTAssertEqual(single.runs.count, 1)
        // 长首句（>28 字）不整句加粗，只强调数字：「94 个」「47 天」「1 个」各成一个粗体 run
        let long = AgentDeepReportView.emphasizedParagraph("本期完成 94 个任务，分布在 47 天，其中高优先级只有 1 个，整体节奏没有掉档。后面还有一句。")
        XCTAssertEqual(long.runs.count, 7, "3 个数字强调 run + 4 段常规 run")
    }

    // MARK: - 报告数据组件（2026-11-20 报告改版）跨端契约

    /// 字面量 = 后端 goalComponents/componentComputator + mapper.anchorComponents 真实输出（覆盖 8 种 kind），
    /// 后端组件结构改动时用 /tmp/gen-fixture.mjs 同款脚本重新生成并替换。
    private let componentsFixture = #"""
    {"reportComponents":[{"id":"c1","kind":"progress","anchor":-1,"payload":{"title":"目标进度 · 体重","unit":"kg","current":75.4,"start":78,"target":72,"fraction":0.43,"timeFraction":0.531043956043956,"statusLabel":"略落后","tone":"warn","isStale":false,"caption":"起点 78kg（9/1） · 目标 72kg（1/31）","projections":[{"label":"按整体节奏","value":"约 2/16 达成","tone":"warn"},{"label":"按最近 3 周节奏","value":"约 4/12 达成","tone":"warn"}]}},{"id":"c2","kind":"trendLine","anchor":0,"payload":{"title":"每周平均体重","unit":"kg","points":[{"label":"9/26","value":77.3},{"label":"10/3","value":77},{"label":"10/10","value":76.6},{"label":"10/17","value":76.2},{"label":"10/24","value":75.9},{"label":"10/31","value":75.6},{"label":"11/7","value":75.5},{"label":"11/14","value":75.4}],"planStart":76.8,"planEnd":74.8,"highlightFrom":5,"caption":"近 3 周明显变慢"}},{"id":"c3","kind":"habitStrip","anchor":1,"payload":{"title":"关联习惯 · 每格 1 天，每组 1 周","rows":[{"name":"健身","sub":"约每周 2 次","rateText":"16 天","statusLabel":"掉档","tone":"bad","days":[1,0,0,1,0,0,1,0,0,1,0,0,1,0,0,1,0,0,1,0,0,1,0,0,1,0,0,1,0,0,1,0,0,1,0,0,1,0,0,0,0,0,1,0,0,0,0,0,1,0,0,0,0,0,1,0]},{"name":"深蹲","sub":"约每周 2 次","rateText":"16 天","statusLabel":"跟随健身","tone":"neutral","days":[1,0,0,1,0,0,1,0,0,1,0,0,1,0,0,1,0,0,1,0,0,1,0,0,1,0,0,1,0,0,1,0,0,1,0,0,1,0,0,0,0,0,1,0,0,0,0,0,1,0,0,0,0,0,1,0]},{"name":"俯卧撑","sub":"约每周 5.3 次","rateText":"42 天","statusLabel":"稳","tone":"good","days":[1,1,1,0,1,1,1,0,1,1,1,0,1,1,1,0,1,1,1,0,1,1,1,0,1,1,1,0,1,1,1,0,1,1,1,0,1,1,1,0,1,1,1,0,1,1,1,0,1,1,1,0,1,1,1,0]}],"foldedNote":null,"startLabel":"9/25","endLabel":"今天"}},{"id":"c4","kind":"kpiTiles","anchor":-1,"payload":{"tiles":[{"label":"健身","value":"16","unit":"天","delta":"近 3 周 ↓44%","tone":"bad"},{"label":"深蹲","value":"16","unit":"天","delta":"近 3 周 ↓44%","tone":"bad"},{"label":"俯卧撑","value":"42","unit":"天","delta":"近 3 周 ↓7%","tone":"warn"}]}},{"id":"c5","kind":"periodCompare","anchor":1,"payload":{"left":{"label":"前 5 周","rows":[{"label":"健身","value":"2.4 次/周"},{"label":"深蹲","value":"2.4 次/周"},{"label":"体重","value":"-0.3 kg/周"}]},"right":{"label":"近 3 周","rows":[{"label":"健身","value":"1.3 次/周"},{"label":"深蹲","value":"1.3 次/周"},{"label":"体重","value":"-0.2 kg/周"}]},"caption":"同一个人、两种节奏下的对比"}},{"id":"c6","kind":"gapCards","anchor":2,"payload":{"cards":[{"icon":"🍱","title":"没有饮食记录","body":"减重有一大半取决于吃，这部分没有数据，体重变化的原因只能从运动和作息看。","action":"＋ 关联一个记录饮食的习惯"}]}},{"id":"c7","kind":"milestones","anchor":-1,"payload":{"title":"再记录多久能看出什么","items":[{"label":"今天","body":"能看到每个习惯有没有开始做","done":true},{"label":"第 14 天 · 11/29","body":"结果每周记录 2 次以上，就能判断方向"},{"label":"第 21 天 · 12/6","body":"能判断哪个习惯稳、哪个在掉，并给出完成预测"}]}},{"id":"c8","kind":"barSeries","anchor":2,"payload":{"title":"每月完成任务","unit":"个","bars":[{"label":"7月","value":2},{"label":"8月","value":12},{"label":"9月","value":12},{"label":"10月","value":14},{"label":"11月","value":8,"partial":true}],"caption":"11月还没过完"}}]}
    """#

    func testReportComponentsDecodeAllKindsFromBackendOutput() throws {
        let decoded = try JSONDecoder().decode(Client.self, from: Data(componentsFixture.utf8))
        let components = try XCTUnwrap(decoded.reportComponents).items
        let kinds = Set(components.map(\.payload.kind))
        XCTAssertEqual(kinds, ["progress", "trendLine", "habitStrip", "kpiTiles", "periodCompare", "gapCards", "milestones", "barSeries"])
        guard case .progress(let progress)? = components.first(where: { $0.payload.kind == "progress" })?.payload else {
            return XCTFail("缺进度组件")
        }
        XCTAssertEqual(progress.current, 75.4)
        XCTAssertEqual(components.first(where: { $0.payload.kind == "progress" })?.anchor, -1, "进度在「总」区")
        guard case .habitStrip(let strip)? = components.first(where: { $0.payload.kind == "habitStrip" })?.payload else {
            return XCTFail("缺习惯条")
        }
        XCTAssertEqual(strip.rows.first?.days.count, 56)
    }

    func testReportComponentsLossyDecodeKeepsGoodItems() throws {
        let json = #"""
        {"reportComponents":[
          {"id":"c1","kind":"unknownKind","anchor":0,"payload":{}},
          {"id":"c2","kind":"kpiTiles","anchor":-1,"payload":{"tiles":[{"label":"健身","value":"15","unit":"天"}]}},
          {"id":"c3","kind":"habitStrip","anchor":1,"payload":{"rows":"坏掉的"}}
        ]}
        """#
        let decoded = try JSONDecoder().decode(Client.self, from: Data(json.utf8))
        XCTAssertEqual(decoded.reportComponents?.items.map(\.id), ["c2"], "未知 kind 与坏 payload 只丢自己")
    }

    func testRenderedResultRoundTripKeepsComponents() throws {
        let decoded = try JSONDecoder().decode(Client.self, from: Data(componentsFixture.utf8))
        var rendered = HoloRenderedAgentResult(title: "t", summary: "", sections: [], evidenceReferences: [])
        rendered.reportComponents = decoded.reportComponents
        let data = try JSONEncoder().encode(rendered)
        let restored = try JSONDecoder().decode(HoloRenderedAgentResult.self, from: data)
        XCTAssertEqual(restored.components.count, 8, "落库再读回组件不丢")
        XCTAssertEqual(restored.components, rendered.components)
    }

    // MARK: - 对话问目标路由（2026-11-20 报告改版 D 期）

    func testGoalQuestionIntent() {
        XCTAssertTrue(ChatGoalReviewIntent.isGoalQuestion("我最近的目标完成的怎么样？", scenarioID: nil), "真机原问句")
        XCTAssertTrue(ChatGoalReviewIntent.isGoalQuestion("随便问问", scenarioID: "goal"), "显式目标场景")
        XCTAssertFalse(ChatGoalReviewIntent.isGoalQuestion("这个月花了多少钱", scenarioID: nil))
        XCTAssertFalse(ChatGoalReviewIntent.isGoalQuestion("帮我定个目标", scenarioID: nil), "没有问进展不拦")
    }

    func testMentionedGoalPrefersLongestTitle() {
        let a = UUID(), b = UUID()
        let goals = [(id: a, title: "减肥"), (id: b, title: "减肥到 65")]
        XCTAssertEqual(ChatGoalReviewIntent.mentionedGoalID(in: "减肥到 65 的目标怎么样", goals: goals), b)
        XCTAssertEqual(ChatGoalReviewIntent.mentionedGoalID(in: "减肥目标进展如何", goals: goals), a)
        XCTAssertNil(ChatGoalReviewIntent.mentionedGoalID(in: "目标怎么样", goals: goals))
    }

    // MARK: - 分享长图与一屏结论渲染验证（2026-11-30）

    @MainActor
    func testFullReportShareCardRendersStructureAndAllComponents() throws {
        let decoded = try JSONDecoder().decode(Client.self, from: Data(componentsFixture.utf8))
        let report = HoloRenderedReportStructure(
            sections: [
                .init(
                    no: "一",
                    title: "结果：体重还在降，但近 3 周慢了一半",
                    kicker: "前 5 周按计划下降，近 3 周速度掉到一半。",
                    paragraphs: [
                        "这 8 周体重从 78kg 降到 75.4kg，累计减掉 2.6kg，整体仍向下走。按前 5 周每周 -0.35kg 的节奏本来 2 月中旬能到目标，最近 3 周放慢到每周 -0.17kg，照这个节奏会顺延到 4 月。",
                    ],
                    chartHint: nil,
                    noticeBody: "近 3 周称重间隔拉长到 4.5 天一次，波动识别灵敏度下降。",
                    noticeWindow: "数据截止 2026-11-28"
                ),
                .init(
                    no: "二",
                    title: "关联事项：健身和早睡在同一周掉档",
                    kicker: nil,
                    paragraphs: [
                        "4 个关联习惯里，俯卧撑是最稳的一项，8 周完成 42 天且近 3 周仅回落 7%。真正掉档的是健身与深蹲，近 3 周频率都跌了 44%。",
                    ],
                    chartHint: nil,
                    noticeBody: nil,
                    noticeWindow: nil
                ),
                .init(
                    no: "三",
                    title: "还缺什么：饮食记录空白",
                    kicker: nil,
                    paragraphs: [
                        "减重超过一半取决于饮食摄入，而当前目标还没有关联任何饮食记录习惯，近 3 周变慢是否来自晚餐热量反弹目前判断不了。",
                    ],
                    chartHint: nil,
                    noticeBody: nil,
                    noticeWindow: nil
                ),
            ],
            conclusionItems: [
                .init(text: "先把工作日 23:30 前早睡拉回每周 4 晚", sub: "依据：早睡与健身在同一周掉档，睡眠恢复后运动意愿更容易跟上。"),
                .init(text: "健身先恢复到每周 2 次，不必一步加到 3 次", sub: "依据：前 5 周 2.4 次/周已支撑体重按计划下降。"),
            ],
            disclosureNotes: [
                "· 体重按周均聚合计算，消除单日饮水波动干扰。",
                "· 「掉档」定义为近 3 周完成率较前 5 周下降超过 30%。",
            ]
        )

        var result = HoloRenderedAgentResult(
            title: "体重还在降，但最近 3 周慢了一半——健身和早睡同时掉了档",
            summary: "体重累计下降 2.6kg，近 3 周放慢。",
            sections: [],
            evidenceReferences: [],
            question: "我最近「减到 72kg」这个目标完成得怎么样？",
            narrativeSummary: "前 5 周按计划下降，最近 3 周体重降速减半；数据上看，健身频率与早睡在同一周明显掉档，俯卧撑依然稳定。"
        )
        result.reportStructure = report
        result.reportComponents = decoded.reportComponents

        let card = ReportShareCard(
            narrative: AgentDeepAnalysisNarrativeModel(result: result),
            question: result.question,
            scopeLabel: "近 8 周",
            generatedAt: Date(timeIntervalSince1970: 1_795_000_000),
            mode: .full,
            showsBrandFooter: true,
            result: result
        )
        let image = try XCTUnwrap(ReportShareCard.renderExportImage(card))
        XCTAssertEqual(image.size.width, ReportShareCard.cardWidth, accuracy: 1)
        XCTAssertGreaterThan(image.size.height, 900, "完整长图应完整包含正文结构与 8 类组件")
        let cg = try XCTUnwrap(image.cgImage)
        XCTAssertEqual(cg.width, 1125, "完整长图应按真 3x (375*3=1125px) 分块拼接，不被 8000px 上限降清")
        XCTAssertEqual(image.scale, 3, accuracy: 0.01)
        XCTAssertGreaterThan(cg.height, 8500, "完整长图真实高度应突破单张 8192px 上限且无损拼接")

        let tiles = ReportShareSheet.slicePreviewTiles(image, maxTilePixel: 2400)
        XCTAssertGreaterThan(tiles.count, 1, "超长图预览应切分为多片避免纹理降采样")
        XCTAssertTrue(tiles.allSatisfy { $0.cgImage?.width == 1125 }, "每片预览都应保持完整 1125px 宽度（零降采样）")
        XCTAssertTrue(tiles.allSatisfy { ($0.cgImage?.height ?? 0) <= 2400 })
        XCTAssertEqual(tiles.reduce(0) { $0 + ($1.cgImage?.height ?? 0) }, cg.height, "预览切片总高度应严格等于原图")

        savePreviewIfRequested(image, name: "01-full-report.png")
    }

    @MainActor
    func testOnePageShareCardRendersAllArchetypesWithoutClipping() throws {
        let scopeLine = "近 8 周 · 2026年11月"
        let progressComponent = HoloReportComponent.Progress(
            title: "目标进度 · 体重",
            unit: "kg",
            current: 75.4,
            start: 78,
            target: 72,
            fraction: 0.43,
            timeFraction: 0.53,
            statusLabel: "略落后于时间进度",
            tone: .warn,
            isStale: false,
            caption: "起点 78kg（9/1）· 目标 72kg（1/31）· 按近 3 周节奏预计 4 月达成",
            projections: nil
        )
        let longHabits: [ReportShareDigest.HabitBars] = [
            .init(name: "工作日 23:30 前按时上床早睡", statusLabel: "掉档 · 较前 5 周降 44%", tone: .bad, weekly: [5, 4, 5, 4, 5, 2, 2, 2]),
            .init(name: "健身房力量训练（每次 45 分钟以上）", statusLabel: "掉档", tone: .bad, weekly: [3, 3, 3, 2, 3, 1, 1, 1]),
            .init(name: "每天喝水 2000ml 与维生素补充", statusLabel: "稳", tone: .good, weekly: [6, 7, 6, 7, 7, 6, 7, 6]),
            .init(name: "深蹲与核心拉伸", statusLabel: "跟随健身", tone: .neutral, weekly: [3, 3, 3, 2, 3, 1, 1, 0]),
        ]

        // 1. 满配目标复盘（含进度环 + 长习惯名 + 导语 + 下一步）
        let fullGoalDigest = ReportShareDigest(
            title: "体重还在降，但最近 3 周慢了一半——健身和早睡同时掉了档",
            lede: "前 5 周每周降重 0.35kg，近 3 周降到 0.17kg，问题集中出现在作息推迟与训练减频这两条线上。",
            points: [
                .init(title: "结果", line: "累计减重 2.6kg，当前 75.4kg。"),
            ],
            nextStep: "先把工作日 23:30 前早睡守住 4 晚，健身先恢复到每周 2 次，不必一步加到 3 次。",
            progress: progressComponent,
            tiles: [],
            habits: longHabits
        )
        let img1 = try XCTUnwrap(ReportOnePageShareCard.renderExportImage(ReportOnePageShareCard(
            digest: fullGoalDigest,
            question: "我最近「减到 72kg」这个目标完成得怎么样？",
            scopeLine: scopeLine
        )))
        XCTAssertEqual(img1.size.width, ReportOnePageShareCard.cardWidth, accuracy: 1)
        XCTAssertGreaterThanOrEqual(img1.size.height, ReportOnePageShareCard.minCardHeight)
        savePreviewIfRequested(img1, name: "02-onepage-goal-full.png")

        // 2. 通用 KPI 数字卡 + 习惯条
        let kpiDigest = ReportShareDigest(
            title: "本月可支配支出比上月收窄 12%，但夜宵与外卖单价悄悄抬高",
            lede: "总支出控制在预算内，真正的变化是高频小额减少、单笔聚餐金额升高。",
            points: [],
            nextStep: "把周末单笔 150 元以上的聚餐单独记入「社交预算」，观察两周是否仍超标。",
            progress: nil,
            tiles: [
                .init(label: "本月总支出", value: "6,420", unit: "元", delta: "较上月 ↓12%", tone: .good),
                .init(label: "餐饮外卖", value: "2,180", unit: "元", delta: "笔均 ↑18%", tone: .warn),
                .init(label: "储蓄率", value: "38", unit: "%", delta: "高于近半年均值", tone: .good),
            ],
            habits: Array(longHabits.prefix(2))
        )
        let img2 = try XCTUnwrap(ReportOnePageShareCard.renderExportImage(ReportOnePageShareCard(
            digest: kpiDigest,
            question: "这个月钱主要花在哪了，结构健康吗？",
            scopeLine: "本月 · 2026年11月"
        )))
        XCTAssertEqual(img2.size.width, ReportOnePageShareCard.cardWidth, accuracy: 1)
        XCTAssertGreaterThanOrEqual(img2.size.height, ReportOnePageShareCard.minCardHeight)
        savePreviewIfRequested(img2, name: "03-onepage-kpi-habits.png")

        // 3. 纯文字长句压力态（必须自适应撑高、绝不截断或裁切）
        let longTextDigest = ReportShareDigest(
            title: "任务完成节奏整体稳健，但高优先级事项推进偏慢、跨周积压正在变厚",
            lede: "这段时间一共完成了九十四件大小事项并分布在四十七个活跃工作日里，整体行动力并不低，但真正决定长期进度的高优先级事项只占很少一部分。",
            points: [
                .init(
                    title: "任务推进与高优先级分布失衡",
                    line: "常规琐事消化很快，核心项目却往往拖到周五下午才开始启动，导致每周都会剩下两到三件重要事项顺延到下周。"
                ),
                .init(
                    title: "想法记录数量冲高但缺少定期收敛",
                    line: "近四周一共记下九十七条灵感与备忘，绝大多数停留在零散采集阶段，还没有转成明确的任务或主题归档。"
                ),
            ],
            nextStep: "每天上午前两小时只做唯一一件高优先级任务，把零散想法统一留到周日晚上花十五分钟集中筛选转化。",
            progress: nil,
            tiles: [],
            habits: []
        )
        let img3 = try XCTUnwrap(ReportOnePageShareCard.renderExportImage(ReportOnePageShareCard(
            digest: longTextDigest,
            question: "过去两个月我的工作重心和日常执行力到底发生了什么变化？",
            scopeLine: scopeLine
        )))
        XCTAssertEqual(img3.size.width, ReportOnePageShareCard.cardWidth, accuracy: 1)
        XCTAssertGreaterThan(img3.size.height, ReportOnePageShareCard.minCardHeight, "长文本压力态应自适应撑高避免截断")
        savePreviewIfRequested(img3, name: "04-onepage-text-stress.png")

        // 4. 最惨稀疏态（无提问、无组件、无要点、无下一步，仅标题 + 短导语）
        let sparseDigest = ReportShareDigest(
            title: "目标刚开启第 4 天，先保持记录节奏",
            lede: "目前仅有 2 次有效记录，样本还不足以判断趋势方向。",
            points: [],
            nextStep: nil,
            progress: nil,
            tiles: [],
            habits: []
        )
        let img4 = try XCTUnwrap(ReportOnePageShareCard.renderExportImage(ReportOnePageShareCard(
            digest: sparseDigest,
            question: nil,
            scopeLine: "近 4 天 · 2026年11月"
        )))
        XCTAssertEqual(img4.size.width, ReportOnePageShareCard.cardWidth, accuracy: 1)
        XCTAssertGreaterThanOrEqual(img4.size.height, ReportOnePageShareCard.minCardHeight)
        savePreviewIfRequested(img4, name: "05-onepage-sparse.png")

        // 5. 3 周稀疏习惯（验证周数少时柱子依然保持 6pt 纤细竖柱、绝不拉胖）
        let threeWeekDigest = ReportShareDigest(
            title: "新周期第 3 周，早睡与阅读刚立住节奏",
            lede: "前 3 周样本还短，但已经能看出早睡从第 2 周开始明显跟上。",
            points: [],
            nextStep: "继续把工作日早睡稳在每周 4 晚以上，第 4 周末再做一次完整复盘。",
            progress: nil,
            tiles: [],
            habits: [
                .init(name: "早睡", statusLabel: "稳", tone: .good, weekly: [2, 4, 5]),
                .init(name: "睡前阅读 20 分钟", statusLabel: "掉档", tone: .bad, weekly: [4, 2, 1]),
            ]
        )
        let img5 = try XCTUnwrap(ReportOnePageShareCard.renderExportImage(ReportOnePageShareCard(
            digest: threeWeekDigest,
            question: "最近三周新习惯养得怎么样？",
            scopeLine: "近 3 周 · 2026年11月"
        )))
        XCTAssertEqual(img5.size.width, ReportOnePageShareCard.cardWidth, accuracy: 1)
        XCTAssertGreaterThanOrEqual(img5.size.height, ReportOnePageShareCard.minCardHeight)
        savePreviewIfRequested(img5, name: "06-onepage-3week-habits.png")
    }

    private func savePreviewIfRequested(_ image: UIImage, name: String) {
        #if canImport(UIKit)
        guard let dir = ProcessInfo.processInfo.environment["HOLO_SHARE_PREVIEW_DIR"], !dir.isEmpty,
              let data = image.pngData() else { return }
        let url = URL(fileURLWithPath: dir, isDirectory: true).appendingPathComponent(name)
        try? FileManager.default.createDirectory(atPath: dir, withIntermediateDirectories: true)
        try? data.write(to: url)
        #endif
    }
}
#endif
