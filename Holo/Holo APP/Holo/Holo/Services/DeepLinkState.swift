//
//  DeepLinkState.swift
//  Holo
//
//  Deep Link 状态管理
//  用于通知点击后的导航跳转
//

import Foundation
import Combine

struct FinanceAnalysisDeepLink: Equatable {
    var label: String
    var start: Date
    var end: Date
    var sourceEvidenceID: String?
}

struct FinanceEvidenceReviewDeepLink: Equatable {
    var title: String
    var label: String
    var keyword: String?
    var start: Date
    var end: Date
    var baselineStart: Date?
    var baselineEnd: Date?
    var sourceEvidenceID: String?
}

extension DeepLinkState {
    /// 报告证据「点按核对」→ 账单复核页的统一跳转入口。
    /// 聊天页 / 收藏夹等所有报告入口共用，避免 DeepLink 构造漂移。
    static func openFinanceEvidenceReview(_ drilldown: HoloRenderedFinanceDrilldown) {
        var keyword = drilldown.keyword?.trimmingCharacters(in: .whitespacesAndNewlines)
        var start = drilldown.start
        var end = drilldown.end
        // 存量报告治愈（2026-11-10 恩格尔报告实锤）：修复前落库的按月/日分组证据
        // 把「2026-05」这类时间桶当关键词存了，点进去是空页。派发口统一转正：
        // 时间桶形状 → 不带关键词、下钻到该桶时间窗（新报告已在渲染侧根治）
        if let bucket = keyword, !bucket.isEmpty, HoloCloudEvidencePresenter.isTimeBucketKey(bucket) {
            if let bucketStart = HoloCloudEvidencePresenter.timeBucketStart(of: bucket) { start = bucketStart }
            if let bucketEnd = HoloCloudEvidencePresenter.timeBucketEnd(of: bucket) { end = min(bucketEnd, Date()) }
            keyword = nil
        }
        let normalizedKeyword = keyword?.isEmpty == false ? keyword : nil
        DeepLinkState.shared.navigate(to: .financeEvidenceReview(FinanceEvidenceReviewDeepLink(
            title: normalizedKeyword.map { String(localized: "\($0)数据依据") } ?? String(localized: "财务数据依据"),
            label: drilldown.label,
            keyword: normalizedKeyword,
            start: start,
            end: end,
            baselineStart: drilldown.baselineStart,
            baselineEnd: drilldown.baselineEnd,
            sourceEvidenceID: drilldown.sourceEvidenceID
        )))
    }
}

/// Deep Link 跳转目标
/// 各模块通过匹配对应 case 决定是否响应跳转
enum DeepLinkTarget: Equatable {
    case ai(voiceInput: Bool)
    /// 跨模块跳转到 AI 对话页，可预填文本（如「就这条问问 Holo」）
    case chat(prefill: String?)
    case taskDetail(taskId: UUID)
    case goalDetail(goalId: UUID)
    case dailyReminder
    case habitDetail(habitId: UUID)
    /// 输数量/测量型习惯：进习惯页并直接弹出数值输入面板
    case habitRecord(habitId: UUID)
    /// 习惯页（习惯打卡提醒点击进入）
    case habits
    /// 专注一键启动（小组件/控制中心拉起）
    case focusLaunch(minutes: Int?)
    /// 周一晨报：打开今日看板并展示上周小结卡
    case weeklyBrief
    /// 每周回顾：打开个人页并直达每周回顾页（周四晚回顾推送点击进入）
    case weeklyReview
    /// 从 AI Chat 卡片跳转到对应模块
    case finance
    /// 预算详情页（结转回执通知点击进入；FinanceView 消费弹层）
    case budgetDetail
    /// 账户详情页（信用卡还款提醒点击进入；FinanceView 消费弹层）
    case accountDetail(accountId: UUID)
    case transactionDetail(transactionId: UUID)
    case financeAnalysis(FinanceAnalysisDeepLink)
    case financeEvidenceReview(FinanceEvidenceReviewDeepLink)
    case addTransaction
    case tasks
    case addTask
    case recordThought
    case thoughtDetail(thoughtId: UUID)
    /// 纪念日模块
    case anniversaries
    case anniversaryDetail(anniversaryId: UUID)
    /// 今日健康模块
    case health
    /// 回到首页今日看板
    case dailyKanban
    /// 从 AI Chat 卡片跳转到记忆长廊；focusNewMemories=true 时由长廊切到洞察 Tab 并高亮新记忆
    case memoryGallery(focusNewMemories: Bool)
    /// 精准打开指定洞察：由 ChatView 消费，在聊天流直接落成该洞察的回放卡片
    case memoryInsight(insightId: UUID)
    /// 小组件「追问 Holo」：由 ChatView 消费，反查完整 MemoryInsight 并挂载输入栏追问上下文
    case insightFollowUp(insightId: UUID, fallbackPrefill: String?)
    /// 图片自动记账：直达指定待复核项（§25.3，通知点击进入；FinanceView 消费）
    case receiptReview(draftID: UUID)
    /// 图片自动记账：打开最近结果（设置页结果区；FinanceView 消费）
    case receiptBookingResult(resultID: UUID)
    /// 云端分析完成推送点开：直达 AI 页并定位到该结果的消息卡
    /// （messageID 由通知点击时反查；查不到时仅进入 AI 页，结果卡通常在流底部）
    case cloudAnalysisReport(messageID: UUID?)
}

/// Deep Link 状态管理器
/// 管理通知点击后的待跳转目标，各层视图监听此状态实现自动导航
@MainActor
class DeepLinkState: ObservableObject {

    // MARK: - Singleton

    static let shared = DeepLinkState()

    // MARK: - Published Properties

    /// 从对象原地语音发起的开放式求助上下文（进入对话页自动承接，聊完可一键写回该对象）
    @Published var pendingTaskConsult: HoloConsultContext? = nil
    /// 在 AI 对话页内直接拉起语音输入的信号（用于卡片底栏「语音调整」）
    @Published var voiceInputRequestToken: Int = 0
    /// 从「今天」快记抽屉发起的自动发送文本（进入对话页直接发出，免二次点击）
    var pendingChatAutoSendText: String? = nil
    /// 从「今天」快记抽屉发起的直接发图识图请求（进入对话页直接发图）
    var pendingChatImage: (data: Data, caption: String)? = nil

    func requestChatVoiceInput() {
        voiceInputRequestToken += 1
        navigate(to: .ai(voiceInput: true))
    }

    func openChatAndAutoSend(_ text: String) {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else {
            navigate(to: .chat(prefill: nil))
            return
        }
        pendingChatAutoSendText = trimmed
        navigate(to: .chat(prefill: trimmed))
    }

    func openChatWithImage(_ imageData: Data, caption: String = "") {
        let trimmed = caption.trimmingCharacters(in: .whitespacesAndNewlines)
        pendingChatImage = (imageData, trimmed)
        navigate(to: .chat(prefill: trimmed.isEmpty ? nil : trimmed))
    }

    func consumePendingChatAutoSend() -> String? {
        defer { pendingChatAutoSendText = nil }
        return pendingChatAutoSendText
    }

    func consumePendingChatImage() -> (data: Data, caption: String)? {
        defer { pendingChatImage = nil }
        return pendingChatImage
    }

    func openTaskConsult(_ context: HoloConsultContext) {
        pendingTaskConsult = context
        var promptParts: [String] = []
        if let meta = context.entityMetaText, !meta.isEmpty {
            promptParts.append("关于「\(context.entityTitle)」（\(meta)）")
        } else {
            promptParts.append("关于「\(context.entityTitle)」")
        }
        if let detail = context.entityDetail?.trimmingCharacters(in: .whitespacesAndNewlines), !detail.isEmpty {
            let shortDetail = String(detail.prefix(80))
            promptParts.append("备注：\(shortDetail)")
        }
        promptParts.append(context.userQuestion)
        navigate(to: .chat(prefill: promptParts.joined(separator: "，")))
    }

    /// 待跳转的目标
    /// 设置后，HomeView 会自动打开对应模块，模块内部视图会自动弹出详情页
    @Published var pendingTarget: DeepLinkTarget?

    // MARK: - Navigation

    /// 设置跳转目标
    /// 自动处理连续跳转相同目标的情况：先清空再异步设置，确保 onChange 一定能触发
    func navigate(to target: DeepLinkTarget) {
        if pendingTarget == target {
            // 相同目标：先清空让 onChange 检测到变化，再异步设置新值
            pendingTarget = nil
            DispatchQueue.main.async { [weak self] in
                self?.pendingTarget = target
            }
        } else {
            pendingTarget = target
        }
    }

    func handle(url: URL) {
        guard let widgetTarget = HoloWidgetDeepLink.parse(url) else { return }
        // 产品埋点：小组件点击进入 App（v2.4）。holo:// 深链由小组件 widgetURL/Link
        // 与控制组件 AppIntent 产生；通知点击走 didReceive 直连 navigate(to:)，不经此处。
        HoloProductAnalytics.shared.track(.widgetEngaged, [
            "widget": widgetTarget.analyticsWidget,
            "action": "tap",
        ])
        // 锁定态小组件明确直达 Plus 付费墙
        if widgetTarget == .plusPaywall {
            HoloPlusActionCoordinator.shared.requirePlus(
                context: .desktopWidget,
                resume: {}
            )
            return
        }
        // 权益判断用本地快照（冷启动即从磁盘恢复，弱网不误判），不阻塞在网络刷新上——
        // 快捷录入类小组件与控制中心按钮（requiresPlus == false）对免费用户直接放行；
        // 数据与总览类小组件保留 Holo Plus 门禁，购买成功才续跳到目标页。
        if widgetTarget.requiresPlus, !HoloEntitlementState.shared.isPlusActive {
            HoloPlusActionCoordinator.shared.requirePlus(
                context: .desktopWidget,
                resume: {
                    if let target = DeepLinkTarget(widgetTarget) {
                        self.navigate(to: target)
                    }
                }
            )
            return
        }
        if let target = DeepLinkTarget(widgetTarget) {
            navigate(to: target)
        }
    }

    // MARK: - Initialization

    private init() {}
}

private extension DeepLinkTarget {
    init?(_ widgetTarget: HoloWidgetDeepLink) {
        switch widgetTarget {
        case .plusPaywall:
            return nil
        case .ai(let voiceInput):
            self = .ai(voiceInput: voiceInput)
        case .addTransaction:
            self = .addTransaction
        case .financeAnalysis:
            // 今日收支小组件 → 财务分析页，默认展示本月概览
            let monthRange = TimeRange.month.dateRange()
            self = .financeAnalysis(FinanceAnalysisDeepLink(
                label: String(localized: "本月收支"),
                start: monthRange.start,
                end: monthRange.end
            ))
        case .recordThought:
            self = .recordThought
        case .addTask:
            self = .addTask
        case .thoughtDetail(let id):
            self = .thoughtDetail(thoughtId: id)
        case .habits:
            self = .habits
        case .habitDetail(let id):
            self = .habitDetail(habitId: id)
        case .habitRecord(let id):
            self = .habitRecord(habitId: id)
        case .focus(let minutes):
            self = .focusLaunch(minutes: minutes)
        case .tasks:
            self = .tasks
        case .taskDetail(let id):
            self = .taskDetail(taskId: id)
        case .goalDetail(let id):
            self = .goalDetail(goalId: id)
        case .anniversaries:
            self = .anniversaries
        case .health:
            self = .health
        case .memoryGallery(let focusInsights):
            self = .memoryGallery(focusNewMemories: focusInsights)
        case .memoryInsight(let id):
            self = .memoryInsight(insightId: id)
        case .insightFollowUp(let id, let fallbackPrefill):
            self = .insightFollowUp(insightId: id, fallbackPrefill: fallbackPrefill)
        case .chat(let prefill):
            self = .chat(prefill: prefill)
        case .dailyKanban:
            self = .dailyKanban
        }
    }
}
