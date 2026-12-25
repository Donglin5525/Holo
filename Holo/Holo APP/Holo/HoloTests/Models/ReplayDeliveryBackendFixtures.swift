//
//  ReplayDeliveryBackendFixtures.swift
//  HoloTests
//
//  本文件由 scripts/export-replay-delivery-responses.mjs 生成，勿手改。
//
//  内容是后端真实装配（预算包装层 + 供应商适配器 + 额度台账，上游为桩）对云端任务
//  领取 / 回执生命周期产出的响应，按发生顺序排列。真源：
//  HoloBackend/tests/fixtures/exportReplayDeliveryResponses.mjs。后端侧另有防漂移测试。
//  响应体结构体复用 AppleDeviceLinkBackendResponse（同为「状态码 + 响应体原文」）。
//

enum ReplayDeliveryBackendFixtures {
    static let steps: [AppleDeviceLinkBackendResponse] = [
        // 发起：未上传快照前是 uploading
        AppleDeviceLinkBackendResponse(name: #"replay_start"#, status: 200, body: #"{"taskId":"8f7b39ed-b32c-461b-8b0a-cfdabff1930e","status":"uploading","expiresAt":1798307209809}"#),
        // 上传快照后进入队列
        AppleDeviceLinkBackendResponse(name: #"replay_snapshot_uploaded"#, status: 200, body: #"{"ok":true,"status":"queued"}"#),
        // 生成完成、尚未回执：结果可领取
        AppleDeviceLinkBackendResponse(name: #"replay_completed_with_result"#, status: 200, body: #"{"status":"completed","stage":"finalize_report","stageRevision":8,"stageUpdatedAt":1797702409815,"stageTrace":[{"id":"read_memory","status":"done","startedAt":1797702409812,"finishedAt":1797702409812,"detail":"已加载周期素材"},{"id":"deep_analysis","status":"done","startedAt":1797702409813,"finishedAt":1797702409814,"detail":null},{"id":"verify_facts","status":"done","startedAt":1797702409814,"finishedAt":1797702409815,"detail":"回放内容与格式校验通过"},{"id":"finalize_report","status":"done","startedAt":1797702409815,"finishedAt":1797702409815,"detail":null}],"result":{"kind":"period_replay","output":"{\"title\":\"平稳的一周\",\"summary\":\"这一周节奏平稳，记账和打卡都保持得不错。\",\"cards\":[{\"id\":\"c1\",\"type\":\"overview\",\"title\":\"概览\",\"body\":\"本周整体平稳。\",\"evidence\":[]}],\"suggestedQuestions\":[]}","completedAt":"2026-12-19T17:46:49.815Z","engine":"cloud-m2a-replay"}}"#),
        // 回执：服务端销毁结果副本
        AppleDeviceLinkBackendResponse(name: #"replay_ack"#, status: 200, body: #"{"ok":true}"#),
        // 重复回执幂等
        AppleDeviceLinkBackendResponse(name: #"replay_ack_repeated"#, status: 200, body: #"{"ok":true}"#),
        // 回执后再领取：仍是 completed，但不再带 result
        AppleDeviceLinkBackendResponse(name: #"replay_completed_after_ack"#, status: 200, body: #"{"status":"completed","stage":"finalize_report","stageRevision":8,"stageUpdatedAt":1797702409815,"stageTrace":[{"id":"read_memory","status":"done","startedAt":1797702409812,"finishedAt":1797702409812,"detail":"已加载周期素材"},{"id":"deep_analysis","status":"done","startedAt":1797702409813,"finishedAt":1797702409814,"detail":null},{"id":"verify_facts","status":"done","startedAt":1797702409814,"finishedAt":1797702409815,"detail":"回放内容与格式校验通过"},{"id":"finalize_report","status":"done","startedAt":1797702409815,"finishedAt":1797702409815,"detail":null}]}"#),
        // 上游确定性错误：只调一次、不重试
        AppleDeviceLinkBackendResponse(name: #"replay_failed_upstream_400"#, status: 200, body: #"{"status":"failed","stage":"failed","stageRevision":4,"stageUpdatedAt":1797702409829,"stageTrace":[{"id":"read_memory","status":"done","startedAt":1797702409828,"finishedAt":1797702409828,"detail":"已加载周期素材"},{"id":"deep_analysis","status":"failed","startedAt":1797702409828,"finishedAt":1797702409829,"detail":null}],"failureReason":"云端回放生成失败：MODEL_UNAVAILABLE"}"#),
        // 会员额度不足：不外发到模型
        AppleDeviceLinkBackendResponse(name: #"replay_failed_quota_exceeded"#, status: 200, body: #"{"status":"failed","failureReason":"云端回放生成失败：本周洞察额度已用完（QUOTA_EXCEEDED）"}"#),
        // 显式取消
        AppleDeviceLinkBackendResponse(name: #"replay_cancel"#, status: 200, body: #"{"ok":true}"#),
        // 取消后再领取：404
        AppleDeviceLinkBackendResponse(name: #"replay_get_after_cancel"#, status: 404, body: #"{"error":{"code":"NOT_FOUND","message":"内容不存在或已结束"}}"#),
        // 回放摘要信封：kind=replay_digest
        AppleDeviceLinkBackendResponse(name: #"digest_completed_with_result"#, status: 200, body: #"{"status":"completed","result":{"kind":"replay_digest","output":"{\"cumulativeDigest\":\"8月吃了5次麦当劳\",\"coveredRangeStart\":\"2026-08-01\",\"coveredRangeEnd\":\"2026-08-31\",\"keyPatterns\":[],\"trackedGoals\":[]}","completedAt":"2026-12-19T17:46:49.875Z","engine":"cloud-digest"}}"#),
        // 摘要任务不受会员回放额度台账约束
        AppleDeviceLinkBackendResponse(name: #"digest_completed_despite_quota_ledger_denied"#, status: 200, body: #"{"status":"completed","result":{"kind":"replay_digest","output":"{\"cumulativeDigest\":\"8月吃了5次麦当劳\",\"coveredRangeStart\":\"2026-08-01\",\"coveredRangeEnd\":\"2026-08-31\",\"keyPatterns\":[],\"trackedGoals\":[]}","completedAt":"2026-12-19T17:46:49.897Z","engine":"cloud-digest"}}"#),
        // 回放摘要撞上后台成本预算墙
        AppleDeviceLinkBackendResponse(name: #"digest_failed_background_budget"#, status: 200, body: #"{"status":"failed","failureReason":"云端摘要归纳失败：BACKGROUND_BUDGET_EXCEEDED"}"#),
    ]

    static func step(_ name: String) -> AppleDeviceLinkBackendResponse {
        guard let found = steps.first(where: { $0.name == name }) else { fatalError("领取生命周期夹具缺失：\(name)") }
        return found
    }
}
