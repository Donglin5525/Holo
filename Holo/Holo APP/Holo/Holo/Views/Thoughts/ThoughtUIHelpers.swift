//
//  ThoughtUIHelpers.swift
//  Holo
//
//  观点模块 - UI 辅助类型和扩展
//  包含心情枚举、Core Data 扩展等
//

import SwiftUI
#if canImport(UIKit)
#else
import AppKit
#endif
import CoreData

// MARK: - 心情枚举

/// 心情类型枚举
enum ThoughtMoodType: String, CaseIterable, Codable {
    case happy = "happy"      // 开心
    case sad = "sad"          // 难过
    case angry = "angry"      // 愤怒
    case calm = "calm"        // 平静
    case thinking = "thinking" // 思考
    case inspired = "inspired" // 灵感

    /// 从字符串初始化
    init?(from string: String?) {
        guard let string = string else { return nil }
        self.init(rawValue: string)
    }

    /// 显示名称
    var displayName: String {
        switch self {
        case .happy: return String(localized: "开心")
        case .sad: return String(localized: "难过")
        case .angry: return String(localized: "愤怒")
        case .calm: return String(localized: "平静")
        case .thinking: return String(localized: "思考")
        case .inspired: return String(localized: "灵感")
        }
    }

    /// Emoji 图标
    var emoji: String {
        switch self {
        case .happy: return "😄"
        case .sad: return "😢"
        case .angry: return "😤"
        case .calm: return "😌"
        case .thinking: return "🤔"
        case .inspired: return "💡"
        }
    }

    /// 主色调
    var color: Color {
        switch self {
        case .happy: return Color(red: 245/255, green: 158/255, blue: 11/255)
        case .sad: return Color(red: 59/255, green: 130/255, blue: 246/255)
        case .angry: return Color(red: 239/255, green: 68/255, blue: 68/255)
        case .calm: return Color(red: 16/255, green: 185/255, blue: 129/255)
        case .thinking: return Color(red: 139/255, green: 92/255, blue: 246/255)
        case .inspired: return Color(red: 251/255, green: 191/255, blue: 36/255)
        }
    }

    /// 浅色背景（明暗双模式：浅色柔和粉彩，深色低透明同色系底）
    var backgroundColor: Color {
        switch self {
        case .happy:
            return Color.holoDynamic(
                light: HoloDynamicColor(red: 254/255, green: 243/255, blue: 199/255, alpha: 1),
                dark: HoloDynamicColor(red: 245/255, green: 158/255, blue: 11/255, alpha: 0.18)
            )
        case .sad:
            return Color.holoDynamic(
                light: HoloDynamicColor(red: 219/255, green: 234/255, blue: 254/255, alpha: 1),
                dark: HoloDynamicColor(red: 59/255, green: 130/255, blue: 246/255, alpha: 0.18)
            )
        case .angry:
            return Color.holoDynamic(
                light: HoloDynamicColor(red: 254/255, green: 226/255, blue: 226/255, alpha: 1),
                dark: HoloDynamicColor(red: 239/255, green: 68/255, blue: 68/255, alpha: 0.18)
            )
        case .calm:
            return Color.holoDynamic(
                light: HoloDynamicColor(red: 209/255, green: 250/255, blue: 229/255, alpha: 1),
                dark: HoloDynamicColor(red: 16/255, green: 185/255, blue: 129/255, alpha: 0.18)
            )
        case .thinking:
            return Color.holoDynamic(
                light: HoloDynamicColor(red: 237/255, green: 233/255, blue: 254/255, alpha: 1),
                dark: HoloDynamicColor(red: 139/255, green: 92/255, blue: 246/255, alpha: 0.18)
            )
        case .inspired:
            return Color.holoDynamic(
                light: HoloDynamicColor(red: 254/255, green: 243/255, blue: 199/255, alpha: 1),
                dark: HoloDynamicColor(red: 251/255, green: 191/255, blue: 36/255, alpha: 0.18)
            )
        }
    }
}

// MARK: - Thought 扩展

extension Thought: Identifiable {}

/// 想法卡片日期文本的固定格式缓存（创建 DateFormatter 本身昂贵，列表滚动/重渲染高频取用）
private enum CachedDateFormatters {
    static let timeOfDay: DateFormatter = {
        let formatter = DateFormatter()
        formatter.dateFormat = "HH:mm"
        return formatter
    }()

    static let monthDay: DateFormatter = {
        let formatter = DateFormatter()
        formatter.setLocalizedDateFormatFromTemplate("MMMMdd")
        return formatter
    }()
}

extension Thought {
    /// 心情类型
    var moodType: ThoughtMoodType? {
        ThoughtMoodType(from: mood)
    }

    /// 预览文本（去除格式，前 80 个字符）
    var previewText: String {
        MarkdownRenderer.previewText(content)
    }

    /// 去除格式的完整纯文本（保留段落换行，用于卡片自适应显示）
    ///
    /// 2026-12-06 主线程治理：这是计算属性，每次访问都会整篇重新解析 Markdown，
    /// 而小组件挑选想法时排序比较器、过滤、取摘要各取一遍，120 条想法一轮就是上千次
    /// 解析（真机录制里这一项独占主线程约 780ms）。按正文内容缓存结果，正文没变就不再解析；
    /// NSCache 线程安全、内存吃紧时自动清，卡片重渲染也同样受益。
    var plainContent: String {
        let key = content as NSString
        if let hit = Self.plainContentCache.object(forKey: key) { return hit as String }
        let value = MarkdownParser.stripFormatting(content)
            .trimmingCharacters(in: .whitespacesAndNewlines)
        Self.plainContentCache.setObject(value as NSString, forKey: key)
        return value
    }

    private static let plainContentCache: NSCache<NSString, NSString> = {
        let cache = NSCache<NSString, NSString>()
        cache.countLimit = 800
        return cache
    }()

    /// 内容中的内联标签名称（与编辑器提取口径一致：支持路径、CJK 前置、校验触发位置）
    var inlineTags: [String] {
        InlineTagDetector.extractTags(from: content)
    }

    /// 格式化日期。DateFormatter 创建成本高（卡片每次重渲染都会取日期文本），
    /// 固定格式按实例缓存复用；仅主线程（SwiftUI body）调用。
    var formattedDate: String {
        let calendar = Calendar.current
        if calendar.isDateInToday(createdAt) {
            return String(localized: "今天 \(CachedDateFormatters.timeOfDay.string(from: createdAt))")
        } else if calendar.isDateInYesterday(createdAt) {
            return String(localized: "昨天 \(CachedDateFormatters.timeOfDay.string(from: createdAt))")
        } else {
            return CachedDateFormatters.monthDay.string(from: createdAt)
        }
    }

    /// 标签数组
    var tagArray: [ThoughtTag] {
        (tags as? Set<ThoughtTag>)?.sorted { $0.name < $1.name } ?? []
    }

    /// 用户自己打的标签名（正文 # / 手动），不含 AI。
    /// assignment 是事实源；tagArray 是兼容镜像，编辑保存时会把保留的 AI 标签也加回去，
    /// 直接读它会把 AI 标签伪装成用户标签（彩色 chip、丢失 AI 身份）。
    var userTagNames: [String] {
        guard let assignments = tagAssignments as? Set<ThoughtTagAssignment> else {
            return []
        }
        let userSources = [
            ThoughtTagAssignment.Source.manual.rawValue,
            ThoughtTagAssignment.Source.inline.rawValue
        ]
        return assignments
            .filter { userSources.contains($0.source) && $0.rejectedAt == nil }
            .sorted { $0.assignedAt > $1.assignedAt }
            .compactMap { $0.tag?.name }
    }

    /// 用户认可的标签名（自己打的 + 确认过 AI 建议的），与治理页「我的标签」、
    /// fetchUserRecognizedTagNames 同一口径。确认 AI 标签后它应立即以用户标签形态
    /// 出现在卡片和详情页——否则确认的即时效果是标签「消失」。
    /// 同身份折叠：正文 #focus 与确认后的 AI 副本「未分类/focus」保留用户自己打的形态。
    var recognizedTagNames: [String] {
        guard let assignments = tagAssignments as? Set<ThoughtTagAssignment> else {
            return []
        }
        let own = assignments
            .filter {
                $0.source == ThoughtTagAssignment.Source.manual.rawValue
                    || $0.source == ThoughtTagAssignment.Source.inline.rawValue
            }
            .sorted { $0.assignedAt > $1.assignedAt }
            .compactMap { $0.tag?.name }

        let confirmed = assignments
            .filter { $0.source == ThoughtTagAssignment.Source.confirmedAI.rawValue && $0.rejectedAt == nil }
            .sorted { $0.assignedAt > $1.assignedAt }
            .compactMap { $0.tag?.name }
            .filter { name in
                !own.contains { ThoughtTagNormalizer.sharesIdentity($0, name) }
            }

        return own + confirmed
    }

    /// 是否已被收纳进有效主题。读源统一（2026-09-27 P0-A）：走 link 投影，
    /// V3 AI 归入的关系同样使「未归类」翻转。
    var hasActiveTopic: Bool {
        ThoughtTopicLinkProjection.effectiveTopics(for: self).contains { topic in
            topic.status != "hidden" && topic.status != "merged"
        }
    }

    /// 当前所属的分类主题（classification 单选语义，nil = 未归类）。
    /// 保持读旧关系：V2 分类待确认队列专属口径，不掺 V3 AI 关系（P0-A 决策）。
    var classificationTopic: Topic? {
        guard let topics = topics as? Set<Topic> else { return nil }
        return topics.first { $0.isClassificationTopic }
    }

    /// AI 自动整理的可展示标签名（V2 有效口径：confirmedAI + 通过校验且正文版本一致的自动索引）
    /// V1 旧 ai 关系迁移后为 legacy 状态，不再进入任何展示/筛选（2026-09-05 方案 §7.3）
    var visibleAITagNames: [String] {
        visibleAIAssignments.compactMap { $0.tag?.name }
    }

    /// 群落聚类信号：该想法全部可见标签（自己打的 + AI 的，路径或叶子词均可）
    /// ——已有的标签天然是想法的自我描述，冷启动群落用它共现成簇，无需新增 AI 调用
    var allVisibleTagNames: [String] {
        var seen: Set<String> = []
        return (userTagNames + visibleAITagNames).compactMap { name in
            let key = ThoughtTagNormalizer.key(name)
            return seen.insert(key).inserted ? name : nil
        }
    }

    /// AI 标签分配（V2 有效口径，方案 §7.3）：
    /// - confirmedAI：用户确认过的，始终有效；
    /// - ai：必须 indexVersion==2、indexState==active 且 basisTextHash==当前正文——
    ///   正文编辑后旧自动标签即时失效，legacy 旧关系不再展示。
    /// 性能优化：惰性按需计算正文版本 hash——全手动/confirmedAI/非 V2 active 场景零哈希开销，
    /// 仅当确实存在候选 V2 active AI 标签时才计算一次并在本条想法内复用。
    var visibleAIAssignments: [ThoughtTagAssignment] {
        guard let assignments = tagAssignments as? Set<ThoughtTagAssignment>,
              !assignments.isEmpty else {
            return []
        }
        var cachedHash: String?
        var visible: [ThoughtTagAssignment] = []
        for assignment in assignments {
            guard assignment.rejectedAt == nil else { continue }
            switch assignment.sourceEnum {
            case .confirmedAI:
                visible.append(assignment)
            case .ai:
                guard assignment.indexVersion == ThoughtTagIndexProjection.currentIndexVersion,
                      assignment.indexState == ThoughtIndexState.active.rawValue else {
                    continue
                }
                let currentHash: String
                if let existing = cachedHash {
                    currentHash = existing
                } else {
                    let computed = ThoughtTagIndexProjection.cachedTextHash(content)
                    cachedHash = computed
                    currentHash = computed
                }
                if assignment.basisTextHash == currentHash {
                    visible.append(assignment)
                }
            default:
                continue
            }
        }
        return visible.sorted { $0.assignedAt > $1.assignedAt }
    }

    /// 引用数量
    var referenceCount: Int {
        (references as? Set<ThoughtReference>)?.count ?? 0
    }

    /// 被引用数量
    var referencedByCount: Int {
        (referencedBy as? Set<ThoughtReference>)?.count ?? 0
    }
}

// MARK: - 整条想法复制

extension Thought {
    /// 整条想法的用户可见全文（复制口径）：Markdown 存储标记（`**`、`++` 等）渲染掉，
    /// #标签/@引用 保留可读前缀，任务关系标记不输出——与编辑器内选中复制的
    /// `visiblePlainText` 同源，复制到其他 App 不会带存储格式。
    var visibleCopyText: String {
        MarkdownTextView.visiblePlainText(from: RichContentSerializer.nodes(
            richJSON: richContentJSON,
            fallbackPlainText: content
        ))
    }
}

/// 复制整条想法到系统剪贴板并给出「已复制」反馈。
/// 想法列表长按菜单、主题详情成员卡长按菜单、卡片「…」更多操作共用，避免口径漂移。
@MainActor
func copyThoughtToPasteboard(_ thought: Thought) {
    #if canImport(UIKit)
    UIPasteboard.general.string = thought.visibleCopyText
    #else
    NSPasteboard.general.clearContents()
    NSPasteboard.general.setString(thought.visibleCopyText, forType: .string)
    #endif
    HapticManager.light()
    HoloToastCenter.shared.show(String(localized: "已复制"), type: .success)
}

// MARK: - ThoughtTag 扩展

extension ThoughtTag: Identifiable {}

extension ThoughtTag {
    /// 标签颜色
    var tagColor: Color {
        guard let colorHex = color else { return .holoPrimary }
        return Color(hex: colorHex)
    }
}

// MARK: - UUID Identifiable 扩展

extension UUID: @retroactive Identifiable {
    public var id: UUID { self }
}
