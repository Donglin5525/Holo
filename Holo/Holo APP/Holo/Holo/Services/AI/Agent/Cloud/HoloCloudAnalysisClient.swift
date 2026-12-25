//
//  HoloCloudAnalysisClient.swift
//  Holo
//
//  云端异步分析（二期 M2b）——服务端任务接口的设备侧客户端。
//  start → 上传快照 → （云端执行）→ 轮询状态/领取结果 / 取消销毁。
//  结果允许重复领取，签收后服务端才销毁副本。
//

import Foundation
import os.log

/// 回执只传处置结果。兼容旧服务端，尚无写盘证据时不发送结论。
enum CloudResultOutcome: String, Sendable {
    case persisted, discarded, unknown
}

/// 云端任务生命周期接口（深度分析/追问/目标复盘/周期回放共用）。
/// HoloCloudAnalysisService 只依赖这五个动作，测试注入假实现覆盖轮询、签收与取消分支。
protocol HoloCloudAnalysisTaskAPI: AnyObject {
    func start(question: String, taskType: String) async throws -> HoloCloudAnalysisClient.StartResponse
    func start(
        question: String,
        taskType: String,
        scenarioId: String?,
        parentReportBrief: String?,
        hasGoalScope: Bool
    ) async throws -> HoloCloudAnalysisClient.StartResponse
    func uploadSnapshot(taskId: String, snapshotJSON: Data) async throws
    func fetchStatus(taskId: String) async throws -> HoloCloudAnalysisClient.StatusResponse
    func ackResult(taskId: String, outcome: CloudResultOutcome) async throws
    func cancel(taskId: String) async throws
}

extension HoloCloudAnalysisTaskAPI {
    func start(
        question: String,
        taskType: String,
        scenarioId: String?,
        parentReportBrief: String?,
        hasGoalScope: Bool
    ) async throws -> HoloCloudAnalysisClient.StartResponse {
        try await start(question: question, taskType: taskType)
    }
}

extension HoloCloudAnalysisClient: HoloCloudAnalysisTaskAPI {}

@MainActor
final class HoloCloudAnalysisClient {

    struct StartResponse: Decodable {
        /// 2026-12-18 智能定域结果（真源：HoloBackend/src/app.js POST /v1/ai/agent/cloud/start）
        struct DomainScope: Decodable, Equatable, Sendable {
            let mode: String
            let domains: [String]
            let includeCrossDomain: Bool
            let source: String
            let reason: String?
        }

        let taskId: String
        let status: String
        let expiresAt: Double
        var domainScope: DomainScope? = nil
    }

    struct StatusResponse: Decodable {
        struct StageTraceItem: Decodable, Equatable, Sendable {
            let id: String
            let status: String
            let startedAt: Double?
            let finishedAt: Double?
            let detail: String?
        }

        let status: String
        /// context_plan 阶段流（2026-09-09 方案 §5.3.6）：轮询兜底与 SSE 同一快照词表
        let stage: String?
        let stageRevision: Int?
        let stageUpdatedAt: Double?
        /// Agent 步骤外显轨迹（2026-12-12）：后端真实步骤起止时间与非敏感计数摘要；旧后端缺失解码为 nil
        var stageTrace: [StageTraceItem]? = nil
        let result: CloudResult?
        let failureReason: String?

        struct CloudResult: Decodable {
            let title: String?
            let claims: [CloudClaim]?
            let reasoning: String?
            let evidence: [CloudEvidence]?
            let completedAt: String?
            /// v17：final_claims 时的自然摘要（温暖陪伴 P0 契约止损——云端早已生成，
            /// 此前协议未解码导致设备端只能分号拼接）。旧结果缺失解码为 nil。
            /// 注：须为 var+默认值——let+默认值不参与 Codable 合成，会恒为 nil。
            var narrativeSummary: String? = nil
            /// v21：跨维度核心发现（卡片首屏主展示位）；旧结果缺失解码为 nil。
            var keyInsight: String? = nil
            /// P0 交付核验（2026-09-19）：与工具 Ledger 对账后产生的降级/剥离
            /// 警告（METRIC_MISMATCH/NARRATIVE_INCONSISTENT 等）；旧结果缺失解码为 nil。
            var warnings: [String]? = nil
            /// 快照截止时间（诚实边界展示）；旧结果缺失解码为 nil。
            var snapshotCutoffAt: String? = nil
            /// S03 快照覆盖完整性回显（2026-10-04 体检）：按数据集的总量/提供量/
            /// 截断标记；旧结果缺失解码为 nil。
            var snapshotCoverage: [String: DatasetCoverage]? = nil

            struct DatasetCoverage: Decodable {
                var totalRows: Int? = nil
                var providedRows: Int? = nil
                var truncated: Bool? = nil
                var coveredFrom: String? = nil
            }

            /// 冻结任务的主时间范围回显（Unix 秒，客户端发起时冻结）；旧结果缺失解码为 nil。
            var taskRange: CloudTaskRange? = nil

            struct CloudTaskRange: Decodable {
                let label: String
                let start: Double
                let end: Double
            }

            /// v27 报告结构（章节/节导语/图表表态/结论条目/口径注）；旧结果缺失解码为 nil。
            var reportStructure: CloudReportStructure? = nil
            /// 2026-11-20 报告改版：程序算好的数据组件（进度/热力条/对比…），逐项容错解码；旧结果为 nil。
            var reportComponents: HoloReportComponentList? = nil

            /// 目标闭环（§6.4）：后端白名单校验后原样回显的目标范围（线上为 ISO8601 字符串，
            /// HoloAgentGoalScope 自带解码）；非目标任务 / 旧结果为 nil。
            var goalScope: HoloAgentGoalScope? = nil
            /// 目标闭环（§6.5）：服务端白名单消毒后的修正草案线上形态（日期为 ISO8601 字符串，
            /// 由 HoloCloudAnalysisService 映射成 GoalAdjustmentDraftV2）；缺失为 nil。
            var goalAdjustmentDraft: CloudGoalAdjustmentDraft? = nil

            struct CloudGoalAdjustmentDraft: Decodable {
                var schemaVersion: Int? = nil
                let draftID: String
                let goalID: String
                let baseRevisionID: String
                var sourceDigest: String? = nil
                var createdAt: String? = nil
                var expiresAt: String? = nil
                var expectedObservation: String? = nil
                var operations: [Operation]? = nil

                struct Operation: Decodable {
                    let id: String
                    let kind: String
                    var targetEntityID: String? = nil
                    var targetBindingID: String? = nil
                    var draftRef: String? = nil
                    var role: String? = nil
                    var taskSpec: TaskSpec? = nil
                    var habitSpec: GoalAdjustmentHabitSpecV2? = nil
                    var budgetRule: BudgetRule? = nil
                    var fundSchedule: [FundInstallment]? = nil
                    var review: Review? = nil
                    var criteriaChange: CriteriaChange? = nil
                    var currentSummary: String? = nil
                    var proposedSummary: String? = nil
                    var reason: String? = nil
                    var appliesFrom: String? = nil
                    var appliesThrough: String? = nil
                    var affectedObjectTitle: String? = nil
                }
                struct TaskSpec: Decodable {
                    let title: String
                    var dueDate: String? = nil
                    var plannedStart: String? = nil
                    var plannedEnd: String? = nil
                    var priority: Int? = nil
                    var note: String? = nil
                }
                struct BudgetRule: Decodable {
                    var bindingID: String? = nil
                    let accountID: String
                    var categoryID: String? = nil
                    let amount: Double
                    let period: String
                    var startDate: String? = nil
                    var reuseExistingBudgetID: String? = nil
                }
                struct FundInstallment: Decodable {
                    let dueDate: String
                    let amount: Double
                    var note: String? = nil
                }
                struct Review: Decodable {
                    var cadenceDays: Int? = nil
                    var nextReviewAt: String? = nil
                    var observationWindowDays: Int? = nil
                    var verificationFocus: [String]? = nil
                }
                struct CriteriaChange: Decodable {
                    var newSuccessCriteria: String? = nil
                    var newTargetValue: Double? = nil
                    var newDeadline: String? = nil
                    var reason: String? = nil
                }
            }

            /// 周期回放任务（kind == "period_replay"）：模型生成的回放 JSON 原文
            let kind: String?
            let output: String?

            struct CloudReportStructure: Decodable {
                struct Section: Decodable {
                    let no: String?
                    let title: String?
                    let kicker: String?
                    let paragraphClaimIDs: [String]?
                    let chartHint: ChartHint?
                    let notice: Notice?
                    struct ChartHint: Decodable {
                        let kind: String?
                        let dataset: String?
                        let caption: String?
                    }
                    struct Notice: Decodable {
                        let bodyClaimID: String?
                        let window: String?
                    }
                }
                let sections: [Section]?
                let conclusionItems: [ConclusionItem]?
                let disclosureNotes: [String]?
                struct ConclusionItem: Decodable {
                    let claimID: String?
                    let sub: String?
                }
            }

            struct CloudClaim: Decodable {
                var id: String? = nil
                let summary: String?
                let displayText: String?
                let evidenceIDs: [String]?
                /// claim 产物类型（observation/change/pattern/correlation/suggestion）；
                /// 云端 Validator 已规范化，旧结果缺失解码为 nil
                var type: String? = nil
                var confidence: Double? = nil
                /// v21：这条数据在该用户生活里意味着什么的低置信解读；旧结果缺失解码为 nil
                var interpretation: String? = nil
                /// v23：这条发现的点破式标题（云端资产管家式提炼，作为章节主题）；
                /// 后端已做数字对账（编数标题被清空）；旧结果缺失解码为 nil 走短句回退
                var claimTitle: String? = nil
                /// P0 交付核验后的结构化指标断言——值已与本次工具 Ledger 对账，
                /// 可直接作为数字真相消费（不再只把 displayText 当数字）；旧结果缺失解码为 nil。
                var metricAssertions: [CloudMetricAssertion]? = nil

                struct CloudMetricAssertion: Decodable {
                    let metricKey: String
                    var value: Double? = nil
                    var baselineValue: Double? = nil
                    var unit: String? = nil
                    var comparison: String? = nil
                    var evidenceIDs: [String]? = nil
                }
            }

            /// 云端回传的证据原料：metric = 聚合统计口径；rows = 行明细样本
            /// （人话摘录，含备注原文）。设备端据此渲染「依据」区块。
            struct CloudEvidence: Decodable {
                let kind: String?
                let metricKey: String?
                let dataset: String?
                let group: String?
                let value: Double?
                let unit: String?
                let formula: String?
                let sourceCount: Int?
                let count: Int?
                let excerpts: [String]?
            }
        }
    }

    enum CloudAnalysisError: LocalizedError {
        case serviceDisabled
        case uploadRejected(String)

        var errorDescription: String? {
            switch self {
            case .serviceDisabled: return "云端分析暂未开放"
            case .uploadRejected(let reason): return "快照上传被拒绝：\(reason)"
            }
        }
    }

    private let logger = Logger(subsystem: "com.holo.app", category: "CloudAnalysis")
    private let baseURL: String
    private let apiClient: APIClient
    private let deviceIdProvider: () -> String
    private let urlSession: URLSession

    init(
        baseURL: String = HoloBackendEnvironment.baseURL,
        apiClient: APIClient = .shared,
        deviceIdProvider: @escaping () -> String = { HoloBackendDeviceIdentity.shared.deviceId },
        urlSession: URLSession = .shared
    ) {
        self.baseURL = baseURL
        self.apiClient = apiClient
        self.deviceIdProvider = deviceIdProvider
        self.urlSession = urlSession
    }

    private var headers: [String: String] {
        [
            "X-Holo-Device-Id": deviceIdProvider(),
            "Content-Type": "application/json",
        ]
    }

    func start(question: String, taskType: String = "deep_analysis") async throws -> StartResponse {
        try await start(
            question: question,
            taskType: taskType,
            scenarioId: nil,
            parentReportBrief: nil,
            hasGoalScope: false
        )
    }

    func start(
        question: String,
        taskType: String = "deep_analysis",
        scenarioId: String? = nil,
        parentReportBrief: String? = nil,
        hasGoalScope: Bool = false
    ) async throws -> StartResponse {
        let request = APIRequest(
            baseURL: baseURL,
            path: "/v1/ai/agent/cloud/start",
            method: .post,
            headers: ["X-Holo-Device-Id": deviceIdProvider()],
            body: StartBody(
                question: question,
                taskType: taskType,
                scenarioId: scenarioId,
                parentReportBrief: parentReportBrief.map { String($0.prefix(1000)) },
                hasGoalScope: hasGoalScope ? true : nil
            )
        )
        do {
            return try await apiClient.send(request)
        } catch let error as APIError {
            // 503 SERVICE_DISABLED：服务未启用（密钥未配置），与瞬时故障区分开
            if case .backendError(let statusCode, _, _, _) = error, statusCode == 503 {
                throw CloudAnalysisError.serviceDisabled
            }
            throw error
        }
    }

    /// 上传快照：raw JSON 直发（后端即收即加密落存，本地不落盘明文副本）
    func uploadSnapshot(taskId: String, snapshotJSON: Data) async throws {
        guard let url = URL(string: "\(baseURL)/v1/ai/agent/cloud/\(taskId)/snapshot") else {
            throw APIError.invalidURL
        }
        var request = URLRequest(url: url)
        request.httpMethod = "PUT"
        request.timeoutInterval = 60
        request.httpBody = snapshotJSON
        for (key, value) in headers { request.setValue(value, forHTTPHeaderField: key) }
        request.setValue(APIRequest.quotaModeCreditsValue, forHTTPHeaderField: APIRequest.quotaModeHeader)
        // S01：直连上传也带设备会话（与 APIClient 主链路同一注入规则）
        await HoloDeviceSessionManager.shared.attachAuthorization(to: &request)
        let (data, response) = try await urlSession.data(for: request)
        guard let http = response as? HTTPURLResponse else { throw APIError.serverError("无效响应") }
        guard (200..<300).contains(http.statusCode) else {
            throw CloudAnalysisError.uploadRejected("HTTP \(http.statusCode)")
        }
        _ = data
    }

    func fetchStatus(taskId: String) async throws -> StatusResponse {
        let request = APIRequest(
            baseURL: baseURL,
            path: "/v1/ai/agent/cloud/\(taskId)",
            method: .get,
            headers: ["X-Holo-Device-Id": deviceIdProvider()],
            body: Optional<EmptyBody>.none
        )
        return try await apiClient.send(request)
    }

    /// 结果领取确认（R1）：结果已处置后回执，服务端销毁密文副本
    func ackResult(taskId: String, outcome: CloudResultOutcome) async throws {
        struct AckResponse: Decodable { let ok: Bool }
        var headers = ["X-Holo-Device-Id": deviceIdProvider()]
        if outcome != .unknown { headers["X-Holo-Result-Outcome"] = outcome.rawValue }
        let request = APIRequest(
            baseURL: baseURL,
            path: "/v1/ai/agent/cloud/\(taskId)/ack",
            method: .post,
            headers: headers,
            body: AckBody()
        )
        let _: AckResponse = try await apiClient.send(request)
    }

    func cancel(taskId: String) async throws {
        struct CancelResponse: Decodable { let ok: Bool }
        let request = APIRequest(
            baseURL: baseURL,
            path: "/v1/ai/agent/cloud/\(taskId)",
            method: .delete,
            headers: ["X-Holo-Device-Id": deviceIdProvider()],
            body: Optional<EmptyBody>.none
        )
        let _: CancelResponse = try await apiClient.send(request)
    }

    /// 设备推送令牌上报（「分析完成」通知用）：token = APNs 64 位十六进制
    func registerDeviceToken(_ token: String) async throws {
        struct AckResponse: Decodable { let ok: Bool }
        let request = APIRequest(
            baseURL: baseURL,
            path: "/v1/ai/agent/cloud/device-token",
            method: .post,
            headers: ["X-Holo-Device-Id": deviceIdProvider()],
            body: TokenBody(token: token)
        )
        let _: AckResponse = try await apiClient.send(request)
    }

    private struct StartBody: Encodable {
        let question: String
        let taskType: String
        let scenarioId: String?
        let parentReportBrief: String?
        let hasGoalScope: Bool?
    }

    private struct TokenBody: Encodable {
        let token: String
    }

    private struct AckBody: Encodable {}

    /// GET/DELETE 无请求体的占位（APIRequest.body 无默认值）
    private struct EmptyBody: Encodable {}
}
