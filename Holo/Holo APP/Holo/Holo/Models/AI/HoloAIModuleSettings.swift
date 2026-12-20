//
//  HoloAIModuleSettings.swift
//  Holo
//
//  HoloAI 8 大模块统一定义与新增 4 项用户开关持久化层。
//  零外部业务依赖，供 Model / Service / View 与单测直接复用。
//

import Foundation
import Combine

extension Notification.Name {
    static let holoAIModuleSettingsDidChange = Notification.Name("holoAIModuleSettingsDidChange")
}

/// HoloAI 设置页「方案 B」的 8 大模块标识
enum HoloAIModuleID: String, CaseIterable, Identifiable, Hashable, Sendable {
    case memory
    case discovery
    case today
    case thoughts
    case replay
    case finance
    case goals
    case capture

    enum Group: Sendable {
        case core
        case modules
    }

    var id: String { rawValue }

    var group: Group {
        switch self {
        case .memory, .discovery:
            return .core
        case .today, .thoughts, .replay, .finance, .goals, .capture:
            return .modules
        }
    }

    var title: String {
        switch self {
        case .memory: return String(localized: "对话与长期记忆")
        case .discovery: return String(localized: "一个发现")
        case .today: return String(localized: "每日简报")
        case .thoughts: return String(localized: "自动整理与关联")
        case .replay: return String(localized: "周期回顾")
        case .finance: return String(localized: "分类记忆与识图记账")
        case .goals: return String(localized: "进度建议与风险提醒")
        case .capture: return String(localized: "截图捕捉与语音")
        }
    }

    var moduleStamp: String? {
        switch self {
        case .memory, .discovery: return nil
        case .today: return String(localized: "今天页")
        case .thoughts: return String(localized: "想法")
        case .replay: return String(localized: "记忆长廊")
        case .finance: return String(localized: "财务")
        case .goals: return String(localized: "目标")
        case .capture: return String(localized: "快捷输入")
        }
    }

    var subtitle: String {
        switch self {
        case .memory: return String(localized: "记住你的偏好与生活习惯，回答更懂你。")
        case .discovery: return String(localized: "在对话页主动提示记录里的新规律，不发通知。")
        case .today: return String(localized: "每天总结今日重点与提醒，帮你理清头绪。")
        case .thoughts: return String(localized: "保存后自动归入主题，并在详情页显示相关旧想法。")
        case .replay: return String(localized: "后台自动生成每日、每周观察与每月生活回顾。")
        case .finance: return String(localized: "记住商品分类习惯，支持小票与账单识图入账。")
        case .goals: return String(localized: "结合记录给出目标建议，停滞或临期时提醒。")
        case .capture: return String(localized: "截屏自动记账记事，以及语音转文字与摘要。")
        }
    }

    var enabledEffectCopy: String {
        switch self {
        case .memory: return String(localized: "开启后：回答会参考你的档案和已记住的习惯，不必每次重复背景。")
        case .discovery: return String(localized: "开启后：有值得留意的变化时，对话页顶部轻提示，点开附带真实依据。")
        case .today: return String(localized: "开启后：打开今天页时顶部先用两句话总结重点节奏，下方接今天待办。")
        case .thoughts: return String(localized: "开启后：随手写下想法就会自动归类主题，并翻出以前写过的相关笔记。")
        case .replay: return String(localized: "开启后：把零散足迹整理成连贯的每日、每周与每月回顾页，打开即读。")
        case .finance: return String(localized: "开启后：扫描小票或截图即可识别金额商户，并按你改过的习惯自动分类。")
        case .goals: return String(localized: "开启后：目标停滞太久或快到截止日期时，温和提醒并给出可执行小步。")
        case .capture: return String(localized: "开启后：按操作按钮或敲背截屏，自动拆出账单/待办/想法；语音说话即时转写。")
        }
    }

    var disabledEffectCopy: String {
        switch self {
        case .memory: return String(localized: "关闭后：对话只看你当前说的话，不再主动回忆或新增长期记忆。")
        case .discovery: return String(localized: "关闭后：对话页顶部保持安静空白，不会主动生成规律提醒。")
        case .today: return String(localized: "关闭后：顶部简报收起，今天页只保留简洁的基础待办列表。")
        case .thoughts: return String(localized: "关闭后：只按时间顺序保存原话，不自动归类或推荐相关旧想法。")
        case .replay: return String(localized: "关闭后：记忆长廊只保留每日原始记录，不再后台自动生成回顾文案。")
        case .finance: return String(localized: "关闭后：识图自动记账与分类习惯匹配暂停，需手动选择金额和分类。")
        case .goals: return String(localized: "关闭后：目标页只安静显示你的进度条和记录，不主动提示风险或建议。")
        case .capture: return String(localized: "关闭后：快捷截屏识别与语音转文字将暂停，需手动打字录入。")
        }
    }

    static var coreModules: [HoloAIModuleID] {
        allCases.filter { $0.group == .core }
    }

    static var featureModules: [HoloAIModuleID] {
        allCases.filter { $0.group == .modules }
    }
}

/// 4 个新增模块级开关的 UserDefaults 存储（缺省全开，需配合总开关 HoloAIDataProcessingConsent 一起生效）
@MainActor
final class HoloAIModuleSettings: ObservableObject {

    static let shared = HoloAIModuleSettings()

    nonisolated enum Keys {
        static let todayBriefEnabled = "holo_ai_module_todayBrief_enabled"
        static let financeAIEnabled = "holo_ai_module_finance_enabled"
        static let goalAIEnabled = "holo_ai_module_goals_enabled"
        static let captureAndVoiceAIEnabled = "holo_ai_module_captureVoice_enabled"
    }

    private let defaults: UserDefaults

    @Published var todayBriefEnabled: Bool {
        didSet {
            defaults.set(todayBriefEnabled, forKey: Keys.todayBriefEnabled)
            postChange()
        }
    }

    @Published var financeAIEnabled: Bool {
        didSet {
            defaults.set(financeAIEnabled, forKey: Keys.financeAIEnabled)
            postChange()
        }
    }

    @Published var goalAIEnabled: Bool {
        didSet {
            defaults.set(goalAIEnabled, forKey: Keys.goalAIEnabled)
            postChange()
        }
    }

    @Published var captureAndVoiceAIEnabled: Bool {
        didSet {
            defaults.set(captureAndVoiceAIEnabled, forKey: Keys.captureAndVoiceAIEnabled)
            postChange()
        }
    }

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        self.todayBriefEnabled = Self.readBool(forKey: Keys.todayBriefEnabled, in: defaults)
        self.financeAIEnabled = Self.readBool(forKey: Keys.financeAIEnabled, in: defaults)
        self.goalAIEnabled = Self.readBool(forKey: Keys.goalAIEnabled, in: defaults)
        self.captureAndVoiceAIEnabled = Self.readBool(forKey: Keys.captureAndVoiceAIEnabled, in: defaults)
    }

    private func postChange() {
        NotificationCenter.default.post(name: .holoAIModuleSettingsDidChange, object: self)
    }

    // MARK: - 后台/非 MainActor 安全读取（缺省 true）

    private nonisolated static func readBool(forKey key: String, in defaults: UserDefaults) -> Bool {
        defaults.object(forKey: key) as? Bool ?? true
    }

    nonisolated static func isTodayBriefEnabled(in defaults: UserDefaults = .standard) -> Bool {
        readBool(forKey: Keys.todayBriefEnabled, in: defaults)
    }

    nonisolated static func isFinanceAIEnabled(in defaults: UserDefaults = .standard) -> Bool {
        readBool(forKey: Keys.financeAIEnabled, in: defaults)
    }

    nonisolated static func isGoalAIEnabled(in defaults: UserDefaults = .standard) -> Bool {
        readBool(forKey: Keys.goalAIEnabled, in: defaults)
    }

    nonisolated static func isCaptureAndVoiceAIEnabled(in defaults: UserDefaults = .standard) -> Bool {
        readBool(forKey: Keys.captureAndVoiceAIEnabled, in: defaults)
    }

    nonisolated static var isTodayBriefEnabled: Bool { isTodayBriefEnabled() }
    nonisolated static var isFinanceAIEnabled: Bool { isFinanceAIEnabled() }
    nonisolated static var isGoalAIEnabled: Bool { isGoalAIEnabled() }
    nonisolated static var isCaptureAndVoiceAIEnabled: Bool { isCaptureAndVoiceAIEnabled() }
}
