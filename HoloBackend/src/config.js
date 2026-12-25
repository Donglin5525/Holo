// 分层升级（2026-12-23 三方盲测拍板）：当基础通道为 qwen/qwen3.7-flash 时，
// 仅以下 15 条「用户直面交互 / 高感知低频洞察」路由默认走 HOLO_EXPERIENCE_MODEL（qwen3.8-flash）；
// 其余 31 条高频后台与解析路由继续守住 qwen3.7-flash。
// 回滚：设 HOLO_EXPERIENCE_MODEL=qwen3.7-flash 重建容器即可一键回退，无需改代码。
export const EXPERIENCE_UPGRADE_PURPOSES = Object.freeze(new Set([
  "chat",
  "chat_agent",
  "analysis",
  "insight",
  "weekly_plan_generation",
  "health_insight_generation",
  "portrait_synthesis",
  "today_daily_brief",
  "personal_context_planning",
  "goal_workshop",
  "today_relief_plan",
  "matter_execution_plan",
  "task_starter",
  "thought_insight_v1",
  "discovery_insight_v2",
]));

export function resolveExperienceModel(env, explicitModel, resolvedProvider, fallbackModel) {
  if (typeof explicitModel === "string" && explicitModel.trim()) {
    return explicitModel.trim();
  }
  if (resolvedProvider === "qwen" && fallbackModel === "qwen3.7-flash") {
    const target = typeof env?.HOLO_EXPERIENCE_MODEL === "string" ? env.HOLO_EXPERIENCE_MODEL.trim() : "";
    return target || "qwen3.8-flash";
  }
  return fallbackModel;
}

const DEFAULT_CONFIG = {
  auth: {
    enforceAppAttest: process.env.HOLO_ENFORCE_APP_ATTEST === "true",
    // 设备会话强制（2026-10-04 体检 S01）：true 时设备路由必须携带与设备号同主体的
    // 设备会话 JWT（客户端持 Ed25519 私钥挑战签名换取）。默认 false——
    // 必须等携带会话的客户端版本完成铺量后才能打开，否则旧版本全体 401。
    enforceDeviceSession: process.env.HOLO_ENFORCE_DEVICE_SESSION === "true",
    deviceSessionTtlSeconds: Number(process.env.HOLO_DEVICE_SESSION_TTL_SECONDS ?? 86_400),
    deviceSessionChallengeTtlSeconds: Number(process.env.HOLO_DEVICE_SESSION_CHALLENGE_TTL_SECONDS ?? 300),
    appleClientIds: csv(
      process.env.HOLO_APPLE_CLIENT_IDS ?? "com.tangyuxuan.holo-app,com.tangyuxuan.holo-app.mac,com.holo.Holo",
    ),
    internalDiagnosticsAppleSubs: csv(process.env.HOLO_INTERNAL_DIAGNOSTICS_APPLE_SUBS ?? ""),
    sessionSecret: process.env.HOLO_SESSION_SECRET ?? "",
    sessionTtlSeconds: Number(process.env.HOLO_SESSION_TTL_SECONDS ?? 3600),
    sessionIssuer: process.env.HOLO_SESSION_ISSUER ?? "holo-ai-gateway",
    sessionAudience: process.env.HOLO_SESSION_AUDIENCE ?? "holo-ios",
    // Sign in with Apple 凭证撤销（App Store Guideline 5.1.1v）：账号删除时
    // 用 .p8 私钥签 client_secret，调 Apple /auth/revoke 撤销用户 identity token。
    appleRevoke: {
      teamId: process.env.APPLE_TEAM_ID ?? "6WZ5TXGPQY",
      keyId: process.env.APPLE_KEY_ID ?? "",
      clientId: process.env.APPLE_REVOKE_CLIENT_ID ?? "com.tangyuxuan.holo-app",
      privateKeyPem: process.env.APPLE_PRIVATE_KEY_PEM ?? "",
      // P02：refresh token 落库加密密钥（base64 32 字节或任意字符串派生）。
      // 未配置时 token 不入库，撤销退化为 REFRESH_TOKEN_UNAVAILABLE 引导路径。
      tokenEncryptionKey: process.env.HOLO_APPLE_TOKEN_ENCRYPTION_KEY ?? "",
    },
    // APNs 推送（云端分析完成通知）：密钥内容必须显式配置（APNS_KEY_CONTENT），
    // 不回落 APPLE_PRIVATE_KEY_PEM——那把 key 未必勾了 APNs，误用只会得到隐晦的 403。
    apns: {
      keyId: process.env.APNS_KEY_ID ?? "",
      teamId: process.env.APNS_TEAM_ID ?? process.env.APPLE_TEAM_ID ?? "6WZ5TXGPQY",
      bundleId: process.env.APNS_BUNDLE_ID ?? "com.tangyuxuan.holo-app",
      // PEM 文本，或 "base64:" 前缀的 base64 编码（.env 单行友好）
      keyContent: process.env.APNS_KEY_CONTENT ?? "",
    },
  },
  limits: {
    chatRequestsPerMinute: Number(process.env.HOLO_CHAT_REQUESTS_PER_MINUTE ?? 20),
    chatRequestsPerDay: Number(process.env.HOLO_CHAT_REQUESTS_PER_DAY ?? 50),
    asrRequestsPerMinute: Number(process.env.HOLO_ASR_REQUESTS_PER_MINUTE ?? 10),
    asrRequestsPerDay: Number(process.env.HOLO_ASR_REQUESTS_PER_DAY ?? 20),
    asrMaxBytes: Number(process.env.HOLO_ASR_MAX_BYTES ?? 10 * 1024 * 1024),
    // AI 内容举报（App Store Guideline 1.2）：按设备限流，防止刷举报。
    reportRequestsPerMinute: Number(process.env.HOLO_REPORT_REQUESTS_PER_MINUTE ?? 5),
    reportRequestsPerDay: Number(process.env.HOLO_REPORT_REQUESTS_PER_DAY ?? 20),
    // 用户反馈（设置页「反馈给开发者」）：比举报更严，反馈无需高频。
    feedbackRequestsPerMinute: Number(process.env.HOLO_FEEDBACK_REQUESTS_PER_MINUTE ?? 1),
    feedbackRequestsPerDay: Number(process.env.HOLO_FEEDBACK_REQUESTS_PER_DAY ?? 5),
    // 官网下载来源归因时间窗（小时）：同 IP 点过「下载」后在此窗口内首次联网的
    // 设备判为官网来源（模糊匹配，IP+时间窗口径见 webAnalytics.js）。
    webAttributionWindowHours: Number(process.env.HOLO_WEB_ATTRIBUTION_WINDOW_HOURS ?? 24),
    // 单张反馈图片解码后上限（App 端压缩承诺 ≤1MB，留余量），最多 3 张由路由校验。
    feedbackMaxImageBytes: Number(process.env.HOLO_FEEDBACK_MAX_IMAGE_BYTES ?? 1536 * 1024),
    // 截图识别记账 & 全能截图捕捉：单张图片上限与反馈对齐；
    // 商业额度由统一月度积分池把关，此处防刷限流放宽到 150/天避免误杀高频 Plus 用户。
    visionMaxImageBytes: Number(process.env.HOLO_VISION_MAX_IMAGE_BYTES ?? 1536 * 1024),
    visionMaxImages: Number(process.env.HOLO_VISION_MAX_IMAGES ?? 4),
    visionRequestsPerMinute: Number(process.env.HOLO_VISION_REQUESTS_PER_MINUTE ?? 10),
    visionRequestsPerDay: Number(process.env.HOLO_VISION_REQUESTS_PER_DAY ?? 150),
    // Agent 遥测批量上报：低频（前台化/冷却时 diff 上报），单批 ≤100 条由路由校验。
    agentTelemetryUploadsPerMinute: Number(process.env.HOLO_AGENT_TELEMETRY_UPLOADS_PER_MINUTE ?? 10),
    agentTelemetryUploadsPerDay: Number(process.env.HOLO_AGENT_TELEMETRY_UPLOADS_PER_DAY ?? 500),
    // 产品埋点批量上报（2026-10-19 方案）：与 Agent 遥测同款节奏（前台化/进后台各一次）。
    productEventUploadsPerMinute: Number(process.env.HOLO_PRODUCT_EVENTS_PER_MINUTE ?? 10),
    productEventUploadsPerDay: Number(process.env.HOLO_PRODUCT_EVENTS_PER_DAY ?? 500),
    // 云端异步分析（二期）：创建与快照上传限流；额度池接入在 M2 执行器上线时统一接线。
    cloudAnalysisStartsPerMinute: Number(process.env.HOLO_CLOUD_ANALYSIS_STARTS_PER_MINUTE ?? 6),
    cloudAnalysisStartsPerDay: Number(process.env.HOLO_CLOUD_ANALYSIS_STARTS_PER_DAY ?? 30),
    // context_plan 云端任务启动限流（与端点层 personal_context_planning 同口径）
    cloudContextPlanStartsPerMinute: Number(process.env.HOLO_CLOUD_CONTEXT_PLAN_STARTS_PER_MINUTE ?? 10),
    cloudContextPlanStartsPerDay: Number(process.env.HOLO_CLOUD_CONTEXT_PLAN_STARTS_PER_DAY ?? 60),
    cloudAnalysisSnapshotMaxBytes: Number(process.env.HOLO_CLOUD_ANALYSIS_SNAPSHOT_MAX_BYTES ?? 2 * 1024 * 1024),
    // 个人档案通道：profileBrief 随请求上传的体积上限（字节）。档案文件端上限 8KB，
    // 12KB 上限留出余量；超限拒绝（400），不静默截断——截断会让用户误以为档案全量生效。
    profileBriefMaxBytes: Number(process.env.HOLO_PROFILE_BRIEF_MAX_BYTES ?? 12 * 1024),
    // 推送令牌上报：启动/令牌轮换时一次，正常用户远低于此额度。
    deviceTokenReportsPerMinute: Number(process.env.HOLO_DEVICE_TOKEN_REPORTS_PER_MINUTE ?? 10),
    deviceTokenReportsPerDay: Number(process.env.HOLO_DEVICE_TOKEN_REPORTS_PER_DAY ?? 50),
  },
  // 图片自动记账 · 服务端总闸（2026-09-14 完整方案 §26.2/§30.2）：
  // 客户端必须同时满足本地开关、本总闸和本地确定性门禁才允许自动写账；
  // 本字段缺失或 false 时客户端只能转复核。红线触发时改 env 重启即可全量转复核，不用发版。
  visionAutomation: {
    autoCommitAllowed: process.env.HOLO_VISION_AUTO_COMMIT_ALLOWED === "true",
    policyVersion: process.env.HOLO_VISION_AUTO_COMMIT_POLICY_VERSION ?? "v1",
  },
  // 截图记账 · 个人转账/红包总闸（2026-11-06 东林拍板一期开放 A 类）：客户端在识图请求里声明
  // capabilities:["personal_transfer"] 且本总闸开着，personal_transfer 才放行记账；否则按老口径
  // 降级为 transfer_screenshot（老版本 App 恒走降级，行为与此前一致）。
  // 应急：env 置 HOLO_VISION_PERSONAL_TRANSFER_ENABLED=false 重建容器即全量按老口径拦截，不用发版。
  visionPersonalTransfer: {
    enabled: process.env.HOLO_VISION_PERSONAL_TRANSFER_ENABLED !== "false",
  },
  // 积分规则 v2（2026-12-22《Holo积分与触顶体验产品方案》）按稳定主体放量的总开关：
  // none=全关（默认，所有用户沿用 v1）；acceptance=仅真机验收模式的主体；all=全量。
  // subjects 可点名具体额度主体先行。已送出的赠分与已受理任务不因关闸回收。
  creditsV2: {
    rollout: process.env.HOLO_CREDITS_V2_ROLLOUT ?? "none",
    subjects: [],
  },
  // 个人档案通道（2026-11-01 东林拍板「档案=通用指令而非备注」）：用户在 App 亲手写的
  // 个人档案（称呼/身份/健康限制/沟通偏好…）作为「用户本人说明」随请求上云，由
  // serverPromptPolicy 在所有产出给用户看的 purpose 统一注入成指令级 system 消息。
  // 深度报告 C 方案总闸（2026-11-07 设计）：enabled 且（deviceIds 为空=全部 或 含该设备）时，
  // start 路由把 deep_analysis 任务改写为 deep_report（新引擎）；回滚=env 改回 agent_loop 重启
  deepReportEngine: {
    enabled: process.env.HOLO_DEEP_REPORT_ENGINE === "deep_report",
    deviceIds: (process.env.HOLO_DEEP_REPORT_DEVICE_IDS ?? "").split(",").map((s) => s.trim()).filter(Boolean),
  },
  // 总闸：env 置 HOLO_PROFILE_CHANNEL_ENABLED=false 重启即全链关闭（不出指令、不收字段），不用发版。
  profileChannel: {
    enabled: process.env.HOLO_PROFILE_CHANNEL_ENABLED !== "false",
  },
  routes: {
    chat: {
      provider: process.env.HOLO_CHAT_PROVIDER ?? "mock",
      model: resolveExperienceModel(
        process.env,
        undefined,
        process.env.HOLO_CHAT_PROVIDER ?? "mock",
        process.env.HOLO_CHAT_MODEL ?? "holo-mock",
      ),
      temperature: Number(process.env.HOLO_CHAT_TEMPERATURE ?? 0.2),
      // 4096：completion 计费含推理输出；推理模型（v4-flash）不配 reasoning_effort 时
      // 1024 上限会被思考吃满导致 content 空（2026-09-08 空白消息事故实锤），放宽上限。
      maxTokens: Number(process.env.HOLO_CHAT_MAX_TOKENS ?? 4096),
      // 不配 reasoning_effort 时推理模型默认全速思考，正文极易被挤空；low 档保正文。
      reasoningEffort: process.env.HOLO_CHAT_REASONING_EFFORT ?? "low",
    },
    chat_agent: {
      provider: process.env.HOLO_CHAT_AGENT_PROVIDER ?? process.env.HOLO_CHAT_PROVIDER ?? "mock",
      model: resolveExperienceModel(
        process.env,
        process.env.HOLO_CHAT_AGENT_MODEL,
        process.env.HOLO_CHAT_AGENT_PROVIDER ?? process.env.HOLO_CHAT_PROVIDER ?? "mock",
        process.env.HOLO_CHAT_MODEL ?? "holo-mock",
      ),
      temperature: Number(process.env.HOLO_CHAT_AGENT_TEMPERATURE ?? 0.2),
      maxTokens: Number(process.env.HOLO_CHAT_AGENT_MAX_TOKENS ?? 4096),
      // 原生 Tool Calling 自由对话双轨新通道（1.2.3+）：日常自由对话与 5 个扁平工具无需长思维链，
      // 对 Qwen 系默认关闭 enable_thinking（从根源消除 15~20s 隐形推理耗时），可经 env 随时开启。
      reasoningEffort: process.env.HOLO_CHAT_AGENT_REASONING_EFFORT ?? "low",
      enableThinking: process.env.HOLO_CHAT_AGENT_ENABLE_THINKING === undefined
        ? false
        : process.env.HOLO_CHAT_AGENT_ENABLE_THINKING === "true",
    },
    analysis: {
      provider: process.env.HOLO_ANALYSIS_PROVIDER ?? process.env.HOLO_CHAT_PROVIDER ?? "mock",
      model: resolveExperienceModel(
        process.env,
        process.env.HOLO_ANALYSIS_MODEL,
        process.env.HOLO_ANALYSIS_PROVIDER ?? process.env.HOLO_CHAT_PROVIDER ?? "mock",
        process.env.HOLO_CHAT_MODEL ?? "holo-mock",
      ),
      temperature: Number(process.env.HOLO_ANALYSIS_TEMPERATURE ?? 0.2),
      maxTokens: Number(process.env.HOLO_ANALYSIS_MAX_TOKENS ?? 4096),
      // §reasoning-budget（2026-10-09 全量补档）：不配 effort → 模型默认满档思考。
      // low 档与 chat 同级：自由问答保理解质量，思考开销可控。
      reasoningEffort: process.env.HOLO_ANALYSIS_REASONING_EFFORT ?? "low",
    },
    intent: {
      provider: process.env.HOLO_INTENT_PROVIDER ?? process.env.HOLO_CHAT_PROVIDER ?? "mock",
      model: process.env.HOLO_INTENT_MODEL ?? process.env.HOLO_CHAT_MODEL ?? "holo-mock",
      temperature: Number(process.env.HOLO_INTENT_TEMPERATURE ?? 0),
      maxTokens: Number(process.env.HOLO_INTENT_MAX_TOKENS ?? 4096),
      // §reasoning-off（2026-09-04 成本治理）：意图识别是单步分类任务，输出固定 schema 短 JSON，
      // 不需要多步推理。生产实测（近30天 ai_call_logs）thinking 档下 completion 的 81% 是
      // reasoning tokens，全部按输出价计费。与 thought_organization 同机制配 none；
      // 识别质量的兜底是确定性意图直判（buildDeterministicIntentCompletion）+ iOS 端澄清追问。
      reasoningEffort: process.env.HOLO_INTENT_REASONING_EFFORT ?? "none",
    },
    flexible_query_planner: {
      provider: process.env.HOLO_FLEXIBLE_QUERY_PLANNER_PROVIDER
        ?? process.env.HOLO_INTENT_PROVIDER
        ?? process.env.HOLO_CHAT_PROVIDER
        ?? "mock",
      model: process.env.HOLO_FLEXIBLE_QUERY_PLANNER_MODEL
        ?? process.env.HOLO_INTENT_MODEL
        ?? process.env.HOLO_CHAT_MODEL
        ?? "holo-mock",
      temperature: Number(process.env.HOLO_FLEXIBLE_QUERY_PLANNER_TEMPERATURE ?? 0),
      maxTokens: Number(process.env.HOLO_FLEXIBLE_QUERY_PLANNER_MAX_TOKENS ?? 4096),
      // §reasoning-budget（2026-10-09 全量补档）：规划器输出固定 schema 短 JSON，
      // 与 intent 同理（单步分类/规划，无多步推理需求）配 none。
      reasoningEffort: process.env.HOLO_FLEXIBLE_QUERY_PLANNER_REASONING_EFFORT ?? "none",
    },
    insight: {
      provider: process.env.HOLO_INSIGHT_PROVIDER ?? process.env.HOLO_CHAT_PROVIDER ?? "mock",
      model: resolveExperienceModel(
        process.env,
        process.env.HOLO_INSIGHT_MODEL,
        process.env.HOLO_INSIGHT_PROVIDER ?? process.env.HOLO_CHAT_PROVIDER ?? "mock",
        process.env.HOLO_CHAT_MODEL ?? "holo-mock",
      ),
      temperature: Number(process.env.HOLO_INSIGHT_TEMPERATURE ?? 0.3),
      maxTokens: Number(process.env.HOLO_INSIGHT_MAX_TOKENS ?? 4096),
      // §latency: 周期回放默认吃上游满血推理档（未传 effort 时），长输出叠加长思维链导致
      // 生成动辄 60s+；low 档可稳定输出洞察 JSON，耗时约减半。
      reasoningEffort: process.env.HOLO_INSIGHT_REASONING_EFFORT ?? "low",
    },
    weekly_plan_generation: {
      provider: process.env.HOLO_WEEKLY_PLAN_PROVIDER ?? process.env.HOLO_CHAT_PROVIDER ?? "mock",
      model: resolveExperienceModel(
        process.env,
        process.env.HOLO_WEEKLY_PLAN_MODEL,
        process.env.HOLO_WEEKLY_PLAN_PROVIDER ?? process.env.HOLO_CHAT_PROVIDER ?? "mock",
        process.env.HOLO_CHAT_MODEL ?? "holo-mock",
      ),
      temperature: Number(process.env.HOLO_WEEKLY_PLAN_TEMPERATURE ?? 0.2),
      maxTokens: Number(process.env.HOLO_WEEKLY_PLAN_MAX_TOKENS ?? 4096),
      // §latency: 周计划组装输出是简单结构化 JSON（非 agent 协议），none 档实测
      // 6-8s（low 档 15-25s）且 3/3 输出有效；复杂协议（agent_loop 工具轮）不适用 none。
      reasoningEffort: process.env.HOLO_WEEKLY_PLAN_REASONING_EFFORT ?? "none",
    },
    replayDigest: {
      provider: process.env.HOLO_REPLAY_DIGEST_PROVIDER ?? process.env.HOLO_INSIGHT_PROVIDER ?? process.env.HOLO_CHAT_PROVIDER ?? "mock",
      model: process.env.HOLO_REPLAY_DIGEST_MODEL ?? process.env.HOLO_INSIGHT_MODEL ?? process.env.HOLO_CHAT_MODEL ?? "holo-mock",
      temperature: Number(process.env.HOLO_REPLAY_DIGEST_TEMPERATURE ?? 0.2),
      // §reasoning-budget: 跨周期归纳是复杂任务，推理模型（deepseek-flash）会先在
      // reasoning_content 里展开大量思考，再写 content。maxTokens=1024 时思维链就吃满，
      // finish_reason=length，content 为空 → App 端报"回放摘要返回格式不正确"。
      // 提到 4096，与 insight / memory_domain_extraction 等同类复杂任务对齐。
      maxTokens: Number(process.env.HOLO_REPLAY_DIGEST_MAX_TOKENS ?? 4096),
      // §quota-isolation: 周期回放历史摘要归纳（后台迁移任务）原本与主聊天共用
      // 全局 chatRequestsPerDay=50，会挤占用户正常额度。此处给它独立配额桶。
      requestLimits: {
        perMinute: Number(process.env.HOLO_REPLAY_DIGEST_REQUESTS_PER_MINUTE ?? 10),
        perDay: Number(process.env.HOLO_REPLAY_DIGEST_REQUESTS_PER_DAY ?? 30),
      },
      // §reasoning-budget（2026-09-04 成本治理）：此前未配 effort → 模型默认满档思考，
      // 生产实测（近14天）completion 的 87% 是 reasoning tokens，且平均 23s 的流式时长
      // 有 54%（74/136）撞 30s 网关超时被中止——中止前烧掉的输出 token 照常计费，
      // 用户重试再花一遍。low 档保住跨周期归纳的串联质量，同时把时长压回超时线内。
      reasoningEffort: process.env.HOLO_REPLAY_DIGEST_REASONING_EFFORT ?? "low",
    },
    health_insight_generation: {
      provider: process.env.HOLO_HEALTH_INSIGHT_PROVIDER ?? process.env.HOLO_INSIGHT_PROVIDER ?? process.env.HOLO_CHAT_PROVIDER ?? "mock",
      model: resolveExperienceModel(
        process.env,
        process.env.HOLO_HEALTH_INSIGHT_MODEL,
        process.env.HOLO_HEALTH_INSIGHT_PROVIDER ?? process.env.HOLO_INSIGHT_PROVIDER ?? process.env.HOLO_CHAT_PROVIDER ?? "mock",
        process.env.HOLO_INSIGHT_MODEL ?? process.env.HOLO_CHAT_MODEL ?? "holo-mock",
      ),
      temperature: Number(process.env.HOLO_HEALTH_INSIGHT_TEMPERATURE ?? 0.35),
      maxTokens: Number(process.env.HOLO_HEALTH_INSIGHT_MAX_TOKENS ?? 1600),
      // §reasoning-budget（2026-10-09 全量补档）：此前未配 effort → 满档思考，
      // 生产实测（2026-10-03~09）completion 的 82% 是 reasoning tokens。低档与 insight
      // 同级；若洞察质量下降可经 env 调回。
      reasoningEffort: process.env.HOLO_HEALTH_INSIGHT_REASONING_EFFORT ?? "low",
    },
    thought_voice_summary: {
      provider: process.env.HOLO_THOUGHT_VOICE_SUMMARY_PROVIDER
        ?? process.env.HOLO_CHAT_PROVIDER
        ?? "mock",
      // §provider-model-pairing（2026-11-09 事故）：model 必须与 provider 走同一条回退链。
      // 此前为防被旧 HOLO_CHAT_MODEL 拖回 deepseek-chat 而写死 "deepseek-flash"；10-15 全量切 qwen 后
      // provider 随 HOLO_CHAT_PROVIDER 变成 qwen、model 仍是 deepseek-flash → 上游 MODEL_UNAVAILABLE，
      // 语音智能总结 100% 失败 25 天（生产 env 已补 HOLO_THOUGHT_VOICE_SUMMARY_MODEL 止血）。
      // 防回归：tests/routes-provider-model-pairing.test.js。
      model: process.env.HOLO_THOUGHT_VOICE_SUMMARY_MODEL
        ?? process.env.HOLO_CHAT_MODEL
        ?? "holo-mock",
      temperature: Number(process.env.HOLO_THOUGHT_VOICE_SUMMARY_TEMPERATURE ?? 0.3),
      maxTokens: Number(process.env.HOLO_THOUGHT_VOICE_SUMMARY_MAX_TOKENS ?? 6144),
      // §reasoning-off: 语音总结是轻量文本整理任务，不需要推理模型先思考再输出。
      // 关闭思考（reasoning_effort=none）后：① 耗时从 ~1800ms 降到 ~1000ms；
      // ② 输出预算留给原意保留，避免长录音为了适配预算被强行压缩。
      // 与 agent_loop（用 low）同属 buildUpstreamBody 的 reasoning_effort 透传机制。
      reasoningEffort: process.env.HOLO_THOUGHT_VOICE_SUMMARY_REASONING_EFFORT ?? "none",
    },
    memory_observer: {
      provider: process.env.HOLO_MEMORY_OBSERVER_PROVIDER
        ?? process.env.HOLO_CHAT_PROVIDER
        ?? "mock",
      model: process.env.HOLO_MEMORY_OBSERVER_MODEL
        ?? process.env.HOLO_CHAT_MODEL
        ?? "holo-mock",
      temperature: Number(process.env.HOLO_MEMORY_OBSERVER_TEMPERATURE ?? 0.1),
      maxTokens: Number(process.env.HOLO_MEMORY_OBSERVER_MAX_TOKENS ?? 2048),
      // §reasoning-off: 与 thought_organization 同因——记忆观察/萃取是结构化信号处理，
      // 推理模型先在 reasoning_content 展开长思考导致耗时超上游 30s 网关超时
      //（生产 2026-08-04 起记忆萃取 73% 请求 "This operation was aborted"，中位 30.7s）。
      reasoningEffort: process.env.HOLO_MEMORY_OBSERVER_REASONING_EFFORT ?? "low",
    },
    memory_domain_extraction: {
      provider: process.env.HOLO_MEMORY_DOMAIN_EXTRACTION_PROVIDER
        ?? process.env.HOLO_MEMORY_OBSERVER_PROVIDER
        ?? process.env.HOLO_CHAT_PROVIDER
        ?? "mock",
      model: process.env.HOLO_MEMORY_DOMAIN_EXTRACTION_MODEL
        ?? process.env.HOLO_MEMORY_OBSERVER_MODEL
        ?? process.env.HOLO_CHAT_MODEL
        ?? "holo-mock",
      temperature: Number(process.env.HOLO_MEMORY_DOMAIN_EXTRACTION_TEMPERATURE ?? 0.1),
      maxTokens: Number(process.env.HOLO_MEMORY_DOMAIN_EXTRACTION_MAX_TOKENS ?? 4096),
      // §reasoning-off: 输入是客户端预筛后的结构化信号包、输出是固定 schema，
      // 不需要重推理；关思考后耗时预期从 ~30s+ 降到与 thought_organization 同量级。
      reasoningEffort: process.env.HOLO_MEMORY_DOMAIN_EXTRACTION_REASONING_EFFORT ?? "none",
      requestLimits: {
        perMinute: Number(process.env.HOLO_MEMORY_DOMAIN_EXTRACTION_REQUESTS_PER_MINUTE ?? 6),
        perDay: Number(process.env.HOLO_MEMORY_DOMAIN_EXTRACTION_REQUESTS_PER_DAY ?? 60),
      },
    },
    memory_cross_domain_fusion: {
      provider: process.env.HOLO_MEMORY_CROSS_DOMAIN_FUSION_PROVIDER
        ?? process.env.HOLO_MEMORY_DOMAIN_EXTRACTION_PROVIDER
        ?? process.env.HOLO_CHAT_PROVIDER
        ?? "mock",
      model: process.env.HOLO_MEMORY_CROSS_DOMAIN_FUSION_MODEL
        ?? process.env.HOLO_MEMORY_DOMAIN_EXTRACTION_MODEL
        ?? process.env.HOLO_CHAT_MODEL
        ?? "holo-mock",
      temperature: Number(process.env.HOLO_MEMORY_CROSS_DOMAIN_FUSION_TEMPERATURE ?? 0.1),
      maxTokens: Number(process.env.HOLO_MEMORY_CROSS_DOMAIN_FUSION_MAX_TOKENS ?? 4096),
      // 跨域融合含候选关联判断，保留 low 档思考（与 agent_loop 同级）。
      reasoningEffort: process.env.HOLO_MEMORY_CROSS_DOMAIN_FUSION_REASONING_EFFORT ?? "low",
      requestLimits: {
        perMinute: Number(process.env.HOLO_MEMORY_CROSS_DOMAIN_FUSION_REQUESTS_PER_MINUTE ?? 2),
        perDay: Number(process.env.HOLO_MEMORY_CROSS_DOMAIN_FUSION_REQUESTS_PER_DAY ?? 10),
      },
    },
    finance_action_parser: {
      provider: process.env.HOLO_FINANCE_ACTION_PARSER_PROVIDER ?? process.env.HOLO_INTENT_PROVIDER ?? process.env.HOLO_CHAT_PROVIDER ?? "mock",
      model: process.env.HOLO_FINANCE_ACTION_PARSER_MODEL ?? process.env.HOLO_INTENT_MODEL ?? process.env.HOLO_CHAT_MODEL ?? "holo-mock",
      temperature: Number(process.env.HOLO_FINANCE_ACTION_PARSER_TEMPERATURE ?? 0),
      maxTokens: Number(process.env.HOLO_FINANCE_ACTION_PARSER_MAX_TOKENS ?? 512),
      // §reasoning-budget（2026-10-09 全量补档）：解析器输出固定 schema 短 JSON（maxTokens 512），
      // 满档思考极易吃满上限导致 content 空，与 intent 同机制配 none。
      reasoningEffort: process.env.HOLO_FINANCE_ACTION_PARSER_REASONING_EFFORT ?? "none",
    },
    task_action_parser: {
      provider: process.env.HOLO_TASK_ACTION_PARSER_PROVIDER ?? process.env.HOLO_INTENT_PROVIDER ?? process.env.HOLO_CHAT_PROVIDER ?? "mock",
      model: process.env.HOLO_TASK_ACTION_PARSER_MODEL ?? process.env.HOLO_INTENT_MODEL ?? process.env.HOLO_CHAT_MODEL ?? "holo-mock",
      temperature: Number(process.env.HOLO_TASK_ACTION_PARSER_TEMPERATURE ?? 0),
      maxTokens: Number(process.env.HOLO_TASK_ACTION_PARSER_MAX_TOKENS ?? 512),
      // §reasoning-budget（2026-10-09 全量补档）：同 finance_action_parser。
      reasoningEffort: process.env.HOLO_TASK_ACTION_PARSER_REASONING_EFFORT ?? "none",
    },
    thought_organization: {
      provider: process.env.HOLO_THOUGHT_ORG_PROVIDER ?? process.env.HOLO_CHAT_PROVIDER ?? "mock",
      model: process.env.HOLO_THOUGHT_ORG_MODEL ?? process.env.HOLO_CHAT_MODEL ?? "holo-mock",
      temperature: Number(process.env.HOLO_THOUGHT_ORG_TEMPERATURE ?? 0.2),
      // §reasoning-off: 单条想法分类输出三字段短 JSON，无多步推理需求；输出短、分类质量由端侧低置信待确认池兜底。
      // 关闭思考（reasoning_effort=none，与 thought_voice_summary 同机制）后 reasoning_tokens 归零，
      // maxTokens 全部留给正式输出，根治"思考吃满额度导致 content 为空"（线上 ai_call_logs 实测 27% 空响应，8-05 maxTokens 调 2048 后仍复发）。
      // 若后续观察到低置信比例异常上升，再降级为 "low"。
      reasoningEffort: process.env.HOLO_THOUGHT_ORG_REASONING_EFFORT ?? "none",
      maxTokens: Number(process.env.HOLO_THOUGHT_ORG_MAX_TOKENS ?? 2048),
    },
    // P2（方案 docs/thoughts/plans/2026-08-16-想法智能标签端侧治理实施方案.md §5.2）：
    // 想法语义候选召回的 embedding 通道。向量只作客户端候选池输入（V3 教训：向量永不直接决定用户可见结果）。
    // 默认 mock 伪向量（链路可通、无语义）；生产需在 .env 配 HOLO_EMBEDDING_PROVIDER=qwen 生效。
    thought_embedding: {
      provider: process.env.HOLO_EMBEDDING_PROVIDER ?? "mock",
      model: process.env.HOLO_EMBEDDING_MODEL ?? "text-embedding-v3",
      dimensions: Number(process.env.HOLO_EMBEDDING_DIMENSIONS ?? 1024),
      requestLimits: {
        perMinute: Number(process.env.HOLO_EMBEDDING_REQUESTS_PER_MINUTE ?? 20),
        perDay: Number(process.env.HOLO_EMBEDDING_REQUESTS_PER_DAY ?? 0), // 0：历史回填不设日次数上限
      },
    },
    // 通用个人情境（docs/_common/plans/2026-09-06-HoloAI通用个人情境理解与规划-完整实施方案.md §11）。
    // 萃取/核验是结构化信号处理：none 思考档（与 memory_domain_extraction 同理）；
    // 上限作为配置初值（4/分、60/天），实测后经 .env 调整，不默认无限。
    // 理解引擎提案（2026-11-13 M2.6）：qwen3.7-flash（东林拍板选型），提示词由客户端
    // 构造（与个人情境同模式，后端透传+计费）；输出预算=方案 §7 提案 1.5k。
    understanding_proposal: {
      provider: process.env.HOLO_UNDERSTANDING_PROVIDER ?? process.env.HOLO_PERSONAL_CONTEXT_PROVIDER ?? process.env.HOLO_CHAT_PROVIDER ?? "mock",
      model: process.env.HOLO_UNDERSTANDING_MODEL ?? process.env.HOLO_PERSONAL_CONTEXT_MODEL ?? process.env.HOLO_CHAT_MODEL ?? "holo-mock",
      temperature: Number(process.env.HOLO_UNDERSTANDING_PROPOSAL_TEMPERATURE ?? 0.3),
      maxTokens: Number(process.env.HOLO_UNDERSTANDING_PROPOSAL_MAX_TOKENS ?? 1500),
      reasoningEffort: process.env.HOLO_UNDERSTANDING_PROPOSAL_REASONING_EFFORT ?? "none",
      requestLimits: {
        perMinute: Number(process.env.HOLO_UNDERSTANDING_PROPOSAL_REQUESTS_PER_MINUTE ?? 4),
        perDay: Number(process.env.HOLO_UNDERSTANDING_PROPOSAL_REQUESTS_PER_DAY ?? 30),
      },
    },
    // 全局用户画像与跨模块洞察合成（2026-11-20 重构 Phase 2）：仅走 flash 档（qwen3.7-flash/deepseek-flash），
    // 单次输入七域脱敏特征包+当前画像+黑名单，每 3~7 天触发一次，归后台成本桶。
    portrait_synthesis: {
      provider: process.env.HOLO_PORTRAIT_SYNTHESIS_PROVIDER ?? process.env.HOLO_UNDERSTANDING_PROVIDER ?? process.env.HOLO_PERSONAL_CONTEXT_PROVIDER ?? process.env.HOLO_CHAT_PROVIDER ?? "mock",
      model: resolveExperienceModel(
        process.env,
        process.env.HOLO_PORTRAIT_SYNTHESIS_MODEL,
        process.env.HOLO_PORTRAIT_SYNTHESIS_PROVIDER ?? process.env.HOLO_UNDERSTANDING_PROVIDER ?? process.env.HOLO_PERSONAL_CONTEXT_PROVIDER ?? process.env.HOLO_CHAT_PROVIDER ?? "mock",
        process.env.HOLO_UNDERSTANDING_MODEL ?? process.env.HOLO_PERSONAL_CONTEXT_MODEL ?? process.env.HOLO_CHAT_MODEL ?? "holo-mock",
      ),
      temperature: Number(process.env.HOLO_PORTRAIT_SYNTHESIS_TEMPERATURE ?? 0.3),
      maxTokens: Number(process.env.HOLO_PORTRAIT_SYNTHESIS_MAX_TOKENS ?? 2000),
      reasoningEffort: process.env.HOLO_PORTRAIT_SYNTHESIS_REASONING_EFFORT ?? "none",
      requestLimits: {
        perMinute: Number(process.env.HOLO_PORTRAIT_SYNTHESIS_REQUESTS_PER_MINUTE ?? 2),
        perDay: Number(process.env.HOLO_PORTRAIT_SYNTHESIS_REQUESTS_PER_DAY ?? 10),
      },
    },
    // 新版「今天」每日编排（2026-12-06 共用理解底座 Phase 2）：仅走 flash 档，每日首开 1 次 + 受控重排。
    today_daily_brief: {
      provider: process.env.HOLO_TODAY_DAILY_BRIEF_PROVIDER ?? process.env.HOLO_PORTRAIT_SYNTHESIS_PROVIDER ?? process.env.HOLO_UNDERSTANDING_PROVIDER ?? process.env.HOLO_CHAT_PROVIDER ?? "mock",
      model: resolveExperienceModel(
        process.env,
        process.env.HOLO_TODAY_DAILY_BRIEF_MODEL,
        process.env.HOLO_TODAY_DAILY_BRIEF_PROVIDER ?? process.env.HOLO_PORTRAIT_SYNTHESIS_PROVIDER ?? process.env.HOLO_UNDERSTANDING_PROVIDER ?? process.env.HOLO_CHAT_PROVIDER ?? "mock",
        process.env.HOLO_PORTRAIT_SYNTHESIS_MODEL ?? process.env.HOLO_UNDERSTANDING_MODEL ?? process.env.HOLO_CHAT_MODEL ?? "holo-mock",
      ),
      temperature: Number(process.env.HOLO_TODAY_DAILY_BRIEF_TEMPERATURE ?? 0.3),
      maxTokens: Number(process.env.HOLO_TODAY_DAILY_BRIEF_MAX_TOKENS ?? 1400),
      reasoningEffort: process.env.HOLO_TODAY_DAILY_BRIEF_REASONING_EFFORT ?? "none",
      requestLimits: {
        perMinute: Number(process.env.HOLO_TODAY_DAILY_BRIEF_REQUESTS_PER_MINUTE ?? 4),
        perDay: Number(process.env.HOLO_TODAY_DAILY_BRIEF_REQUESTS_PER_DAY ?? 12),
      },
    },
    personal_context_extraction: {
      provider: process.env.HOLO_PERSONAL_CONTEXT_PROVIDER ?? process.env.HOLO_CHAT_PROVIDER ?? "mock",
      model: process.env.HOLO_PERSONAL_CONTEXT_MODEL ?? process.env.HOLO_CHAT_MODEL ?? "holo-mock",
      temperature: Number(process.env.HOLO_PERSONAL_CONTEXT_EXTRACTION_TEMPERATURE ?? 0.1),
      // 6000（2026-11-27 降本 P2）：iOS 每包段数 12→24，单包候选随之增多；合成评测每条候选约 300
      // 输出 tokens，36 段单包实测 5.7k，24 段留足余量。截断=整包解析失败重付，宁可放宽上限。
      maxTokens: Number(process.env.HOLO_PERSONAL_CONTEXT_EXTRACTION_MAX_TOKENS ?? 6000),
      reasoningEffort: process.env.HOLO_PERSONAL_CONTEXT_EXTRACTION_REASONING_EFFORT ?? "none",
      requestLimits: {
        perMinute: Number(process.env.HOLO_PERSONAL_CONTEXT_EXTRACTION_REQUESTS_PER_MINUTE ?? 4),
        perDay: Number(process.env.HOLO_PERSONAL_CONTEXT_EXTRACTION_REQUESTS_PER_DAY ?? 60),
      },
    },
    personal_context_verification: {
      provider: process.env.HOLO_PERSONAL_CONTEXT_PROVIDER ?? process.env.HOLO_CHAT_PROVIDER ?? "mock",
      model: process.env.HOLO_PERSONAL_CONTEXT_MODEL ?? process.env.HOLO_CHAT_MODEL ?? "holo-mock",
      temperature: Number(process.env.HOLO_PERSONAL_CONTEXT_VERIFICATION_TEMPERATURE ?? 0),
      maxTokens: Number(process.env.HOLO_PERSONAL_CONTEXT_VERIFICATION_MAX_TOKENS ?? 4000),
      // 核验是支持度判断：low 档保判断质量（与跨域融合同级）。
      reasoningEffort: process.env.HOLO_PERSONAL_CONTEXT_VERIFICATION_REASONING_EFFORT ?? "low",
      requestLimits: {
        perMinute: Number(process.env.HOLO_PERSONAL_CONTEXT_VERIFICATION_REQUESTS_PER_MINUTE ?? 4),
        perDay: Number(process.env.HOLO_PERSONAL_CONTEXT_VERIFICATION_REQUESTS_PER_DAY ?? 60),
      },
    },
    personal_context_request: {
      provider: process.env.HOLO_PERSONAL_CONTEXT_PROVIDER ?? process.env.HOLO_CHAT_PROVIDER ?? "mock",
      model: process.env.HOLO_PERSONAL_CONTEXT_MODEL ?? process.env.HOLO_CHAT_MODEL ?? "holo-mock",
      temperature: Number(process.env.HOLO_PERSONAL_CONTEXT_REQUEST_TEMPERATURE ?? 0),
      maxTokens: Number(process.env.HOLO_PERSONAL_CONTEXT_REQUEST_MAX_TOKENS ?? 2000),
      reasoningEffort: process.env.HOLO_PERSONAL_CONTEXT_REQUEST_REASONING_EFFORT ?? "none",
      requestLimits: {
        perMinute: Number(process.env.HOLO_PERSONAL_CONTEXT_REQUEST_REQUESTS_PER_MINUTE ?? 6),
        perDay: Number(process.env.HOLO_PERSONAL_CONTEXT_REQUEST_REQUESTS_PER_DAY ?? 60),
      },
    },
    personal_context_planning: {
      provider: process.env.HOLO_PERSONAL_CONTEXT_PROVIDER ?? process.env.HOLO_CHAT_PROVIDER ?? "mock",
      model: resolveExperienceModel(
        process.env,
        process.env.HOLO_PERSONAL_CONTEXT_PLANNING_MODEL,
        process.env.HOLO_PERSONAL_CONTEXT_PROVIDER ?? process.env.HOLO_CHAT_PROVIDER ?? "mock",
        process.env.HOLO_PERSONAL_CONTEXT_MODEL ?? process.env.HOLO_CHAT_MODEL ?? "holo-mock",
      ),
      temperature: Number(process.env.HOLO_PERSONAL_CONTEXT_PLANNING_TEMPERATURE ?? 0.3),
      // 8000：completion 计费含思考输出，4000 实测被长回答截断致 JSON 解析失败。
      maxTokens: Number(process.env.HOLO_PERSONAL_CONTEXT_PLANNING_MAX_TOKENS ?? 8000),
      // 方案生成含组合推演：low 档。
      reasoningEffort: process.env.HOLO_PERSONAL_CONTEXT_PLANNING_REASONING_EFFORT ?? "low",
      requestLimits: {
        perMinute: Number(process.env.HOLO_PERSONAL_CONTEXT_PLANNING_REQUESTS_PER_MINUTE ?? 10),
        perDay: Number(process.env.HOLO_PERSONAL_CONTEXT_PLANNING_REQUESTS_PER_DAY ?? 60),
      },
    },
    // 目标共创（2026-09-17 完整开发计划任务 3）：分阶段会话契约 JSON。
    // 归 chat 额度池（app.js quotaTypeForPurpose），此处独立限流兜量。
    goal_workshop: {
      provider: process.env.HOLO_GOAL_WORKSHOP_PROVIDER ?? process.env.HOLO_CHAT_PROVIDER ?? "mock",
      model: resolveExperienceModel(
        process.env,
        process.env.HOLO_GOAL_WORKSHOP_MODEL,
        process.env.HOLO_GOAL_WORKSHOP_PROVIDER ?? process.env.HOLO_CHAT_PROVIDER ?? "mock",
        process.env.HOLO_CHAT_MODEL ?? "holo-mock",
      ),
      temperature: Number(process.env.HOLO_GOAL_WORKSHOP_TEMPERATURE ?? 0.3),
      maxTokens: Number(process.env.HOLO_GOAL_WORKSHOP_MAX_TOKENS ?? 4096),
      // 草案生成是组合推演（定义+路径+行动+假设），low 档保结构化质量
      reasoningEffort: process.env.HOLO_GOAL_WORKSHOP_REASONING_EFFORT ?? "low",
      requestLimits: {
        perMinute: Number(process.env.HOLO_GOAL_WORKSHOP_REQUESTS_PER_MINUTE ?? 10),
        perDay: Number(process.env.HOLO_GOAL_WORKSHOP_REQUESTS_PER_DAY ?? 40),
      },
    },
    // Matter「进行中的事」对账（typed proposal 契约）：单轮小输出，与 planning 同模型档位但独立 purpose/计费。
    matter_reconciliation: {
      provider: process.env.HOLO_MATTER_PROVIDER ?? process.env.HOLO_CHAT_PROVIDER ?? "mock",
      model: process.env.HOLO_MATTER_MODEL ?? process.env.HOLO_CHAT_MODEL ?? "holo-mock",
      temperature: Number(process.env.HOLO_MATTER_TEMPERATURE ?? 0.2),
      maxTokens: Number(process.env.HOLO_MATTER_MAX_TOKENS ?? 1500),
      reasoningEffort: process.env.HOLO_MATTER_REASONING_EFFORT ?? "none",
      requestLimits: {
        perMinute: Number(process.env.HOLO_MATTER_REQUESTS_PER_MINUTE ?? 10),
        perDay: Number(process.env.HOLO_MATTER_REQUESTS_PER_DAY ?? 120),
      },
    },
    // 「今天减负」当日安排整理（2026-10-03 实施方案 §11）：单轮 JSON 契约，
    // 默认跟任务分步模型路由；temperature 0.2 / maxTokens 2500 / reasoning none。
    today_relief_plan: {
      provider: process.env.HOLO_TODAY_RELIEF_PROVIDER ?? process.env.HOLO_TASK_EXECUTION_PROVIDER ?? process.env.HOLO_CHAT_PROVIDER ?? "mock",
      model: resolveExperienceModel(
        process.env,
        process.env.HOLO_TODAY_RELIEF_MODEL,
        process.env.HOLO_TODAY_RELIEF_PROVIDER ?? process.env.HOLO_TASK_EXECUTION_PROVIDER ?? process.env.HOLO_CHAT_PROVIDER ?? "mock",
        process.env.HOLO_TASK_EXECUTION_MODEL ?? process.env.HOLO_CHAT_MODEL ?? "holo-mock",
      ),
      temperature: Number(process.env.HOLO_TODAY_RELIEF_TEMPERATURE ?? 0.2),
      maxTokens: Number(process.env.HOLO_TODAY_RELIEF_MAX_TOKENS ?? 2500),
      reasoningEffort: process.env.HOLO_TODAY_RELIEF_REASONING_EFFORT ?? "none",
      requestLimits: {
        perMinute: Number(process.env.HOLO_TODAY_RELIEF_REQUESTS_PER_MINUTE ?? 10),
        perDay: Number(process.env.HOLO_TODAY_RELIEF_REQUESTS_PER_DAY ?? 80),
      },
    },
    // 任务分步推进提案（2026-09-25 实施规格 §6.4）：单轮 JSON 契约，与对账同模型档位、独立 purpose/计费。
    matter_execution_plan: {
      provider: process.env.HOLO_TASK_EXECUTION_PROVIDER ?? process.env.HOLO_MATTER_PROVIDER ?? process.env.HOLO_CHAT_PROVIDER ?? "mock",
      model: resolveExperienceModel(
        process.env,
        process.env.HOLO_TASK_EXECUTION_MODEL,
        process.env.HOLO_TASK_EXECUTION_PROVIDER ?? process.env.HOLO_MATTER_PROVIDER ?? process.env.HOLO_CHAT_PROVIDER ?? "mock",
        process.env.HOLO_MATTER_MODEL ?? process.env.HOLO_CHAT_MODEL ?? "holo-mock",
      ),
      temperature: Number(process.env.HOLO_TASK_EXECUTION_TEMPERATURE ?? 0.2),
      maxTokens: Number(process.env.HOLO_TASK_EXECUTION_MAX_TOKENS ?? 2000),
      reasoningEffort: process.env.HOLO_TASK_EXECUTION_REASONING_EFFORT ?? "none",
      requestLimits: {
        perMinute: Number(process.env.HOLO_TASK_EXECUTION_REQUESTS_PER_MINUTE ?? 10),
        perDay: Number(process.env.HOLO_TASK_EXECUTION_REQUESTS_PER_DAY ?? 80),
      },
    },
    // 任务「帮我起个头」（2026-12-13 个人小事与破拖延助理）：单轮 JSON 契约（draft / micro_step / need_context）。
    task_starter: {
      provider: process.env.HOLO_TASK_STARTER_PROVIDER ?? process.env.HOLO_CHAT_PROVIDER ?? "mock",
      model: resolveExperienceModel(
        process.env,
        process.env.HOLO_TASK_STARTER_MODEL,
        process.env.HOLO_TASK_STARTER_PROVIDER ?? process.env.HOLO_CHAT_PROVIDER ?? "mock",
        process.env.HOLO_CHAT_MODEL ?? "holo-mock",
      ),
      temperature: Number(process.env.HOLO_TASK_STARTER_TEMPERATURE ?? 0.3),
      maxTokens: Number(process.env.HOLO_TASK_STARTER_MAX_TOKENS ?? 1200),
      reasoningEffort: process.env.HOLO_TASK_STARTER_REASONING_EFFORT ?? "none",
      requestLimits: {
        perMinute: Number(process.env.HOLO_TASK_STARTER_REQUESTS_PER_MINUTE ?? 12),
        perDay: Number(process.env.HOLO_TASK_STARTER_REQUESTS_PER_DAY ?? 80),
      },
    },
    // 情境向量：独立 purpose，不沿用 thought_embedding 的「正文已审核」假设（§7.2）；
    // 端点对 personal_context_embedding 强制先过 moderation。
    personal_context_embedding: {
      provider: process.env.HOLO_PERSONAL_CONTEXT_EMBEDDING_PROVIDER ?? process.env.HOLO_EMBEDDING_PROVIDER ?? "mock",
      model: process.env.HOLO_PERSONAL_CONTEXT_EMBEDDING_MODEL ?? process.env.HOLO_EMBEDDING_MODEL ?? "text-embedding-v3",
      dimensions: Number(process.env.HOLO_PERSONAL_CONTEXT_EMBEDDING_DIMENSIONS ?? process.env.HOLO_EMBEDDING_DIMENSIONS ?? 1024),
      requestLimits: {
        perMinute: Number(process.env.HOLO_PERSONAL_CONTEXT_EMBEDDING_REQUESTS_PER_MINUTE ?? 20),
        perDay: Number(process.env.HOLO_PERSONAL_CONTEXT_EMBEDDING_REQUESTS_PER_DAY ?? 120),
      },
    },
    thought_task_extraction: {
      provider: process.env.HOLO_THOUGHT_TASK_EXTRACTION_PROVIDER ?? process.env.HOLO_CHAT_PROVIDER ?? "mock",
      model: process.env.HOLO_THOUGHT_TASK_EXTRACTION_MODEL ?? process.env.HOLO_CHAT_MODEL ?? "holo-mock",
      temperature: Number(process.env.HOLO_THOUGHT_TASK_EXTRACTION_TEMPERATURE ?? 0),
      maxTokens: Number(process.env.HOLO_THOUGHT_TASK_EXTRACTION_MAX_TOKENS ?? 1024),
      // §reasoning-budget（2026-10-09 全量补档）：任务抽取输出短结构化 JSON，与 thought_organization 同理配 none。
      reasoningEffort: process.env.HOLO_THOUGHT_TASK_EXTRACTION_REASONING_EFFORT ?? "none",
    },
    thought_tag_convergence: {
      provider: process.env.HOLO_THOUGHT_CONVERGENCE_PROVIDER ?? process.env.HOLO_CHAT_PROVIDER ?? "mock",
      model: process.env.HOLO_THOUGHT_CONVERGENCE_MODEL ?? process.env.HOLO_CHAT_MODEL ?? "holo-mock",
      temperature: Number(process.env.HOLO_THOUGHT_CONVERGENCE_TEMPERATURE ?? 0.3),
      maxTokens: Number(process.env.HOLO_THOUGHT_CONVERGENCE_MAX_TOKENS ?? 2048),
      // §reasoning-budget（2026-10-09 全量补档）：标签收敛是短列表归纳，none 档足够。
      reasoningEffort: process.env.HOLO_THOUGHT_CONVERGENCE_REASONING_EFFORT ?? "none",
    },
    // 想法自动整理 V2（docs/thoughts/plans/2026-09-05-想法自动整理V2实施方案-GLM.md §5/§6）：
    // A 提取概念 / R 目录筛选 / B 词表对齐，三段结构化短 JSON 输出，非思考模式。
    // 输出上限按方案 §6.3：A 400 / R 160 / B 600 tokens。
    thought_organize_a: {
      provider: process.env.HOLO_THOUGHT_ORG_PROVIDER ?? process.env.HOLO_CHAT_PROVIDER ?? "mock",
      model: process.env.HOLO_THOUGHT_ORG_MODEL ?? process.env.HOLO_CHAT_MODEL ?? "holo-mock",
      temperature: Number(process.env.HOLO_THOUGHT_ORG_A_TEMPERATURE ?? 0),
      reasoningEffort: process.env.HOLO_THOUGHT_ORG_A_REASONING_EFFORT ?? "none",
      maxTokens: Number(process.env.HOLO_THOUGHT_ORG_A_MAX_TOKENS ?? 400),
    },
    thought_organize_r: {
      provider: process.env.HOLO_THOUGHT_ORG_PROVIDER ?? process.env.HOLO_CHAT_PROVIDER ?? "mock",
      model: process.env.HOLO_THOUGHT_ORG_MODEL ?? process.env.HOLO_CHAT_MODEL ?? "holo-mock",
      temperature: Number(process.env.HOLO_THOUGHT_ORG_R_TEMPERATURE ?? 0),
      reasoningEffort: process.env.HOLO_THOUGHT_ORG_R_REASONING_EFFORT ?? "none",
      maxTokens: Number(process.env.HOLO_THOUGHT_ORG_R_MAX_TOKENS ?? 160),
    },
    thought_organize_b: {
      provider: process.env.HOLO_THOUGHT_ORG_PROVIDER ?? process.env.HOLO_CHAT_PROVIDER ?? "mock",
      model: process.env.HOLO_THOUGHT_ORG_MODEL ?? process.env.HOLO_CHAT_MODEL ?? "holo-mock",
      temperature: Number(process.env.HOLO_THOUGHT_ORG_B_TEMPERATURE ?? 0),
      reasoningEffort: process.env.HOLO_THOUGHT_ORG_B_REASONING_EFFORT ?? "none",
      maxTokens: Number(process.env.HOLO_THOUGHT_ORG_B_MAX_TOKENS ?? 600),
    },
    // 想法语义关联 V3（docs/thoughts/plans/2026-09-10-Holo想法本地语义图谱V3-完整实施方案-GLM.md §16.2）：
    // 目标想法 + ≤3 候选主题的最小上下文离散判断（same_thread/related/none/insufficient + 逐字证据）。
    thought_semantic_relate_v1: {
      provider: process.env.HOLO_THOUGHT_SEMANTIC_PROVIDER ?? process.env.HOLO_CHAT_PROVIDER ?? "mock",
      model: process.env.HOLO_THOUGHT_SEMANTIC_MODEL ?? process.env.HOLO_CHAT_MODEL ?? "holo-mock",
      temperature: Number(process.env.HOLO_THOUGHT_SEMANTIC_TEMPERATURE ?? 0),
      reasoningEffort: process.env.HOLO_THOUGHT_SEMANTIC_REASONING_EFFORT ?? "none",
      maxTokens: Number(process.env.HOLO_THOUGHT_SEMANTIC_MAX_TOKENS ?? 1400),
    },
    // 归档类别理解器（2026-10-12 主题双通道·零打扰）：成员证据→类别定义/排除边界。
    // 沿用语义关联同组 env（provider/model 同源），生产零配置；输出短，maxTokens 独立默认。
    thought_category_brief_v1: {
      provider: process.env.HOLO_THOUGHT_SEMANTIC_PROVIDER ?? process.env.HOLO_CHAT_PROVIDER ?? "mock",
      model: process.env.HOLO_THOUGHT_SEMANTIC_MODEL ?? process.env.HOLO_CHAT_MODEL ?? "holo-mock",
      temperature: Number(process.env.HOLO_THOUGHT_SEMANTIC_TEMPERATURE ?? 0),
      reasoningEffort: process.env.HOLO_THOUGHT_SEMANTIC_REASONING_EFFORT ?? "none",
      maxTokens: Number(process.env.HOLO_THOUGHT_CATEGORY_BRIEF_MAX_TOKENS ?? 600),
    },
    // 想法脉络核对（2026-11-16 想法主题与脉络方案 §6 C2）：锚点 × ≤4 候选的独立关系判断。
    // provider/model 跟随聊天通道（显式 env 优先），配对由 routes-provider-model-pairing 测试锁定。
    thought_followup_v1: {
      provider: process.env.HOLO_THOUGHT_FOLLOWUP_PROVIDER ?? process.env.HOLO_CHAT_PROVIDER ?? "mock",
      model: process.env.HOLO_THOUGHT_FOLLOWUP_MODEL ?? process.env.HOLO_CHAT_MODEL ?? "holo-mock",
      temperature: Number(process.env.HOLO_THOUGHT_FOLLOWUP_TEMPERATURE ?? 0),
      reasoningEffort: process.env.HOLO_THOUGHT_FOLLOWUP_REASONING_EFFORT ?? "none",
      // §5 B1：默认输出上限 1200 tokens，独立可关闭
      maxTokens: Number(process.env.HOLO_THOUGHT_FOLLOWUP_MAX_TOKENS ?? 1200),
    },
    // 主题命名/摘要 V3（§4.4/§4.5）：命名是轻量归纳（短输出），摘要是带反复观点的结构化 JSON。
    thought_topic_name_v1: {
      provider: process.env.HOLO_THOUGHT_TOPIC_INSIGHT_PROVIDER ?? process.env.HOLO_CHAT_PROVIDER ?? "mock",
      model: process.env.HOLO_THOUGHT_TOPIC_INSIGHT_MODEL ?? process.env.HOLO_CHAT_MODEL ?? "holo-mock",
      temperature: Number(process.env.HOLO_THOUGHT_TOPIC_INSIGHT_NAME_TEMPERATURE ?? 0.3),
      reasoningEffort: process.env.HOLO_THOUGHT_TOPIC_INSIGHT_REASONING_EFFORT ?? "none",
      maxTokens: Number(process.env.HOLO_THOUGHT_TOPIC_INSIGHT_NAME_MAX_TOKENS ?? 1600),
    },
    thought_topic_summary_v1: {
      provider: process.env.HOLO_THOUGHT_TOPIC_INSIGHT_PROVIDER ?? process.env.HOLO_CHAT_PROVIDER ?? "mock",
      model: process.env.HOLO_THOUGHT_TOPIC_INSIGHT_MODEL ?? process.env.HOLO_CHAT_MODEL ?? "holo-mock",
      temperature: Number(process.env.HOLO_THOUGHT_TOPIC_INSIGHT_SUMMARY_TEMPERATURE ?? 0),
      reasoningEffort: process.env.HOLO_THOUGHT_TOPIC_INSIGHT_REASONING_EFFORT ?? "none",
      maxTokens: Number(process.env.HOLO_THOUGHT_TOPIC_INSIGHT_SUMMARY_MAX_TOKENS ?? 800),
    },
    // 想法按需洞察（2026-09-24 方案 §5.1「帮我想想」）：单条笔记原文 →
    // 具体问题/另一种思路/下一步探索建议，回答区分「你写过的」与「AI 推测」。
    thought_insight_v1: {
      provider: process.env.HOLO_THOUGHT_INSIGHT_PROVIDER ?? process.env.HOLO_CHAT_PROVIDER ?? "mock",
      model: resolveExperienceModel(
        process.env,
        process.env.HOLO_THOUGHT_INSIGHT_MODEL,
        process.env.HOLO_THOUGHT_INSIGHT_PROVIDER ?? process.env.HOLO_CHAT_PROVIDER ?? "mock",
        process.env.HOLO_CHAT_MODEL ?? "holo-mock",
      ),
      temperature: Number(process.env.HOLO_THOUGHT_INSIGHT_TEMPERATURE ?? 0.4),
      reasoningEffort: process.env.HOLO_THOUGHT_INSIGHT_REASONING_EFFORT ?? "low",
      maxTokens: Number(process.env.HOLO_THOUGHT_INSIGHT_MAX_TOKENS ?? 900),
    },
    category_pattern_induction: {
      provider: process.env.HOLO_CATEGORY_INDUCTION_PROVIDER ?? process.env.HOLO_CHAT_PROVIDER ?? "mock",
      model: process.env.HOLO_CATEGORY_INDUCTION_MODEL ?? process.env.HOLO_CHAT_MODEL ?? "holo-mock",
      temperature: Number(process.env.HOLO_CATEGORY_INDUCTION_TEMPERATURE ?? 0.2),
      maxTokens: Number(process.env.HOLO_CATEGORY_INDUCTION_MAX_TOKENS ?? 2048),
      // §reasoning-budget（2026-10-09 全量补档）：跨周期归纳是复杂任务，low 档保归纳质量
      // （与 memory_cross_domain_fusion 同级），仅规避满档默认值。
      reasoningEffort: process.env.HOLO_CATEGORY_INDUCTION_REASONING_EFFORT ?? "low",
    },
    // 账单智能导入（docs/plans/2026-08-17-finance-bill-import-ai-plan.md §5）：
    // 两个 purpose 都只输出短结构化 JSON（列号指认 / 科目路径指认），无多步推理需求，
    // 与 thought_organization 同机制配 reasoningEffort=none。
    bill_column_mapping: {
      provider: process.env.HOLO_BILL_COLUMN_PROVIDER ?? process.env.HOLO_CHAT_PROVIDER ?? "mock",
      model: process.env.HOLO_BILL_COLUMN_MODEL ?? process.env.HOLO_CHAT_MODEL ?? "holo-mock",
      temperature: Number(process.env.HOLO_BILL_COLUMN_TEMPERATURE ?? 0),
      reasoningEffort: process.env.HOLO_BILL_COLUMN_REASONING_EFFORT ?? "none",
      maxTokens: Number(process.env.HOLO_BILL_COLUMN_MAX_TOKENS ?? 1024),
    },
    bill_categorization: {
      provider: process.env.HOLO_BILL_CATEGORIZATION_PROVIDER ?? process.env.HOLO_CHAT_PROVIDER ?? "mock",
      model: process.env.HOLO_BILL_CATEGORIZATION_MODEL ?? process.env.HOLO_CHAT_MODEL ?? "holo-mock",
      temperature: Number(process.env.HOLO_BILL_CATEGORIZATION_TEMPERATURE ?? 0.2),
      reasoningEffort: process.env.HOLO_BILL_CATEGORIZATION_REASONING_EFFORT ?? "none",
      maxTokens: Number(process.env.HOLO_BILL_CATEGORIZATION_MAX_TOKENS ?? 4096),
      // 一次整年账单的科目匹配会连续打 10~30 次调用，限流桶放宽到与 agent_loop 同档。
      requestLimits: {
        perMinute: Number(process.env.HOLO_BILL_CATEGORIZATION_REQUESTS_PER_MINUTE ?? 30),
        perDay: Number(process.env.HOLO_BILL_CATEGORIZATION_REQUESTS_PER_DAY ?? 300),
      },
    },
    // 截图识别记账（2026-09-09 方案 §5）：视觉抽取单次调用。DeepSeek 视觉通道
    //（2026-09-09 东林拍板定版 DeepSeek 不换模型，2026-09-23 代码默认值与生产 env 对齐，
    // 删掉误导性的 qwen3-vl-plus 默认）。钥匙独立于主 DEEPSEEK_API_KEY，避免视觉实验
    // 模型与主聊天通道互相牵连。
    // §model-rename（2026-10-09）：deepseek-v4-flash-vision-exp 已随 V4 系下线、被官方「暂时」
    // 路由到 V4.1 Flash——正名 deepseek-flash（V4.1 原生多模态，image_url 格式不变，
    // 实测识别正常且 effort=none 思考归零与旧通道一致）。
    vision_extraction: {
      provider: process.env.HOLO_VISION_EXTRACTION_PROVIDER ?? "deepseek-vision",
      model: process.env.HOLO_VISION_EXTRACTION_MODEL ?? "deepseek-flash",
      temperature: Number(process.env.HOLO_VISION_EXTRACTION_TEMPERATURE ?? 0),
      // 6000：为多商品购物小账 JSON（最长 60 条明细）留足输出余量，同时保持 deepseek-flash + reasoningEffort=none。
      maxTokens: Number(process.env.HOLO_VISION_EXTRACTION_MAX_TOKENS ?? 6000),
      // 思考档位 none：单步感知任务不需要多步推理（同 intent §reasoning-off 先例，
      // 实测关思考快 2-3 倍质量不掉）。与生产 env 对齐，env 仍可调档。
      reasoningEffort: process.env.HOLO_VISION_EXTRACTION_REASONING_EFFORT ?? "none",
      requestLimits: {
        perMinute: Number(process.env.HOLO_VISION_REQUESTS_PER_MINUTE ?? 10),
        perDay: Number(process.env.HOLO_VISION_REQUESTS_PER_DAY ?? 150),
      },
    },
    // 全能截图捕捉（2026-11-30）：账单 + 任务待办 + 想法灵感统一端点；
    // 严格沿用 deepseek-flash + reasoningEffort=none 降延迟与成本红线。
    vision_capture: {
      provider: process.env.HOLO_VISION_CAPTURE_PROVIDER ?? process.env.HOLO_VISION_EXTRACTION_PROVIDER ?? "deepseek-vision",
      model: process.env.HOLO_VISION_CAPTURE_MODEL ?? process.env.HOLO_VISION_EXTRACTION_MODEL ?? "deepseek-flash",
      temperature: Number(process.env.HOLO_VISION_CAPTURE_TEMPERATURE ?? 0),
      maxTokens: Number(process.env.HOLO_VISION_CAPTURE_MAX_TOKENS ?? 6000),
      reasoningEffort: process.env.HOLO_VISION_CAPTURE_REASONING_EFFORT ?? "none",
      requestLimits: {
        perMinute: Number(process.env.HOLO_VISION_CAPTURE_REQUESTS_PER_MINUTE ?? process.env.HOLO_VISION_REQUESTS_PER_MINUTE ?? 10),
        perDay: Number(process.env.HOLO_VISION_CAPTURE_REQUESTS_PER_DAY ?? process.env.HOLO_VISION_REQUESTS_PER_DAY ?? 150),
      },
    },
    // 购物小账明细专路（方案 A 二阶段异步拆解，2026-12-20）：极限瘦身短键输出，仅提商品清单。
    // 严格沿用 deepseek-flash + reasoningEffort=none 降延迟与成本红线。
    vision_line_items: {
      provider: process.env.HOLO_VISION_LINE_ITEMS_PROVIDER ?? process.env.HOLO_VISION_EXTRACTION_PROVIDER ?? "deepseek-vision",
      model: process.env.HOLO_VISION_LINE_ITEMS_MODEL ?? process.env.HOLO_VISION_EXTRACTION_MODEL ?? "deepseek-flash",
      temperature: Number(process.env.HOLO_VISION_LINE_ITEMS_TEMPERATURE ?? 0),
      maxTokens: Number(process.env.HOLO_VISION_LINE_ITEMS_MAX_TOKENS ?? 3500),
      reasoningEffort: process.env.HOLO_VISION_LINE_ITEMS_REASONING_EFFORT ?? "none",
      requestLimits: {
        perMinute: Number(process.env.HOLO_VISION_LINE_ITEMS_REQUESTS_PER_MINUTE ?? process.env.HOLO_VISION_REQUESTS_PER_MINUTE ?? 10),
        perDay: Number(process.env.HOLO_VISION_LINE_ITEMS_REQUESTS_PER_DAY ?? process.env.HOLO_VISION_REQUESTS_PER_DAY ?? 150),
      },
    },
    // 深度报告 C 方案（2026-11-07 设计）：writer/checker 与 agent_loop 同档；
    // writer 单次输出约 1-2 千字、实测 20-60s，默认超时放宽到 120s（provider 支持按调用覆盖）
    // maxTokens 8192（2026-11-21）：11-20 切 deepseek-flash 后 reasoning 思维链变长，
    // 4096 被草稿吃满导致 content 为空（EMPTY_MODEL_OUTPUT，ai_call_logs 实测
    // writer reasoning 2989 / checker reasoning 4096 全额），同 replay_digest 坑
    deep_report_writer: {
      ...deepReportTarget("WRITER"),
      temperature: Number(process.env.HOLO_DEEP_REPORT_WRITER_TEMPERATURE ?? 0.2),
      maxTokens: Number(process.env.HOLO_DEEP_REPORT_WRITER_MAX_TOKENS ?? 8192),
      reasoningEffort: process.env.HOLO_DEEP_REPORT_WRITER_REASONING_EFFORT ?? "medium",
      timeoutMs: Number(process.env.HOLO_DEEP_REPORT_WRITER_TIMEOUT_MS ?? 120_000),
      requestLimits: {
        perMinute: Number(process.env.HOLO_AGENT_LOOP_REQUESTS_PER_MINUTE ?? 60),
        perDay: Number(process.env.HOLO_AGENT_LOOP_REQUESTS_PER_DAY ?? 500),
      },
    },
    deep_report_checker: {
      ...deepReportTarget("CHECKER"),
      temperature: Number(process.env.HOLO_DEEP_REPORT_CHECKER_TEMPERATURE ?? 0),
      maxTokens: Number(process.env.HOLO_DEEP_REPORT_CHECKER_MAX_TOKENS ?? 16384),
      reasoningEffort: process.env.HOLO_DEEP_REPORT_CHECKER_REASONING_EFFORT ?? "low",
      timeoutMs: Number(process.env.HOLO_DEEP_REPORT_CHECKER_TIMEOUT_MS ?? 120_000),
      requestLimits: {
        perMinute: Number(process.env.HOLO_AGENT_LOOP_REQUESTS_PER_MINUTE ?? 60),
        perDay: Number(process.env.HOLO_AGENT_LOOP_REQUESTS_PER_DAY ?? 500),
      },
    },
    agent_loop: {
      provider: process.env.HOLO_AGENT_LOOP_PROVIDER ?? process.env.HOLO_CHAT_PROVIDER ?? "mock",
      model: process.env.HOLO_AGENT_LOOP_MODEL ?? process.env.HOLO_CHAT_MODEL ?? "holo-mock",
      // §depth: 分析深度 v21——温度放宽到 0.2（与 analysis_prompt 对齐，表达不死板）；
      // effort low→medium：实测（scripts/agent-effort-benchmark.mjs，2026-08-19）v4-flash
      // 下 medium 与 low 耗时几乎无差（均 ~300ms，无 30s 网关风险），思维链显著更长，
      // 深度分析是低频高价值场景，没有为延迟压档的理由。
      temperature: Number(process.env.HOLO_AGENT_LOOP_TEMPERATURE ?? 0.2),
      // §reasoning-budget: medium 档思维链实测 8.6k-12.2k 字，单轮 completion 可达 ~7k tok；
      // 8192 有 finish_reason=length 截断风险（replayDigest 同型坑），提至 16384。
      maxTokens: Number(process.env.HOLO_AGENT_LOOP_MAX_TOKENS ?? 16384),
      reasoningEffort: process.env.HOLO_AGENT_LOOP_REASONING_EFFORT ?? "medium",
      requestLimits: {
        perMinute: Number(process.env.HOLO_AGENT_LOOP_REQUESTS_PER_MINUTE ?? 60),
        perDay: Number(process.env.HOLO_AGENT_LOOP_REQUESTS_PER_DAY ?? 500),
      },
    },
    // 深度分析专用模型通道（2026-11-10 东林拍板：只把云端深度分析切 deepseek-flash，
    // 聊天/本地 Agent 等其他 agent_loop 消费者不跟随）。未配置
    // HOLO_CLOUD_DEEP_ANALYSIS_PROVIDER 时为 null，执行器回退 agent_loop 路由，
    // 行为与旧版完全一致；回滚=删 env 两行重建容器，不用发版。
    // 未配置时整个键不存在（值 null 会打崩遍历 routes 的既有测试与管理端序列化）
    ...(process.env.HOLO_CLOUD_DEEP_ANALYSIS_PROVIDER
      ? {
        cloudDeepAnalysis: {
          provider: process.env.HOLO_CLOUD_DEEP_ANALYSIS_PROVIDER,
          model: process.env.HOLO_CLOUD_DEEP_ANALYSIS_MODEL ?? "deepseek-flash",
          temperature: Number(process.env.HOLO_CLOUD_DEEP_ANALYSIS_TEMPERATURE
            ?? process.env.HOLO_AGENT_LOOP_TEMPERATURE ?? 0.2),
          maxTokens: Number(process.env.HOLO_CLOUD_DEEP_ANALYSIS_MAX_TOKENS
            ?? process.env.HOLO_AGENT_LOOP_MAX_TOKENS ?? 16384),
          reasoningEffort: process.env.HOLO_CLOUD_DEEP_ANALYSIS_REASONING_EFFORT
            ?? process.env.HOLO_AGENT_LOOP_REASONING_EFFORT ?? "medium",
        },
      }
      : {}),
    // HoloAI「一个发现」两阶段（2026-10-23 实施包 §4 预算初值 生成 ≤3072、核验 ≤2048；1.1.5 S7 起生成 ≤8192 含思考草稿）；
    // 输入 16k 总上限由 backgroundCostGuard.maxInputBytes + 端点 96KiB body 闸共同兜底。
    // 专用控制器调用，通用 chat 端点显式拒绝这两个 purpose（防旁路，见 app.js）。
    // 1.1.5 S8：provider/model 经 discoveryRouteTarget 选取——显式 env 优先，否则跟随聊天通道（同 HoloAI 其他功能）。
    discovery_candidate_v1: {
      ...discoveryRouteTarget(process.env, "CANDIDATE"),
      temperature: Number(process.env.HOLO_DISCOVERY_CANDIDATE_TEMPERATURE ?? 0.3),
      // 1.1.5 S7：3072 → 8192。deepseek-chat 在 reasoning_effort=low 下草稿与正文共用 max_tokens
      //（qwen3.7-flash 经 DashScope 时 max_tokens 只限正文，生产实测 completion 达 8182 而上限 3072）：
      // 2026-11-02 真机 20:32 成功 2817（草稿 1913），21:08 顶到 3072 截断（TRUNCATED_MODEL_RESPONSE）；
      // r17 试评亦有一次恰好 3072。正文本身 p50≈750，8192 给草稿留足余量；异步取件下多出的耗时用户无感。
      maxTokens: Number(process.env.HOLO_DISCOVERY_CANDIDATE_MAX_TOKENS ?? 8192),
      // 候选生成含跨材料联系判断，low 档保结构化质量（与 cross_domain_fusion 同级）。
      reasoningEffort: process.env.HOLO_DISCOVERY_CANDIDATE_REASONING_EFFORT ?? "low",
      requestLimits: {
        perMinute: Number(process.env.HOLO_DISCOVERY_REQUESTS_PER_MINUTE ?? 4),
        perDay: Number(process.env.HOLO_DISCOVERY_REQUESTS_PER_DAY ?? 40),
      },
    },
    discovery_verify_v1: {
      ...discoveryRouteTarget(process.env, "VERIFY"),
      temperature: Number(process.env.HOLO_DISCOVERY_VERIFY_TEMPERATURE ?? 0),
      // 4096（2026-10-23 试评修复）：上游 deepseek-chat 已路由为推理模型（deepseek-flash），
      // 2048 时 reasoning 可独吃全部输出预算导致 content 空（试评 4/54 判决 finish=length，
      // 05 §4.6 禁重试即本批终止）。与 replayDigest/insight 同型修复先例。
      maxTokens: Number(process.env.HOLO_DISCOVERY_VERIFY_MAX_TOKENS ?? 4096),
      // 核验是支持度判断（宁可 reject 不可放水）。effort=none（2026-10-23 试评修复）：
      // 逐句支持度判断不需要长思考，none 档把输出预算全部留给判决 JSON；
      // 若后续观察到判级质量下降，可经 env 调回 low。
      reasoningEffort: process.env.HOLO_DISCOVERY_VERIFY_REASONING_EFFORT ?? "none",
      requestLimits: {
        perMinute: Number(process.env.HOLO_DISCOVERY_REQUESTS_PER_MINUTE ?? 4),
        perDay: Number(process.env.HOLO_DISCOVERY_REQUESTS_PER_DAY ?? 40),
      },
    },
    // v3 选题+文案填空（2026-11-08）：一次调用，输入 ≤30 条形状摘要（无金额无数值），
    // 输出选中观察 + 带空位模板。跟随聊天通道路由（显式 env 优先）。
    discovery_topic_v1: {
      ...discoveryRouteTarget(process.env, "TOPIC"),
      temperature: Number(process.env.HOLO_DISCOVERY_TOPIC_TEMPERATURE ?? 0.5),
      // 输出=一个选择+两段短模板，2048 富余（含 qwen dashscope 正文与草稿分离口径）。
      maxTokens: Number(process.env.HOLO_DISCOVERY_TOPIC_MAX_TOKENS ?? 2048),
      // 选择+短文案不需要长思考；none 档把预算全留给 JSON（同 verify 教训）。
      reasoningEffort: process.env.HOLO_DISCOVERY_TOPIC_REASONING_EFFORT ?? "none",
      requestLimits: {
        perMinute: Number(process.env.HOLO_DISCOVERY_TOPIC_REQUESTS_PER_MINUTE ?? 2),
        perDay: Number(process.env.HOLO_DISCOVERY_TOPIC_REQUESTS_PER_DAY ?? 5),
      },
    },
    // v4 洞察化（2026-11-20 方案 02-B1）：画像+特征+意图 → 一条及格线洞察。
    // 模型与 portrait_synthesis 同档（Flash 档）；reasoning=low——none 档会输出坏 JSON
    // （02-B1 明示）；每设备每天 ≤3 次（每天一条 + 重试余量）。
    discovery_insight_v2: {
      provider: process.env.HOLO_DISCOVERY_INSIGHT_PROVIDER
        ?? process.env.HOLO_PORTRAIT_SYNTHESIS_PROVIDER
        ?? process.env.HOLO_UNDERSTANDING_PROVIDER
        ?? process.env.HOLO_CHAT_PROVIDER ?? "mock",
      model: resolveExperienceModel(
        process.env,
        process.env.HOLO_DISCOVERY_INSIGHT_MODEL,
        process.env.HOLO_DISCOVERY_INSIGHT_PROVIDER
          ?? process.env.HOLO_PORTRAIT_SYNTHESIS_PROVIDER
          ?? process.env.HOLO_UNDERSTANDING_PROVIDER
          ?? process.env.HOLO_CHAT_PROVIDER ?? "mock",
        process.env.HOLO_PORTRAIT_SYNTHESIS_MODEL
          ?? process.env.HOLO_UNDERSTANDING_MODEL
          ?? process.env.HOLO_CHAT_MODEL ?? "holo-mock",
      ),
      temperature: Number(process.env.HOLO_DISCOVERY_INSIGHT_TEMPERATURE ?? 0.4),
      // 输出=一个 selected 对象（≤90 字正文+≤3 条证据模板），2048 富余。
      maxTokens: Number(process.env.HOLO_DISCOVERY_INSIGHT_MAX_TOKENS ?? 2048),
      reasoningEffort: process.env.HOLO_DISCOVERY_INSIGHT_REASONING_EFFORT ?? "low",
      requestLimits: {
        perMinute: Number(process.env.HOLO_DISCOVERY_INSIGHT_REQUESTS_PER_MINUTE ?? 1),
        perDay: Number(process.env.HOLO_DISCOVERY_INSIGHT_REQUESTS_PER_DAY ?? 3),
      },
    },
  },
  // HoloAI「一个发现」服务端总开关与预算初值（2026-10-23 实施包 §3/§4）。
  // enabled 默认 false：kill switch——质量或成本问题时改 env 重启即全量停新调用（T49）。
  discovery: {
    enabled: process.env.HOLO_DISCOVERY_ENABLED === "true",
    // v3 选题端点独立灰度闸（2026-11-08 方案）：与旧批链路开关互不影响；
    // 旧 enabled 已关闸退役，新端点单独放量。回退=env 改 false 重启。
    topicEnabled: process.env.HOLO_DISCOVERY_TOPIC_ENABLED === "true",
    // v4 洞察灰度闸（2026-11-20 方案 02-B5）：默认 false；关闭时 discovery_insight_v2
    // 返回 noneReason="disabled"，iOS 回落 v3 链路。回退=env 改 false 重启。
    insightV2Enabled: process.env.HOLO_DISCOVERY_INSIGHT_V2_ENABLED === "true",
    // 预算墙（2026-11-21 东林拍板）：按「实际送达的卡」计数，7 天滚动窗口；
    // 撞墙返回 noneReason="quota_exhausted"（不调上游、iOS 不回落 v3、展示升级引导）。
    insightFreeWeekly: Number(process.env.HOLO_DISCOVERY_INSIGHT_FREE_WEEKLY ?? 1),
    insightPlusWeekly: Number(process.env.HOLO_DISCOVERY_INSIGHT_PLUS_WEEKLY ?? 5),
    topicMaxCandidates: Number(process.env.HOLO_DISCOVERY_TOPIC_MAX_CANDIDATES ?? 30),
    policyVersion: process.env.HOLO_DISCOVERY_POLICY_VERSION ?? "v1",
    allowedDomains: ["thought", "task", "habit"],
    runsPerDay: Number(process.env.HOLO_DISCOVERY_RUNS_PER_DAY ?? 1),
    // 03 §3.5：body 上限 96KiB；输入 16k token 总上限在 backgroundCostGuard.maxInputBytes 兜底
    maxBodyBytes: Number(process.env.HOLO_DISCOVERY_MAX_BODY_BYTES ?? 96 * 1024),
    leaseSeconds: Number(process.env.HOLO_DISCOVERY_LEASE_SECONDS ?? 600),
    inputBudgetTokens: Number(process.env.HOLO_DISCOVERY_INPUT_BUDGET_TOKENS ?? 16_384),
    responseFormat: process.env.HOLO_DISCOVERY_RESPONSE_FORMAT === "none" ? null : { type: "json_object" },
    // 1.1.5 S6：服务端原因失败（格式三连败/上游错误/作业中断/核验失败）不烧当天名额，
    // 同一上海日最多尝试 attemptsPerDay 次（成本上限 ≈ 3×3×¥0.02/人/天，另有全局后台预算兜底）
    attemptsPerDay: Number(process.env.HOLO_DISCOVERY_ATTEMPTS_PER_DAY ?? 3),
    // 1.1.5 S3/S4：候选异步作业。启动后 run 租约延长到 asyncLeaseSeconds（客户端在此期间取件+核验），
    // 结果 AES-256-GCM 落库（密钥默认复用云端分析密钥，经 HKDF 域隔离派生；缺失则异步端点 503、
    // capabilities.features.asyncCandidates=false，客户端回落同步端点）
    asyncLeaseSeconds: Number(process.env.HOLO_DISCOVERY_ASYNC_LEASE_SECONDS ?? 24 * 3600),
    pollAfterSeconds: Number(process.env.HOLO_DISCOVERY_POLL_AFTER_SECONDS ?? 3),
    pollRequestsPerMinute: Number(process.env.HOLO_DISCOVERY_POLL_REQUESTS_PER_MINUTE ?? 30),
    pollRequestsPerDay: Number(process.env.HOLO_DISCOVERY_POLL_REQUESTS_PER_DAY ?? 600),
    jobEncryptionKey: process.env.HOLO_DISCOVERY_JOB_ENCRYPTION_KEY
      ?? process.env.HOLO_CLOUD_ANALYSIS_ENCRYPTION_KEY ?? "",
  },
  providers: {
    deepseek: {
      type: "openai-compatible",
      baseURL: process.env.DEEPSEEK_BASE_URL ?? "https://api.deepseek.com",
      apiKey: process.env.DEEPSEEK_API_KEY,
    },
    // 截图识别专用 DeepSeek 通道（2026-09-09 东林拍板走 DeepSeek 视觉模型，2026-10-09 正名
    // deepseek-flash，V4.1 原生多模态）：
    // 钥匙独立于主 DEEPSEEK_API_KEY，避免视觉实验模型与主聊天通道互相牵连。
    "deepseek-vision": {
      type: "openai-compatible",
      baseURL: process.env.DEEPSEEK_VISION_BASE_URL ?? process.env.DEEPSEEK_BASE_URL ?? "https://api.deepseek.com",
      apiKey: process.env.DEEPSEEK_VISION_API_KEY ?? process.env.DEEPSEEK_API_KEY,
    },
    qwen: {
      embeddingBatchSize: 10,
      type: "openai-compatible",
      baseURL: process.env.QWEN_BASE_URL ?? "https://dashscope.aliyuncs.com/compatible-mode/v1",
      // QWEN_BASE_URL 默认就是 DashScope 兼容模式，生产只配了 DASHSCOPE_API_KEY（ASR 在用），
      // 缺 QWEN_API_KEY 时回退同一把钥匙。（截图识别已定版 DeepSeek，不走 qwen 通道。）
      apiKey: process.env.QWEN_API_KEY ?? process.env.DASHSCOPE_API_KEY,
    },
    moonshot: {
      type: "openai-compatible",
      baseURL: process.env.MOONSHOT_BASE_URL ?? "https://api.moonshot.cn/v1",
      apiKey: process.env.MOONSHOT_API_KEY,
    },
    zhipu: {
      type: "openai-compatible",
      baseURL: process.env.ZHIPU_BASE_URL ?? "https://open.bigmodel.cn/api/paas/v4",
      apiKey: process.env.ZHIPU_API_KEY,
    },
  },
  asr: {
    provider: process.env.HOLO_ASR_PROVIDER ?? "mock",
    dashscopeApiKey: process.env.DASHSCOPE_API_KEY,
    dashscopeHttpURL: process.env.DASHSCOPE_ASR_HTTP_URL
      ?? "https://dashscope.aliyuncs.com/api/v1/services/aigc/multimodal-generation/generation",
    dashscopeWebSocketURL: process.env.DASHSCOPE_ASR_WEBSOCKET_URL ?? "wss://dashscope.aliyuncs.com/api-ws/v1/realtime",
    model: process.env.DASHSCOPE_ASR_MODEL ?? "qwen3-asr-flash",
    language: process.env.DASHSCOPE_ASR_LANGUAGE ?? "zh",
    // 自动语种识别：默认开启，避免强锁纯中文导致中英混说词汇被强转谐音错字。
    autoLanguage: process.env.DASHSCOPE_ASR_AUTO_LANGUAGE !== "false",
    // 逆文本归一化（ITN）：将口述数字/时间/单位规范化为书面形式。
    enableItn: process.env.DASHSCOPE_ASR_ENABLE_ITN !== "false",
    sampleRate: Number(process.env.DASHSCOPE_ASR_SAMPLE_RATE ?? 16_000),
    // 中文数字智能归一化：计数场景（二十元→20元）转阿拉伯数字，成语/概数保留中文。
    // 默认开启，设 HOLO_ASR_CHINESE_NUMBER_CONVERSION=false 可关闭。
    chineseNumberConversionEnabled: process.env.HOLO_ASR_CHINESE_NUMBER_CONVERSION !== "false",
  },
  admin: {
    token: process.env.HOLO_ADMIN_TOKEN ?? "",
    username: process.env.HOLO_ADMIN_USERNAME ?? "admin",
    password: process.env.HOLO_ADMIN_PASSWORD ?? "",
    sessionSecret: process.env.HOLO_ADMIN_SESSION_SECRET ?? "",
    logMaxEntries: Number(process.env.HOLO_ADMIN_LOG_MAX_ENTRIES ?? 200),
    logDetailMaxChars: Number(process.env.HOLO_ADMIN_LOG_DETAIL_MAX_CHARS ?? 20_000),
  },
  aiCallLogs: {
    enabled: process.env.HOLO_AI_CALL_LOGS_ENABLED !== "false",
  },
  subscription: {
    appleVerificationMode: process.env.HOLO_APPLE_VERIFICATION_MODE ?? "disabled",
    // 同一笔购买（originalTransactionId）最多绑定的设备数（2026-10-31 审计 D2：
    // JWS 不记名，无上限时一份 Plus 凭证可解锁任意多台设备且各享完整配额）
    deviceLimit: Math.max(1, Number(process.env.HOLO_SUBSCRIPTION_DEVICE_LIMIT ?? 3) || 3),
    // 订阅乱序保护（2026-12-22 P1-01）：enforce = 旧交易晚到不覆盖较新权益；
    // shadow = 只记录差异、仍按旧行为覆盖（回滚开关）
    outOfOrderPolicy: process.env.HOLO_SUBSCRIPTION_OUT_OF_ORDER_POLICY ?? "enforce",
    // production 验单的苹果凭据（mode=production 时首次验单前必须配齐，缺失报 503）：
    // 密钥来自 App Store Connect 的 In-App Purchase key（.p8），二选一：内联 PEM 或文件路径。
    apple: {
      bundleId: process.env.HOLO_APPLE_BUNDLE_ID ?? "com.tangyuxuan.holo-app",
      bundleIds: parseAllowedAppleBundleIds(
        process.env.HOLO_APPLE_BUNDLE_IDS,
        process.env.HOLO_APPLE_BUNDLE_ID ?? "com.tangyuxuan.holo-app",
      ),
      appAppleId: Number(process.env.HOLO_APPLE_APP_APPLE_ID ?? 0) || 0,
      macAppAppleId: Number(process.env.HOLO_APPLE_MAC_APP_APPLE_ID ?? 0) || 0,
      issuerId: process.env.HOLO_APPLE_ISSUER_ID ?? "",
      keyId: process.env.HOLO_APPLE_KEY_ID ?? "",
      privateKeyPem: process.env.HOLO_APPLE_PRIVATE_KEY_PEM ?? "",
      privateKeyPath: process.env.HOLO_APPLE_KEY_PATH ?? "",
    },
  },
  // AI 内容安全审核（App Store Guideline 1.2）：阿里云文本审核增强版。
  // 未配置 AccessKey 时降级放行，配置后自动生效。
  moderation: {
    enabled: process.env.HOLO_MODERATION_ENABLED !== "false",
    accessKeyId: process.env.ALIBABA_CLOUD_ACCESS_KEY_ID ?? "",
    accessKeySecret: process.env.ALIBABA_CLOUD_ACCESS_KEY_SECRET ?? "",
    endpoint: process.env.HOLO_MODERATION_ENDPOINT ?? "green-cip.cn-shanghai.aliyuncs.com",
    service: process.env.HOLO_MODERATION_SERVICE ?? "chat_detection_pro",
  },
  // 产品埋点（2026-10-19 自建方案）：匿名使用事件收集总开关。关闭时端点收下
  // 事件但即弃（2xx accepted:0），客户端清队列——env 可不发版全量关停收集。
  productAnalytics: {
    enabled: process.env.HOLO_PRODUCT_ANALYTICS_ENABLED !== "false",
  },
  // 想法自动整理 V2（方案 §6.3 默认工程预算；服务器执行，客户端不可提升）。
  // privacyVerified：供应商留存证据（缓存/日志/审核边界）经人工核实后由 env 显式开启；
  // 未核实 + 非 mock provider 时端点返回 PRIVACY_ROUTE_UNVERIFIED，不发送任何数据。
  thoughtOrganize: {
    enabled: process.env.HOLO_THOUGHT_ORGANIZE_ENABLED !== "false",
    privacyVerified: process.env.HOLO_THOUGHT_ORG_PRIVACY_VERIFIED === "true",
    deadlineMs: Number(process.env.HOLO_THOUGHT_ORG_DEADLINE_MS ?? 60_000),
    catalog: {
      fullCharBudget: Number(process.env.HOLO_THOUGHT_ORG_CATALOG_FULL_CHAR_BUDGET ?? 18_000),
      nameCharBudget: Number(process.env.HOLO_THOUGHT_ORG_CATALOG_NAME_CHAR_BUDGET ?? 12_000),
    },
    budgets: {
      perTaskMaxCNY: Number(process.env.HOLO_THOUGHT_ORG_TASK_MAX_CNY ?? 0.03),
      perSubjectDailyCNY: Number(process.env.HOLO_THOUGHT_ORG_DAILY_MAX_CNY ?? 0.20),
      moderationPerCallCNY: Number(process.env.HOLO_THOUGHT_ORG_MODERATION_CNY ?? 0.0005),
    },
    // 定价基准：DeepSeek V4 Flash 高峰未命中输入 ¥3/M、输出 ¥9/M（方案 §6.3 实价，env 可随路由调整）
    pricing: {
      inputPerMillionCNY: Number(process.env.HOLO_THOUGHT_ORG_INPUT_PRICE ?? 3),
      outputPerMillionCNY: Number(process.env.HOLO_THOUGHT_ORG_OUTPUT_PRICE ?? 9),
    },
    requestLimits: {
      perMinute: Number(process.env.HOLO_THOUGHT_ORG_REQUESTS_PER_MINUTE ?? 20),
      perDay: Number(process.env.HOLO_THOUGHT_ORG_REQUESTS_PER_DAY ?? 500),
    },
  },
  // 想法语义关联 V3：独立预算/限流（不占对话与整理额度，方案 §21）
  thoughtSemanticRelate: {
    enabled: process.env.HOLO_THOUGHT_SEMANTIC_ENABLED !== "false",
    privacyVerified: process.env.HOLO_THOUGHT_SEMANTIC_PRIVACY_VERIFIED === "true",
    deadlineMs: Number(process.env.HOLO_THOUGHT_SEMANTIC_DEADLINE_MS ?? 30_000),
    budgets: {
      perSubjectDailyCNY: Number(process.env.HOLO_THOUGHT_SEMANTIC_DAILY_MAX_CNY ?? 0), // 保留费用台账，不以日预算阻断整理
      moderationPerCallCNY: Number(process.env.HOLO_THOUGHT_SEMANTIC_MODERATION_CNY ?? 0.0005),
    },
    pricing: {
      inputPerMillionCNY: Number(process.env.HOLO_THOUGHT_SEMANTIC_INPUT_PRICE ?? 3),
      outputPerMillionCNY: Number(process.env.HOLO_THOUGHT_SEMANTIC_OUTPUT_PRICE ?? 9),
    },
    requestLimits: {
      perMinute: Number(process.env.HOLO_THOUGHT_SEMANTIC_REQUESTS_PER_MINUTE ?? 20),
      perDay: Number(process.env.HOLO_THOUGHT_SEMANTIC_REQUESTS_PER_DAY ?? 0),
    },
    // 语义关联输出预算（2026-12-21 执行包 A · 3.2）：按候选数有界放宽，见 semanticRelateOutputBudget.js。
    // 默认值依据：紧凑输出下每个正向归属 ≈ JSON 键名 45 + 两段 40 字证据 ≈ 135 token，留到 150；
    // 12 候选 = 80 + 150×12 = 1880 < 硬顶 2400。≤8 候选时不放宽（1880 之前仍用路由 1400）。
    outputBudget: {
      perCandidateTokens: Number(process.env.HOLO_THOUGHT_SEMANTIC_PER_CANDIDATE_TOKENS ?? 150),
      overheadTokens: Number(process.env.HOLO_THOUGHT_SEMANTIC_OVERHEAD_TOKENS ?? 80),
      hardCapTokens: Number(process.env.HOLO_THOUGHT_SEMANTIC_HARD_CAP_TOKENS ?? 2400),
    },
  },
  // 想法归类 schema 4（类别规则层，2026-11-16 方案 §4 A2/W1）：独立灰度闸，默认关闭。
  // 关闭时 schema 4 请求按稳定错误码拒绝，schema 1/2/3 完全不读此开关。
  thoughtScopeRules: {
    enabled: process.env.HOLO_THOUGHT_SCOPE_RULES_ENABLED === "true",
  },
  // 想法脉络核对（2026-11-16 方案 §6 C2 / §2 A13）：独立灰度闸，默认 false——
  // 服务端暗开 + 客户端试点双成立才可出网。privacyVerified：供应商留存证据经人工
  // 核实后 env 显式开启；未核实 + 非 mock provider 时端点返回 PRIVACY_ROUTE_UNVERIFIED。
  // pilotSubjects：试点白名单 = 服务端解析的可信主体 SHA-256（backgroundSubject 口径），
  // 客户端自报设备 ID 不算数；空数组 = 无试点主体（能力口 followupVersion 恒 0）。
  thoughtFollowup: {
    enabled: process.env.HOLO_THOUGHT_FOLLOWUP_ENABLED === "true",
    privacyVerified: process.env.HOLO_THOUGHT_FOLLOWUP_PRIVACY_VERIFIED === "true",
    pilotSubjects: csv(process.env.HOLO_THOUGHT_ORGANIZATION_PILOT_SUBJECTS ?? ""),
    deadlineMs: Number(process.env.HOLO_THOUGHT_FOLLOWUP_DEADLINE_MS ?? 30_000),
    budgets: {
      perSubjectDailyCNY: Number(process.env.HOLO_THOUGHT_FOLLOWUP_DAILY_MAX_CNY ?? 0),
      moderationPerCallCNY: Number(process.env.HOLO_THOUGHT_FOLLOWUP_MODERATION_CNY ?? 0.0005),
    },
    pricing: {
      inputPerMillionCNY: Number(process.env.HOLO_THOUGHT_FOLLOWUP_INPUT_PRICE ?? 3),
      outputPerMillionCNY: Number(process.env.HOLO_THOUGHT_FOLLOWUP_OUTPUT_PRICE ?? 9),
    },
    requestLimits: {
      perMinute: Number(process.env.HOLO_THOUGHT_FOLLOWUP_REQUESTS_PER_MINUTE ?? 4),
      perDay: Number(process.env.HOLO_THOUGHT_FOLLOWUP_REQUESTS_PER_DAY ?? 12),
    },
  },
  // 主题命名/摘要 V3：两端点共享预算池（Phase 5 低频事件），限流各自独立桶
  thoughtTopicInsight: {
    enabled: process.env.HOLO_THOUGHT_TOPIC_INSIGHT_ENABLED !== "false",
    privacyVerified: process.env.HOLO_THOUGHT_TOPIC_INSIGHT_PRIVACY_VERIFIED === "true",
    deadlineMs: Number(process.env.HOLO_THOUGHT_TOPIC_INSIGHT_DEADLINE_MS ?? 30_000),
    budgets: {
      perSubjectDailyCNY: Number(process.env.HOLO_THOUGHT_TOPIC_INSIGHT_DAILY_MAX_CNY ?? 0),
      moderationPerCallCNY: Number(process.env.HOLO_THOUGHT_TOPIC_INSIGHT_MODERATION_CNY ?? 0.0005),
    },
    pricing: {
      inputPerMillionCNY: Number(process.env.HOLO_THOUGHT_TOPIC_INSIGHT_INPUT_PRICE ?? 3),
      outputPerMillionCNY: Number(process.env.HOLO_THOUGHT_TOPIC_INSIGHT_OUTPUT_PRICE ?? 9),
    },
    requestLimits: {
      perMinute: Number(process.env.HOLO_THOUGHT_TOPIC_INSIGHT_REQUESTS_PER_MINUTE ?? 20),
      perDay: Number(process.env.HOLO_THOUGHT_TOPIC_INSIGHT_REQUESTS_PER_DAY ?? 0),
    },
  },
  // 想法按需洞察（2026-09-24 方案 §5.1）：用户主动点击才发生，独立小额预算
  thoughtInsight: {
    enabled: process.env.HOLO_THOUGHT_INSIGHT_ENABLED !== "false",
    privacyVerified: process.env.HOLO_THOUGHT_INSIGHT_PRIVACY_VERIFIED === "true",
    deadlineMs: Number(process.env.HOLO_THOUGHT_INSIGHT_DEADLINE_MS ?? 45_000),
    budgets: {
      perSubjectDailyCNY: Number(process.env.HOLO_THOUGHT_INSIGHT_DAILY_MAX_CNY ?? 0.15),
      moderationPerCallCNY: Number(process.env.HOLO_THOUGHT_INSIGHT_MODERATION_CNY ?? 0.0005),
    },
    pricing: {
      inputPerMillionCNY: Number(process.env.HOLO_THOUGHT_INSIGHT_INPUT_PRICE ?? 3),
      outputPerMillionCNY: Number(process.env.HOLO_THOUGHT_INSIGHT_OUTPUT_PRICE ?? 9),
    },
    requestLimits: {
      perMinute: Number(process.env.HOLO_THOUGHT_INSIGHT_REQUESTS_PER_MINUTE ?? 10),
      perDay: Number(process.env.HOLO_THOUGHT_INSIGHT_REQUESTS_PER_DAY ?? 50),
    },
  },
};

function csv(value) {
  return [...new Set(String(value).split(",").map((item) => item.trim()).filter(Boolean))];
}

/// 洞察输出预算按周期档位分档：monthly/quarterly/custom 的长内容（4-7 张卡 +
/// evidence + memoryCandidate）提到 ≥8192，其余周期维持 route 原值。
/// 思考型模型的 reasoning 与正文共享 maxTokens，4096 下长周期内容会被截断
/// （TRUNCATED_MODEL_RESPONSE = 额度已扣但客户端拿到失败）。periodType 来自
/// iOS 组装的素材 JSON（本地端点与云端 executor 两处共用此函数）。
export function insightMaxTokensFor(periodType, baseMaxTokens) {
  const longForm = periodType === "monthly" || periodType === "quarterly" || periodType === "custom";
  if (!longForm) return baseMaxTokens;
  return Math.max(baseMaxTokens ?? 0, 8192);
}

/**
 * 「一个发现」阶段路由的 provider/model 选择（1.1.5 S8，2026-11-02 东林拍板）。
 * 与 HoloAI 其他功能同口径：显式 HOLO_DISCOVERY_<STAGE>_PROVIDER/MODEL 优先，否则跟随聊天通道
 * （生产 HOLO_CHAT_PROVIDER/MODEL = qwen/qwen3.7-flash）。
 * 撤销 S2「有 DeepSeek 钥匙即钉 deepseek-chat」：S2 是同步链路下的止血（qwen 候选 60–71s 超客户端
 * 60s 超时）；S3/S4 异步取件后客户端轮询 ≈4 分钟/会话、作业上限 5 分钟，慢模型不再阻断。
 * 显式 env 保留为回滚通道（例：HOLO_DISCOVERY_CANDIDATE_PROVIDER=deepseek + _MODEL=deepseek-chat）。
 * 函数声明会提升，DEFAULT_CONFIG 在模块顶部即可调用。
 * @param {Record<string, string|undefined>} env
 * @param {"CANDIDATE"|"VERIFY"} stage
 * @returns {{ provider: string, model: string }}
 */
export function discoveryRouteTarget(env, stage) {
  return {
    provider: env[`HOLO_DISCOVERY_${stage}_PROVIDER`] ?? env.HOLO_CHAT_PROVIDER ?? "mock",
    model: env[`HOLO_DISCOVERY_${stage}_MODEL`] ?? env.HOLO_CHAT_MODEL ?? "holo-mock",
  };
}

/**
 * 深度报告新引擎 writer/checker 的 provider/model（成对选取，防错配）：
 * 自身 env 优先 → 深度分析专用通道（2026-11-10 东林拍板深度分析走 deepseek-flash）→ agent_loop 链。
 * 2026-11-20 补：此前只有旧引擎跟随专用通道，新引擎仍落 qwen。
 */
function deepReportTarget(role) {
  const env = process.env;
  if (env[`HOLO_DEEP_REPORT_${role}_PROVIDER`]) {
    return {
      provider: env[`HOLO_DEEP_REPORT_${role}_PROVIDER`],
      model: env[`HOLO_DEEP_REPORT_${role}_MODEL`] ?? env.HOLO_AGENT_LOOP_MODEL ?? env.HOLO_CHAT_MODEL ?? "holo-mock",
    };
  }
  if (env.HOLO_CLOUD_DEEP_ANALYSIS_PROVIDER) {
    return { provider: env.HOLO_CLOUD_DEEP_ANALYSIS_PROVIDER, model: env.HOLO_CLOUD_DEEP_ANALYSIS_MODEL ?? "deepseek-flash" };
  }
  return {
    provider: env.HOLO_AGENT_LOOP_PROVIDER ?? env.HOLO_CHAT_PROVIDER ?? "mock",
    model: env.HOLO_AGENT_LOOP_MODEL ?? env.HOLO_CHAT_MODEL ?? "holo-mock",
  };
}

export function loadConfig(overrides = {}) {
  return {
    // 后台维护止损预算，采用高于当前 Flash 账单价的保守费率；不是会员展示额度。
    backgroundCost: {
      dailyCNY: Number(process.env.HOLO_BACKGROUND_DAILY_CNY ?? 0.30),
      monthlyCNY: Number(process.env.HOLO_BACKGROUND_MONTHLY_CNY ?? 2),
      // 发现池独立止损（2026-10-30 拆池）：后台整理池被烧穿时连坐饿死「一个发现」
      // 首次体验（10-28 事故）；一次 candidate+verify 全流程按现价约 ¥0.05，月 ¥5 富余。
      discoveryDailyCNY: Number(process.env.HOLO_DISCOVERY_DAILY_CNY ?? 1),
      discoveryMonthlyCNY: Number(process.env.HOLO_DISCOVERY_MONTHLY_CNY ?? 5),
      globalDailyCNY: Number(process.env.HOLO_BACKGROUND_GLOBAL_DAILY_CNY ?? 3),
      globalMonthlyCNY: Number(process.env.HOLO_BACKGROUND_GLOBAL_MONTHLY_CNY ?? 60),
      maxInputBytes: Number(process.env.HOLO_BACKGROUND_MAX_INPUT_BYTES ?? 98304),
      minBuild: Number(process.env.HOLO_BACKGROUND_MIN_BUILD ?? 32),
      inputPerMillionCNY: Number(process.env.HOLO_BACKGROUND_INPUT_PRICE ?? 3),
      outputPerMillionCNY: Number(process.env.HOLO_BACKGROUND_OUTPUT_PRICE ?? 9),
      cachedPerMillionCNY: Number(process.env.HOLO_BACKGROUND_CACHED_PRICE ?? 0.1),
      // 开发设备池（2026-11-09）：上报过 build_channel=debug 埋点的设备，其后台调用单独记账——
      // 不占真实用户的全局止损闸；单设备额度放宽（东林日用机跑内部灰度的个人档案链路，
      // ¥2/月池 10 天见底）；另设开发全局闸兜底开发版失控。默认值按东林真机 11 月实测峰值/日均留约 3 倍余量。
      // env 置 HOLO_BACKGROUND_DEV_POOL_ENABLED=false 即回退单池（全部按真实用户池记账）。
      devPoolEnabled: process.env.HOLO_BACKGROUND_DEV_POOL_ENABLED !== "false",
      // 想法语义关联的滚动失败保护（2026-12-21 执行包 A · 3.3）：独立于「连续 3 次失败暂停」，
      // 解决「失败中间穿插成功 → 连续计数被清空 → 累计失败仍持续花钱」。
      // mode 默认 shadow = 只计数、只出统计、不改变任何生产用户的行为；enforce 需东林按数据拍板后经 env 开启。
      relateRollingGuard: {
        mode: process.env.HOLO_THOUGHT_RELATE_ROLLING_GUARD ?? "shadow", // shadow | enforce | off
        windowMs: Number(process.env.HOLO_THOUGHT_RELATE_ROLLING_WINDOW_MS ?? 15 * 60_000),
        minCalls: Number(process.env.HOLO_THOUGHT_RELATE_ROLLING_MIN_CALLS ?? 6),
        minInvalid: Number(process.env.HOLO_THOUGHT_RELATE_ROLLING_MIN_INVALID ?? 4),
        minInvalidRatio: Number(process.env.HOLO_THOUGHT_RELATE_ROLLING_MIN_RATIO ?? 2 / 3),
        pauseMs: Number(process.env.HOLO_THOUGHT_RELATE_ROLLING_PAUSE_MS ?? 15 * 60_000),
      },
      dev: {
        dailyCNY: Number(process.env.HOLO_BACKGROUND_DEV_DAILY_CNY ?? 1),
        monthlyCNY: Number(process.env.HOLO_BACKGROUND_DEV_MONTHLY_CNY ?? 20),
        discoveryDailyCNY: Number(process.env.HOLO_BACKGROUND_DEV_DISCOVERY_DAILY_CNY ?? 1),
        discoveryMonthlyCNY: Number(process.env.HOLO_BACKGROUND_DEV_DISCOVERY_MONTHLY_CNY ?? 5),
        globalDailyCNY: Number(process.env.HOLO_BACKGROUND_DEV_GLOBAL_DAILY_CNY ?? 3),
        globalMonthlyCNY: Number(process.env.HOLO_BACKGROUND_DEV_GLOBAL_MONTHLY_CNY ?? 40),
      },
      ...overrides.backgroundCost,
    },
    auth: {
      ...DEFAULT_CONFIG.auth,
      ...overrides.auth,
    },
    limits: {
      ...DEFAULT_CONFIG.limits,
      ...overrides.limits,
    },
    visionAutomation: {
      ...DEFAULT_CONFIG.visionAutomation,
      ...overrides.visionAutomation,
    },
    visionPersonalTransfer: {
      ...DEFAULT_CONFIG.visionPersonalTransfer,
      ...overrides.visionPersonalTransfer,
    },
    creditsV2: {
      ...DEFAULT_CONFIG.creditsV2,
      ...overrides.creditsV2,
    },
    // 2026-11-20 补并：11-07 起此键漏并入，运行时总闸恒为 undefined，新引擎从未在生产生效
    deepReportEngine: {
      ...DEFAULT_CONFIG.deepReportEngine,
      ...overrides.deepReportEngine,
    },
    routes: {
      ...DEFAULT_CONFIG.routes,
      ...overrides.routes,
    },
    providers: {
      ...DEFAULT_CONFIG.providers,
      ...overrides.providers,
    },
    asr: {
      ...DEFAULT_CONFIG.asr,
      ...overrides.asr,
    },
    admin: {
      ...DEFAULT_CONFIG.admin,
      ...overrides.admin,
    },
    aiCallLogs: {
      ...DEFAULT_CONFIG.aiCallLogs,
      ...overrides.aiCallLogs,
    },
    subscription: {
      ...DEFAULT_CONFIG.subscription,
      ...overrides.subscription,
    },
    moderation: {
      ...DEFAULT_CONFIG.moderation,
      ...overrides.moderation,
    },
    discovery: {
      ...DEFAULT_CONFIG.discovery,
      ...overrides.discovery,
    },
    productAnalytics: {
      ...DEFAULT_CONFIG.productAnalytics,
      ...overrides.productAnalytics,
    },
    thoughtSemanticRelate: {
      ...DEFAULT_CONFIG.thoughtSemanticRelate,
      ...overrides.thoughtSemanticRelate,
      budgets: {
        ...DEFAULT_CONFIG.thoughtSemanticRelate.budgets,
        ...(overrides.thoughtSemanticRelate?.budgets ?? {}),
      },
      pricing: {
        ...DEFAULT_CONFIG.thoughtSemanticRelate.pricing,
        ...(overrides.thoughtSemanticRelate?.pricing ?? {}),
      },
      requestLimits: {
        ...DEFAULT_CONFIG.thoughtSemanticRelate.requestLimits,
        ...(overrides.thoughtSemanticRelate?.requestLimits ?? {}),
      },
      outputBudget: {
        ...DEFAULT_CONFIG.thoughtSemanticRelate.outputBudget,
        ...(overrides.thoughtSemanticRelate?.outputBudget ?? {}),
      },
    },
    thoughtScopeRules: {
      ...DEFAULT_CONFIG.thoughtScopeRules,
      ...overrides.thoughtScopeRules,
    },
    // 想法证据编号试验（2026-12-19 后端优化 C2）：默认关闭，关闭时语义关联走原有校验路径、行为与现状一致。
    // 开启条件：真实模型对照评测达标并获东林授权、试验模板已登记版本、客户端后备模板已同步
    // （见 docs/_common/plans/2026-12-19-Holo后端优化执行包/交接/AI4-C2-交接说明.md §10）。
    // 在调用时读取环境变量，便于测试与运行前核对实际生效值。
    thoughtEvidenceSpans: {
      enabled: process.env.HOLO_THOUGHT_EVIDENCE_SPANS_ENABLED === "true",
      ...overrides.thoughtEvidenceSpans,
    },
    thoughtFollowup: {
      ...DEFAULT_CONFIG.thoughtFollowup,
      ...overrides.thoughtFollowup,
      budgets: {
        ...DEFAULT_CONFIG.thoughtFollowup.budgets,
        ...(overrides.thoughtFollowup?.budgets ?? {}),
      },
      pricing: {
        ...DEFAULT_CONFIG.thoughtFollowup.pricing,
        ...(overrides.thoughtFollowup?.pricing ?? {}),
      },
      requestLimits: {
        ...DEFAULT_CONFIG.thoughtFollowup.requestLimits,
        ...(overrides.thoughtFollowup?.requestLimits ?? {}),
      },
      pilotSubjects: overrides.thoughtFollowup?.pilotSubjects
        ?? DEFAULT_CONFIG.thoughtFollowup.pilotSubjects,
    },
    thoughtTopicInsight: {
      ...DEFAULT_CONFIG.thoughtTopicInsight,
      ...overrides.thoughtTopicInsight,
      budgets: {
        ...DEFAULT_CONFIG.thoughtTopicInsight.budgets,
        ...(overrides.thoughtTopicInsight?.budgets ?? {}),
      },
      pricing: {
        ...DEFAULT_CONFIG.thoughtTopicInsight.pricing,
        ...(overrides.thoughtTopicInsight?.pricing ?? {}),
      },
      requestLimits: {
        ...DEFAULT_CONFIG.thoughtTopicInsight.requestLimits,
        ...(overrides.thoughtTopicInsight?.requestLimits ?? {}),
      },
    },
    thoughtInsight: {
      ...DEFAULT_CONFIG.thoughtInsight,
      ...overrides.thoughtInsight,
      budgets: {
        ...DEFAULT_CONFIG.thoughtInsight.budgets,
        ...(overrides.thoughtInsight?.budgets ?? {}),
      },
      pricing: {
        ...DEFAULT_CONFIG.thoughtInsight.pricing,
        ...(overrides.thoughtInsight?.pricing ?? {}),
      },
      requestLimits: {
        ...DEFAULT_CONFIG.thoughtInsight.requestLimits,
        ...(overrides.thoughtInsight?.requestLimits ?? {}),
      },
    },
    thoughtOrganize: {
      ...DEFAULT_CONFIG.thoughtOrganize,
      ...overrides.thoughtOrganize,
      catalog: {
        ...DEFAULT_CONFIG.thoughtOrganize.catalog,
        ...(overrides.thoughtOrganize?.catalog ?? {}),
      },
      budgets: {
        ...DEFAULT_CONFIG.thoughtOrganize.budgets,
        ...(overrides.thoughtOrganize?.budgets ?? {}),
      },
      pricing: {
        ...DEFAULT_CONFIG.thoughtOrganize.pricing,
        ...(overrides.thoughtOrganize?.pricing ?? {}),
      },
      requestLimits: {
        ...DEFAULT_CONFIG.thoughtOrganize.requestLimits,
        ...(overrides.thoughtOrganize?.requestLimits ?? {}),
      },
    },
    asrProvider: overrides.asrProvider,
    appleIdentityVerifier: overrides.appleIdentityVerifier,
    appleRevokeService: overrides.appleRevokeService,
    appleTokenStore: overrides.appleTokenStore,
    holoSessionService: overrides.holoSessionService,
    deviceSessionService: overrides.deviceSessionService,
    adminLogStore: overrides.adminLogStore,
    usageStore: overrides.usageStore,
    quotaActionLedgerStore: overrides.quotaActionLedgerStore,
    // 测试用：注入额度账本的时钟，验证跨月结算等时间边界
    quotaNow: overrides.quotaNow,
    entitlementStore: overrides.entitlementStore,
    acceptanceStore: overrides.acceptanceStore,
    appleReceiptVerifier: overrides.appleReceiptVerifier,
    providerOverrides: overrides.providerOverrides,
    contentReportStore: overrides.contentReportStore,
    feedbackStore: overrides.feedbackStore,
    agentTelemetryStore: overrides.agentTelemetryStore,
    productEventStore: overrides.productEventStore,
    crashReportStore: overrides.crashReportStore,
    webAnalytics: overrides.webAnalytics,
    quotaModeDefault:
      String(overrides.quotaModeDefault ?? process.env.HOLO_QUOTA_MODE_DEFAULT ?? "legacy").toLowerCase() === "credits"
        ? "credits"
        : "legacy",
    cloudAnalysisTaskStore: overrides.cloudAnalysisTaskStore,
    cloudAnalysisExecutor: overrides.cloudAnalysisExecutor,
    deviceTokenStore: overrides.deviceTokenStore,
    apnsSender: overrides.apnsSender,
    cloudAnalysisEncryptionKey:
      overrides.cloudAnalysisEncryptionKey
        ?? process.env.HOLO_CLOUD_ANALYSIS_ENCRYPTION_KEY
        ?? "",
    feedbackImagesDir:
      overrides.feedbackImagesDir ?? process.env.HOLO_FEEDBACK_IMAGES_DIR ?? "/data/feedback-images",
    contentModeration: overrides.contentModeration,
    agentStepIdempotencyStore: overrides.agentStepIdempotencyStore,
    agentStepIdempotencyEncryptionKey:
      overrides.agentStepIdempotencyEncryptionKey
        ?? process.env.HOLO_AGENT_STEP_IDEMPOTENCY_ENCRYPTION_KEY
        ?? "",
    agentStepIdempotencyPreviousEncryptionKeys:
      overrides.agentStepIdempotencyPreviousEncryptionKeys
        ?? process.env.HOLO_AGENT_STEP_IDEMPOTENCY_PREVIOUS_ENCRYPTION_KEYS
        ?? "",
    thoughtOrganizeBudgetStore: overrides.thoughtOrganizeBudgetStore,
    discoveryControlStore: overrides.discoveryControlStore,
    discoveryRunStore: overrides.discoveryRunStore,
    discoveryStageJobStore: overrides.discoveryStageJobStore,
    runtimeEnvironment: overrides.runtimeEnvironment ?? process.env.NODE_ENV ?? "development",
    agentStepIdempotencyTtlSeconds: Number(
      overrides.agentStepIdempotencyTtlSeconds
        ?? process.env.HOLO_AGENT_STEP_IDEMPOTENCY_TTL_SECONDS
        ?? 86_400,
    ),
    agentStepIdempotencyCleanupIntervalMs: Number(
      overrides.agentStepIdempotencyCleanupIntervalMs
        ?? process.env.HOLO_AGENT_STEP_IDEMPOTENCY_CLEANUP_INTERVAL_MS
        ?? 3_600_000,
    ),
    database: overrides.database ?? null,
    // D1 云任务调度参数（2026-12-19）：全部可选，缺省用调度器内置值（并发 2 / 每设备 1 / 租约 120 秒 / 最多 3 次）。
    // 上线后可按观察用环境变量校准，不必发版；只接受正数。
    cloudTaskScheduling: {
      ...optionalPositiveNumbers({
        maxConcurrent: process.env.HOLO_CLOUD_TASK_MAX_CONCURRENT,
        maxPerDevice: process.env.HOLO_CLOUD_TASK_MAX_PER_DEVICE,
        leaseMs: process.env.HOLO_CLOUD_TASK_LEASE_MS,
        maxAttempts: process.env.HOLO_CLOUD_TASK_MAX_ATTEMPTS,
      }),
      ...optionalPositiveNumbers(overrides.cloudTaskScheduling ?? {}),
    },
    // 2026-12-19 后端优化 A1：正文采集只服务于离线合成调试，必须「非生产」且显式写 local-synthetic。
    // 旧值 "true" 在任何环境都不再开启采集；生产即使误配也不生效（存储层还有一道运行环境闸门）。
    contentCaptureEnabled: overrides.contentCaptureEnabled === true
      || (process.env.HOLO_LOG_CAPTURE_CONTENT === "local-synthetic"
        && (overrides.runtimeEnvironment ?? process.env.NODE_ENV ?? "development") !== "production"),
    logRetentionDays: Number(process.env.HOLO_LOG_RETENTION_DAYS ?? 30),
    dbPath: process.env.HOLO_DB_PATH ?? "/data/holo-backend.db",
  };
}

/** 只保留能解析成正数的项；未设置或非法的键不出现，让模块用自己的默认值。 */
function optionalPositiveNumbers(source) {
  const result = {};
  for (const [key, raw] of Object.entries(source ?? {})) {
    if (raw == null || raw === "") continue;
    const value = Number(raw);
    if (Number.isFinite(value) && value > 0) result[key] = value;
  }
  return result;
}

function parseAllowedAppleBundleIds(rawValue, primaryBundleId) {
  if (typeof rawValue === "string" && rawValue.trim()) {
    const parsed = rawValue.split(",").map((s) => s.trim()).filter(Boolean);
    if (parsed.length > 0) return [...new Set(parsed)];
  }
  return [...new Set([primaryBundleId, "com.tangyuxuan.holo-app.mac"].filter(Boolean))];
}
