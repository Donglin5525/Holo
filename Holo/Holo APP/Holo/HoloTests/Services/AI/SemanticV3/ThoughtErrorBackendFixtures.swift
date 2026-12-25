//
//  ThoughtErrorBackendFixtures.swift
//  HoloTests
//
//  本文件由 scripts/export-thought-error-responses.mjs 生成，勿手改。
//
//  内容是后端真实函数对想法后台入口产出的错误响应（状态码 + 响应体原文）。
//  真源：HoloBackend/tests/fixtures/exportThoughtErrorResponses.mjs；
//  每条的产出方式见 producedBy 注释。后端侧另有防漂移测试比对同一份数据。
//  响应体结构体复用 AppleDeviceLinkBackendResponse（同为「状态码 + 响应体原文」）。
//

enum ThoughtErrorBackendFixtures {
    /// 每条夹具：响应 + 期望的客户端识别结果 + 恢复时间的毫秒时间戳（用于校验两种 ISO 写法的解析）
    struct Item {
        let response: AppleDeviceLinkBackendResponse
        let expect: String
        let resetAtEpochMs: Int64?
    }

    static let items: [Item] = [
        Item(response: AppleDeviceLinkBackendResponse(name: #"invalid_request_title_too_long"#, status: 400, body: #"{"error":{"code":"INVALID_REQUEST","message":"请求参数无效"}}"#), expect: #"httpError|400"#, resetAtEpochMs: nil),
        Item(response: AppleDeviceLinkBackendResponse(name: #"rate_limited_invalid_request_burst"#, status: 429, body: #"{"error":{"code":"RATE_LIMITED","message":"今天的 AI 使用次数已达上限，稍后再试","reason":"invalid_request_limit","resetAt":"2026-12-19T09:07:00.000Z"}}"#), expect: #"thoughtRateLimited|RATE_LIMITED|invalid_request_limit|nil"#, resetAtEpochMs: 1797671220000),
        Item(response: AppleDeviceLinkBackendResponse(name: #"rate_limited_minute_window"#, status: 429, body: #"{"error":{"code":"RATE_LIMITED","message":"今天的 AI 使用次数已达上限，稍后再试","reason":"minute_limit","resetAt":"2026-12-19T09:07:00.000Z"}}"#), expect: #"thoughtRateLimited|RATE_LIMITED|minute_limit|nil"#, resetAtEpochMs: 1797671220000),
        Item(response: AppleDeviceLinkBackendResponse(name: #"input_too_large"#, status: 413, body: #"{"error":{"code":"INPUT_TOO_LARGE","message":"这条内容过长，暂时无法自动整理"}}"#), expect: #"httpError|413"#, resetAtEpochMs: nil),
        Item(response: AppleDeviceLinkBackendResponse(name: #"budget_subject_day"#, status: 429, body: #"{"error":{"code":"BUDGET_EXCEEDED","message":"今天的自动整理额度已用完，明天会自动恢复","resetAt":"2026-12-20T00:00:00+08:00","dailyBudgetCNY":0,"scope":"subject_day"}}"#), expect: #"thoughtRateLimited|BUDGET_EXCEEDED|nil|subject_day"#, resetAtEpochMs: 1797696000000),
        Item(response: AppleDeviceLinkBackendResponse(name: #"pause_semantic_relate"#, status: 429, body: #"{"error":{"code":"BACKGROUND_RETRY_DEFERRED","message":"这批内容暂时无法整理，已暂停重复尝试","scope":"semantic_relate","resetAt":"2026-12-19T09:21:30.000Z"}}"#), expect: #"thoughtRateLimited|BACKGROUND_RETRY_DEFERRED|nil|semantic_relate"#, resetAtEpochMs: 1797672090000),
        Item(response: AppleDeviceLinkBackendResponse(name: #"pause_category_brief"#, status: 429, body: #"{"error":{"code":"BACKGROUND_RETRY_DEFERRED","message":"这批内容暂时无法整理，已暂停重复尝试","scope":"category_brief","resetAt":"2026-12-19T09:21:30.000Z"}}"#), expect: #"thoughtRateLimited|BACKGROUND_RETRY_DEFERRED|nil|category_brief"#, resetAtEpochMs: 1797672090000),
        Item(response: AppleDeviceLinkBackendResponse(name: #"budget_background_day"#, status: 429, body: #"{"error":{"code":"BACKGROUND_BUDGET_EXCEEDED","message":"后台整理额度已用完，将在额度恢复后继续，不影响已有记录和主动聊天","resetAt":"2026-12-20T16:00:00.000Z","scope":"subject_day"}}"#), expect: #"thoughtRateLimited|BACKGROUND_BUDGET_EXCEEDED|nil|subject_day"#, resetAtEpochMs: 1797782400000),
        Item(response: AppleDeviceLinkBackendResponse(name: #"budget_background_month"#, status: 429, body: #"{"error":{"code":"BACKGROUND_BUDGET_EXCEEDED","message":"后台整理额度已用完，将在额度恢复后继续，不影响已有记录和主动聊天","resetAt":"2027-01-01T00:00:00+08:00","scope":"subject_month"}}"#), expect: #"thoughtRateLimited|BACKGROUND_BUDGET_EXCEEDED|nil|subject_month"#, resetAtEpochMs: 1798732800000),
        Item(response: AppleDeviceLinkBackendResponse(name: #"evidence_cooldown"#, status: 429, body: #"{"error":{"code":"BACKGROUND_RETRY_DEFERRED","message":"这批内容暂时无法整理，已暂停重复尝试","resetAt":"2026-12-20T09:22:45.924Z"}}"#), expect: #"thoughtRateLimited|BACKGROUND_RETRY_DEFERRED|nil|nil"#, resetAtEpochMs: 1797758565924),
        Item(response: AppleDeviceLinkBackendResponse(name: #"operation_in_progress"#, status: 409, body: #"{"error":{"code":"OPERATION_IN_PROGRESS","message":"这条想法正在整理中，请稍候"}}"#), expect: #"httpError|409"#, resetAtEpochMs: nil),
        Item(response: AppleDeviceLinkBackendResponse(name: #"model_output_invalid"#, status: 502, body: #"{"error":{"code":"MODEL_OUTPUT_INVALID","message":"整理结果异常，稍后会自动重试"}}"#), expect: #"backendError|502|MODEL_OUTPUT_INVALID"#, resetAtEpochMs: nil),
        Item(response: AppleDeviceLinkBackendResponse(name: #"semantic_disabled"#, status: 503, body: #"{"error":{"code":"THOUGHT_SEMANTIC_DISABLED","message":"想法整理暂未开放，笔记不受影响"}}"#), expect: #"backendError|503|THOUGHT_SEMANTIC_DISABLED"#, resetAtEpochMs: nil),
        Item(response: AppleDeviceLinkBackendResponse(name: #"client_update_required"#, status: 426, body: #"{"error":{"code":"BACKGROUND_CLIENT_UPDATE_REQUIRED","message":"请更新 App 以继续后台整理，已有记录不受影响"}}"#), expect: #"httpError|426"#, resetAtEpochMs: nil),
        Item(response: AppleDeviceLinkBackendResponse(name: #"legacy_rate_limited"#, status: 429, body: #"{"error":{"code":"RATE_LIMITED","message":"今天的 AI 使用次数已达上限，稍后再试"}}"#), expect: #"thoughtRateLimited|RATE_LIMITED|nil|nil"#, resetAtEpochMs: nil),
    ]
}
