import Foundation

nonisolated enum ThoughtSemanticRetryPolicy {
    static func code(_ error: Error) -> String {
        if case APIError.thoughtRateLimited(let code, _, _, _, _) = error { return code }
        if case APIError.backendError(_, let code, _, _) = error { return code ?? "NETWORK_UNAVAILABLE" }
        if case APIError.rateLimited = error { return "RATE_LIMITED" }
        if error is ThoughtTopicVerifierError || error is ThoughtSemanticExecutorError { return "INVALID_AI_RESULT" }
        if case APIError.decodingError = error { return "INVALID_AI_RESULT" }
        return "NETWORK_UNAVAILABLE"
    }

    static func userMessage(for code: String) -> String {
        switch code {
        case "PRIVACY_ROUTE_UNVERIFIED": return "AI 整理服务尚未开放，笔记已保留，服务可用后继续。"
        case "BUDGET_EXCEEDED", "BACKGROUND_BUDGET_EXCEEDED": return "本月 AI 积分已用完，笔记都在，下月 1 日重置后自动继续。"
        case "DAILY_RATE_LIMITED": return "当前 AI 整理请求较多，恢复后自动继续。"
        case "RATE_LIMITED": return "整理请求稍密，稍候自动继续。"
        case "INVALID_AI_RESULT", "MODEL_OUTPUT_INVALID": return "AI 返回结果未通过核对，未更改主题，可重试。"
        case "CONTENT_DEFERRED": return "部分笔记暂未通过 AI 处理审核，原文已保留。"
        default: return "网络或服务暂不可用，稍后自动继续，笔记都在。"
        }
    }
    /// 面向用户的等待说明（B3）：等待类 429 直接用后端按作用范围给出的文案——
    /// 日预算是「今天用完明天恢复」，不是「本月 AI 积分已用完」；其余错误沿用按码取文案。
    static func message(for error: Error) -> String {
        if case APIError.thoughtRateLimited(_, let reason, let scope, _, let message) = error {
            // 分钟限频下一分钟就恢复；后端对它用的是「今天的 AI 使用次数已达上限」这句通用文案，
            // 与事实不符（2026-12-19 从后端真实响应夹具发现）——这两类不采信后端文案。
            // 文案本身已交 AI1 在 errors.js 按原因区分。
            if reason == "minute_limit" || reason == "invalid_request_limit" { return "整理请求稍密，稍候自动继续。" }
            if let message, !message.isEmpty { return message }
            switch scope {
            case "subject_day", "global_day": return "今天的自动整理额度已用完，明天会自动恢复。"
            case "subject_month", "global_month": return "本月 AI 积分已用完，笔记都在，下月 1 日重置后自动继续。"
            default: break
            }
            if reason == "minute_limit" || reason == "invalid_request_limit" { return "整理请求稍密，稍候自动继续。" }
        }
        return userMessage(for: code(error))
    }
    static func isTerminal(_ error: Error) -> Bool {
        if error is ThoughtTopicVerifierError { return true }
        if error is ThoughtSemanticExecutorError { return true }
        if case APIError.backendError(let status, _, _, _) = error { return (400...428).contains(status) && status != 409 }
        if case APIError.httpError(let status, _) = error { return (400...428).contains(status) && status != 409 }
        if case APIError.decodingError = error { return true }
        return false
    }
    /// 关联与简报的无效输出已按证据冷却一天，其他用途沿用各自的重试节奏。
    static func relateDelay(_ error: Error, attempt: Int) -> TimeInterval {
        if case APIError.backendError(502, let code, _, _) = error,
           code == "MODEL_OUTPUT_INVALID" || code == "EMPTY_MODEL_RESPONSE" { return 24 * 3600 }
        return delay(error, attempt: attempt)
    }

    static func delay(_ error: Error, attempt: Int) -> TimeInterval {
        if case APIError.thoughtRateLimited(let code, let reason, let scope, let resetAt, _) = error {
            return waitLimitDelay(code: code, reason: reason, scope: scope, resetAt: resetAt, attempt: attempt)
        }
        if case APIError.rateLimited = error { return 60 }
        if case APIError.backendError(let status, let code, _, _) = error {
            // 模型格式错误不需要等外部额度恢复，避免指数退避把单条笔记挂起很久。
            // C1（2026-11-12 降本四修）：连续第 3 次起退避拉到 15 分钟，防模型抽风日
            // 同一坏输出被 60 秒节奏反复付费；配合执行器 attempt≥5 终态封顶。
            if code == "MODEL_OUTPUT_INVALID" { return attempt >= 3 ? 900 : 60 }
            // 预算墙（当日后台/整理额度用尽）整池等次日重置：精确匹配此前漏了带
            // 前缀的 BACKGROUND_BUDGET_EXCEEDED，落到 429→60s 分支，叠加积压队列
            // 变成每 4 秒空打一次、一天 246 次的风暴（2026-11-01 实锤）。两个
            // BUDGET 码的后台池都按东八区切天，等待对齐东八区次日零点。
            if code == "BUDGET_EXCEEDED" || code == "BACKGROUND_BUDGET_EXCEEDED" || code == "DAILY_RATE_LIMITED" {
                return secondsUntilNextDay(offsetFromGMT: code == "DAILY_RATE_LIMITED" ? 0 : 8 * 3_600, now: Date())
            }
            if status == 429 { return 60 }
            if status == 503 { return 900 }
        }
        return min(60 * pow(2, Double(min(attempt, 6))), 3_600)
    }

    /// 等待类 429 的退避时长（B3）：优先用服务端 resetAt；缺失、解析不出、已过去（设备时钟偏差）
    /// 或明显不合理时按已知桶回退——分钟限频 60 秒、日预算到东八区次日、月预算到下月 1 日；
    /// 同一证据冷却没有时间或未知限频则有限退避。任何情况下都不会是 0，不会立即空转。
    static func waitLimitDelay(code: String?, reason: String?, scope: String?, resetAt: Date?, attempt: Int, now: Date = Date()) -> TimeInterval {
        if let resetAt {
            let delta = resetAt.timeIntervalSince(now)
            if delta > 0, delta <= 32 * 24 * 3600 { return delta }
        }
        if reason == "daily_limit" { return secondsUntilNextDay(offsetFromGMT: 0, now: now) }
        switch scope {
        case "subject_day", "global_day": return secondsUntilNextDay(offsetFromGMT: 8 * 3_600, now: now)
        case "subject_month", "global_month": return secondsUntilNextMonth(now: now)
        default: break
        }
        if reason == "minute_limit" || reason == "invalid_request_limit" { return 60 }
        // 同一证据冷却缺时间：按一小时计（冷却来源是模型输出无效 24 小时或上游故障 1 小时）
        if code == "BACKGROUND_RETRY_DEFERRED" { return 3_600 }
        // 未知限频：首次 60 秒，之后翻倍，上限 1 小时
        return min(3_600, 60 * pow(2, Double(min(max(attempt - 1, 0), 6))))
    }

    /// 到东八区下一个自然日零点的秒数
    static func secondsUntilNextDay(offsetFromGMT: Int, now: Date) -> TimeInterval {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(secondsFromGMT: offsetFromGMT)!
        return calendar.startOfDay(for: now).addingTimeInterval(86_400).timeIntervalSince(now)
    }

    /// 到东八区下月 1 日零点的秒数
    static func secondsUntilNextMonth(now: Date) -> TimeInterval {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(secondsFromGMT: 8 * 3_600)!
        let components = calendar.dateComponents([.year, .month], from: now)
        guard let nextMonth = calendar.date(from: DateComponents(year: components.year, month: (components.month ?? 1) + 1, day: 1)) else {
            return 3_600
        }
        return nextMonth.timeIntervalSince(now)
    }
}
