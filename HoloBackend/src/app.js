import { Hono } from "hono";
import { randomBytes, randomUUID } from "node:crypto";
import { readFileSync } from "node:fs";

import { createErrorResponse, describeError, GatewayError, publicMessage } from "./errors.js";
import { createInMemoryUsageStore } from "./usage/inMemoryUsageStore.js";
import { createSqliteUsageStore } from "./usage/sqliteUsageStore.js";
import { createBackgroundCostGuard, createDevSubjectResolver, backgroundSubject, BACKGROUND_PURPOSES, backgroundPathPurpose } from "./usage/backgroundCostGuard.js";
import { createMockChatProvider } from "./providers/mockChatProvider.js";
import { createOpenAICompatibleProvider } from "./providers/openAICompatibleProvider.js";
import { createMockAsrProvider } from "./providers/mockAsrProvider.js";
import { createDashScopeAsrProvider } from "./providers/dashScopeAsrProvider.js";
import { getFinanceCategoryCatalog } from "./catalog/financeCategoryCatalog.js";
import { validateAgentLoopContent } from "./agentResponseValidator.js";
import { createStepIdempotencyStore } from "./agent/stepIdempotencyStore.js";
import { createStepResponseCipher } from "./agent/stepResponseCipher.js";
import { getPrompt, listPrompts, listPromptMetadata, setDatabase } from "./prompts/promptRegistry.js";
import { normalizeChineseNumbers } from "./chineseNumberConverter.js";
import { collectInsight, insightAllowedNumbers, insightHasHealth, validatedInsight } from "./agent/insightDelivery.js";
import { loadConfig, insightMaxTokensFor } from "./config.js";
import { createAdminLogStore } from "./admin/adminLogStore.js";
import { messageContentLength } from "./admin/aiCallLogProjection.js";
import { accumulateSseStats, createSseStats, measureSseChunk } from "./admin/sseOutputStats.js";
import { registerAdminRoutes } from "./admin/adminRoutes.js";
import { createRequestLogger } from "./middleware/requestLogger.js";
import { createDatabase } from "./db/database.js";
import { createLogRetentionSweeper } from "./db/logRetention.js";
import {
  computeBusinessMetrics,
  createBusinessEventRecorder,
  createBusinessEventStore,
  rollupBusinessEvents,
} from "./observability/businessEvents.js";
import { createAppleIdentityVerifier } from "./auth/appleIdentityVerifier.js";
import { createAppleRevokeService } from "./auth/appleRevokeService.js";
import { createAppleTokenStore } from "./auth/appleTokenStore.js";
import { createAppleDeviceLinkStore } from "./auth/appleDeviceLinkStore.js";
import { createAppleDeviceLinkService } from "./auth/appleDeviceLinkService.js";
import { createHoloSessionService } from "./auth/holoSession.js";
import { createDeviceSessionService } from "./auth/deviceSession.js";
import { requireInternalDiagnostics } from "./auth/internalDiagnosticsAuth.js";
import {
  injectServerPrompt,
  buildVisionExtractionMessages,
  buildVisionCaptureMessages,
  buildVisionLineItemsMessages,
} from "./prompts/serverPromptPolicy.js";
import { buildDeterministicIntentCompletion } from "./intentResponseStabilizer.js";
import { createEntitlementStore } from "./subscription/entitlementStore.js";
import { createAcceptanceStore } from "./subscription/acceptanceStore.js";
import { createFeatureFlagStore } from "./subscription/featureFlagStore.js";
import { verifyMigrations } from "./db/migrations.js";
import { createEntitlementResolver } from "./subscription/entitlementResolver.js";
import { createAppleReceiptVerifier, reportAppleVerifierPreflight } from "./subscription/appleReceiptVerifier.js";
import { HOLO_PLUS_PRODUCT_IDS } from "./subscription/productIds.js";
import { createQuotaActionLedgerStore } from "./usage/quotaActionLedgerStore.js";
import { CREDIT_RULES_V2, getQuotaRule, LEGACY_QUOTA_TYPES, QUOTA_TYPES } from "./usage/quotaPolicy.js";
import {
  completionReplayKey,
  createCompletionReplayCache,
  replayAccountSubject,
  REPLAYABLE_COMPLETION_PURPOSES,
} from "./usage/completionReplayCache.js";
import { createContentReportStore } from "./reports/contentReportStore.js";
import { createFeedbackStore } from "./feedback/feedbackStore.js";
import { createAgentTelemetryStore, RETENTION_MS as AGENT_TELEMETRY_RETENTION_MS } from "./agent/agentTelemetryStore.js";
import { createProductEventStore, RETENTION_MS as PRODUCT_EVENT_RETENTION_MS } from "./product/productEventStore.js";
import { createCrashReportStore, RETENTION_MS as CRASH_REPORT_RETENTION_MS } from "./product/crashReportStore.js";
import { createCloudAnalysisTaskStore } from "./agent/cloudAnalysisTaskStore.js";
import { createCloudAnalysisExecutor } from "./agent/cloudAnalysisExecutor.js";
import { classifyDomainScope } from "./agent/deepReport/domainRouter.js";
import { normalizeGoalScope, MAX_GOAL_REVIEW_BYTES } from "./agent/goalScopeContract.js";
import { createDeviceTokenStore } from "./push/deviceTokenStore.js";
import { createApnsSender } from "./push/apnsSender.js";
import { createWebAnalyticsStore } from "./web/webAnalytics.js";
import { createContentModerationService } from "./moderation/contentModerationService.js";
import { createThoughtOrganizeBudgetStore } from "./thoughts/thoughtOrganizeBudgetStore.js";
import { createDiscoveryControlStore } from "./discovery/discoveryControlStore.js";
import { createDiscoveryRunStore } from "./discovery/discoveryRunStore.js";
import { createDiscoveryStageJobStore } from "./discovery/discoveryStageJobStore.js";
import { registerDiscoveryRoutes, DISCOVERY_PURPOSES } from "./discovery/discoveryController.js";
import { registerTopicSelectionRoutes } from "./discovery/discoveryTopicController.js";
import {
  validateInsightPacket, parseModelDraft, evaluateInsightDraft, repairInsightDraft,
  buildDraftEnvelope, extractModelJson,
} from "./discovery/insightGate.js";
import { createInsightDeliveryStore } from "./discovery/insightDeliveryStore.js";
import { createThoughtOrganizeService } from "./thoughts/organizeService.js";
import { createThoughtSemanticRelateService } from "./thoughts/semanticRelateService.js";
import { createThoughtCategoryBriefService } from "./thoughts/categoryBriefService.js";
import { createThoughtTopicInsightService } from "./thoughts/topicInsightService.js";
import { createThoughtInsightService } from "./thoughts/thoughtInsightService.js";
import { createThoughtFollowupService } from "./thoughts/followupService.js";
import {
  createThoughtRequestGate,
  readBoundedBody,
  readThoughtRequestBody,
  THOUGHT_REQUEST_KINDS,
} from "./thoughts/thoughtRequestGate.js";
import { FOLLOWUP_LIMITS, organizationCapabilities } from "./thoughts/followupSchema.js";
import { ORGANIZE_LIMITS } from "./thoughts/organizeSchema.js";
import { extractJsonContent, normalizeUnderstanding, resolveVisionCapabilities } from "./vision/understandingContract.js";
import { normalizeReceiptDetail } from "./vision/receiptLineItemsContract.js";
import { normalizeCapture, resolveCaptureEnabledDomains } from "./vision/captureContract.js";
import {
  VISION_CLOSING_REMINDER,
  visionCaptionLine,
  visionCustomCategoriesLine,
  visionKnownItemsLine,
  visionLineItemsInstruction,
  visionLineItemsProbeInstruction,
  visionLineItemsContextSuffix,
  visionMultiImageInstruction,
} from "./vision/visionPromptParts.js";

const CLIENT_ROUTING_FIELDS = ["baseURL", "baseUrl", "apiKey", "provider", "model"];
// 仅对显式声明支持原生 Tool Calling 的新通道开放 tools / tool_calls / tool_call_id 协议；
// 老轨道（intent / chat 等）保持原校验与转发逻辑零改动，确保 1.2.1/1.2.2 老用户零回归。
const TOOL_CALLING_PURPOSES = new Set(["chat_agent"]);
const MAX_CLIENT_TOOLS = 16;
// 请求日志保留 7 天（与 requestLogger 的启动清理同口径）；AI 调用日志保留期取 config.logRetentionDays。
const REQUEST_LOG_RETENTION_DAYS = 7;
// 后台成本台账保留期（与 backgroundCostGuard 启动清理的 90 天一致）
const BACKGROUND_COST_RETENTION_DAYS = 90;
const days = (retentionMs) => retentionMs / (24 * 3600 * 1000);
// 业务事件原事件保留 7 天，之后只保留日汇总（C1）。
const BUSINESS_EVENT_RETENTION_DAYS = 7;

// 对客户端仍是普通 JSON 响应；网关到上游内部改用流式拉取，
// 避免长结构化任务在首字节前被 30s 网络空闲墙切断。
const INTERNAL_STREAM_COMPLETION_PURPOSES = new Set([
  "agent_loop",
  "insight",
  "memory_observer",
  "memory_domain_extraction",
  "memory_cross_domain_fusion",
]);

function buildAdminReleaseStatus(config, agentStepEncryption, db = null) {
  return {
    ok: true,
    service: "holo-ai-gateway",
    generatedAt: new Date().toISOString(),
    // 发布身份：发版核验据此比对「正在跑的」与「目标」版本，不以健康检查代替
    release: {
      commit: process.env.HOLO_RELEASE_COMMIT ?? null,
      sourceDigest: process.env.HOLO_RELEASE_SOURCE_DIGEST ?? null,
      buildTime: process.env.HOLO_RELEASE_BUILD_TIME ?? null,
    },
    prompts: listPromptMetadata().map((metadata) => ({
      ...metadata,
      content: getPrompt(metadata.type)?.content ?? "",
    })),
    routes: sanitizeRoutes(config.routes),
    database: {
      configured: Boolean(config.dbPath),
      path: undefined,
      // 迁移记录与代码期望逐条核对（只读）：发版核验据此判断迁移是否全部完成
      migrations: db ? verifyMigrations(db) : null,
    },
    security: {
      agentStepIdempotencyResponseEncryption: agentStepEncryption?.algorithm ?? "unavailable",
    },
  };
}

function buildPublicReleaseStatus() {
  return {
    ok: true,
    service: "holo-ai-gateway",
    release: {
      commit: process.env.HOLO_RELEASE_COMMIT ?? null,
      sourceDigest: process.env.HOLO_RELEASE_SOURCE_DIGEST ?? null,
      buildTime: process.env.HOLO_RELEASE_BUILD_TIME ?? null,
    },
  };
}

function sanitizeRoutes(routes) {
  return Object.fromEntries(
    Object.entries(routes).map(([purpose, route]) => [
      purpose,
      {
        provider: route.provider,
        model: route.model,
        temperature: route.temperature,
        maxTokens: route.maxTokens,
        requestLimits: route.requestLimits ? { ...route.requestLimits } : undefined,
      },
    ]),
  );
}

export function createApp(overrides = {}) {
  const config = loadConfig(overrides);
  const app = new Hono();
  // 路由内未捕获的异常统一走受控错误协议：对外不泄露异常原文，控制台只输出受控描述（A1）。
  app.onError((error, context) => createErrorResponse(context, error));

  // 生产必须显式注入持久密钥；开发/测试可使用进程内临时密钥。
  // 在创建数据库前校验，避免密钥缺失时仍打开生产数据文件。
  const stepResponseCipher = config.agentStepIdempotencyStore
    ? null
    : createStepResponseCipher({
        primaryKey: config.agentStepIdempotencyEncryptionKey,
        previousKeys: config.agentStepIdempotencyPreviousEncryptionKeys,
        allowEphemeral: config.runtimeEnvironment !== "production",
      });

  // SQLite 数据库（可选，测试时可以不传）
  const database = config.database ?? createDatabase({ dbPath: config.dbPath });

  // C1（2026-12-19）：业务事件记录器。追踪摘要的密钥取服务端会话密钥（跨重启稳定、不可反推）；
  // 未配置密钥时（本地 / 测试）用进程内临时密钥。record 永不向业务路径抛错。
  const businessEventStore = createBusinessEventStore(database.db, {
    hashKey: config.auth.sessionSecret || config.agentStepIdempotencyEncryptionKey || undefined,
  });
  const businessEvents = createBusinessEventRecorder(businessEventStore);
  app.businessEvents = businessEvents;

  // 注入数据库到 Prompt 管理
  setDatabase(database.db);

  const usageStore = config.usageStore ?? createSqliteUsageStore(database.db);
  // B2（2026-12-19，AI4 交付、AI1 接线）：想法三入口的请求准入守卫。
  // 非法请求不再占合法请求的业务名额；类别定义与语义关联分桶计数，总量仍被入口计数封顶。
  // 拒绝回调的 record 只含枚举与小整数，不含任何用户内容。
  // 守卫的拒绝回调是同步调用的（在 admit() 内部）。准入前把主体与输入摘要放到这里，
  // 拒绝事件据此计算「同一主体同一输入重复被拒」；admit 返回后立即清空，不跨请求残留。
  const thoughtRejectionContext = { current: null };
  const thoughtGate = createThoughtRequestGate({
    usageStore,
    onRejected: (record) => noteThoughtRequestRejection(businessEvents, record, thoughtRejectionContext.current),
  });
  app.thoughtRequestGate = thoughtGate;
  function admitThoughtRequest({ kind, deviceId, body, limits, userAgent }) {
    thoughtRejectionContext.current = { deviceId, inputFingerprint: canonicalRequestFingerprint(body) };
    try {
      return thoughtGate.admit({ kind, deviceId, body, limits, userAgent });
    } finally {
      thoughtRejectionContext.current = null;
    }
  }
  const entitlementStore = config.entitlementStore ?? createEntitlementStore(database.db);
  const acceptanceStore = config.acceptanceStore ?? createAcceptanceStore(database.db);
  const appleDeviceLinkStore =
    config.appleDeviceLinkStore ?? createAppleDeviceLinkStore(database.db);
  const entitlementResolver = createEntitlementResolver({
    entitlementStore,
    acceptanceStore,
    appleDeviceLinkStore,
  });
  const featureFlagStore = config.featureFlagStore ?? createFeatureFlagStore(database.db);
  const quotaActionLedgerStore = config.quotaActionLedgerStore ?? createQuotaActionLedgerStore(database.db, {
    rulesFor: ({ subjectId }) => creditRulesV2For(config.creditsV2, subjectId),
    ...(config.quotaNow ? { now: config.quotaNow } : {}),
  });
  const appleReceiptVerifier =
    config.appleReceiptVerifier ?? createAppleReceiptVerifier(config.subscription);
  // 启动预检：逐应用报一次正式验签器配置状态。只记日志，不阻止启动——
  // 缺 Mac 数字编号不能拖垮已上线的 iOS 验单服务
  reportAppleVerifierPreflight(config.subscription);
  const stepIdempotencyStore =
    config.agentStepIdempotencyStore
      ?? createStepIdempotencyStore(database.db, { responseCipher: stepResponseCipher });
  app.agentStepIdempotencyEncryption = stepIdempotencyStore.encryptionMetadata?.() ?? null;
  const completionReplayCache = config.completionReplayCache ?? createCompletionReplayCache();
  // TTL 清理定时器：测试注入 fake store 时不启动，避免定时器泄漏
  const agentStepCleanup = config.agentStepIdempotencyStore
    ? { stop() {} }
    : startAgentStepCleanupTimer(stepIdempotencyStore, config.agentStepIdempotencyCleanupIntervalMs);
  app.agentStepIdempotencyCleanup = agentStepCleanup;
  const adminLogStore =
    config.adminLogStore ??
    createAdminLogStore({
      maxEntries: config.admin.logMaxEntries,
      maxDetailChars: config.admin.logDetailMaxChars,
      db: database.db,
      contentCaptureEnabled: config.contentCaptureEnabled,
      runtimeEnvironment: config.runtimeEnvironment,
      retentionDays: config.logRetentionDays,
    });
  const contentReportStore = config.contentReportStore ?? createContentReportStore(database.db);
  const feedbackStore =
    config.feedbackStore ?? createFeedbackStore(database.db, { imagesDir: config.feedbackImagesDir });
  const agentTelemetryStore =
    config.agentTelemetryStore ?? createAgentTelemetryStore(database.db);
  const productEventStore =
    config.productEventStore ?? createProductEventStore(database.db);
  const crashReportStore =
    config.crashReportStore ?? createCrashReportStore(database.db);
  // 官网流量统计与下载来源归因（2026-11-30）：表由 migration #27 创建。
  const webAnalytics =
    config.webAnalytics ?? createWebAnalyticsStore(database.db, {
      windowHours: config.limits.webAttributionWindowHours,
    });
  // 云端异步分析（二期 M1）：密钥未配置时优雅禁用（端点统一 503），配置后自动启用——
  // M1 部署不强制先配 ECS 环境变量，零风险上线；生产密钥纪律与 step 缓存一致。
  let cloudAnalysisTaskStore = config.cloudAnalysisTaskStore ?? null;
  if (!cloudAnalysisTaskStore && config.cloudAnalysisEncryptionKey) {
    try {
      cloudAnalysisTaskStore = createCloudAnalysisTaskStore(database.db, {
        encryptionKey: config.cloudAnalysisEncryptionKey,
      });
    } catch (error) {
      console.error("[holo-backend] 云端分析密钥无效，功能保持禁用:", describeError(error));
    }
  }
  // 云端分析任务 7 天过期兜底清理（复用同一清理节拍；store 未启用时无操作）
  const cloudTaskCleanup = cloudAnalysisTaskStore ? startAgentStepCleanupTimer(
    { purgeExpired: (now) => cloudAnalysisTaskStore.purgeExpired(now) },
    config.agentStepIdempotencyCleanupIntervalMs,
  ) : null;
  const backgroundCostGuard = createBackgroundCostGuard(database.db, config.backgroundCost, Date.now, {
    isDevSubject: config.backgroundCost.devPoolEnabled
      ? createDevSubjectResolver({ db: database.db, entitlementStore })
      : undefined,
  });
  const providers = backgroundCostGuard.wrapProviders(createProviders(config));
  const asrProvider = createAsrProvider(config);
  // 云端执行器（M2a）：store 启用且 agent_loop route 可用时创建；
  // 执行采用进程内 fire-and-forget + 启动扫描 queued 孤儿（单实例，无队列基建）。
  // 必须在 providers 声明之后（生产密钥启用时曾因顺序错误创建失败）。
  let cloudAnalysisExecutor = config.cloudAnalysisExecutor ?? null;
  // 推送通知（云端分析完成）：token 行 → APNs 发送；环境探测结果回写、
  // 410 卸载删行都在 notifier 内闭环；密钥未配置时整体 no-op（不影响分析链路）。
  const deviceTokenStore = config.deviceTokenStore ?? createDeviceTokenStore(database.db);
  let apnsSender = config.apnsSender ?? null;
  if (!apnsSender) {
    const rawKey = config.auth.apns.keyContent;
    const keyPem = rawKey.startsWith("base64:")
      ? Buffer.from(rawKey.slice("base64:".length), "base64").toString("utf8")
      : rawKey;
    if (config.auth.apns.keyId && keyPem.trim()) {
      apnsSender = createApnsSender({
        keyPem,
        keyId: config.auth.apns.keyId,
        teamId: config.auth.apns.teamId,
        bundleId: config.auth.apns.bundleId,
        log: (message) => console.log("[apns]", message),
      });
    }
  }
  const analysisPushNotifier = apnsSender?.configured
    ? {
        async notifyTaskCompleted(deviceId, { title, body, category, custom }) {
          const row = deviceTokenStore.get(deviceId);
          if (!row) return;
          const result = await apnsSender.send({
            token: row.token,
            environment: row.environment ?? undefined,
            title,
            body,
            category,
            custom,
          });
          if (result.ok) {
            if (result.environment && result.environment !== row.environment) {
              deviceTokenStore.markEnvironment(deviceId, result.environment);
            }
          } else if (result.reason === "unregistered") {
            deviceTokenStore.remove(deviceId);
          } else {
            console.log("[apns] 推送未送达:", JSON.stringify({
              // 设备号只留前 8 位用于关联，不在控制台输出完整设备标识
              device: deviceLabel(deviceId), reason: result.reason, apnsReason: result.apnsReason ?? null, status: result.status ?? null,
            }));
          }
        },
      }
    : null;
  if (cloudAnalysisTaskStore && !cloudAnalysisExecutor && config.routes.agent_loop) {
    try {
      cloudAnalysisExecutor = createCloudAnalysisExecutor({
        taskStore: cloudAnalysisTaskStore,
        providers,
        // 深度分析专用模型通道（2026-11-10）：配置 HOLO_CLOUD_DEEP_ANALYSIS_* 才生效，
        // 未配置回退 agent_loop——聊天/本地 Agent 等其他 agent_loop 消费者不跟随
        route: config.routes.cloudDeepAnalysis ?? config.routes.agent_loop,
        insightRoute: config.routes.insight ?? null,
        digestRoute: config.routes.replayDigest ?? null,
        contextPlanRoute: config.routes.personal_context_planning ?? null,
        pushNotifier: analysisPushNotifier,
        quotaLedger: quotaActionLedgerStore,
        entitlementResolver,
        // 云端任务 AI 调用补记账：usage 落 ai_call_logs 独立列，成本核算不再有云端盲区
        aiCallLogger: config.aiCallLogs?.enabled ? adminLogStore : null,
        // C1：业务事件记录器（running / upstream_attempt / validated / completed / failed 等由执行器上报）
        businessEvents,
        // D1：调度参数（并发 / 每设备并发 / 租约 / 尝试上限），未配置的键由调度器用内置默认值
        scheduling: config.cloudTaskScheduling,
        // 预算端到端修复（报告理解方案）：replay_digest worker 显式预算主体
        backgroundBudget: { guard: backgroundCostGuard, entitlementStore },
        // 深度报告 C 方案（2026-11-07 设计）：writer/checker 路由注入执行器
        deepReportRoutes: {
          writer: config.routes.deep_report_writer ?? null,
          checker: config.routes.deep_report_checker ?? null,
        },
        // 个人档案通道总闸与体积上限（snapshot.profileBrief 注入深度分析/回放/规划）
        profileChannelEnabled: config.profileChannel?.enabled,
        profileBriefMaxBytes: config.limits?.profileBriefMaxBytes,
        defaultQuotaMode: config.quotaModeDefault,
      });
    } catch (error) {
      console.error("[holo-backend] 云端分析执行器创建失败（任务将停留在 queued）:", describeError(error));
    }
  }
  if (cloudAnalysisExecutor) {
    // 启动恢复（D1）：优先用执行器的租约感知恢复——只重排确实卡死的在途任务，并持续领取，
    // 不再只扫前 50 条；注入的替身执行器没有 resume 时退回旧的启动扫描。
    setImmediate(() => {
      try {
        if (typeof cloudAnalysisExecutor.resume === "function") {
          cloudAnalysisExecutor.resume();
        } else {
          resumeQueuedCloudAnalysisTasks(cloudAnalysisTaskStore, cloudAnalysisExecutor);
        }
      } catch (error) {
        console.error("[holo-backend] 云端分析启动恢复失败:", describeError(error));
      }
    });
    // 关停句柄（D2）：server.js 在停止接单后调用——停止领取 → 等在途结束 → 超时则中止并把任务交还队列。幂等。
    app.cloudTaskShutdown = (options) => Promise.resolve(cloudAnalysisExecutor.shutdown?.(options));
  }
  const captureAiCallLogs = config.aiCallLogs.enabled;
  const appleIdentityVerifier = config.appleIdentityVerifier ?? createAppleIdentityVerifier({
    clientIds: config.auth.appleClientIds,
  });
  // B1（2026-12-19）：设备会话校验 → Apple 身份校验 → 带写入代次的条件写入 → 观测计数，
  // 收敛到 auth/appleDeviceLinkService（AI3 交付，AI1 接线）。失败原因只进观测计数，不进响应。
  const appleDeviceLinkService = config.appleDeviceLinkService ?? createAppleDeviceLinkService({
    appleIdentityVerifier,
    appleDeviceLinkStore,
    getDeviceId: (context) => getDeviceId(context, config),
    observe: (event) => observeAppleLink(businessEvents, event),
  });
  app.appleDeviceLinkService = appleDeviceLinkService;
  const appleRevokeService = config.appleRevokeService ?? createAppleRevokeService({
    teamId: config.auth.appleRevoke?.teamId,
    keyId: config.auth.appleRevoke?.keyId,
    clientId: config.auth.appleRevoke?.clientId,
    privateKeyPem: config.auth.appleRevoke?.privateKeyPem,
  });
  // P02：授权码换得的 refresh token 加密留存，账号删除时凭它真正撤销 SIWA 凭证
  const appleTokenStore = config.appleTokenStore ?? createAppleTokenStore(database.db, {
    encryptionKey: config.auth.appleRevoke?.tokenEncryptionKey,
  });
  const holoSessionService = config.holoSessionService ?? createConfiguredSessionService(config.auth);
  // 设备会话服务（S01）：与用户会话共用同一签名密钥、不同 audience（holo-device）；
  // 密钥未配置或不足 32 字节时为 null（端点报 503、强制开关下 getDeviceId 报
  // AUTH_UNAVAILABLE 失败关闭，与用户会话同语义）。
  const deviceSessionService = config.deviceSessionService
    ?? (Buffer.byteLength(String(config.auth.sessionSecret ?? ""), "utf8") >= 32
      ? createDeviceSessionService({
        secret: config.auth.sessionSecret,
        issuer: config.auth.sessionIssuer,
        ttlSeconds: config.auth.deviceSessionTtlSeconds,
        challengeTtlSeconds: config.auth.deviceSessionChallengeTtlSeconds,
      })
      : null);
  // 回写注册（2026-10-30 审计 D1）：getDeviceId 等设备路由按 config 单点取用。
  // 此前服务实例只存在于局部变量、config 侧永远读不到——强制开关
  // （enforceDeviceSession）一旦打开，所有设备路由都会误报 503 AUTH_UNAVAILABLE，
  // 而签发端点用的是局部变量照常工作。loadConfig 每次 createApp 新建对象，无串扰。
  if (config.deviceSessionService == null && deviceSessionService != null) {
    config.deviceSessionService = deviceSessionService;
  }
  const contentModeration =
    config.contentModeration ?? createContentModerationService(config.moderation);

  // 想法自动整理 V2：费用台账 + A/R/B 编排服务（无状态，不进持久化任务库）。
  // recoverStale 把崩溃残留的悬挂预留按上界转入已消耗，防止预算泄漏。
  const thoughtOrganizeBudgetStore =
    config.thoughtOrganizeBudgetStore ?? createThoughtOrganizeBudgetStore(database.db);
  thoughtOrganizeBudgetStore.recoverStale();
  // 周期恢复（2026-12-21 执行包 D2）：启动扫描只处理已超 10 分钟的悬挂预留；崩溃后 1 分钟就重启的
  // 进程里，旧行还要再等 9 分钟才到阈值——若此后没有同 ID 重入或再重启，它会一直占着预算。
  // 低频（默认每分钟）有界扫描补上这一段；关停时清理定时器。
  const thoughtBudgetRecovery = startThoughtBudgetRecoveryTimer(
    thoughtOrganizeBudgetStore,
    config.thoughtBudgetRecoveryIntervalMs ?? 60_000,
  );
  const thoughtOrganizeService = createThoughtOrganizeService({
    config,
    providers,
    adminLogStore,
    budgetStore: thoughtOrganizeBudgetStore,
    contentModeration,
  });

  // 想法语义关联 V3（方案 §16.2）：预算挂靠整理记账类（operationId 维度幂等），上限独立；
  // 复用进程内 6 小时断线重放缓存（客户端切后台 499 后重试同内容直接命中，不再重付模型）
  const thoughtSemanticRelateService = createThoughtSemanticRelateService({
    config,
    providers,
    adminLogStore,
    budgetStore: thoughtOrganizeBudgetStore,
    contentModeration,
    completionReplayCache,
    backgroundCostGuard,
    // C2：证据编号试验的灰度开关位置（默认关闭）。开启条件与试验路径由 thoughts 模块实现，
    // 关闭时语义关联走原有校验路径；开关本身由 AI1 在这里接入。
    evidenceSpansEnabled: config.thoughtEvidenceSpans.enabled === true,
  });

  // 归档类别理解器（2026-10-12 主题双通道·零打扰）：同预算记账类；
  // 开关/隐私/限流复用 thoughtSemanticRelate 配置（同一隐私家族同一套闸门）
  const thoughtCategoryBriefService = createThoughtCategoryBriefService({
    config,
    providers,
    adminLogStore,
    budgetStore: thoughtOrganizeBudgetStore,
    contentModeration,
    backgroundCostGuard,
    // B2：类别定义接入断线重放缓存（与语义关联同一套，按账号主体隔离）
    completionReplayCache,
  });

  // 主题命名/摘要 V3（方案 §4.4/§4.5）：同预算记账类，两端点共享独立预算池
  // 想法按需洞察（2026-09-24 方案 §5.1）：同预算记账类，独立预算池
  const thoughtInsightService = createThoughtInsightService({
    config,
    providers,
    adminLogStore,
    budgetStore: thoughtOrganizeBudgetStore,
    contentModeration,
  });

  const thoughtTopicInsightService = createThoughtTopicInsightService({
    config,
    providers,
    adminLogStore,
    budgetStore: thoughtOrganizeBudgetStore,
    contentModeration,
    completionReplayCache,
  });

  // 想法脉络核对（2026-11-16 方案 §6 C2）：无状态核对服务；预算挂整理记账类（operationId
  // UUID 幂等），开关/试点白名单/隐私闸/限流独立配置（thoughtFollowup，默认全关）。
  const thoughtFollowupService = createThoughtFollowupService({
    config,
    providers,
    adminLogStore,
    budgetStore: thoughtOrganizeBudgetStore,
    contentModeration,
  });

  // HoloAI「一个发现」（2026-10-23 实施包 G3/D06+D07）：控制/运行存储。
  // 总开关 config.discovery.enabled（HOLO_DISCOVERY_ENABLED，默认 false）——
  // 未启用时 capabilities 仍返回 enabled=false 供客户端解释，其余端点统一 503。
  // 路由注册在下方后台成本中间件之后（Hono 只对先注册的中间件生效——
  // 与 thought 路由同模式：阶段请求先经 checkIngress 建域，再进控制器）。
  const discoveryControlStore = config.discoveryControlStore
    ?? createDiscoveryControlStore(database.db);
  const discoveryRunStore = config.discoveryRunStore ?? createDiscoveryRunStore(database.db, {
    attemptsPerDay: config.discovery.attemptsPerDay,
  });
  // 1.1.5 S3/S4：候选异步作业存储。密钥缺失/无效时优雅禁用（异步端点 503、capabilities
  // features.asyncCandidates=false，客户端回落同步端点）——与云端分析密钥同纪律。
  let discoveryStageJobStore = config.discoveryStageJobStore ?? null;
  if (!discoveryStageJobStore && config.discovery.jobEncryptionKey) {
    try {
      discoveryStageJobStore = createDiscoveryStageJobStore(database.db, {
        encryptionKey: config.discovery.jobEncryptionKey,
      });
    } catch (error) {
      console.error("[holo-backend] 发现异步作业密钥无效，异步候选保持禁用:", describeError(error));
    }
  }

  // 请求耗时日志中间件
  const requestLogger = createRequestLogger(database.db);
  app.use('*', requestLogger.middleware);
  requestLogger.startFlushTimer();
  app.requestLogger = requestLogger;
  // 日志保留期（2026-12-19 后端优化 A1）：启动清一次，之后按周期分批清理两张日志表。
  // 不再由各存储各自在构造时删表；失败只计数，句柄挂在 app 上供关停汇总与指标读取。
  const logRetention = createLogRetentionSweeper(database.db, {
    targets: [
      { table: "request_logs", retentionDays: REQUEST_LOG_RETENTION_DAYS },
      { table: "ai_call_logs", retentionDays: config.logRetentionDays },
      {
        // 业务事件：原事件只留 7 天，过期前先聚合成日汇总（不含追踪摘要）再删除
        table: "business_events",
        column: "created_at_ms",
        retentionDays: BUSINESS_EVENT_RETENTION_DAYS,
        beforeDelete: (cutoffMs) => {
          rollupBusinessEvents(database.db, { olderThanMs: cutoffMs });
        },
      },
      // 2026-12-22 P2-10：以下三张表原本只在「收到新数据时」顺手清理，低流量或长期运行时
      // 过期行会一直留着。保留期与各存储内的清理用同一常量，这里只多了按周期的兜底。
      { table: "product_events", column: "received_at_ms", retentionDays: days(PRODUCT_EVENT_RETENTION_MS) },
      { table: "crash_reports", column: "received_at_ms", retentionDays: days(CRASH_REPORT_RETENTION_MS) },
      { table: "agent_telemetry_events", column: "received_at_ms", retentionDays: days(AGENT_TELEMETRY_RETENTION_MS) },
      // 后台成本台账：此前只在进程启动时清一次，长期不重启时 90 天前的行不会过期
      { table: "background_cost_calls", column: "created_at", unit: "ms", retentionDays: BACKGROUND_COST_RETENTION_DAYS },
    ],
  });
  app.logRetention = logRetention;
  logRetention.start();
  // 关停汇总（D2 由 server.js 调用）：先停周期任务，再冲刷缓冲日志。可重复调用。
  let shutdownDone = false;
  app.shutdown = async () => {
    if (shutdownDone) return;
    shutdownDone = true;
    logRetention.stop();
    agentStepCleanup.stop();
    cloudTaskCleanup?.stop();
    thoughtBudgetRecovery.stop();
    requestLogger.shutdown();
    businessEvents.flush();
  };

  // 后台调用统一建立可信预算主体，入口先挡旧版/超长内容，再在模型调用处原子预留。
  app.use("/v1/*", async (context, next) => {
    if (context.req.method !== "POST") return next();
    // backgroundPathPurpose（2026-10-23）：在静态 BACKGROUND_PATHS 之外前缀匹配
    // 「一个发现」两阶段路径（/v1/discovery/runs/:id/candidates|verify，含动态 runID 段）
    const pathPurpose = backgroundPathPurpose(context.req.path);
    if (!pathPurpose && context.req.path !== "/v1/ai/chat/completions") return next();
    try {
      // B2：有界读取——Content-Length 超限直接 413，缺头（分块传输）时流式累计字节、超限即中止；
      // 解析结果记入 context（holoRequestBody），下游想法路由复用真实字节数做路由上限检查。
      const body = await readBoundedIngressBody(context, config.backgroundCost.maxInputBytes);
      const purpose = pathPurpose ?? body?.purpose;
      if (!BACKGROUND_PURPOSES.has(purpose)) return next();
      const deviceId = await getDeviceId(context, config);
      const subject = backgroundSubject(deviceId, entitlementStore.get(deviceId));
      backgroundCostGuard.checkIngress({ subject, userAgent: context.req.header("user-agent"), body });
      return await backgroundCostGuard.run(subject, next);
    } catch (error) {
      return createErrorResponse(context, error);
    }
  });

  // 「一个发现」路由组：注册在后台成本中间件之后（Hono 中间件只作用于先注册的
  // 中间件之后匹配的路由），阶段请求先经 checkIngress（字节数/最低版本/预算试探）
  // 并建立 AsyncLocalStorage 预算主体域，再进入控制器。
  registerDiscoveryRoutes(app, {
    config,
    providers,
    getDeviceId,
    entitlementStore,
    usageStore,
    adminLogStore,
    getSessionId,
    controlStore: discoveryControlStore,
    runStore: discoveryRunStore,
    stageJobStore: discoveryStageJobStore,
    backgroundCostGuard,
    captureAiCallLogs,
  });
  // v4 洞察送达台账（预算墙计数；自迁移表，只存 device_id+时间戳）。
  const insightDeliveryStore = createInsightDeliveryStore(database.db);

  // v3 选题端点（2026-11-08 方案）：独立灰度闸 config.discovery.topicEnabled，默认关。
  registerTopicSelectionRoutes(app, {
    config,
    providers,
    database,
    getDeviceId,
    entitlementStore,
    backgroundCostGuard,
  });

  const runAdminTestChat = createAdminTestChatRunner({
    config,
    providers,
    logStore: adminLogStore,
  });

  registerAdminRoutes(app, {
    config,
    logStore: adminLogStore,
    featureFlagStore,
    runTestChat: runAdminTestChat,
    getReleaseStatus: () => buildAdminReleaseStatus(
      config,
      app.agentStepIdempotencyEncryption,
      database.db,
    ),
    reportStore: contentReportStore,
    feedbackStore,
    db: database.db,
    acceptanceStore,
    entitlementResolver,
    getBusinessMetrics: ({ hours }) => sampleBusinessMetrics(hours),
  });

  // C1：业务指标快照。每次调用顺带记住本次队列等待数，供「连续两个采样点增长」判定。
  let previousQueueWaiting = null;
  function sampleBusinessMetrics(hours) {
    const sinceMs = Date.now() - hours * 3600 * 1000;
    const report = computeBusinessMetrics(database.db, {
      sinceMs,
      runtime: {
        requestLogger: () => requestLogger.stats(),
        adminLogStore: () => adminLogStore.stats?.() ?? null,
        businessEvents: () => businessEvents.stats(),
        logRetention: () => logRetention.stats(),
        // 调度器运行态：在途数、等待数、是否已停止领取、并发上限、租约是否启用（纯计数与布尔）
        cloudScheduler: () => cloudAnalysisExecutor?.stats?.() ?? null,
        // 想法预算运行态（D）：悬挂预留数量/金额/最老年龄 + 被拒绝的迟到/重复/错主体写入口计数
        thoughtBudget: () => (thoughtOrganizeBudgetStore.runningSnapshot
          ? { ...thoughtOrganizeBudgetStore.runningSnapshot(), rejects: thoughtOrganizeBudgetStore.rejectStats?.() ?? null }
          : null),
        relateRollingGuard: () => backgroundCostGuard.relateRollingStats?.() ?? null,
        previousQueueWaiting,
      },
    });
    previousQueueWaiting = report.cloudTasks.queue.waiting;
    return report;
  }

  app.get("/v1/health", (context) => {
    return context.json({
      ok: true,
      service: "holo-ai-gateway",
    });
  });

  // 公网法律文档页（App Store 审核与用户浏览器入口；内容与 App 内
  // LegalDocumentSheet 同源，更新法务文案时两处同步改）
  const legalDoc = (kind) => (context) => {
    const fallback = "en";
    let lang = context.req.query("lang");
    if (!lang) {
      const accept = String(context.req.header("accept-language") ?? "").toLowerCase();
      if (/zh-(tw|hk|hant|hmo?|mo)/.test(accept)) {
        lang = "zh-Hant";
      } else if (/^zh|,zh/.test(accept)) {
        lang = "zh-Hans";
      } else if (/^en/.test(accept)) {
        lang = "en";
      } else {
        lang = fallback;
      }
    }
    const known = ["zh-Hans", "zh-Hant", "en"];
    const resolved = known.includes(lang) ? lang : fallback;
    context.header("Content-Type", "text/html; charset=utf-8");
    context.header("Cache-Control", "public, max-age=3600");
    try {
      return context.body(legalDocCache[`${kind}-${resolved}`] ?? "");
    } catch {
      return context.text("Document unavailable", 503);
    }
  };
  const legalDocCache = {
    "privacy-zh-Hans": readFileSync(new URL("./legal/privacy-zh-Hans.html", import.meta.url), "utf8"),
    "privacy-zh-Hant": readFileSync(new URL("./legal/privacy-zh-Hant.html", import.meta.url), "utf8"),
    "privacy-en": readFileSync(new URL("./legal/privacy-en.html", import.meta.url), "utf8"),
    "terms-zh-Hans": readFileSync(new URL("./legal/terms-zh-Hans.html", import.meta.url), "utf8"),
    "terms-zh-Hant": readFileSync(new URL("./legal/terms-zh-Hant.html", import.meta.url), "utf8"),
    "terms-en": readFileSync(new URL("./legal/terms-en.html", import.meta.url), "utf8"),
  };
  app.get("/privacy", legalDoc("privacy"));
  app.get("/terms", legalDoc("terms"));

  app.post("/v1/auth/apple/session", async (context) => {
    try {
      if (!holoSessionService) {
        throw new GatewayError("AUTH_UNAVAILABLE", "Holo session secret is not configured", 503);
      }
      const request = await readJson(context);
      let identity;
      try {
        identity = await appleIdentityVerifier.verify(request.identityToken);
      } catch {
        throw new GatewayError("INVALID_APPLE_IDENTITY", "Apple identity token is invalid", 401);
      }
      const token = await holoSessionService.issue(identity.sub);
      const session = await holoSessionService.verify(token);
      context.header("Cache-Control", "no-store");
      return context.json({
        token,
        expiresAt: session.expiresAt,
        internalDiagnostics: session.internalDiagnostics,
      });
    } catch (error) {
      return createErrorResponse(context, error);
    }
  });

  app.post("/v1/auth/apple/link-device", async (context) => {
    try {
      return await appleDeviceLinkService.handleLinkRequest(context, await readJson(context));
    } catch (error) {
      return createErrorResponse(context, error);
    }
  });

  app.delete("/v1/auth/apple/link-device", async (context) => {
    try {
      return await appleDeviceLinkService.handleUnlinkRequest(context);
    } catch (error) {
      return createErrorResponse(context, error);
    }
  });

  // App Store Guideline 5.1.1v / TN3194：账号删除时撤销 Sign in with Apple 凭证。
  // P02（2026-10-04 体检）：撤销接口只认 access/refresh token——此前误传 identity
  // token（hint=id_token），撤销从未真正生效。现在：登录时客户端把授权码报到
  // register-revocation-token，后端换 refresh token 加密留存；删除时凭留存 token
  // 真正撤销并即焚。历史账号无留存 token 时返回 ok=false（200），删除流程照常
  // 继续并由客户端给出官方撤销指引——不以撤销失败阻断账号删除。
  app.post("/v1/auth/apple/register-revocation-token", async (context) => {
    try {
      const request = await readJson(context);
      let identity;
      try {
        identity = await appleIdentityVerifier.verify(request.identityToken);
      } catch {
        throw new GatewayError("INVALID_APPLE_IDENTITY", "Apple identity token is invalid", 401);
      }
      // 携带有效设备会话时顺手关联该设备与 Apple 账号（支持跨端权益同步）。
      // 缺少设备会话时跳过附带绑定，不阻断合法的撤销凭证登记（B1：linkIncidental 永不抛错）。
      // 新客户端只由显式、带代次的绑定写入；迟到的撤销登记不可改绑设备。
      if (context.req.header("x-holo-sharing-generation") == null) {
        await appleDeviceLinkService.linkIncidental(context, identity);
      }
      if (!appleRevokeService.isConfigured() || !appleTokenStore.configured) {
        throw new GatewayError("APPLE_REVOKE_NOT_CONFIGURED", "Apple credential revocation is not configured", 503);
      }
      try {
        const { refreshToken } = await appleRevokeService.exchangeAuthorizationCode(
          request.authorizationCode,
          { clientId: identity.audience },
        );
        appleTokenStore.save(identity.sub, refreshToken);
      } catch (error) {
        throw new GatewayError(
          "APPLE_TOKEN_EXCHANGE_FAILED",
          error.message || "Apple authorization code exchange failed",
          502,
        );
      }
      context.header("Cache-Control", "no-store");
      return context.json({ ok: true });
    } catch (error) {
      return createErrorResponse(context, error);
    }
  });

  app.post("/v1/auth/apple/revoke", async (context) => {
    try {
      const request = await readJson(context);
      let identity;
      try {
        identity = await appleIdentityVerifier.verify(request.identityToken);
      } catch {
        throw new GatewayError("INVALID_APPLE_IDENTITY", "Apple identity token is invalid", 401);
      }
      if (!appleRevokeService.isConfigured()) {
        throw new GatewayError("APPLE_REVOKE_NOT_CONFIGURED", "Apple credential revocation is not configured", 503);
      }
      // 请求携带新鲜授权码时先换先存（覆盖旧 token），再走留存凭证撤销
      if (typeof request.authorizationCode === "string" && request.authorizationCode.length > 0
        && appleTokenStore.configured) {
        try {
          const { refreshToken } = await appleRevokeService.exchangeAuthorizationCode(
            request.authorizationCode,
            { clientId: identity.audience },
          );
          appleTokenStore.save(identity.sub, refreshToken);
        } catch {
          // 换取失败不阻断撤销——继续用已留存的 token
        }
      }
      const storedToken = appleTokenStore.lookup(identity.sub);
      if (!storedToken) {
        appleDeviceLinkStore.removeByAppleSub(identity.sub);
        context.header("Cache-Control", "no-store");
        return context.json({ ok: false, reason: "REFRESH_TOKEN_UNAVAILABLE" });
      }
      try {
        await appleRevokeService.revoke(storedToken, { clientId: identity.audience });
      } catch (error) {
        throw new GatewayError(
          "APPLE_REVOKE_FAILED",
          error.message || "Apple credential revocation failed",
          502,
        );
      }
      // 撤销成功即焚：SIWA 凭证已吊销，留存凭证完成使命
      appleTokenStore.remove(identity.sub);
      appleDeviceLinkStore.removeByAppleSub(identity.sub);
      context.header("Cache-Control", "no-store");
      return context.json({ ok: true });
    } catch (error) {
      return createErrorResponse(context, error);
    }
  });

  app.get("/v1/internal/ai-logs/:requestId", async (context) => {
    try {
      await requireInternalDiagnostics(context, holoSessionService);
      const entry = adminLogStore.get(context.req.param("requestId"));
      if (!entry) {
        throw new GatewayError("INTERNAL_LOG_NOT_FOUND", "Internal log is not in the hot cache", 404);
      }
      context.header("Cache-Control", "no-store");
      return context.json({ log: entry });
    } catch (error) {
      return createErrorResponse(context, error);
    }
  });

  app.get("/v1/release/status", (context) => {
    return context.json(buildPublicReleaseStatus());
  });

  if (overrides.exposePromptEndpointsForTests === true) {
    app.get("/v1/prompts", (context) => {
      return context.json({
        prompts: listPrompts(),
      });
    });

    app.get("/v1/prompts/meta", (context) => {
      return context.json({
        prompts: listPromptMetadata(),
      });
    });

    app.get("/v1/prompts/:type", (context) => {
      try {
        const prompt = getPrompt(context.req.param("type"));
        if (!prompt) {
          throw new GatewayError("PROMPT_NOT_FOUND", "Prompt type is not supported", 404);
        }
        return context.json(prompt);
      } catch (error) {
        return createErrorResponse(context, error);
      }
    });
  }

  app.get("/v1/catalog/finance-categories", (context) => {
    return context.json(getFinanceCategoryCatalog());
  });

  // 官网埋点（2026-11-30）：浏览器 beacon 调用，无鉴权无 cookie。
  // 只收 kind(view/download)+path+referrer，UA/IP 从请求头取；view 按 IP+路径去重。
  // 供官网流量统计与「官网下载装机」模糊归因（同 IP 时间窗匹配，见 webAnalytics.js）。
  const WEB_HIT_ALLOWED_ORIGINS = ["https://holoapp.cn", "https://www.holoapp.cn"];
  app.post("/v1/web/hit", async (context) => {
    const origin = context.req.header("origin");
    if (origin && WEB_HIT_ALLOWED_ORIGINS.includes(origin)) {
      context.header("Access-Control-Allow-Origin", origin);
      context.header("Vary", "Origin");
    }
    try {
      if (Number(context.req.header("content-length") ?? 0) > 2048) {
        throw new GatewayError("PAYLOAD_TOO_LARGE", "Request body too large", 413);
      }
      const body = await readJson(context);
      const kind = body.kind;
      if (kind !== "view" && kind !== "download") {
        throw new GatewayError("INVALID_REQUEST", "kind must be view or download", 400);
      }
      webAnalytics.recordHit({
        kind,
        campaign: body.campaign,
        trafficSource: body.trafficSource,
        path: typeof body.path === "string" ? body.path.slice(0, 200) : "/",
        referrer: typeof body.referrer === "string" ? body.referrer.slice(0, 300) : null,
        ip: clientIp(context),
        userAgent: (context.req.header("user-agent") ?? "").slice(0, 300),
      });
      return context.json({ ok: true });
    } catch (error) {
      return createErrorResponse(context, error);
    }
  });

  app.post("/v1/app-attest/challenge", async (context) => {
    try {
      await readJson(context);
      return context.json({
        challenge: randomBytes(32).toString("base64url"),
        expiresInSeconds: 300,
      });
    } catch (error) {
      return createErrorResponse(context, error);
    }
  });

  app.post("/v1/app-attest/assert", async (context) => {
    try {
      const request = await readJson(context);

      if (!config.auth.enforceAppAttest && request.debug === true) {
        return context.json({
          ok: true,
          mode: "debug",
        });
      }

      throw new GatewayError("APP_ATTEST_REQUIRED", "App Attest is not implemented yet", 401);
    } catch (error) {
      return createErrorResponse(context, error);
    }
  });

  // 设备会话（S01）：持钥证明换短效 JWT。挑战一次性防重放；同一签名密钥不同 audience。
  app.post("/v1/auth/device/challenge", async (context) => {
    try {
      if (!deviceSessionService) {
        throw new GatewayError("AUTH_UNAVAILABLE", "Device session secret is not configured", 503);
      }
      await readJson(context);
      context.header("Cache-Control", "no-store");
      return context.json(deviceSessionService.issueChallenge());
    } catch (error) {
      return createErrorResponse(context, error);
    }
  });

  app.post("/v1/auth/device/session", async (context) => {
    try {
      if (!deviceSessionService) {
        throw new GatewayError("AUTH_UNAVAILABLE", "Device session secret is not configured", 503);
      }
      const request = await readJson(context);
      let token;
      try {
        token = await deviceSessionService.issueSession({
          deviceId: request.deviceId,
          publicKey: request.publicKey,
          signature: request.signature,
          challenge: request.challenge,
        });
      } catch (error) {
        throw new GatewayError("INVALID_DEVICE_BINDING", error.message, 401);
      }
      const session = await deviceSessionService.verifySession(token);
      // 官网下载来源归因（2026-11-30）：设备首次联网时判定一次，失败不影响登录。
      try {
        webAnalytics.attributeDevice(request.deviceId, clientIp(context));
      } catch (error) {
        console.error("[web-analytics] attribution failed:", describeError(error));
      }
      context.header("Cache-Control", "no-store");
      return context.json({
        token,
        expiresAt: session.expiresAt,
      });
    } catch (error) {
      return createErrorResponse(context, error);
    }
  });

  function sharingGeneration(context) {
    const raw = context.req.header("x-holo-sharing-generation");
    if (raw == null) return null;
    return /^[1-9][0-9]*$/.test(raw) && Number.isSafeInteger(Number(raw)) ? Number(raw) : 0;
  }

  const subscriptionStatusFor = (context, deviceId, quotaMode = config.quotaModeDefault) => {
    const entitlement = entitlementResolver.resolve(deviceId, sharingGeneration(context));
    // 仅传来源类别，绝不回传购买者标识。旧 App 忽略该头。
    if (entitlement.source === "backend" && entitlement.isPlusActive) {
      context.header("x-holo-plus-origin", entitlement.usageSubjectId === `purchase:${deviceId}` ? "direct" : "shared");
    }
    const status = buildSubscriptionStatus(entitlement, quotaActionLedgerStore, { quotaMode });
    // 服务端可控行为开关（admin 改完即生效，客户端下次刷新订阅状态时应用）
    status.featureFlags = featureFlagStore.getAll();
    return status;
  };

  app.get("/v1/subscription/status", async (context) => {
    try {
      const deviceId = await getDeviceId(context, config);
      context.header("Cache-Control", "no-store");
      return context.json(subscriptionStatusFor(context, deviceId, resolveQuotaMode(context, config)));
    } catch (error) {
      return createErrorResponse(context, error);
    }
  });

  app.post("/v1/subscription/sync", async (context) => {
    try {
      const deviceId = await getDeviceId(context, config);
      const request = await readJson(context);
      const verified = await appleReceiptVerifier.verify(request);
      // 归属防复用（2026-10-31 审计 D2）：同一笔购买绑定设备数有上限。
      // 本机已绑同一笔购买的重放（换设备/续期 re-sync）不受影响——以购买链记录为准，
      // 即使设备当前生效的是另一条链。
      if (verified.tier === "plus" && verified.originalTransactionId) {
        const samePurchase = entitlementStore.ownsPurchase(deviceId, verified.originalTransactionId);
        if (!samePurchase) {
          const others = entitlementStore.countOtherActiveDevicesByOriginalTransaction(
            verified.originalTransactionId,
            deviceId,
          );
          if (others >= config.subscription.deviceLimit) {
            throw new GatewayError(
              "SUBSCRIPTION_DEVICE_LIMIT",
              "This subscription is already linked to the maximum number of devices",
              409,
              { deviceLimit: config.subscription.deviceLimit },
            );
          }
        }
      }
      // 乱序保护（2026-12-22 P1-01）：旧交易晚到不覆盖较新权益；重复同步幂等；
      // 证据不足且会降级时暂缓，由客户端稍后重新同步。shadow 只记录不拦截（回滚开关）。
      const shadow = config.subscription.outOfOrderPolicy === "shadow";
      const outcome = entitlementStore.applyVerified(deviceId, verified, shadow ? { force: true } : undefined);
      context.header("Cache-Control", "no-store");
      return context.json({
        ...subscriptionStatusFor(context, deviceId, resolveQuotaMode(context, config)),
        syncResult: {
          applied: outcome.applied || (shadow && outcome.decision === "applied"),
          reason: outcome.detail ?? null,
          decision: outcome.decision,
        },
      });
    } catch (error) {
      return createErrorResponse(context, error);
    }
  });

  app.post("/v1/subscription/acceptance", async (context) => {
    try {
      await requireInternalDiagnostics(context, holoSessionService);
      const deviceId = await getDeviceId(context, config);
      const request = await readJson(context);
      if (request.mode === "followPurchase") {
        acceptanceStore.clear(deviceId);
      } else if (request.mode === "free" || request.mode === "plus") {
        acceptanceStore.set(deviceId, request.mode);
      } else {
        throw new GatewayError("INVALID_ACCEPTANCE_MODE", "Unsupported acceptance mode", 400);
      }
      context.header("Cache-Control", "no-store");
      return context.json(subscriptionStatusFor(context, deviceId, resolveQuotaMode(context, config)));
    } catch (error) {
      return createErrorResponse(context, error);
    }
  });

  app.post("/v1/subscription/acceptance/reset", async (context) => {
    try {
      await requireInternalDiagnostics(context, holoSessionService);
      const deviceId = await getDeviceId(context, config);
      const entitlement = entitlementResolver.resolve(deviceId, sharingGeneration(context));
      if (entitlement.source !== "acceptance") {
        throw new GatewayError(
          "ACCEPTANCE_MODE_REQUIRED",
          "Quota reset is only available in acceptance mode",
          400,
        );
      }
      quotaActionLedgerStore.reset(entitlement.usageSubjectId);
      context.header("Cache-Control", "no-store");
      return context.json(subscriptionStatusFor(context, deviceId, resolveQuotaMode(context, config)));
    } catch (error) {
      return createErrorResponse(context, error);
    }
  });

  app.post("/v1/ai/chat/completions", async (context) => {
    let quotaReservation = null;
    try {
      const request = await readJson(context);
      validateChatRequest(request, { profileBriefMaxBytes: config.limits?.profileBriefMaxBytes });
      rejectClientRouting(request);

      const purpose = request.purpose ?? "chat";
      // 防旁路（2026-10-23 实施包 03 §3.1）：「一个发现」两个 purpose 只能由专用
      // 控制器调用（run/授权/预算/租约全链路检查），通用 chat 即使注册了路由也直接拒绝，
      // 避免发现变成无控制的低成本通道。
      if (purpose === DISCOVERY_PURPOSES.candidates || purpose === DISCOVERY_PURPOSES.verify) {
        throw new GatewayError("DISCOVERY_PURPOSE_BYPASS_BLOCKED", "Discovery purposes require the dedicated endpoints", 400);
      }
      const route = config.routes[purpose];
      if (!route) {
        throw new GatewayError("UNKNOWN_PURPOSE", `Unsupported purpose: ${purpose}`, 400);
      }

      const deviceId = await getDeviceId(context, config);
      const entitlement = entitlementResolver.resolve(deviceId, sharingGeneration(context));
      const quotaType = quotaTypeForPurpose(purpose);
      const quotaActionId = resolveQuotaActionId(request, purpose);
      const requestLimits = resolveChatRequestLimits(config, route);
      const usage = usageStore.consume({
        deviceId,
        purpose,
        minuteLimit: requestLimits.perMinute,
        dailyLimit: requestLimits.perDay,
      });
      if (!usage.allowed) {
        throw new GatewayError("RATE_LIMITED", "Device rate limit exceeded", 429);
      }

      const provider = providers.get(route.provider);
      if (!provider) {
        throw new GatewayError("MODEL_UNAVAILABLE", `Provider unavailable: ${route.provider}`, 503);
      }

      if (quotaType) {
        quotaReservation = {
          subjectId: entitlement.usageSubjectId,
          tier: entitlement.tier,
          quotaType,
          actionId: quotaActionId,
          mode: resolveQuotaMode(context, config),
        };
        const reservation = quotaActionLedgerStore.reserve(quotaReservation);
        if (!reservation.allowed) {
          quotaReservation = null;
          const quotaError = quotaExceededError(reservation);
          if (captureAiCallLogs) {
            const quotaLogId = adminLogStore.startAiCall({
              deviceId,
              purpose,
              sessionId: getSessionId(context),
              provider: route.provider,
              model: route.model,
              stream: request.stream === true,
              request: {
                messageCount: request.messages.length,
                messageRoles: request.messages.map((message) => message.role),
                responseFormat: request.response_format ?? null,
              },
            });
            adminLogStore.finishAiCall(quotaLogId, {
              status: "quota_exceeded",
              error: serializeError(quotaError),
              response: quotaError.details,
            });
          }
          throw quotaError;
        }
        quotaReservation = {
          ...quotaReservation,
          actionId: reservation.actionId,
          cost: reservation.cost,
          // 结算必须回到受理时的原周期（2026-12-22 P1-02）：跨月完成的操作不能算进新月
          periodKey: reservation.periodKey,
          // 预留归属标记（2026-12-22 P1-02）：迟到的重复释放删不掉别的执行者的预留
          ownerToken: reservation.ownerToken ?? null,
        };
        context.header("X-Holo-Quota-Type", quotaType);
      }

      const isToolCallingPurpose = TOOL_CALLING_PURPOSES.has(purpose);
      const serverPrompt = injectServerPrompt(purpose, request.messages, {
        language: context.req.header("x-holo-language"),
        intentQuantityVersion: context.req.header("x-holo-intent-quantity"),
        // 个人档案通道：用户亲写档案原文随请求上行，服务端统一注入（详见 serverPromptPolicy）
        profileBrief: request.profileBrief,
        profileChannelEnabled: config.profileChannel?.enabled,
        profileBriefMaxBytes: config.limits?.profileBriefMaxBytes,
        // 透传客户端工具定义以识别老客户端能力边界（防旧端+新后端静默错答）
        clientTools: isToolCallingPurpose ? request.tools : undefined,
      });
      const isAgentLoop = purpose === "agent_loop";
      const upstreamRequest = {
        purpose,
        messages: serverPrompt.messages,
        stream: request.stream === true,
        model: route.model,
        temperature: route.temperature,
        maxTokens: route.maxTokens,
        responseFormat: request.response_format,
        reasoningEffort: route.reasoningEffort,
        ...(typeof route.enableThinking === "boolean" ? { enableThinking: route.enableThinking } : {}),
        ...(isToolCallingPurpose && Array.isArray(request.tools) && request.tools.length > 0
          ? { tools: request.tools }
          : {}),
        ...(isToolCallingPurpose && request.tool_choice !== undefined
          ? { toolChoice: request.tool_choice }
          : {}),
        ...(isToolCallingPurpose && typeof request.parallel_tool_calls === "boolean"
          ? { parallelToolCalls: request.parallel_tool_calls }
          : {}),
        ...(isToolCallingPurpose ? { includeUsage: true } : {}),
        // agent_loop 是 step 幂等请求：锁屏/切后台导致的客户端断开是系统行为而非用户意图，
        // 不能连坐取消上游模型调用（2026-08-30 锁屏事故：30s 后台窗口内模型边算边被掐，
        // 缓存永远建不起来，4 次重试全部从头算全部作废）。断开后让上游算完并落幂等缓存，
        // 客户端重发同 stepID 直接命中秒回，每个后台窗口都能推进一步。
        // 其余 purpose（含流式 chat）保持断开即止，不为已离开的连接浪费上游算力。
        // 后台萃取类同理（2026-11-27 降本）：断开后算完并落进程内重放缓存，重发同一包直接命中。
        clientSignal: isAgentLoop || REPLAYABLE_COMPLETION_PURPOSES.has(purpose)
          ? undefined
          : context.req.raw.signal,
      };
      const stepIdentity = resolveAgentStepIdentity(isAgentLoop, request);
      // 日志入口只传元数据（2026-12-19 后端优化 A1）：不为日志复制 messages 或正文；
      // 所有用途一视同仁，正文类 purpose 不再需要单独名单。存储层另有最终约束。
      // 唯一例外是本机合成调试模式（非生产且显式开启，capturesContent 为 true）：
      // 此时才把 messages 交给日志组件用于本地排障。
      const logRequestSummary = adminLogStore.capturesContent?.(purpose) === true
        ? {
            messages: upstreamRequest.messages,
            responseFormat: request.response_format ?? null,
            temperature: route.temperature,
            maxTokens: route.maxTokens,
          }
        : {
            messageCount: upstreamRequest.messages.length,
            messageRoles: upstreamRequest.messages.map((message) => message.role),
            contentLength: upstreamRequest.messages.reduce(
              (total, message) => total + messageContentLength(message.content),
              0,
            ),
            responseFormat: request.response_format ?? null,
            temperature: route.temperature,
            maxTokens: route.maxTokens,
            ...(isAgentLoop
              ? { runId: request.runId ?? null, stepId: request.stepId ?? null }
              : {}),
          };
      const logId = captureAiCallLogs
        ? adminLogStore.startAiCall({
            deviceId,
            purpose,
            sessionId: getSessionId(context),
            provider: route.provider,
            model: route.model,
            promptType: serverPrompt.promptType,
            promptVersion: serverPrompt.promptVersion,
            stream: upstreamRequest.stream,
            request: logRequestSummary,
          })
        : null;

      if (logId) {
        context.header("X-Holo-Request-Id", logId);
      }

      // AI 内容安全审核（App Store Guideline 1.2）：调用上游模型前审核用户输入。
      // 命中违规则释放配额、记录日志并返回拦截响应，不把违规内容送到模型。
      const moderationResult = await contentModeration.moderate(
        extractLastUserText(upstreamRequest.messages),
      );
      if (!moderationResult.passed) {
        releaseQuota(quotaActionLedgerStore, quotaReservation);
        if (logId) {
          adminLogStore.finishAiCall(logId, {
            status: "moderation_blocked",
            response: {
              labels: moderationResult.labels,
              riskLevel: moderationResult.riskLevel,
            },
          });
        }
        if (upstreamRequest.stream) {
          return streamModerationBlocked({ requestId: logId, quotaType });
        }
        return context.json(moderationRefusalCompletion(), 200);
      }

      // 「一个发现」v4 洞察（2026-11-20 方案 02-B4 方案 A）：缓冲后校验模式——
      // 不透传模型原始流（闸门必须在完整输出上跑），对客户端以 SSE 心跳保活，
      // 收齐 → insightGate → 轻量修复/拒因重试一次 → 单个最终 chunk 输出校验过的
      // InsightDraft JSON。iOS SSEParser 跳过 ": hb" 注释行，天然兼容。
      if (purpose === "discovery_insight_v2") {
        return await handleInsightV2Completion(context, {
          request, upstreamRequest, provider, route, config,
          language: context.req.header("x-holo-language"),
          deviceId, entitlement,
          insightDeliveryStore,
          logId, captureAiCallLogs, adminLogStore,
          quotaReservation, quotaActionLedgerStore,
        });
      }

      if (upstreamRequest.stream) {
        return streamChat(context, provider, upstreamRequest, {
          insightHealth: purpose === "insight" ? insightHasHealth(request.messages) : undefined,
          logStore: logId ? adminLogStore : null,
          logId,
          requestId: logId,
          quotaType,
          onSuccess: () => commitQuota(quotaActionLedgerStore, quotaReservation),
          onFailure: () => releaseQuota(quotaActionLedgerStore, quotaReservation),
        });
      }

      let acquiredStep = null;
      let insightUsage = null;
      try {
        if (stepIdentity) {
          const stepGate = acquireAgentStep(
            stepIdempotencyStore,
            stepIdentity,
            config.agentStepIdempotencyTtlSeconds,
          );
          if (stepGate.type === "conflict") {
            logAgentStepEvent("agent_step_conflict", stepIdentity, { errorCode: "STEP_ID_CONFLICT" });
            throw new GatewayError("STEP_ID_CONFLICT", "Step was already used with a different payload", 409);
          }
          if (stepGate.type === "in_progress") {
            logAgentStepEvent("agent_step_in_progress", stepIdentity, { errorCode: "STEP_IN_PROGRESS" });
            throw new GatewayError("STEP_IN_PROGRESS", "Step is currently in progress", 409);
          }
          if (stepGate.type === "failed_final") {
            logAgentStepEvent("agent_step_failed_final_replayed", stepIdentity, {
              errorCode: stepGate.record.errorCode ?? "UPSTREAM_ERROR",
            });
            throw new GatewayError(
              stepGate.record.errorCode ?? "UPSTREAM_ERROR",
              "Step previously failed with a terminal error",
              stepGate.record.errorStatus ?? 502,
            );
          }
          if (stepGate.type === "completed") {
            logAgentStepEvent("agent_step_idempotency_hit", stepIdentity);
            if (logId) {
              adminLogStore.finishAiCall(logId, {
                status: "success",
                response: {
                  status: "idempotency_hit",
                  runId: stepIdentity.runId,
                  stepId: stepIdentity.stepId,
                  usage: stepGate.record.usage ?? null,
                },
              });
            }
            context.header("X-Holo-Step-Idempotency", "hit");
            commitQuota(quotaActionLedgerStore, quotaReservation);
            return context.json(JSON.parse(stepGate.record.response));
          }
          acquiredStep = stepIdentity;
          logAgentStepEvent("agent_step_acquired", stepIdentity);
        }
        const deterministicIntentResult = purpose === "intent"
          ? buildDeterministicIntentCompletion(upstreamRequest.messages, route.model)
          : null;
        // 长结构化任务用流式拉取（provider 支持时）。返回结构与
        // complete() 一致，下游的校验、幂等、审核和日志契约不变。
        const useStream = INTERNAL_STREAM_COMPLETION_PURPOSES.has(purpose)
          && typeof provider.completeViaStream === "function";
        const upstreamComplete = useStream
          ? provider.completeViaStream.bind(provider)
          : provider.complete.bind(provider);
        const replayable = !deterministicIntentResult && REPLAYABLE_COMPLETION_PURPOSES.has(purpose);
        const replay = replayable
          ? await completionReplayCache.run(
              completionReplayKey({ deviceId, request: upstreamRequest }),
              () => upstreamComplete(upstreamRequest),
            )
          : null;
        if (replay && replay.source !== "upstream") {
          context.header("X-Holo-Replay", replay.source);
        }
        let result = replay?.result ?? deterministicIntentResult ?? (purpose === "insight"
          ? await completeInsightWithRetry(upstreamComplete, upstreamRequest)
          : await upstreamComplete(upstreamRequest));
        if (purpose === "insight") {
          insightUsage = result.usage ?? null;
          const choice = result.choices[0];
          const content = validatedInsight(
            choice.message.content,
            choice.finish_reason,
            insightHasHealth(request.messages),
            insightAllowedNumbers(request.messages),
          );
          upstreamRequest.clientSignal?.throwIfAborted();
          result = { ...result, choices: [{ ...choice, message: { ...choice.message, content } }] };
        }
        if (purpose === "agent_loop") {
          const agentContent = result?.choices?.[0]?.message?.content;
          const agentValidation = validateAgentLoopContent(agentContent ?? "");
          if (!agentValidation.valid) {
            // 向后兼容已发布客户端：Agent 模型偶发输出坏 JSON 时，不能用 502
            // 提前终止整个用户任务。返回一个可解码的继续推理轮，让客户端正常
            // 消耗本轮预算、提交新 step，并把恢复标记带给下一轮模型。
            result.choices[0].message.content = JSON.stringify({
              status: "need_more_analysis",
              reasoning: [
                "[HOLO_AGENT_RESPONSE_RECOVERY_V1]",
                "上一轮输出未通过 Agent 协议校验；请丢弃坏结构并重新生成完整 JSON。",
              ].join("\n"),
              toolRequests: [],
              claims: [],
              warnings: ["response_contract_recovery"],
            });
            if (stepIdentity) {
              logAgentStepEvent("agent_response_recovery_envelope", stepIdentity, {
                errorCode: "INVALID_AGENT_JSON",
              });
            }
          } else {
            if (stepIdentity && agentValidation.repairs?.length > 0) {
              logAgentStepEvent("agent_response_repaired", stepIdentity, {
                repairs: agentValidation.repairs,
              });
            }
            result.choices[0].message.content = agentValidation.content;
          }
        }
        // 非流式输出审核：模型生成内容命中违规时替换为拒绝文案（App Store Guideline 1.2）。
        // 流式输出不做审核，靠输入审核 + 上游模型自身安全兜底。
        const outputMessage = result?.choices?.[0]?.message;
        if (outputMessage) {
          const outputText = extractMessageText(outputMessage.content);
          const outputModeration = outputText.trim()
            ? await contentModeration.moderate(outputText)
            : { passed: true };
          if (!outputModeration.passed) {
            outputMessage.content = MODERATION_REFUSAL_MESSAGE;
            result.choices[0].finish_reason = "content_filter";
            result.moderation_blocked = true;
          }
        }
        if (acquiredStep) {
          stepIdempotencyStore.markCompleted(
            acquiredStep.runId,
            acquiredStep.stepId,
            result,
            result?.usage ?? null,
          );
          logAgentStepEvent("agent_step_completed", acquiredStep, {
            inputTokens: result?.usage?.prompt_tokens ?? null,
            outputTokens: result?.usage?.completion_tokens ?? null,
          });
        }
        if (logId) {
          adminLogStore.finishAiCall(logId, {
            status: "success",
            // 原始 completion 由存储层投影为结束原因 / 输出长度 / 用量，正文不进日志
            response: replay && replay.source !== "upstream"
              ? { status: `replay_${replay.source}` }
              : result,
            // 重放命中没有新的上游计费：不记 usage，避免账单对账重复计算
            usage: replay && replay.source !== "upstream" ? null : (result?.usage ?? null),
          });
        }
        commitQuota(quotaActionLedgerStore, quotaReservation);
        return context.json(result);
      } catch (error) {
        if (acquiredStep) {
          recordAgentStepFailure(stepIdempotencyStore, acquiredStep, error);
          logAgentStepEvent("agent_step_failed", acquiredStep, {
            errorCode: error instanceof GatewayError ? error.code : "UPSTREAM_ERROR",
          });
        }
        if (logId) {
          adminLogStore.finishAiCall(logId, {
            status: "error",
            ...(insightUsage ? { usage: insightUsage } : {}),
            error: serializeError(error),
          });
        }
        throw error;
      }
    } catch (error) {
      releaseQuota(quotaActionLedgerStore, quotaReservation);
      return createErrorResponse(context, error);
    }
  });

  // P2（方案 §5.2）：想法语义候选召回的 embedding 批量端点。
  // 鉴权/限流与 chat 端点同范式；独立 purpose 限流桶（默认 20/分，不设日次数上限，.env 可调）。
  // 不做 moderation：正文在 thought_organization 分类时已审核，同一内容不重复消耗审核调用。
  // 响应不含正文，服务端日志不记录文本与向量内容。
  app.post("/v1/ai/embeddings", async (context) => {
    try {
      const request = await readJson(context);
      const texts = request?.texts;
      if (
        !Array.isArray(texts) || texts.length === 0 || texts.length > 16
        || texts.some((text) => typeof text !== "string" || text.length === 0 || text.length > 2000)
      ) {
        throw new GatewayError("INVALID_REQUEST", "texts must be 1-16 non-empty strings (max 2000 chars each)", 400);
      }
      const purpose = request.purpose ?? "thought_embedding";
      // personal_context_embedding：新原文首次外发，不沿用 thought_embedding 的
      // 「thought_organization 已审核」假设——强制 moderation，未过即拒（§12）。
      const allowedEmbeddingPurposes = new Set(["thought_embedding", "personal_context_embedding"]);
      if (!allowedEmbeddingPurposes.has(purpose)) {
        throw new GatewayError("UNKNOWN_PURPOSE", `Unsupported purpose: ${purpose}`, 400);
      }
      if (contentModeration.isEnabled()) {
        const moderationResult = await contentModeration.moderate(texts.join("\n"));
        if (!moderationResult.passed) {
          throw new GatewayError(
            "MODERATION_BLOCKED",
            "Content failed moderation",
            400,
          );
        }
      }

      const route = config.routes[purpose];
      if (!route) {
        throw new GatewayError("UNKNOWN_PURPOSE", `Unsupported purpose: ${purpose}`, 400);
      }

      const deviceId = await getDeviceId(context, config);
      const requestLimits = {
        perMinute: route.requestLimits?.perMinute ?? config.limits.chatRequestsPerMinute,
        perDay: route.requestLimits?.perDay ?? config.limits.chatRequestsPerDay,
      };
      const usage = usageStore.consume({
        deviceId,
        purpose,
        minuteLimit: requestLimits.perMinute,
        dailyLimit: requestLimits.perDay,
      });
      if (!usage.allowed) {
        throw new GatewayError("RATE_LIMITED", "Device rate limit exceeded", 429, { reason: usage.reason });
      }

      const provider = providers.get(route.provider);
      if (!provider || typeof provider.embed !== "function") {
        throw new GatewayError("MODEL_UNAVAILABLE", `Provider unavailable: ${route.provider}`, 503);
      }

      const result = await provider.embed({
        purpose,
        texts,
        model: route.model,
        dimensions: route.dimensions,
        clientSignal: context.req.raw.signal,
      });
      if (result.vectors.length !== texts.length) {
        throw new GatewayError("MODEL_UNAVAILABLE", "Embeddings count mismatch", 503);
      }

      context.header("Cache-Control", "no-store");
      return context.json({ model: result.model, dimensions: result.vectors[0]?.length ?? 0, vectors: result.vectors });
    } catch (error) {
      return createErrorResponse(context, error);
    }
  });

  // 想法自动整理 V2（方案 §6.1）：无状态专用端点。一次请求内完成 A/R/B 编排，
  // 不写任务库、不缓存结果；日志走 metadata_only 强制集（adminLogStore）。
  // 鉴权与限流与 chat 端点同范式；不占会员配额池，由模块自建金额预算台账控制成本。
  app.post("/v1/thoughts/organize", async (context) => {
    try {
      if (!config.thoughtOrganize?.enabled) {
        throw new GatewayError("THOUGHT_ORGANIZE_DISABLED", "Thought organize is disabled", 503);
      }
      // 隐私路由闸门（方案 §2.6）：供应商留存证据未经核实时，不向任何真实供应商发送数据。
      // mock provider 仅用于开发/测试联调，不受此闸门限制。
      const organizeRouteA = config.routes.thought_organize_a;
      const usesMockProvider = organizeRouteA?.provider === "mock";
      if (!usesMockProvider && !config.thoughtOrganize.privacyVerified) {
        throw new GatewayError("PRIVACY_ROUTE_UNVERIFIED", "Privacy route is not verified", 503);
      }
      if (!organizeRouteA) {
        throw new GatewayError("MODEL_UNAVAILABLE", "Organize routes are not configured", 503);
      }

      const contentLength = Number(context.req.header("content-length") ?? 0);
      if (contentLength > ORGANIZE_LIMITS.requestBodyMaxBytes) {
        throw new GatewayError(
          "INPUT_TOO_LARGE",
          `Request body exceeds ${ORGANIZE_LIMITS.requestBodyMaxBytes} bytes`,
          413,
        );
      }

      const deviceId = await getDeviceId(context, config);
      const entitlement = entitlementResolver.resolve(deviceId, sharingGeneration(context));
      const usage = usageStore.consume({
        deviceId,
        purpose: "thought_organize",
        minuteLimit: config.thoughtOrganize.requestLimits.perMinute,
        dailyLimit: config.thoughtOrganize.requestLimits.perDay,
      });
      if (!usage.allowed) {
        throw new GatewayError("RATE_LIMITED", "Device rate limit exceeded", 429);
      }

      const body = await readJson(context);
      const result = await thoughtOrganizeService.organize({
        deviceId,
        subjectId: entitlement.usageSubjectId,
        body,
        clientSignal: context.req.raw.signal,
      });
      context.header("Cache-Control", "no-store");
      return context.json(result);
    } catch (error) {
      return createErrorResponse(context, error);
    }
  });

  // 想法语义关联 V3（2026-09-10 方案 §16.2）：目标想法 × ≤3 候选主题的离散关系判断。
  // 隐私闸门与整理端点同口径：供应商留存未核实时不向真实供应商发送数据。
  app.post("/v1/thoughts/semantic-relate", async (context) => {
    try {
      if (!config.thoughtSemanticRelate?.enabled) {
        throw new GatewayError("THOUGHT_SEMANTIC_DISABLED", "Thought semantic relate is disabled", 503);
      }
      const relateRoute = config.routes.thought_semantic_relate_v1;
      const usesMockProvider = relateRoute?.provider === "mock";
      if (!usesMockProvider && !config.thoughtSemanticRelate.privacyVerified) {
        throw new GatewayError("PRIVACY_ROUTE_UNVERIFIED", "Privacy route is not verified", 503);
      }
      if (!relateRoute) {
        throw new GatewayError("MODEL_UNAVAILABLE", "Semantic relate route is not configured", 503);
      }

      // B2：鉴权前按路由上限取请求体（413/400）→ 鉴权 → 守卫三道计数（入口总量 / 非法上限 / 业务次数）
      const body = await readThoughtRequestBody(context, THOUGHT_REQUEST_KINDS.semantic_relate.maxBytes);
      // 灰度闸必须先于契约校验（既有契约，service 内也是这个顺序）：关闭态下任何 schema 4 请求——
      // 不论字段是否合法——拿到同一个稳定错误码，不泄漏校验细节。守卫在 service 之前校验，故在此前置。
      if (body?.schemaVersion === 4 && !config.thoughtScopeRules?.enabled) {
        throw new GatewayError("THOUGHT_SCOPE_RULES_DISABLED", "Thought scope rules are disabled", 503);
      }
      const deviceId = await getDeviceId(context, config);
      const entitlement = entitlementResolver.resolve(deviceId, sharingGeneration(context));
      const admitted = admitThoughtRequest({
        kind: "semantic_relate",
        deviceId,
        body,
        limits: config.thoughtSemanticRelate.requestLimits,
        userAgent: context.req.header("user-agent"),
      });
      if (!admitted.ok) throw admitted.error;

      const result = await thoughtSemanticRelateService.relate({
        deviceId,
        subjectId: entitlement.usageSubjectId,
        replaySubject: replayAccountSubject({ deviceId, entitlement, appleDeviceLinkStore, sharingGeneration: sharingGeneration(context), accountHint: context.req.header("x-holo-account-hint") }),
        body,
        parsed: admitted.parsed,
        clientSignal: context.req.raw.signal,
        onReplay: (source) => context.header("X-Holo-Replay", source),
      });
      context.header("Cache-Control", "no-store");
      return context.json(result);
    } catch (error) {
      return createErrorResponse(context, error);
    }
  });

  // 归档类别理解器（2026-10-12 主题双通道·零打扰）：成员证据→类别定义/排除边界。
  // 与 relate 同口径的闸门（开关/隐私/限流复用 thoughtSemanticRelate 配置）。
  app.post("/v1/thoughts/category-brief", async (context) => {
    try {
      if (!config.thoughtSemanticRelate?.enabled) {
        throw new GatewayError("THOUGHT_SEMANTIC_DISABLED", "Thought semantic relate is disabled", 503);
      }
      const briefRoute = config.routes.thought_category_brief_v1;
      const usesMockProvider = briefRoute?.provider === "mock";
      if (!usesMockProvider && !config.thoughtSemanticRelate.privacyVerified) {
        throw new GatewayError("PRIVACY_ROUTE_UNVERIFIED", "Privacy route is not verified", 503);
      }
      if (!briefRoute) {
        throw new GatewayError("MODEL_UNAVAILABLE", "Category brief route is not configured", 503);
      }

      // B2：同 semantic-relate——路由上限取请求体 → 鉴权 → 守卫；类别定义的业务桶独立于语义关联
      const body = await readThoughtRequestBody(context, THOUGHT_REQUEST_KINDS.category_brief.maxBytes);
      const deviceId = await getDeviceId(context, config);
      const entitlement = entitlementResolver.resolve(deviceId, sharingGeneration(context));
      const admitted = admitThoughtRequest({
        kind: "category_brief",
        deviceId,
        body,
        limits: config.thoughtSemanticRelate.requestLimits,
        userAgent: context.req.header("user-agent"),
      });
      if (!admitted.ok) throw admitted.error;

      const result = await thoughtCategoryBriefService.brief({
        deviceId,
        subjectId: entitlement.usageSubjectId,
        body,
        parsed: admitted.parsed,
        replaySubject: replayAccountSubject({ deviceId, entitlement, appleDeviceLinkStore, sharingGeneration: sharingGeneration(context), accountHint: context.req.header("x-holo-account-hint") }),
        clientSignal: context.req.raw.signal,
        onReplay: (source) => context.header("X-Holo-Replay", source),
      });
      context.header("Cache-Control", "no-store");
      return context.json(result);
    } catch (error) {
      return createErrorResponse(context, error);
    }
  });

  // 主题命名/摘要 V3（方案 §4.4/§4.5）：与 relate 同口径的隐私闸门——
  // 供应商留存未核实时不向真实供应商发送数据；mock 通道不设闸（本地链路可通）。
  const topicInsightPurposeByPath = {
    "/v1/thoughts/topic-name": {
      enabled: "name",
      route: "thought_topic_name_v1",
      kind: "topic_name",
      run: (service, args) => service.nameTopic(args),
    },
    "/v1/thoughts/topic-summary": {
      enabled: "summary",
      route: "thought_topic_summary_v1",
      kind: "topic_summary",
      run: (service, args) => service.summarizeTopic(args),
    },
  };
  for (const [path, spec] of Object.entries(topicInsightPurposeByPath)) {
    app.post(path, async (context) => {
      try {
        if (!config.thoughtTopicInsight?.enabled) {
          throw new GatewayError("THOUGHT_TOPIC_INSIGHT_DISABLED", "Topic insight is disabled", 503);
        }
        const route = config.routes[spec.route];
        const usesMockProvider = route?.provider === "mock";
        if (!usesMockProvider && !config.thoughtTopicInsight.privacyVerified) {
          throw new GatewayError("PRIVACY_ROUTE_UNVERIFIED", "Privacy route is not verified", 503);
        }
        if (!route) {
          throw new GatewayError("MODEL_UNAVAILABLE", `${spec.route} route is not configured`, 503);
        }

        // B2：路由上限取请求体 → 鉴权 → 守卫；主题命名 / 摘要各用独立的入口与业务桶
        const body = await readThoughtRequestBody(context, THOUGHT_REQUEST_KINDS[spec.kind].maxBytes);
        const deviceId = await getDeviceId(context, config);
        const entitlement = entitlementResolver.resolve(deviceId, sharingGeneration(context));
        const admitted = admitThoughtRequest({
          kind: spec.kind,
          deviceId,
          body,
          limits: config.thoughtTopicInsight.requestLimits,
          userAgent: context.req.header("user-agent"),
        });
        if (!admitted.ok) throw admitted.error;

        const result = await spec.run(thoughtTopicInsightService, {
          deviceId,
          subjectId: entitlement.usageSubjectId,
          replaySubject: replayAccountSubject({ deviceId, entitlement, appleDeviceLinkStore, sharingGeneration: sharingGeneration(context), accountHint: context.req.header("x-holo-account-hint") }),
          body,
          parsed: admitted.parsed,
          clientSignal: context.req.raw.signal,
          onReplay: (source) => context.header("X-Holo-Replay", source),
        });
        context.header("Cache-Control", "no-store");
        return context.json(result);
      } catch (error) {
        return createErrorResponse(context, error);
      }
    });
  }

  // 想法组织能力口（2026-11-16 方案 §6 C2 / §2 A13）：只传状态不传正文。按既有设备
  // 鉴权 + 可信主体解析（backgroundSubject 与后台入口同口径）；试点白名单只认服务端
  // 解析的主体，客户端自报设备 ID 不算数。错误不回显配置或主体标识。
  // 旧后端无此路由 404 = 不支持；本路由永远 200（关闭态以版本 0 表达），加 no-store。
  app.get("/v1/thoughts/organization-capabilities", async (context) => {
    try {
      const deviceId = await getDeviceId(context, config);
      const subject = backgroundSubject(deviceId, entitlementStore.get(deviceId));
      context.header("Cache-Control", "no-store");
      return context.json(organizationCapabilities(config, { pilotSubject: subject }));
    } catch (error) {
      return createErrorResponse(context, error);
    }
  });

  // 想法脉络核对（2026-11-16 方案 §6 C2）：锚点 × ≤4 候选的独立关系判断，无状态端点。
  // 闸门顺序：功能开关 → 隐私闸（供应商留存未核实不发送，mock 本地链路不设闸）→
  // 设备鉴权/可信主体 → 试点白名单（非试点与关闭态同一稳定错误码，不回显配置）→
  // 实际字节数检查（先于 JSON 解析与供应商调用，覆盖无 Content-Length 与分块传输）→
  // 设备限流 → 后台预算试探 + 预算主体域（供应商调用经 wrapProviders 记账）。
  // 不经 /v1/ai/chat/completions 兜底；能力失败/隐私闸关闭直接拒绝。
  app.post("/v1/thoughts/verify-followup", async (context) => {
    try {
      if (!config.thoughtFollowup?.enabled) {
        throw new GatewayError("THOUGHT_FOLLOWUP_DISABLED", "Thought followup is disabled", 503);
      }
      const followupRoute = config.routes.thought_followup_v1;
      const usesMockProvider = followupRoute?.provider === "mock";
      if (!usesMockProvider && !config.thoughtFollowup.privacyVerified) {
        throw new GatewayError("PRIVACY_ROUTE_UNVERIFIED", "Privacy route is not verified", 503);
      }
      if (!followupRoute) {
        throw new GatewayError("MODEL_UNAVAILABLE", "thought_followup_v1 route is not configured", 503);
      }

      const deviceId = await getDeviceId(context, config);
      const subject = backgroundSubject(deviceId, entitlementStore.get(deviceId));
      if (!config.thoughtFollowup.pilotSubjects.includes(subject)) {
        throw new GatewayError("THOUGHT_FOLLOWUP_DISABLED", "Thought followup is disabled", 503);
      }

      const raw = await context.req.text();
      if (Buffer.byteLength(raw, "utf8") > FOLLOWUP_LIMITS.requestBodyMaxBytes) {
        throw new GatewayError(
          "INPUT_TOO_LARGE",
          `Request body exceeds ${FOLLOWUP_LIMITS.requestBodyMaxBytes} bytes`,
          413,
        );
      }
      let body;
      try {
        body = JSON.parse(raw);
      } catch {
        throw new GatewayError("INVALID_JSON", "Request body must be valid JSON", 400);
      }

      const entitlement = entitlementResolver.resolve(deviceId, sharingGeneration(context));
      const usage = usageStore.consume({
        deviceId,
        purpose: "thought_followup",
        minuteLimit: config.thoughtFollowup.requestLimits.perMinute,
        dailyLimit: config.thoughtFollowup.requestLimits.perDay,
      });
      if (!usage.allowed) {
        throw new GatewayError("RATE_LIMITED", "Device rate limit exceeded", 429, { reason: usage.reason });
      }

      backgroundCostGuard.checkIngress({ subject, userAgent: context.req.header("user-agent"), body });
      const result = await backgroundCostGuard.run(subject, () =>
        thoughtFollowupService.verify({
          deviceId,
          subjectId: entitlement.usageSubjectId,
          body,
          clientSignal: context.req.raw.signal,
        }));
      context.header("Cache-Control", "no-store");
      return context.json(result);
    } catch (error) {
      return createErrorResponse(context, error);
    }
  });

  // 想法按需洞察（2026-09-24 方案 §5.1「帮我想想」）：用户主动触发、
  // 独立小额预算；隐私闸门与整理/relate 同口径（供应商留存未核实不发送真实数据）
  const THOUGHT_INSIGHT_LIMITS = { requestBodyMaxBytes: 64 * 1024 };
  app.post("/v1/thoughts/insight", async (context) => {
    try {
      if (!config.thoughtInsight?.enabled) {
        throw new GatewayError("THOUGHT_INSIGHT_DISABLED", "Thought insight is disabled", 503);
      }
      const insightRoute = config.routes.thought_insight_v1;
      const usesMockProvider = insightRoute?.provider === "mock";
      if (!usesMockProvider && !config.thoughtInsight.privacyVerified) {
        throw new GatewayError("PRIVACY_ROUTE_UNVERIFIED", "Privacy route is not verified", 503);
      }
      if (!insightRoute) {
        throw new GatewayError("MODEL_UNAVAILABLE", "thought_insight_v1 route is not configured", 503);
      }

      const contentLength = Number(context.req.header("content-length") ?? 0);
      if (contentLength > THOUGHT_INSIGHT_LIMITS.requestBodyMaxBytes) {
        throw new GatewayError(
          "INPUT_TOO_LARGE",
          `Request body exceeds ${THOUGHT_INSIGHT_LIMITS.requestBodyMaxBytes} bytes`,
          413,
        );
      }

      const deviceId = await getDeviceId(context, config);
      const entitlement = entitlementResolver.resolve(deviceId, sharingGeneration(context));
      const usage = usageStore.consume({
        deviceId,
        purpose: "thought_insight",
        minuteLimit: config.thoughtInsight.requestLimits.perMinute,
        dailyLimit: config.thoughtInsight.requestLimits.perDay,
      });
      if (!usage.allowed) {
        throw new GatewayError("RATE_LIMITED", "Device rate limit exceeded", 429);
      }

      const body = await readJson(context);
      const result = await thoughtInsightService.insight({
        deviceId,
        subjectId: entitlement.usageSubjectId,
        body,
        clientSignal: context.req.raw.signal,
      });
      context.header("Cache-Control", "no-store");
      return context.json(result);
    } catch (error) {
      return createErrorResponse(context, error);
    }
  });

  app.post("/v1/asr/transcriptions", async (context) => {
    let quotaReservation = null;
    try {
      const deviceId = await getDeviceId(context, config);
      const formData = await context.req.formData();
      const audio = formData.get("audio");
      if (!isUploadedFile(audio)) {
        throw new GatewayError("INVALID_REQUEST", "audio file is required", 400);
      }

      if (audio.size > config.limits.asrMaxBytes) {
        throw new GatewayError("AUDIO_TOO_LARGE", "Audio file is too large", 413);
      }

      const audioBuffer = await audio.arrayBuffer();
      const entitlement = entitlementResolver.resolve(deviceId, sharingGeneration(context));
      const durationSeconds = resolveAudioDurationSeconds(
        formData.get("durationSeconds")?.toString(),
        audioBuffer,
      );
      validateAsrDuration(entitlement.tier, durationSeconds);

      const usage = usageStore.consume({
        deviceId,
        purpose: "asr",
        minuteLimit: config.limits.asrRequestsPerMinute,
        dailyLimit: config.limits.asrRequestsPerDay,
      });
      if (!usage.allowed) {
        throw new GatewayError("RATE_LIMITED", "Device rate limit exceeded", 429);
      }

      quotaReservation = {
        subjectId: entitlement.usageSubjectId,
        tier: entitlement.tier,
        quotaType: QUOTA_TYPES.asr,
        actionId: normalizedActionId(formData.get("usageActionId")?.toString()) ?? randomUUID(),
        durationSeconds,
        mode: resolveQuotaMode(context, config),
      };
      const reservation = quotaActionLedgerStore.reserve(quotaReservation);
      if (!reservation.allowed) {
        quotaReservation = null;
        throw quotaExceededError(reservation);
      }
      quotaReservation = {
        ...quotaReservation,
        actionId: reservation.actionId,
        cost: reservation.cost,
        // 结算必须回到受理时的原周期（2026-12-22 P1-02）：跨月完成的操作不能算进新月
        periodKey: reservation.periodKey,
          // 预留归属标记（2026-12-22 P1-02）：迟到的重复释放删不掉别的执行者的预留
          ownerToken: reservation.ownerToken ?? null,
      };
      context.header("X-Holo-Quota-Type", QUOTA_TYPES.asr);

      const logId = captureAiCallLogs
        ? adminLogStore.startAiCall({
            deviceId,
            purpose: "asr_transcription",
            sessionId: getSessionId(context),
            provider: "dashscope",
            model: config.asr.model,
            stream: false,
            asrFileType: audio.type,
            request: { asr: true },
          })
        : null;

      try {
        const rawContextHint = formData.get("contextHint")?.toString()?.trim() ?? "";
        const contextHint = rawContextHint ? rawContextHint.slice(0, 600) : null;
        const result = await asrProvider.transcribe({
          audio: audioBuffer,
          fileName: audio.name,
          mimeType: audio.type,
          locale: formData.get("locale")?.toString() ?? null,
          contextHint,
          // 客户端取消传到上游（2026-12-22 P2-09）：断开后立即关掉到供应商的连接，额度预留随失败释放
          signal: context.req.raw.signal,
        });
        // 新版聊天用用户确认的原文校验数量。旧聊天沿用中文数字归一化。
        const asrSource = formData.get("source")?.toString() ?? null;
        const preservesQuantityInput = asrSource === "chat" && context.req.header("x-holo-intent-quantity") === "1";
        if (
          config.asr.chineseNumberConversionEnabled &&
          (asrSource === null || asrSource === "chat") &&
          !preservesQuantityInput &&
          typeof result.text === "string"
        ) {
          result.text = normalizeChineseNumbers(result.text);
        }
        if (logId) {
          const transcriptText = result.text ?? JSON.stringify(result);
          adminLogStore.finishAiCall(logId, {
            status: "success",
            response: result,
            asrResultLength: transcriptText.length,
          });
        }
        commitQuota(quotaActionLedgerStore, quotaReservation);
        return context.json(result);
      } catch (error) {
        if (logId) {
          adminLogStore.finishAiCall(logId, {
            status: "error",
            error: serializeError(error),
          });
        }
        throw error;
      }
    } catch (error) {
      releaseQuota(quotaActionLedgerStore, quotaReservation);
      return createErrorResponse(context, error);
    }
  });

  // AI 内容举报（App Store Guideline 1.2）
  // 鉴权：与聊天/语音一致，使用设备标识（X-Holo-Device-Id）。
  // 不复用 holoSession：该 session 仅用于内部诊断，且客户端在正式版不会携带。
  app.post("/v1/reports", async (context) => {
    try {
      const deviceId = await getDeviceId(context, config);
      const request = await readJson(context);

      if (typeof request.messageId !== "string" || request.messageId.trim().length === 0) {
        throw new GatewayError("INVALID_REQUEST", "messageId is required", 400);
      }
      if (typeof request.reason !== "string" || request.reason.trim().length === 0) {
        throw new GatewayError("INVALID_REQUEST", "reason is required", 400);
      }
      if (request.reason.length > 200) {
        throw new GatewayError("INVALID_REQUEST", "reason is too long", 400);
      }

      const detail = typeof request.detail === "string" ? request.detail.slice(0, 1000) : null;
      const contentSnapshot = typeof request.contentSnapshot === "string"
        ? request.contentSnapshot.slice(0, 4000)
        : null;

      // 复用现有限流桶（rate_limits 表），purpose=report 独立计数
      const usage = usageStore.consume({
        deviceId,
        purpose: "report",
        minuteLimit: config.limits.reportRequestsPerMinute,
        dailyLimit: config.limits.reportRequestsPerDay,
      });
      if (!usage.allowed) {
        throw new GatewayError("REPORT_RATE_LIMITED", "Report rate limit exceeded", 429);
      }

      contentReportStore.create({
        deviceId,
        messageId: request.messageId.trim(),
        reason: request.reason.trim(),
        detail,
        contentSnapshot,
      });

      return context.json({ ok: true });
    } catch (error) {
      return createErrorResponse(context, error);
    }
  });

  // 用户反馈（设置页「反馈给开发者」）
  // 鉴权与举报一致：设备标识（X-Holo-Device-Id），无需登录态。
  // 图片以 base64 数组随 JSON 提交，解码校验 JPEG 魔数后写文件系统（见 feedbackStore）。
  const FEEDBACK_CATEGORIES = new Set(["suggestion", "issue", "other"]);
  const FEEDBACK_CONTACT_TYPES = new Set(["wechat", "qq", "email", "phone"]);
  // ===== 截图识别记账 & 全能截图捕捉（图片内存转传、识别完即弃、metadata_only 日志）=====
  async function handleVisionRoute(context, { purpose, buildPromptMessages, handleOutput }) {
    let logId = null;
    let logFinished = false;
    let quotaReservation = null;
    // 阶段耗时（2026-12-22 P2-09）：接收 / 预处理 / 审核 / 模型 / 结构校验，各记整数毫秒。
    // 只记耗时与字节数，不记图片与文字；用于回答「用户等的那几秒花在哪一段」。
    const stageMs = {};
    let stageStartedAt = Date.now();
    const markStage = (name) => {
      const nowMs = Date.now();
      stageMs[name] = nowMs - stageStartedAt;
      stageStartedAt = nowMs;
    };
    let imageBytes = 0;
    const finishLog = (payload) => {
      if (logId && !logFinished) {
        logFinished = true;
        markStage("validate");
        const response = payload.response && typeof payload.response === "object" ? payload.response : {};
        adminLogStore.finishAiCall(logId, {
          ...payload,
          response: { ...response, stageMs: { ...stageMs }, imageBytes },
        });
      }
    };
    try {
      const route = config.routes[purpose];
      if (!route) {
        throw new GatewayError("SERVICE_DISABLED", `${purpose} is not configured`, 503);
      }
      const provider = providers.get(route.provider);
      if (!provider) {
        throw new GatewayError("MODEL_UNAVAILABLE", `Provider unavailable: ${route.provider}`, 503);
      }

      const deviceId = await getDeviceId(context, config);
      const entitlement = entitlementResolver.resolve(deviceId, sharingGeneration(context));
      const request = await readJson(context);
      const caption = typeof request.text === "string" ? request.text.trim().slice(0, 500) : "";
      markStage("receive");

      const rawImages = Array.isArray(request.images)
        ? request.images
        : (typeof request.image === "string" && request.image.length > 0 ? [request.image] : []);
      if (rawImages.length === 0) {
        throw new GatewayError("INVALID_REQUEST", "image (base64 JPEG) or images array is required", 400);
      }
      const maxVisionImages = config.limits.visionMaxImages ?? 4;
      if (rawImages.length > maxVisionImages) {
        throw new GatewayError("INVALID_REQUEST", `at most ${maxVisionImages} images are allowed`, 400);
      }
      const normalizedImages = [];
      for (const item of rawImages) {
        if (typeof item !== "string" || item.length === 0) {
          throw new GatewayError("INVALID_REQUEST", "each image must be base64 JPEG data", 400);
        }
        const imageBuffer = Buffer.from(item, "base64");
        if (imageBuffer.length < 4 || imageBuffer[0] !== 0xff || imageBuffer[1] !== 0xd8) {
          throw new GatewayError("INVALID_REQUEST", "image must be JPEG data", 400);
        }
        if (imageBuffer.length > config.limits.visionMaxImageBytes) {
          throw new GatewayError("IMAGE_TOO_LARGE", "image exceeds size limit", 413);
        }
        imageBytes += imageBuffer.length;
        normalizedImages.push(item);
      }
      markStage("preprocess");

      const requestLimits = resolveChatRequestLimits(config, route);
      const usage = usageStore.consume({
        deviceId,
        purpose,
        minuteLimit: requestLimits.perMinute,
        dailyLimit: requestLimits.perDay,
      });
      if (!usage.allowed) {
        throw new GatewayError("RATE_LIMITED", "Device rate limit exceeded", 429);
      }

      // 随图文字过文本审核；图片本体不审核（moderation 只支持文本），由理解单护栏兜底。
      if (caption) {
        const moderationResult = await contentModeration.moderate(caption);
        if (!moderationResult.passed) {
          throw new GatewayError("CONTENT_BLOCKED", "Caption failed content moderation", 400);
        }
      }
      markStage("moderate");

      // 仅新版客户端（x-holo-quota-mode: credits）将截图识别纳入月度 AI 积分池；
      // 老版本（<=1.2.1）保持原样不扣分、不拦截。
      const quotaMode = resolveQuotaMode(context, config);
      if (quotaMode === "credits") {
        quotaReservation = {
          subjectId: entitlement.usageSubjectId,
          tier: entitlement.tier,
          quotaType: QUOTA_TYPES.vision,
          actionId: normalizedActionId(request.usageActionId) ?? randomUUID(),
          mode: quotaMode,
        };
        const reservation = quotaActionLedgerStore.reserve(quotaReservation);
        if (!reservation.allowed) {
          quotaReservation = null;
          throw quotaExceededError(reservation);
        }
        // 方案 A 两阶段同 usageActionId 复用：已存在预留/已提交记录时不得再次扣分或误释放一阶段额度
        if (reservation.duplicate === true) {
          quotaReservation = null;
        } else {
          quotaReservation = {
          ...quotaReservation,
          actionId: reservation.actionId,
          cost: reservation.cost,
          // 结算必须回到受理时的原周期（2026-12-22 P1-02）：跨月完成的操作不能算进新月
          periodKey: reservation.periodKey,
          // 预留归属标记（2026-12-22 P1-02）：迟到的重复释放删不掉别的执行者的预留
          ownerToken: reservation.ownerToken ?? null,
        };
        }
        context.header("X-Holo-Quota-Type", QUOTA_TYPES.vision);
      }

      const serverPrompt = buildPromptMessages({ request, caption, images: normalizedImages });
      logId = captureAiCallLogs
        ? adminLogStore.startAiCall({
            deviceId,
            purpose,
            sessionId: getSessionId(context),
            provider: route.provider,
            model: route.model,
            promptType: serverPrompt.promptType,
            promptVersion: serverPrompt.promptVersion,
            stream: false,
            request: {
              stage: purpose,
              messageCount: 1,
              messageRoles: ["user"],
              contentLength: caption.length,
              responseFormat: null,
            },
          })
        : null;
      if (logId) {
        context.header("X-Holo-Request-Id", logId);
      }

      let result;
      try {
        result = await provider.complete({
          purpose,
          messages: serverPrompt.messages,
          stream: false,
          model: route.model,
          temperature: route.temperature,
          maxTokens: route.maxTokens,
          reasoningEffort: route.reasoningEffort,
        ...(typeof route.enableThinking === "boolean" ? { enableThinking: route.enableThinking } : {}),
          clientSignal: context.req.raw.signal,
        });
      } catch (error) {
        if (error instanceof GatewayError) throw error;
        throw new GatewayError("UPSTREAM_ERROR", error?.message ?? "vision upstream failed", 502);
      }
      markStage("model");
      const content = result?.choices?.[0]?.message?.content ?? "";
      return handleOutput({
        content,
        request,
        result,
        imageCount: normalizedImages.length,
        finishLog,
        commitVisionQuota: () => commitQuota(quotaActionLedgerStore, quotaReservation),
        releaseVisionQuota: () => releaseQuota(quotaActionLedgerStore, quotaReservation),
      });
    } catch (error) {
      releaseQuota(quotaActionLedgerStore, quotaReservation);
      finishLog({ status: "error", error: serializeError(error) });
      return createErrorResponse(context, error);
    }
  }

  app.post("/v1/ai/vision/extract", (context) =>
    handleVisionRoute(context, {
      purpose: "vision_extraction",
      buildPromptMessages: ({ request, caption, images }) => {
        const captionLine = visionCaptionLine(caption);
        const customCategoriesLine = visionCustomCategoriesLine(request.customCategoriesHint);
        const knownItemsLine = visionKnownItemsLine(request.knownItemsHint);
        const { allowReceiptLineItems, allowReceiptLineItemsAsync } = resolveVisionCapabilities(request, {
          personalTransferEnabled: config.visionPersonalTransfer.enabled,
        });
        const lineItemsLine = allowReceiptLineItems
          ? visionLineItemsInstruction(true)
          : visionLineItemsProbeInstruction(allowReceiptLineItemsAsync);
        const multiImageLine = visionMultiImageInstruction(images.length);
        const serverPrompt = buildVisionExtractionMessages([
          { type: "text", text: VISION_CLOSING_REMINDER },
          ...images.map((base64) => ({ type: "image_url", image_url: { url: `data:image/jpeg;base64,${base64}` } })),
        ]);
        serverPrompt.messages[0].content[0].text += captionLine + customCategoriesLine + knownItemsLine + lineItemsLine + multiImageLine;
        return serverPrompt;
      },
      handleOutput: ({ content, request, result, imageCount, finishLog, commitVisionQuota, releaseVisionQuota }) => {
        // v4 个人转账/红包 + 一期小账明细：客户端声明能力 + 服务端总闸（老客户端恒降级）
        const { allowPersonalTransfer, allowReceiptLineItems } = resolveVisionCapabilities(request, {
          personalTransferEnabled: config.visionPersonalTransfer.enabled,
        });
        let understanding;
        let guards;
        try {
          ({ understanding, guards } = normalizeUnderstanding(extractJsonContent(content), {
            allowPersonalTransfer,
            allowReceiptLineItems,
          }));
        } catch (error) {
          finishLog({ status: "error", error: serializeError(error) });
          throw new GatewayError(
            "UPSTREAM_INVALID_RESPONSE",
            "Vision model returned unparseable output",
            502,
          );
        }
        // 无关图片未产生有效记账意图时不扣分
        if (understanding.imageType === "unrelated") {
          releaseVisionQuota();
        } else {
          commitVisionQuota();
        }
        finishLog({
          status: "success",
          response: {
            stage: "vision_extraction",
            outcome: understanding.imageType,
            imageType: understanding.imageType,
            unrelatedCategory: understanding.unrelatedCategory,
            imageCount,
            confidence: understanding.confidence,
            paymentStatus: understanding.paymentStatus,
            transactionCount: understanding.transactions.length,
          },
          usage: result?.usage ?? null,
        });
        // v2 自动化总闸（2026-09-14 完整方案 §26.2）：不含用户数据；
        // 客户端缺失该字段时一律按 false 处理（只能复核，不能自动写）。
        return context.json({
          ok: true,
          understanding,
          guards,
          automationPolicy: {
            autoCommitAllowed: config.visionAutomation.autoCommitAllowed,
            policyVersion: config.visionAutomation.policyVersion,
          },
        });
      },
    }),
  );

  // 购物小账明细专路（方案 A 二阶段异步拆解，2026-12-20）
  // 共享一阶段 usageActionId 时不重复扣分；独立调用（如账单页事后补明细）正常按 1 次识图计费。
  app.post("/v1/ai/vision/extract-line-items", (context) =>
    handleVisionRoute(context, {
      purpose: "vision_line_items",
      buildPromptMessages: ({ request, caption, images }) => {
        const captionLine = visionCaptionLine(caption);
        const customCategoriesLine = visionCustomCategoriesLine(request.customCategoriesHint);
        const contextSuffix = visionLineItemsContextSuffix({
          paidTotal: request.paidTotal,
          merchant: request.merchant,
          imageCount: images.length,
        });
        const serverPrompt = buildVisionLineItemsMessages(
          images.map((base64) => ({ type: "image_url", image_url: { url: `data:image/jpeg;base64,${base64}` } })),
        );
        serverPrompt.messages[0].content[0].text += contextSuffix + captionLine + customCategoriesLine;
        return serverPrompt;
      },
      handleOutput: ({ content, request, result, imageCount, finishLog, commitVisionQuota, releaseVisionQuota }) => {
        let parsed;
        try {
          parsed = extractJsonContent(content);
        } catch (error) {
          finishLog({ status: "error", error: serializeError(error) });
          throw new GatewayError(
            "UPSTREAM_INVALID_RESPONSE",
            "Vision line items model returned unparseable output",
            502,
          );
        }
        const paidTotalNum = Number(request.paidTotal);
        const authoritativePaidTotal = Number.isFinite(paidTotalNum) && paidTotalNum > 0
          ? paidTotalNum
          : (parsed?.pt ?? parsed?.paidTotal);
        const merchantFallback = typeof request.merchant === "string" && request.merchant.trim()
          ? request.merchant.trim().slice(0, 120)
          : null;
        const receiptDetail = normalizeReceiptDetail(parsed, {
          transactionAmount: authoritativePaidTotal,
          transactionType: "expense",
          isTransfer: false,
          merchantFallback,
        });
        if (receiptDetail) {
          commitVisionQuota();
        } else {
          releaseVisionQuota();
        }
        finishLog({
          status: "success",
          response: {
            stage: "vision_line_items",
            outcome: receiptDetail ? "extracted" : "empty",
            imageCount,
            itemCount: receiptDetail?.items?.length ?? 0,
            allocationMode: receiptDetail?.allocationMode ?? null,
          },
          usage: result?.usage ?? null,
        });
        return context.json({
          ok: true,
          receiptDetail,
        });
      },
    }),
  );

  // 全能截图捕捉端点（2026-11-30：记账 + 任务待办 + 想法灵感 Schema v5）
  // 响应形状真源：captureContract.js + 本返回体；与 iOS HoloVisionCaptureService / VisionCaptureContractTests 对齐。
  app.post("/v1/ai/vision/capture", (context) =>
    handleVisionRoute(context, {
      purpose: "vision_capture",
      buildPromptMessages: ({ request, caption, images }) => {
        const captionLine = visionCaptionLine(caption);
        const customCategoriesLine = visionCustomCategoriesLine(request.customCategoriesHint);
        const knownItemsLine = visionKnownItemsLine(request.knownItemsHint);
        const enabledDomains = resolveCaptureEnabledDomains(request);
        const domainLine = `\n\n本次启用识别范围：${enabledDomains.join("、")}。`;
        const { allowReceiptLineItems, allowReceiptLineItemsAsync } = resolveVisionCapabilities(request, {
          personalTransferEnabled: config.visionPersonalTransfer.enabled,
        });
        const lineItemsLine = allowReceiptLineItems
          ? visionLineItemsInstruction(true)
          : visionLineItemsProbeInstruction(allowReceiptLineItemsAsync);
        const multiImageLine = visionMultiImageInstruction(images.length);
        const serverPrompt = buildVisionCaptureMessages([
          { type: "text", text: VISION_CLOSING_REMINDER },
          ...images.map((base64) => ({ type: "image_url", image_url: { url: `data:image/jpeg;base64,${base64}` } })),
        ]);
        serverPrompt.messages[0].content[0].text += domainLine + captionLine + customCategoriesLine + knownItemsLine + lineItemsLine + multiImageLine;
        return serverPrompt;
      },
      handleOutput: ({ content, request, result, imageCount, finishLog, commitVisionQuota, releaseVisionQuota }) => {
        const { allowPersonalTransfer, allowReceiptLineItems } = resolveVisionCapabilities(request, {
          personalTransferEnabled: config.visionPersonalTransfer.enabled,
        });
        const enabledDomains = resolveCaptureEnabledDomains(request);
        let capture;
        let guards;
        try {
          ({ capture, guards } = normalizeCapture(extractJsonContent(content), {
            allowPersonalTransfer,
            allowReceiptLineItems,
            enabledDomains,
          }));
        } catch (error) {
          finishLog({ status: "error", error: serializeError(error) });
          throw new GatewayError(
            "UPSTREAM_INVALID_RESPONSE",
            "Vision capture model returned unparseable output",
            502,
          );
        }
        // 无可捕捉内容（captureIntent=reject）不扣分
        if (capture.captureIntent === "reject") {
          releaseVisionQuota();
        } else {
          commitVisionQuota();
        }
        finishLog({
          status: "success",
          response: {
            stage: "vision_capture",
            outcome: capture.captureIntent,
            captureIntent: capture.captureIntent,
            imageType: capture.imageType,
            imageCount,
            confidence: capture.confidence,
            transactionCount: capture.billing.transactions.length,
            taskCount: capture.tasks.length,
            hasThought: capture.thought !== null,
          },
          usage: result?.usage ?? null,
        });
        return context.json({
          ok: true,
          capture,
          guards,
          automationPolicy: {
            autoCommitAllowed: config.visionAutomation.autoCommitAllowed,
            policyVersion: config.visionAutomation.policyVersion,
          },
        });
      },
    }),
  );

  app.post("/v1/feedback", async (context) => {
    try {
      const deviceId = await getDeviceId(context, config);
      const request = await readJson(context);

      if (!FEEDBACK_CATEGORIES.has(request.category)) {
        throw new GatewayError("INVALID_REQUEST", "category must be suggestion | issue | other", 400);
      }
      if (typeof request.content !== "string" || request.content.trim().length === 0) {
        throw new GatewayError("INVALID_REQUEST", "content is required", 400);
      }

      const contactValue = typeof request.contactValue === "string" ? request.contactValue.trim().slice(0, 60) : null;
      const contactType = typeof request.contactType === "string" ? request.contactType : null;
      if (contactValue && !FEEDBACK_CONTACT_TYPES.has(contactType)) {
        throw new GatewayError("INVALID_REQUEST", "contactType must be wechat | qq | email | phone", 400);
      }

      const rawImages = Array.isArray(request.images) ? request.images : [];
      if (rawImages.length > 3) {
        throw new GatewayError("INVALID_REQUEST", "at most 3 images are allowed", 400);
      }
      const imageBuffers = rawImages.map((image) => {
        const buffer = Buffer.from(String(image), "base64");
        if (buffer.length < 4 || buffer[0] !== 0xff || buffer[1] !== 0xd8) {
          throw new GatewayError("INVALID_REQUEST", "images must be JPEG data", 400);
        }
        if (buffer.length > config.limits.feedbackMaxImageBytes) {
          throw new GatewayError("IMAGE_TOO_LARGE", "image exceeds size limit", 413);
        }
        return buffer;
      });

      // 复用现有限流桶（rate_limits 表），purpose=feedback 独立计数
      const usage = usageStore.consume({
        deviceId,
        purpose: "feedback",
        minuteLimit: config.limits.feedbackRequestsPerMinute,
        dailyLimit: config.limits.feedbackRequestsPerDay,
      });
      if (!usage.allowed) {
        throw new GatewayError("FEEDBACK_RATE_LIMITED", "Feedback rate limit exceeded", 429);
      }

      feedbackStore.create({
        deviceId,
        category: request.category,
        content: request.content.trim().slice(0, 2000),
        contactType: contactValue ? contactType : null,
        contactValue,
        appVersion: typeof request.appVersion === "string" ? request.appVersion.slice(0, 40) : null,
        osVersion: typeof request.osVersion === "string" ? request.osVersion.slice(0, 40) : null,
        imageBuffers,
      });

      return context.json({ ok: true });
    } catch (error) {
      return createErrorResponse(context, error);
    }
  });

  // ===== 云端异步分析（二期 M1：任务底座）=====
  // 生命周期：start 创建(uploading) → 上传快照(queued) → [M2 执行器接管 running→completed/failed]
  // → GET 回传结果即销毁密文 / DELETE 取消整行销毁 / 7 天过期兜底清理。
  // 隐私契约：快照/问题/失败原因/结果全部密文落存；完成/失败立即销毁输入侧数据。
  const requireCloudAnalysisStore = () => {
    if (!cloudAnalysisTaskStore) {
      throw new GatewayError("SERVICE_DISABLED", "Cloud analysis is not enabled", 503);
    }
    return cloudAnalysisTaskStore;
  };

  app.post("/v1/ai/agent/cloud/start", async (context) => {
    try {
      const store = requireCloudAnalysisStore();
      const deviceId = await getDeviceId(context, config);
      const request = await readJson(context);

      const question = typeof request.question === "string" ? request.question.trim() : "";
      if (!question || question.length > 2000) {
        throw new GatewayError("INVALID_REQUEST", "question must be 1-2000 chars", 400);
      }
      // 任务类型白名单：deep_analysis=多轮 Agent 循环；period_replay=周期回放单轮生成；
      // replay_digest=回放摘要归纳（后台静默维护，2026-09-05 云端化）；
      // context_plan=个人情境规划单轮生成（2026-09-09 方案 §5.3）
      const taskType = typeof request.taskType === "string" ? request.taskType : "deep_analysis";
      if (!["deep_analysis", "period_replay", "replay_digest", "context_plan"].includes(taskType)) {
        throw new GatewayError("INVALID_REQUEST", `Unsupported taskType: ${taskType}`, 400);
      }

      // 限流分桶：摘要归纳起始沿用 direct replayDigest 的独立桶（历史回填批处理
      // 不挤占用户可视的深度分析/回放启动额度）；context_plan 与端点层规划路由同一
      // 限流口径（10/分、60/天），不挤占深度分析启动额度
      const isDigestStart = taskType === "replay_digest";
      const isContextPlanStart = taskType === "context_plan";
      const usage = usageStore.consume({
        deviceId,
        purpose: isDigestStart
          ? "cloud_replay_digest_start"
          : isContextPlanStart
            ? "cloud_context_plan_start"
            : "cloud_analysis_start",
        minuteLimit: isDigestStart
          ? config.routes.replayDigest.requestLimits.perMinute
          : isContextPlanStart
            ? config.limits.cloudContextPlanStartsPerMinute
            : config.limits.cloudAnalysisStartsPerMinute,
        dailyLimit: isDigestStart
          ? config.routes.replayDigest.requestLimits.perDay
          : isContextPlanStart
            ? config.limits.cloudContextPlanStartsPerDay
            : config.limits.cloudAnalysisStartsPerDay,
      });
      if (!usage.allowed) {
        throw new GatewayError("RATE_LIMITED", "Device rate limit exceeded", 429);
      }

      const routedTaskType = resolveRoutedTaskType(config, deviceId, taskType);
      const scenarioId = typeof request.scenarioId === "string" && request.scenarioId.trim()
        ? request.scenarioId.trim().slice(0, 64)
        : null;
      const parentReportBrief = typeof request.parentReportBrief === "string" && request.parentReportBrief.trim()
        ? request.parentReportBrief.trim().slice(0, 1000)
        : null;
      const hasGoalScope = request.hasGoalScope === true;

      let domainScope = null;
      if (taskType === "deep_analysis" && !hasGoalScope) {
        const routerRoute = config.routes.deep_report_checker ?? config.routes.intent ?? config.routes.chat ?? null;
        const routerProvider = routerRoute ? providers.get(routerRoute.provider) : null;
        const useModelRouter = Boolean(routerRoute && routerProvider && routerRoute.provider !== "mock");
        domainScope = await classifyDomainScope({
          question,
          scenarioId,
          parentReportBrief,
          timeoutMs: 3500,
          callModel: useModelRouter
            ? async (messages, { timeoutMs }) => {
                const logId = captureAiCallLogs
                  ? adminLogStore.startAiCall({
                      requestId: context.get("requestId") ?? randomUUID(),
                      deviceId,
                      purpose: "cloud_deep_report_domain_router",
                      provider: routerRoute.provider,
                      model: routerRoute.model,
                      stream: false,
                      messages: null,
                    })
                  : null;
                try {
                  const response = await routerProvider.complete({
                    model: routerRoute.model,
                    messages,
                    temperature: 0,
                    maxTokens: 300,
                    reasoningEffort: "none",
                    timeoutMs,
                    responseFormat: { type: "json_object" },
                  });
                  if (logId) {
                    adminLogStore.finishAiCall(logId, { status: "success", response: null, usage: response?.usage ?? null });
                  }
                  const content = response?.choices?.[0]?.message?.content;
                  if (typeof content !== "string" || !content.trim()) throw new Error("EMPTY_MODEL_OUTPUT");
                  return content;
                } catch (error) {
                  if (logId) {
                    adminLogStore.finishAiCall(logId, {
                      status: "error",
                      response: null,
                      error: { code: error?.code ?? "UPSTREAM_ERROR", message: String(error?.message ?? error) },
                    });
                  }
                  throw error;
                }
              }
            : null,
          log: (msg) => console.log(`[domain-router] ${msg}`),
        });
      }

      const task = store.create({ deviceId, question, taskType: routedTaskType });
      businessEvents.record({ kind: "cloud_task", name: "accepted", taskId: task.id, deviceId, taskType: routedTaskType });
      context.header("Cache-Control", "no-store");
      return context.json({
        taskId: task.id,
        status: "uploading",
        expiresAt: task.expiresAt,
        ...(domainScope ? { domainScope } : {}),
      });
    } catch (error) {
      return createErrorResponse(context, error);
    }
  });

  app.put("/v1/ai/agent/cloud/:id/snapshot", async (context) => {
    try {
      const store = requireCloudAnalysisStore();
      const deviceId = await getDeviceId(context, config);
      const task = store.get(context.req.param("id"));
      if (!task || task.device_id !== deviceId) {
        throw new GatewayError("NOT_FOUND", "Task not found", 404);
      }
      if (task.status !== "uploading") {
        throw new GatewayError("INVALID_STATE", `Snapshot already received (status=${task.status})`, 409);
      }
      const raw = await context.req.text();
      if (!raw || raw.length > config.limits.cloudAnalysisSnapshotMaxBytes) {
        throw new GatewayError("SNAPSHOT_TOO_LARGE", "Snapshot exceeds size limit", 413);
      }
      // 快照必须是合法 JSON 对象（各数据域的结构化全集）；原文即刻加密落存，不落明文日志
      let parsed;
      try {
        parsed = JSON.parse(raw);
      } catch {
        throw new GatewayError("INVALID_REQUEST", "Snapshot must be valid JSON", 400);
      }
      if (!parsed || typeof parsed !== "object" || Array.isArray(parsed)) {
        throw new GatewayError("INVALID_REQUEST", "Snapshot must be a JSON object", 400);
      }
      // 目标闭环（2026-10-20 最终规格 §6.4 / §9.6）：goalScope 必须过服务端白名单
      // （schema/UUID/ISO 窗口/长度），goalReview 体积封顶；不合法不接受上传
      if (parsed.goalScope != null) {
        const check = normalizeGoalScope(parsed.goalScope);
        if (!check.ok) {
          throw new GatewayError("INVALID_GOAL_SCOPE", check.reason, 400);
        }
        if (parsed.goalReview != null) {
          const reviewSize = JSON.stringify(parsed.goalReview).length;
          if (reviewSize > MAX_GOAL_REVIEW_BYTES) {
            throw new GatewayError("GOAL_REVIEW_TOO_LARGE", "goalReview exceeds size limit", 413);
          }
        }
      }
      const quotaMode = resolveQuotaMode(context, config);
      const attached = store.attachSnapshot({ id: task.id, snapshot: raw, quotaMode, sharingGeneration: sharingGeneration(context) });
      if (!attached) {
        throw new GatewayError("INVALID_STATE", "Snapshot already received", 409);
      }
      // 快照齐备即触发云端执行（fire-and-forget：状态轮询与即焚语义都在 store 内闭环）
      if (cloudAnalysisExecutor) {
        cloudAnalysisExecutor
          .run(task.id, { quotaMode })
          .catch((error) => console.error("[holo-backend] 云端分析任务执行异常:", task.id, describeError(error)));
      }
      businessEvents.record({ kind: "cloud_task", name: "queued", taskId: task.id, deviceId, taskType: task.task_type ?? null });
      return context.json({ ok: true, status: "queued" });
    } catch (error) {
      return createErrorResponse(context, error);
    }
  });

  app.get("/v1/ai/agent/cloud/:id", async (context) => {
    try {
      const store = requireCloudAnalysisStore();
      const deviceId = await getDeviceId(context, config);
      const task = store.getDecrypted(context.req.param("id"));
      if (!task || task.device_id !== deviceId) {
        throw new GatewayError("NOT_FOUND", "Task not found", 404);
      }
      context.header("Cache-Control", "no-store");
      const body = { status: task.status };
      // context_plan 阶段流（§5.3.6）及 Agent 步骤轨迹（2026-12-12）：
      // 轮询兜底与步骤外显共用同一快照，stageTrace 仅含非敏感步骤状态/时间戳/计数摘要。
      if (task.stage) {
        body.stage = task.stage;
        body.stageRevision = task.stage_revision ?? 0;
        body.stageUpdatedAt = task.updated_at_ms ?? null;
      }
      if (task.stage_trace_json) {
        try {
          const parsedTrace = JSON.parse(task.stage_trace_json);
          if (Array.isArray(parsedTrace)) {
            body.stageTrace = parsedTrace;
          }
        } catch {
          // 忽略损坏的轨迹 JSON，不阻断主状态查询
        }
      }
      if (task.status === "completed" && task.result) {
        // 领取不删（R1）：删除权交给客户端落地后的 ack——响应在网络回程丢失时
        // 结果不丢，冷启动恢复轮询可再次领取；未 ack 由 7 天过期兜底。
        body.result = JSON.parse(task.result);
        // 取件不等于送达：回执只证明已处置，落库另记 persisted
        businessEvents.record({ kind: "cloud_task", name: "fetched", taskId: task.id, taskType: task.task_type ?? null });
      } else if (task.status === "failed" && task.failureReason) {
        body.failureReason = task.failureReason;
      }
      return context.json(body);
    } catch (error) {
      return createErrorResponse(context, error);
    }
  });

  // 结果领取确认（R1）：客户端已处置后销毁密文。旧客户端只有回执，落库状态未知。
  app.post("/v1/ai/agent/cloud/:id/ack", async (context) => {
    try {
      const store = requireCloudAnalysisStore();
      const deviceId = await getDeviceId(context, config);
      const task = store.get(context.req.param("id"));
      if (!task || task.device_id !== deviceId) {
        throw new GatewayError("NOT_FOUND", "Task not found", 404);
      }
      // 只接受首次实际销毁时的受控枚举，重放回执不能改变结论。
      if (store.consumeResult(task.id)) {
        const event = { kind: "cloud_task", taskId: task.id, taskType: task.task_type ?? null };
        businessEvents.record({ ...event, name: "acknowledged" });
        const outcome = context.req.header("x-holo-result-outcome");
        if (outcome === "persisted" || outcome === "discarded") {
          businessEvents.record({ ...event, name: outcome });
        }
      }
      return context.json({ ok: true });
    } catch (error) {
      return createErrorResponse(context, error);
    }
  });

  // 设备推送令牌上报（云端分析完成通知用）：APNs token = 64 位十六进制；
  // 低频上报（启动/令牌轮换），轻限流防刷。
  app.post("/v1/ai/agent/cloud/device-token", async (context) => {
    try {
      const deviceId = await getDeviceId(context, config);
      const request = await readJson(context);
      const token = typeof request.token === "string" ? request.token.trim().toLowerCase() : "";
      if (!/^[0-9a-f]{64}$/.test(token)) {
        throw new GatewayError("INVALID_REQUEST", "token must be 64 hex chars", 400);
      }
      const usage = usageStore.consume({
        deviceId,
        purpose: "device_token_report",
        minuteLimit: config.limits.deviceTokenReportsPerMinute,
        dailyLimit: config.limits.deviceTokenReportsPerDay,
      });
      if (!usage.allowed) {
        throw new GatewayError("RATE_LIMITED", "Device rate limit exceeded", 429);
      }
      deviceTokenStore.upsert(deviceId, token);
      context.header("Cache-Control", "no-store");
      return context.json({ ok: true });
    } catch (error) {
      return createErrorResponse(context, error);
    }
  });

  app.delete("/v1/ai/agent/cloud/:id", async (context) => {
    try {
      const store = requireCloudAnalysisStore();
      const deviceId = await getDeviceId(context, config);
      const task = store.get(context.req.param("id"));
      if (!task || task.device_id !== deviceId) {
        throw new GatewayError("NOT_FOUND", "Task not found", 404);
      }
      store.cancel(task.id);
      businessEvents.record({ kind: "cloud_task", name: "cancelled", taskId: task.id, taskType: task.task_type ?? null });
      return context.json({ ok: true });
    } catch (error) {
      return createErrorResponse(context, error);
    }
  });

  // Agent 遥测批量上报：iOS 端锁屏租约/执行恢复/任务终态等技术诊断事件的
  // 服务端落地。出障时远端可直接还原时间线（2026-08-30 锁屏事故：证据只在
  // 手机本地，排查靠推演）。字段与 iOS HoloAgentTelemetryEvent 一一对应，
  // 仅收白名单技术字段，不收任何用户内容。
  app.post("/v1/ai/agent/telemetry", async (context) => {
    try {
      const deviceId = await getDeviceId(context, config);
      const request = await readJson(context);

      const usage = usageStore.consume({
        deviceId,
        purpose: "agent_telemetry",
        minuteLimit: config.limits.agentTelemetryUploadsPerMinute,
        dailyLimit: config.limits.agentTelemetryUploadsPerDay,
      });
      if (!usage.allowed) {
        throw new GatewayError("RATE_LIMITED", "Device rate limit exceeded", 429);
      }

      const rawEvents = Array.isArray(request.events) ? request.events : null;
      if (!rawEvents || rawEvents.length === 0) {
        throw new GatewayError("INVALID_REQUEST", "events must be a non-empty array", 400);
      }
      if (rawEvents.length > 100) {
        throw new GatewayError("INVALID_REQUEST", "at most 100 events per batch", 400);
      }

      const events = rawEvents.map(normalizeAgentTelemetryEvent);
      const inserted = agentTelemetryStore.insertBatch(deviceId, events);
      return context.json({ ok: true, accepted: inserted });
    } catch (error) {
      return createErrorResponse(context, error);
    }
  });

  // 产品埋点批量上报（2026-10-19 自建方案）：匿名使用事件（模块曝光/记账/打卡/
  // 建任务/付费墙漏斗）。与 Agent 遥测同款管线（设备鉴权+限流+白名单+幂等）。
  // HOLO_PRODUCT_ANALYTICS_ENABLED=false 时收下即弃（2xx accepted:0），客户端收到
  // 成功响应即清队列——env 不发版即可全量关停收集。
  app.post("/v1/product/events", async (context) => {
    try {
      const deviceId = await getDeviceId(context, config);
      context.header("Cache-Control", "no-store");
      if (!config.productAnalytics.enabled) {
        return context.json({ ok: true, accepted: 0, disabled: true });
      }
      const request = await readJson(context);

      const usage = usageStore.consume({
        deviceId,
        purpose: "product_events",
        minuteLimit: config.limits.productEventUploadsPerMinute,
        dailyLimit: config.limits.productEventUploadsPerDay,
      });
      if (!usage.allowed) {
        throw productUploadRateLimitError(context, usage);
      }

      const rawEvents = Array.isArray(request.events) ? request.events : null;
      if (!rawEvents || rawEvents.length === 0) {
        throw new GatewayError("INVALID_REQUEST", "events must be a non-empty array", 400);
      }
      if (rawEvents.length > 100) {
        throw new GatewayError("INVALID_REQUEST", "at most 100 events per batch", 400);
      }

      const events = rawEvents.map(normalizeProductEvent);
      const inserted = productEventStore.insertBatch(deviceId, events);
      return context.json({ ok: true, accepted: inserted });
    } catch (error) {
      return createErrorResponse(context, error);
    }
  });

  // 崩溃与卡顿诊断上报（2026-12-10 闪退上报）：iOS 经 MetricKit 取得的崩溃/卡顿
  // 调用栈，下次启动后批量补报。设备鉴权、总开关、限流与 /v1/product/events 同款；
  // 每份报告 id 由客户端按「类型+发生时刻+异常码」确定性生成，重发幂等去重。
  app.post("/v1/product/crash-reports", async (context) => {
    try {
      const deviceId = await getDeviceId(context, config);
      context.header("Cache-Control", "no-store");
      if (!config.productAnalytics.enabled) {
        return context.json({ ok: true, accepted: 0, disabled: true });
      }
      if (Number(context.req.header("content-length") ?? 0) > CRASH_REPORT_BATCH_MAX_BYTES) {
        throw new GatewayError("PAYLOAD_TOO_LARGE", "Request body too large", 413);
      }
      const request = await readJson(context);

      const usage = usageStore.consume({
        deviceId,
        purpose: "product_events",
        minuteLimit: config.limits.productEventUploadsPerMinute,
        dailyLimit: config.limits.productEventUploadsPerDay,
      });
      if (!usage.allowed) {
        throw productUploadRateLimitError(context, usage);
      }

      const rawReports = Array.isArray(request.reports) ? request.reports : null;
      if (!rawReports || rawReports.length === 0) {
        throw new GatewayError("INVALID_REQUEST", "reports must be a non-empty array", 400);
      }
      if (rawReports.length > 10) {
        throw new GatewayError("INVALID_REQUEST", "at most 10 reports per batch", 400);
      }

      const reports = rawReports.map(normalizeCrashReport);
      const inserted = crashReportStore.insertBatch(deviceId, reports);
      return context.json({ ok: true, accepted: inserted });
    } catch (error) {
      return createErrorResponse(context, error);
    }
  });

  return app;
}

function isUploadedFile(value) {
  return Boolean(
    value &&
    typeof value === "object" &&
    typeof value.arrayBuffer === "function" &&
    typeof value.size === "number",
  );
}

function createAsrProvider(config) {
  if (config.asrProvider) {
    return config.asrProvider;
  }

  if (config.asr.provider === "dashscope") {
    return createDashScopeAsrProvider(config.asr);
  }

  return createMockAsrProvider();
}

function createProviders(config) {
  const providers = new Map();
  providers.set("mock", createMockChatProvider());

  for (const [name, providerConfig] of Object.entries(config.providers)) {
    if (providerConfig.type === "openai-compatible") {
      providers.set(name, createOpenAICompatibleProvider(providerConfig));
    }
  }

  for (const [name, provider] of config.providerOverrides ?? []) {
    providers.set(name, provider);
  }

  return providers;
}

async function completeInsightWithRetry(complete, request) {
  const retryRequest = bumpInsightTokenBudget({ ...request, responseFormat: undefined });
  let result = await complete(retryRequest);
  let failure = classifyInsightResponse(result);
  if (!failure) return result;

  result = await complete(retryRequest);
  failure = classifyInsightResponse(result);
  if (!failure) return result;
  throw new GatewayError(failure, failure, 502);
}

/// 洞察调用前按周期档位调整输出预算（口径见 config.insightMaxTokensFor）。
/// 素材（user message JSON）里的 periodType 是分档依据。
function bumpInsightTokenBudget(request) {
  try {
    const userContent = [...(request.messages ?? [])]
      .reverse()
      .find((m) => m.role === "user")?.content ?? "";
    const periodType = JSON.parse(userContent)?.periodType;
    return {
      ...request,
      maxTokens: insightMaxTokensFor(periodType, request.maxTokens),
    };
  } catch {
    // 素材不是合法 JSON（调用方直接传文本测试等）：维持原预算
    return request;
  }
}

function classifyInsightResponse(result) {
  const choice = result?.choices?.[0];
  if (choice?.finish_reason === "length") return "TRUNCATED_MODEL_RESPONSE";
  const content = choice?.message?.content;
  if (typeof content !== "string" || content.trim() === "") return "EMPTY_MODEL_RESPONSE";
  if (!content.includes("{") || !content.includes("}")) return "INVALID_INSIGHT_JSON";
  return null;
}

function createConfiguredSessionService(auth) {
  if (!auth.sessionSecret) return null;
  return createHoloSessionService({
    secret: auth.sessionSecret,
    internalSubjects: auth.internalDiagnosticsAppleSubs,
    ttlSeconds: auth.sessionTtlSeconds,
    issuer: auth.sessionIssuer,
    audience: auth.sessionAudience,
  });
}

function createAdminTestChatRunner({ config, providers, logStore }) {
  return async function runAdminTestChat({ message, purpose, systemPrompt }) {
    const route = config.routes[purpose];
    if (!route) {
      throw new GatewayError("UNKNOWN_PURPOSE", `Unsupported purpose: ${purpose}`, 400);
    }

    const provider = providers.get(route.provider);
    if (!provider) {
      throw new GatewayError("MODEL_UNAVAILABLE", `Provider unavailable: ${route.provider}`, 503);
    }

    const systemContent = systemPrompt ?? "You are handling a Holo admin console test request.";
    const upstreamRequest = {
      messages: [
        { role: "system", content: systemContent },
        { role: "user", content: message },
      ],
      stream: false,
      model: route.model,
      temperature: route.temperature,
      maxTokens: route.maxTokens,
      // 与主链路（/v1/ai/chat/completions）同构：透传 route 的思考档，测试台行为=生产行为。
      reasoningEffort: route.reasoningEffort,
      responseFormat: null,
    };
    const logId = logStore.startAiCall({
      deviceId: "admin-console",
      purpose,
      provider: route.provider,
      model: route.model,
      stream: false,
      // 日志只留元数据；测试输入与模型输出经结果页直接返回给管理员，不进日志（A1）
      request: {
        messageCount: upstreamRequest.messages.length,
        messageRoles: upstreamRequest.messages.map((message) => message.role),
        contentLength: upstreamRequest.messages.reduce((total, message) => total + messageContentLength(message.content), 0),
        responseFormat: null,
        temperature: route.temperature,
        maxTokens: route.maxTokens,
      },
    });

    try {
      const result = await provider.complete(upstreamRequest);
      logStore.finishAiCall(logId, {
        status: "success",
        response: result,
      });
      return { logId, result };
    } catch (error) {
      logStore.finishAiCall(logId, {
        status: "error",
        error: serializeError(error),
      });
      throw error;
    }
  };
}

async function readJson(context) {
  try {
    return await context.req.json();
  } catch {
    throw new GatewayError("INVALID_JSON", "Request body must be valid JSON", 400);
  }
}

// 客户端真实 IP：ECS nginx 反代补 X-Forwarded-For，首段为原始客户端；
// 兜底 X-Real-IP；两者皆无（本地直连测试）返回空串。
function clientIp(context) {
  const forwarded = context.req.header("x-forwarded-for");
  if (forwarded) return forwarded.split(",")[0].trim().slice(0, 64);
  return (context.req.header("x-real-ip") ?? "").slice(0, 64);
}

function validateChatRequest(request, options = {}) {
  if (!Array.isArray(request.messages) || request.messages.length === 0) {
    throw new GatewayError("INVALID_REQUEST", "messages must be a non-empty array", 400);
  }

  const purpose = request.purpose ?? "chat";
  const allowToolCalling = TOOL_CALLING_PURPOSES.has(purpose);

  for (const message of request.messages) {
    if (!["system", "user", "assistant", "tool"].includes(message.role)) {
      throw new GatewayError("INVALID_REQUEST", "message role is invalid", 400);
    }

    if (allowToolCalling && message.role === "assistant" && Array.isArray(message.tool_calls) && message.tool_calls.length > 0) {
      if (message.content !== null && message.content !== undefined && typeof message.content !== "string") {
        throw new GatewayError("INVALID_REQUEST", "assistant tool_calls message content must be string or null", 400);
      }
      for (const toolCall of message.tool_calls) {
        if (
          !toolCall ||
          typeof toolCall.id !== "string" || !toolCall.id.trim() ||
          toolCall.type !== "function" ||
          !toolCall.function ||
          typeof toolCall.function.name !== "string" || !toolCall.function.name.trim() ||
          typeof toolCall.function.arguments !== "string"
        ) {
          throw new GatewayError("INVALID_REQUEST", "assistant tool_calls item is invalid", 400);
        }
      }
      continue;
    }

    if (allowToolCalling && message.role === "tool") {
      if (typeof message.tool_call_id !== "string" || !message.tool_call_id.trim()) {
        throw new GatewayError("INVALID_REQUEST", "tool message must include non-empty tool_call_id", 400);
      }
      if (typeof message.content !== "string") {
        throw new GatewayError("INVALID_REQUEST", "tool message content must be a string", 400);
      }
      continue;
    }

    if (typeof message.content !== "string" || message.content.length === 0) {
      throw new GatewayError("INVALID_REQUEST", "message content must be a non-empty string", 400);
    }
  }

  if (request.tools !== undefined) {
    if (!allowToolCalling) {
      throw new GatewayError("INVALID_REQUEST", `tools is not supported for purpose: ${purpose}`, 400);
    }
    if (!Array.isArray(request.tools) || request.tools.length > MAX_CLIENT_TOOLS) {
      throw new GatewayError("INVALID_REQUEST", `tools must be an array of at most ${MAX_CLIENT_TOOLS} items`, 400);
    }
    for (const tool of request.tools) {
      if (
        !tool ||
        tool.type !== "function" ||
        !tool.function ||
        typeof tool.function.name !== "string" || !tool.function.name.trim()
      ) {
        throw new GatewayError("INVALID_REQUEST", "tool definition is invalid", 400);
      }
    }
  }

  if (request.tool_choice !== undefined) {
    if (!allowToolCalling) {
      throw new GatewayError("INVALID_REQUEST", `tool_choice is not supported for purpose: ${purpose}`, 400);
    }
    const validStringChoice = ["auto", "none", "required"].includes(request.tool_choice);
    const validObjectChoice =
      typeof request.tool_choice === "object" &&
      request.tool_choice !== null &&
      request.tool_choice.type === "function" &&
      typeof request.tool_choice.function?.name === "string" &&
      request.tool_choice.function.name.trim().length > 0;
    if (!validStringChoice && !validObjectChoice) {
      throw new GatewayError("INVALID_REQUEST", "tool_choice is invalid", 400);
    }
  }

  if (request.parallel_tool_calls !== undefined) {
    if (!allowToolCalling || typeof request.parallel_tool_calls !== "boolean") {
      throw new GatewayError("INVALID_REQUEST", "parallel_tool_calls must be a boolean on tool-calling purposes", 400);
    }
  }

  if (request.usageActionId !== undefined && !normalizedActionId(request.usageActionId)) {
    throw new GatewayError("INVALID_REQUEST", "usageActionId is invalid", 400);
  }

  // 个人档案通道：可缺省；给了就必须是非空字符串且不超体积上限（超限 400 拒绝，
  // 不静默截断——截断会让用户误以为档案全量生效）。
  const profileBriefMaxBytes = options.profileBriefMaxBytes ?? 12 * 1024;
  if (request.profileBrief !== undefined) {
    if (typeof request.profileBrief !== "string" || !request.profileBrief.trim()) {
      throw new GatewayError("INVALID_REQUEST", "profileBrief must be a non-empty string", 400);
    }
    if (Buffer.byteLength(request.profileBrief, "utf8") > profileBriefMaxBytes) {
      throw new GatewayError("PROFILE_BRIEF_TOO_LARGE", "profileBrief exceeds size limit", 400);
    }
  }
}

function rejectClientRouting(request) {
  const blockedField = CLIENT_ROUTING_FIELDS.find((field) => Object.hasOwn(request, field));
  if (blockedField) {
    throw new GatewayError(
      "INVALID_CLIENT_ROUTING",
      `Client is not allowed to set ${blockedField}`,
      400,
    );
  }
}

async function getDeviceId(context, config) {
  const deviceId = context.req.header("x-holo-device-id");
  if (deviceId) {
    // S01（2026-10-04）：编号只是标识不是凭证。强制开启时必须出示与编号同主体的
    // 设备会话（客户端持钥挑战签名换取），防止伪造/冒用编号创建云任务或在他人
    // 编号边界内活动。单点收口——所有调用 getDeviceId 的设备路由自动复用同一规则。
    if (config.auth.enforceDeviceSession) {
      if (!config.deviceSessionService) {
        throw new GatewayError("AUTH_UNAVAILABLE", "Device session secret is not configured", 503);
      }
      const bearer = context.req.header("authorization");
      const token = bearer?.startsWith("Bearer ") ? bearer.slice("Bearer ".length) : null;
      if (!token) {
        throw new GatewayError("DEVICE_SESSION_REQUIRED", "Device session is required", 401);
      }
      let session;
      try {
        session = await config.deviceSessionService.verifySession(token);
      } catch {
        throw new GatewayError("INVALID_DEVICE_SESSION", "Device session is invalid or expired", 401);
      }
      if (session.sub !== deviceId) {
        throw new GatewayError("DEVICE_SESSION_MISMATCH", "Device session does not match device id", 403);
      }
    }
    return deviceId;
  }

  if (config.auth.enforceAppAttest) {
    throw new GatewayError("APP_ATTEST_REQUIRED", "App Attest assertion is required", 401);
  }

  if (config.auth.enforceDeviceSession) {
    throw new GatewayError("DEVICE_SESSION_REQUIRED", "Device session is required", 401);
  }

  return "debug-device";
}

/**
 * 会话关联键（2026-10-19 前后端链路打通）：读客户端 x-holo-session-id 头
 * （前台激活会话 UUID，8-64 字符）。与 requestLogger / product_events 同列对齐；
 * 后台唤醒进程不带此头 → null。
 */
function getSessionId(context) {
  const sessionId = context.req.header('x-holo-session-id');
  return typeof sessionId === 'string' && sessionId.length >= 8 && sessionId.length <= 64
    ? sessionId
    : null;
}

/** 控制台输出用的设备号缩写：只留前 8 位，完整设备标识不进日志（A1）。 */
function deviceLabel(deviceId) {
  return typeof deviceId === "string" && deviceId.length > 8 ? `${deviceId.slice(0, 8)}…` : deviceId;
}

// 内容安全审核命中后的拦截文案（友好、不生硬）。
const MODERATION_REFUSAL_MESSAGE = "抱歉，你的问题我暂时无法回应。换个话题吧。";

// message.content 可能是字符串，也可能是 OpenAI 多模态数组（[{type:"text",text}]）。
function extractMessageText(content) {
  if (typeof content === "string") return content;
  if (Array.isArray(content)) {
    return content
      .map((part) => (typeof part === "string" ? part : part?.text ?? ""))
      .join("");
  }
  return "";
}

function extractLastUserText(messages) {
  const message = messages.findLast((item) => item.role === "user");
  return extractMessageText(message?.content);
}

// 非流式拦截响应：标准 chat completion 结构，finish_reason 标记为 content_filter。
function moderationRefusalCompletion() {
  return {
    choices: [
      {
        index: 0,
        message: { role: "assistant", content: MODERATION_REFUSAL_MESSAGE },
        finish_reason: "content_filter",
      },
    ],
    moderation_blocked: true,
  };
}

// 流式拦截响应：单 chunk（拒绝文案）+ [DONE]，响应头与 streamChat 保持一致。
function streamModerationBlocked(options = {}) {
  const encoder = new TextEncoder();
  const chunk = {
    choices: [
      {
        index: 0,
        delta: { role: "assistant", content: MODERATION_REFUSAL_MESSAGE },
        finish_reason: "content_filter",
      },
    ],
    moderation_blocked: true,
  };
  const stream = new ReadableStream({
    start(controller) {
      controller.enqueue(encoder.encode(`data: ${JSON.stringify(chunk)}\n\n`));
      controller.enqueue(encoder.encode("data: [DONE]\n\n"));
      controller.close();
    },
  });
  return new Response(stream, {
    headers: {
      "cache-control": "no-cache",
      "connection": "keep-alive",
      "content-type": "text/event-stream; charset=UTF-8",
      ...(options.requestId ? { "x-holo-request-id": options.requestId } : {}),
      ...(options.quotaType ? { "x-holo-quota-type": options.quotaType } : {}),
    },
  });
}

/// 从 SSE 透传块提取上游 usage（DeepSeek 在最后一个 chunk 携带；一个块可能含多个 data: 帧）。
/// 调用前先做 chunk.includes('"usage"') 廉价判断，不进流式热路径。
function extractUsageFromSseChunk(chunk) {
  for (const frame of chunk.split("\n\n")) {
    const dataLine = frame.split("\n").find((line) => line.startsWith("data:"));
    if (!dataLine || !dataLine.includes('"usage"')) continue;
    try {
      const parsed = JSON.parse(dataLine.slice("data:".length).trim());
      if (parsed.usage) return parsed.usage;
    } catch {
      return null;
    }
  }
  return null;
}

// 「一个发现」v4 洞察：缓冲校验 + SSE 心跳（2026-11-20 方案 02-B4 方案 A）。
// 闸门权威在服务端（insightGate 六检查 + 拒因重试一次）；对客户端流只发
// 心跳（SSE 注释行，iOS SSEParser 自动跳过）与一个最终 chunk（校验过的
// InsightDraft JSON）。stream=false（curl/测试）→ 普通 completion JSON。
// 心跳间隔 5s：端到端字节流动防 NAT 切断（>20s AI 调用必须流式的红线）。
async function handleInsightV2Completion(context, deps) {
  const {
    request, upstreamRequest, provider, config, language,
    deviceId, entitlement, insightDeliveryStore,
    logId, captureAiCallLogs, adminLogStore, quotaReservation, quotaActionLedgerStore,
  } = deps;

  const finishLog = (status, extra = {}) => {
    if (!captureAiCallLogs || !logId) return;
    adminLogStore.finishAiCall(logId, { status, ...extra });
  };
  const commit = () => commitQuota(quotaActionLedgerStore, quotaReservation);
  const release = () => releaseQuota(quotaActionLedgerStore, quotaReservation);

  // 输入包：user message 是 InsightInputPacket JSON（与 portrait_synthesis 同模式）。
  const lastUser = [...request.messages].reverse().find((message) => message.role === "user");
  let packet;
  try {
    packet = validateInsightPacket(extractModelJson(String(lastUser?.content ?? "")));
  } catch (error) {
    release();
    finishLog("error", { error: serializeError(error) });
    throw error; // 400 由外层 catch 统一返回
  }

  // 灰度闸（02-B5）：关闭时返回 noneReason="disabled"（iOS 收到即回落 v3），不调上游。
  if (config.discovery?.insightV2Enabled !== true) {
    const draftJSON = buildDraftEnvelope({ selected: null, noneReason: "disabled" });
    commit();
    finishLog("success", { response: { gate: { accepted: false, reason: "disabled" } } });
    return insightCompletionResponse(context, draftJSON, upstreamRequest.stream, logId);
  }

  // 预算墙（2026-11-21 东林拍板）：7 天滚动窗口按「实际送达」计数；撞墙零上游成本。
  // 免费 1 条/周、Plus 5 条/周（config 可调）；iOS 收到 quota_exhausted 展示升级引导、不回落 v3。
  const plusActive = entitlement?.isPlusActive === true;
  // 点名看只对 Plus 生效（2026-11-21 B2）；免费请求带了也丢弃（额度照常由服务端计，不构成越权，但不让它改变选题）。
  if (!plusActive && packet.focusFeatureIds) {
    const { focusFeatureIds: _ignored, ...rest } = packet;
    packet = rest;
  }
  const weeklyLimit = plusActive
    ? (config.discovery?.insightPlusWeekly ?? 5)
    : (config.discovery?.insightFreeWeekly ?? 1);
  const usedCount = insightDeliveryStore.countLastWeek(deviceId);
  // 额度信息（2026-11-21 Plus 分层 B1）：撞墙与送达时随信封回传，iOS 用于显示恢复时刻与已看件数。
  const tier = plusActive ? "plus" : "free";
  const quotaInfo = (used) => ({
    used,
    limit: weeklyLimit,
    tier,
    resetAt: insightDeliveryStore.nextReleaseAt(deviceId, weeklyLimit),
  });
  if (weeklyLimit > 0 && usedCount >= weeklyLimit) {
    const draftJSON = buildDraftEnvelope({ selected: null, noneReason: "quota_exhausted", quota: quotaInfo(usedCount) });
    commit();
    finishLog("success", {
      // 日志只留闸门结论与额度计数，洞察正文（draftJSON）不进日志（A1）
      response: {
        gate: {
          accepted: false,
          reason: "quota_exhausted",
          quota: { used: usedCount, limit: weeklyLimit, tier: plusActive ? "plus" : "free" },
        },
      },
    });
    return insightCompletionResponse(context, draftJSON, upstreamRequest.stream, logId);
  }

  const invoke = typeof provider.completeViaStream === "function"
    ? provider.completeViaStream.bind(provider)
    : provider.complete.bind(provider);
  const callUpstream = async (messages) => {
    const result = await invoke({
      ...upstreamRequest,
      messages,
      stream: false, // 上游缓冲拉取：闸门必须看完整输出
      responseFormat: upstreamRequest.responseFormat ?? { type: "json_object" },
    });
    return { text: result?.choices?.[0]?.message?.content ?? "", usage: result?.usage ?? null };
  };
  // 重试时用归一化后的 packet 重建消息（拒因以 retryHint 注入，v3 qwen 教训）。
  const buildMessages = (retryHint) => injectServerPrompt("discovery_insight_v2", [
    { role: "user", content: JSON.stringify(retryHint ? { ...packet, retryHint } : packet) },
  ], {
    language,
    profileBrief: request.profileBrief,
    profileChannelEnabled: config.features?.profileChannelEnabled !== false,
    profileBriefMaxBytes: config.limits?.profileBriefMaxBytes,
  }).messages;

  const generate = async () => {
    let lastReason = "not_json";
    let accepted = null;
    let retried = false;
    let lastUsage = null;
    for (let attempt = 0; attempt < 2 && !accepted; attempt += 1) {
      if (attempt > 0) retried = true;
      const { text, usage } = await callUpstream(buildMessages(
        attempt === 0
          ? null
          : `上一次输出被拒，拒因=${lastReason}。请修复后重新输出完整 JSON。`
      ));
      lastUsage = usage ?? lastUsage;
      const parsed = parseModelDraft(text);
      if (!parsed.ok) { lastReason = parsed.reason; continue; }
      if (parsed.none) { accepted = { noneReason: parsed.noneReason }; break; }
      let check = evaluateInsightDraft(parsed.draft, packet);
      if (!check.ok) {
        const repaired = repairInsightDraft(parsed.draft, packet);
        check = evaluateInsightDraft(repaired, packet);
        if (check.ok) parsed.draft = repaired;
      }
      if (!check.ok) { lastReason = check.reason; continue; }
      accepted = { selected: parsed.draft };
      // 预算墙计数：闸门放行 = 送达（none/被拒不计数）。
      insightDeliveryStore.record(deviceId);
    }
    const gate = {
      accepted: !!accepted?.selected,
      reason: accepted ? null : lastReason,
      noneReason: accepted?.noneReason ?? (accepted?.selected ? null : "gate_rejected"),
      criteria: accepted?.selected?.criteria ?? null,
      retried,
    };
    // 送达时 quota 用「含本次」的 used；quotaInfo 调用时 record 已写入，nextReleaseAt 能看到本次这条。
    const draftJSON = accepted?.selected
      ? buildDraftEnvelope({ selected: accepted.selected, quota: quotaInfo(usedCount + 1) })
      : buildDraftEnvelope({ selected: null, noneReason: accepted?.noneReason ?? "gate_rejected" });
    return { draftJSON, gate, usage: lastUsage };
  };

  if (!upstreamRequest.stream) {
    try {
      const { draftJSON, gate, usage } = await generate();
      commit();
      finishLog("success", { response: { gate: insightGateSummary(gate) }, usage });
      return insightCompletionResponse(context, draftJSON, false, logId);
    } catch (error) {
      release();
      finishLog("error", { error: serializeError(error) });
      throw error;
    }
  }

  const encoder = new TextEncoder();
  const stream = new ReadableStream({
    async start(controller) {
      const heartbeat = setInterval(() => {
        try { controller.enqueue(encoder.encode(": hb\n\n")); } catch { /* 流已关闭 */ }
      }, 5000);
      try {
        const { draftJSON, gate, usage } = await generate();
        clearInterval(heartbeat);
        controller.enqueue(encoder.encode(`data: ${JSON.stringify({ choices: [{ delta: { content: draftJSON } }] })}\n\n`));
        controller.enqueue(encoder.encode("data: [DONE]\n\n"));
        commit();
        finishLog("success", { response: { gate: insightGateSummary(gate) }, usage });
        controller.close();
      } catch (error) {
        clearInterval(heartbeat);
        release();
        finishLog("error", { error: serializeError(error) });
        const code = error instanceof GatewayError ? error.code : "UPSTREAM_ERROR";
        try {
          controller.enqueue(encoder.encode(`event: error\ndata: ${JSON.stringify({ code, message: publicMessage(code) })}\n\n`));
          controller.close();
        } catch { /* 流已关闭（客户端断连）：清理已完成 */ }
      }
    },
  });
  return new Response(stream, {
    headers: {
      "cache-control": "no-cache",
      "connection": "keep-alive",
      "content-type": "text/event-stream; charset=UTF-8",
      ...(logId ? { "x-holo-request-id": logId } : {}),
    },
  });
}

function insightCompletionResponse(context, draftJSON, stream, requestId) {
  if (stream) {
    return new Response(
      `data: ${JSON.stringify({ choices: [{ delta: { content: draftJSON } }] })}\n\ndata: [DONE]\n\n`,
      {
        headers: {
          "content-type": "text/event-stream; charset=UTF-8",
          ...(requestId ? { "x-holo-request-id": requestId } : {}),
        },
      },
    );
  }
  context.header("Cache-Control", "no-store");
  if (requestId) context.header("X-Holo-Request-Id", requestId);
  return context.json({ choices: [{ message: { role: "assistant", content: draftJSON }, finish_reason: "stop" }] });
}

function streamChat(context, provider, request, options = {}) {
  const insight = options.insightHealth !== undefined;
  const cancel = insight ? new AbortController() : null;
  const stream = new ReadableStream({
    async start(controller) {
      const encoder = new TextEncoder();
      // 日志只留元数据（2026-12-19 后端优化 A1）：流式正文不拼接、不留存，只累计输出长度与结束原因。
      // token 用量随流捕获：DeepSeek 把 usage 放在最后一个 chunk，必须从流里单独取出才能落独立列。
      let outputLength = 0;
      let finishReason = null;
      let capturedUsage = null;
      const streamStats = createSseStats();
      // 与非流式口径一致：没有就是 0
      const streamResponseMeta = () => ({
        finishReason,
        contentLength: outputLength + streamStats.contentLength,
        reasoningLength: streamStats.sawReasoningField ? streamStats.reasoningLength : 0,
        toolCallCount: streamStats.toolCallCount,
      });

      let heartbeat;
      try {
        if (insight) {
          const clientSignal = AbortSignal.any([request.clientSignal, cancel.signal].filter(Boolean));
          // SSE 注释保活，旧版客户端也能忽略。只有完整、可交付的回放才能触发成功结算。
          heartbeat = setInterval(() => {
            try { controller.enqueue(encoder.encode(": hb\n\n")); } catch { cancel.abort(); }
          }, 10_000);
          const content = await collectInsight(provider, { ...request, clientSignal, includeUsage: true },
            options.insightHealth, usage => { capturedUsage = usage; }, insightAllowedNumbers(request.messages));
          clientSignal.throwIfAborted();
          outputLength = content.length;
          finishReason = "stop";
          const frame = { choices: [{ index: 0, delta: { content }, finish_reason: finishReason }] };
          controller.enqueue(encoder.encode(`data: ${JSON.stringify(frame)}\n\ndata: [DONE]\n\n`));
        } else {
          for await (const chunk of provider.stream(request)) {
            if (typeof chunk === "string") {
              // SSE 透传块：不解析整帧，只在廉价命中时用正则取 usage 与结束原因
              if (chunk.includes('"usage"')) {
                capturedUsage = extractUsageFromSseChunk(chunk) ?? capturedUsage;
              }
              if (chunk.includes('"finish_reason"')) {
                finishReason = extractFinishReasonFromSseChunk(chunk) ?? finishReason;
              }
              if (chunk.includes('"delta"')) {
                measureSseChunk(streamStats, chunk);
              }
              controller.enqueue(encoder.encode(chunk));
            } else {
              if (chunk.usage) {
                capturedUsage = chunk.usage;
              }
              const choice = chunk.choices?.[0];
              if (choice?.finish_reason) {
                finishReason = choice.finish_reason;
              }
              // 正文字数已由 outputLength 统计，这里只补思考字数与工具调用数，避免相加时翻倍
              outputLength += extractStreamChunkText(chunk).length;
              accumulateSseStats(streamStats, choice?.delta, { countContent: false });
              controller.enqueue(encoder.encode(`data: ${JSON.stringify(chunk)}\n\n`));
            }
          }
          if (!provider.passesThroughSSE) {
            controller.enqueue(encoder.encode("data: [DONE]\n\n"));
          }
        }
        options.logStore?.finishAiCall(options.logId, {
          status: "success",
          response: streamResponseMeta(),
          usage: capturedUsage,
        });
        options.onSuccess?.();
        controller.close();
      } catch (error) {
        const code = error instanceof GatewayError ? error.code : "UPSTREAM_ERROR";
        // 清理先行（2026-10-30 审计 D3）：客户端断连时流已关闭，向流里 enqueue
        // 错误事件自身会再抛——旧顺序里这次再抛会把 onFailure（释放额度预留）与
        // finishAiCall 整个跳过，预留悬挂到 15 分钟 TTL 才被兜底清掉。
        options.onFailure?.();
        options.logStore?.finishAiCall(options.logId, {
          status: "error",
          response: streamResponseMeta(),
          error: serializeError(error),
          usage: capturedUsage,
        });
        try {
          controller.enqueue(encoder.encode(`event: error\ndata: ${JSON.stringify({ code, message: publicMessage(code) })}\n\n`));
          controller.close();
        } catch {
          // 流已关闭（客户端断连）：错误事件写不进去是预期，清理已完成
        }
      } finally {
        clearInterval(heartbeat);
      }
    },
    cancel() { cancel?.abort(); },
  });

  return new Response(stream, {
    headers: {
      "cache-control": "no-cache",
      "connection": "keep-alive",
      "content-type": "text/event-stream; charset=UTF-8",
      ...(options.requestId ? { "x-holo-request-id": options.requestId } : {}),
      ...(options.quotaType ? { "x-holo-quota-type": options.quotaType } : {}),
    },
  });
}

function resolveQuotaMode(context, config) {
  const header = context.req.header("x-holo-quota-mode")?.trim().toLowerCase();
  if (header === "credits") return "credits";
  if (header === "legacy") return "legacy";
  return config?.quotaModeDefault === "credits" ? "credits" : "legacy";
}

/** 积分规则 v2 是否对该额度主体开启（放量开关见 config.creditsV2）；未开启返回 null = 沿用 v1 */
function creditRulesV2For({ rollout, subjects }, subjectId) {
  if (subjects.includes(subjectId) || rollout === "all") return CREDIT_RULES_V2;
  if (rollout === "acceptance" && subjectId.startsWith("acceptance:")) return CREDIT_RULES_V2;
  return null;
}

function buildSubscriptionStatus(entitlement, quotaStore, { quotaMode = "legacy" } = {}) {
  const keys = quotaMode === "credits" ? Object.values(QUOTA_TYPES) : LEGACY_QUOTA_TYPES;
  const quotas = Object.fromEntries(
    keys.map((quotaType) => [
      quotaType,
      quotaStore.peek({
        subjectId: entitlement.usageSubjectId,
        tier: entitlement.tier,
        quotaType,
        mode: quotaMode,
      }),
    ]),
  );
  return {
    tier: entitlement.tier,
    isPlusActive: entitlement.isPlusActive,
    productId: entitlement.productId ?? null,
    expiresAt: entitlement.expiresAt ?? null,
    source: entitlement.source,
    acceptanceMode: entitlement.acceptanceMode,
    products: {
      plusMonthly: HOLO_PLUS_PRODUCT_IDS.monthly,
      plusYearly: HOLO_PLUS_PRODUCT_IDS.yearly,
    },
    quotas,
  };
}

function quotaTypeForPurpose(purpose) {
  // chat/analysis 都是单轮对话（聊天页分析模式成本与闲聊相同），共用对话池；
  // agent_loop 是多轮工具循环（单次 15~25s、多次上游调用），成本高一个量级，独立成池。
  if (purpose === "chat" || purpose === "chat_agent" || purpose === "analysis") return QUOTA_TYPES.chat;
  if (purpose === "agent_loop") return QUOTA_TYPES.deepAnalysis;
  if (purpose === "weekly_plan_generation") return QUOTA_TYPES.lifePlan;
  if (purpose === "finance_action_parser") return QUOTA_TYPES.naturalLanguageFinance;
  // 账单导入的 AI 列映射/科目匹配与自然语言记账同属财务语义池；
  // Plus 前置由客户端在首次 AI 调用前把守，此处只兜量（B3：不开无限量桶）。
  if (purpose === "bill_column_mapping" || purpose === "bill_categorization") return QUOTA_TYPES.naturalLanguageFinance;
  if (purpose === "task_action_parser") return QUOTA_TYPES.naturalLanguageTask;
  if (purpose === "insight") return QUOTA_TYPES.memoryInsight;
  // 通用个人情境：后台萃取/核验不占会员池（独立限流桶兜量）；
  // 请求准备与方案生成是用户交互路径，归 chat 池（客户端另有每 run 生成次数预算）。
  if (purpose === "personal_context_extraction" || purpose === "personal_context_verification") return null;
  if (purpose === "understanding_proposal") return null; // 理解引擎提案：后台桶（与个人情境同口径）
  if (purpose === "portrait_synthesis") return null; // 全局画像与跨模块洞察合成：后台桶
  // v4 洞察（2026-11-20）：每天一条的后台生成，不占会员池（route 另有 3 次/日兜量）。
  if (purpose === "discovery_insight_v2") return null;
  // 新版「今天」每日编排（2026-12-06）：每日首开 1 次，不占对话额度，route 另有 12 次/日兜量。
  if (purpose === "today_daily_brief") return null;
  if (purpose === "personal_context_request" || purpose === "personal_context_planning") return QUOTA_TYPES.chat;
  // Matter 对账：用户交互路径，归 chat 池（route 另有独立限流桶与 maxTokens，成本独立统计）。
  if (purpose === "matter_reconciliation") return QUOTA_TYPES.chat;
  // 任务分步推进提案（2026-09-25 实施规格 §12.5）：用户主动触发。
  // 2026-10-18 起独立成 taskSplit 月池（免费 5/月、Plus 100/月），
  // 客户端以会话稳定 usageActionId 计量——一次拆解（含澄清追问/修复重试）只扣一次。
  if (purpose === "matter_execution_plan") return QUOTA_TYPES.taskSplit;
  // 任务「帮我起个头」（2026-12-13 个人小事与破拖延助理）：用户按需点击触发，归 chat 额度池；
  // 本地积灰筛选与改天/归档零模型调用，客户端按任务+材料指纹复用缓存。
  if (purpose === "task_starter") return QUOTA_TYPES.chat;
  // 「今天减负」当日安排整理（2026-10-03 方案 §11.4）：用户主动触发，归 chat 额度池；
  // 采用/手动操作/继续步骤调用 AI 为 0（客户端只有整理生成走本 purpose）。
  if (purpose === "today_relief_plan") return QUOTA_TYPES.chat;
  // 目标共创：产品决策（东林 2026-09-19 拍板）不占对话额度、免费用户全量开放。
  // 共创由用户主动创建、iOS 端每会话有模型请求预算保险丝，成本可控；
  // 返回 null = 不进额度预约/扣减，仅保留 route 独立限流桶兜量（同 personal_context_extraction 模式）。
  if (purpose === "goal_workshop") return null;
  // 截图识别（2026-09-09 拍板 3）：视觉抽取先不占会员池，独立限流桶 20/天兜量；
  // 上线后测算真实成本再定额度策略（遗留提醒已立项）。
  if (purpose === "vision_extraction" || purpose === "vision_capture" || purpose === "vision_line_items") return null;
  // 「一个发现」两阶段（2026-10-23 实施包 §4.2）：后台自动批次，不占 chat/deepAnalysis
  // 等会员次数池（T21）；批次预算由 discovery_runs 的上海日键 UNIQUE 约束 + 后台金额预算控制。
  if (purpose === "discovery_candidate_v1" || purpose === "discovery_verify_v1") return null;
  return null;
}

/** 与 iOS HoloAgentEventName 一一对应；表驱动收口，端点外不得扩展。 */
const AGENT_TELEMETRY_EVENT_NAMES = new Set([
  "agent_job_created",
  "agent_execution_acquired",
  "agent_execution_attached",
  "agent_execution_stale_rejected",
  "agent_checkpoint_committed",
  "agent_waiting_for_condition",
  "agent_execution_expired",
  "agent_resume_started",
  "agent_resume_stalled",
  "agent_step_idempotency_hit",
  "agent_result_reconciled",
  "agent_job_completed",
  "agent_job_failed",
  "agent_job_cancelled",
  "agent_lease_changed",
]);

/** 与 iOS HoloProductEventName 一一对应（2026-10-19 埋点字典 v1 + 2026-10-25 v2 + 2026-11-07 v2.1 + 2026-11-08 v2.2）；新增事件先加这里再发 iOS。 */
const PRODUCT_EVENT_NAMES = new Set([
  // v1（2026-10-19）
  "app_first_launch",
  "app_session_start",
  "module_view",
  "bill_created",
  "habit_checkin",
  "task_created",
  "paywall_viewed",
  "paywall_purchase_tapped",
  // v2（2026-10-25）：AI 交互 + 记录动作补齐 + 漏斗/数据安全
  "ai_conversation_started",
  "ai_message_sent",
  "ai_deep_report_requested",
  "ai_deep_report_viewed",
  "thought_created",
  "habit_created",
  "account_created",
  "receipt_booking_started",
  "export_performed",
  // v2.1（2026-11-07）：第二周留存钩子实验漏斗（推送点开 + 周回顾查看）
  "notification_opened",
  "weekly_review_viewed",
  // v2.2（2026-11-08）：留存漏斗第一环 + 付费转化终点
  "notification_permission",
  "paywall_purchase_completed",
  // v2.5（2026-12-22 P2-08）：聊天流被中断的原因（服务端只知道连接断了，不知道是谁断的）。
  // reason=user_stop/superseded/client_timeout/quota/network/server/cancelled_unknown，received=是否已收到内容
  "ai_chat_interrupted",
  // v2.5（2026-12-22 P2-09）：截图识别结果首次可编辑的耗时；elapsed_ms=从开始识别到结果可编辑的毫秒数（整数），
  // images=图片张数，mode=fast/full。只含耗时与计数，不含图片或文字
  "receipt_first_editable",
  // v2.3（2026-11-09）：「一个发现」v3 漏斗——iOS 已随 1.1.7 包带上，白名单补登记
  "discovery_enabled",
  "discovery_disabled",
  "discovery_review_opened",
  "discovery_today_shown",
  "discovery_today_action",
  "discovery_pending_action",
  // v2.4（2026-11-22）：留存分析补盲——上报健康/会话时长/识图漏斗中段/推送送达/通知开关/Widget
  "analytics_flush_failure",
  "app_session_end",
  "receipt_booking_outcome",
  "push_token_registered",
  "notification_settings_changed",
  "widget_engaged",
  // v2.5（2026-12-02）：通知询问漏斗——说明页曝光/同意/拒绝 + 系统弹窗结果，按来源入口拆分
  "notification_prompt",
  // v2.6（2026-12-05）：新手引导 V6 四扇门漏斗——曝光/选门/完成/先逛逛/关闭
  "onboarding_door",
  // v2.7：留存复盘，启动、引导编辑、跨日使用与提醒结果
  "app_launch",
  "onboarding_editor",
  "task_completed",
  "task_reopened",
  "goal_created",
  "thought_revisited",
  "thought_edited",
  "health_detail_viewed",
  "ai_action_result",
  "notification_schedule",
  "notification_followup",
  "screenshot_capture",
  // v2.8（2026-12-15）：月度积分被后端拒绝的统一上报——识图/对话/洞察/语音等全部入口
  // 的额度拒绝都经 APIClient 在同一处解码，记在这里才能回答「撞线后用户看到了什么、还回不回来」
  "quota_exceeded",
  // v2.9（2026-12-30）：启动来源 / 页签浏览 / 编辑删除——回答「只有启动记录的设备是谁拉起的」
  // 与「打开了模块但没动手的人在看什么」。params 只含受控枚举，不含用户内容。
  // tab_view：module=finance/task/habit/home，tab=页签稳定英文标识（禁止界面显示文字）
  // record_edited / record_deleted：entity=bill/task/habit/habitRecord/thought/goal/account/list/folder/project
  // app_launch（stage=attempt）同批补 appState=active/inactive/background 与 source=user/remoteNotification/
  // localNotification/url/shortcutItem/widget/location/systemTask/unknown，事件名不变
  "tab_view",
  "record_edited",
  "record_deleted",
]);

const CRASH_REPORT_KINDS = new Set(["crash", "hang"]);
/** 单份诊断原文上限：调用栈全线程 JSON 一般 20–200KB，留足余量并挡住异常大包。 */
const CRASH_REPORT_PAYLOAD_MAX_BYTES = 512 * 1024;
/** 单批请求体上限（客户端每批最多 5 份）。 */
const CRASH_REPORT_BATCH_MAX_BYTES = 3 * 1024 * 1024;

/** 诊断报告归一：类型白名单 + 标识字段截断 + 原文为合法 JSON 字符串且不超限；隐私契约同产品埋点 = 不收用户内容。 */
function normalizeCrashReport(raw) {
  if (!raw || typeof raw !== "object") {
    throw new GatewayError("INVALID_REQUEST", "report must be an object", 400);
  }
  const id = typeof raw.id === "string" ? raw.id.trim() : "";
  if (!id || id.length > 128) {
    throw new GatewayError("INVALID_REQUEST", "report.id must be 1-128 chars", 400);
  }
  if (!CRASH_REPORT_KINDS.has(raw.kind)) {
    throw new GatewayError("INVALID_REQUEST", `unknown report kind: ${String(raw.kind).slice(0, 40)}`, 400);
  }
  const timestampMs = Number(raw.timestampMs);
  if (!Number.isFinite(timestampMs)) {
    throw new GatewayError("INVALID_REQUEST", "report.timestampMs must be a finite number", 400);
  }
  let summary = null;
  if (raw.summary != null) {
    if (typeof raw.summary !== "object" || Array.isArray(raw.summary)) {
      throw new GatewayError("INVALID_REQUEST", "report.summary must be a flat object", 400);
    }
    summary = JSON.stringify(Object.fromEntries(
      Object.entries(raw.summary)
        .slice(0, 16)
        .map(([key, value]) => [key.slice(0, 32), String(value ?? "").slice(0, 400)]),
    ));
  }
  let payload = null;
  if (raw.payload != null) {
    if (typeof raw.payload !== "string") {
      throw new GatewayError("INVALID_REQUEST", "report.payload must be a JSON string", 400);
    }
    if (Buffer.byteLength(raw.payload, "utf8") <= CRASH_REPORT_PAYLOAD_MAX_BYTES) {
      let parsed;
      try {
        parsed = JSON.parse(raw.payload);
      } catch {
        throw new GatewayError("INVALID_REQUEST", "report.payload must be valid JSON", 400);
      }
      if (!parsed || typeof parsed !== "object") {
        throw new GatewayError("INVALID_REQUEST", "report.payload must be a JSON object", 400);
      }
      payload = raw.payload;
    }
    // 超限原文丢弃只留摘要：调用栈偶发超大时仍保住「谁在哪个版本崩」这条主线。
  }
  return {
    id,
    kind: raw.kind,
    timestampMs: Math.trunc(timestampMs),
    appVersion: typeof raw.appVersion === "string" && raw.appVersion ? raw.appVersion.slice(0, 32) : null,
    buildChannel: raw.buildChannel === "debug" || raw.buildChannel === "release"
      ? raw.buildChannel
      : null,
    deviceModel: typeof raw.deviceModel === "string" && raw.deviceModel ? raw.deviceModel.slice(0, 64) : null,
    osVersion: typeof raw.osVersion === "string" && raw.osVersion ? raw.osVersion.slice(0, 64) : null,
    summary,
    payload,
  };
}

/** 产品埋点事件归一：白名单事件名 + 扁平短字符串参数；隐私契约 = 不收用户内容。 */
function normalizeProductEvent(raw) {
  if (!raw || typeof raw !== "object") {
    throw new GatewayError("INVALID_REQUEST", "event must be an object", 400);
  }
  const id = typeof raw.id === "string" ? raw.id.trim() : "";
  if (!id || id.length > 64) {
    throw new GatewayError("INVALID_REQUEST", "event.id must be 1-64 chars", 400);
  }
  if (!PRODUCT_EVENT_NAMES.has(raw.name)) {
    throw new GatewayError("INVALID_REQUEST", `unknown event name: ${String(raw.name).slice(0, 40)}`, 400);
  }
  const timestampMs = Number(raw.timestampMs);
  if (!Number.isFinite(timestampMs)) {
    throw new GatewayError("INVALID_REQUEST", "event.timestampMs must be a finite number", 400);
  }
  const shortString = (value) => (
    typeof value === "string" && value.length > 0 ? value.slice(0, 32) : null
  );
  let params = null;
  if (raw.params != null) {
    if (typeof raw.params !== "object" || Array.isArray(raw.params)) {
      throw new GatewayError("INVALID_REQUEST", "event.params must be a flat object", 400);
    }
    params = Object.fromEntries(
      Object.entries(raw.params)
        .slice(0, 16)
        .map(([key, value]) => [
          key.slice(0, 32),
          String(value).slice(0, 128),
        ]),
    );
  }
  return {
    id,
    name: raw.name,
    timestampMs: Math.trunc(timestampMs),
    params,
    appVersion: shortString(raw.appVersion),
    buildChannel: raw.buildChannel === "debug" || raw.buildChannel === "release"
      ? raw.buildChannel
      : null,
    sessionId: typeof raw.sessionId === "string" && raw.sessionId.length >= 8 && raw.sessionId.length <= 64
      ? raw.sessionId
      : null,
  };
}

/** 遥测事件字段白名单与归一：非法 name/缺 id 拒绝，超长字符串截断，数字非法置空。 */
function normalizeAgentTelemetryEvent(raw) {
  if (!raw || typeof raw !== "object") {
    throw new GatewayError("INVALID_REQUEST", "event must be an object", 400);
  }
  const id = typeof raw.id === "string" ? raw.id.trim() : "";
  if (!id || id.length > 64) {
    throw new GatewayError("INVALID_REQUEST", "event.id must be 1-64 chars", 400);
  }
  if (!AGENT_TELEMETRY_EVENT_NAMES.has(raw.name)) {
    throw new GatewayError("INVALID_REQUEST", `unknown event name: ${String(raw.name).slice(0, 40)}`, 400);
  }
  const timestampMs = Number(raw.timestampMs);
  if (!Number.isFinite(timestampMs)) {
    throw new GatewayError("INVALID_REQUEST", "event.timestampMs must be a finite number", 400);
  }
  const shortString = (value) => (
    typeof value === "string" && value.length > 0 ? value.slice(0, 64) : null
  );
  const optionalInt = (value) => (
    Number.isFinite(value) ? Math.trunc(value) : null
  );
  return {
    id,
    name: raw.name,
    timestampMs: Math.trunc(timestampMs),
    jobID: shortString(raw.jobID),
    jobType: shortString(raw.jobType),
    trigger: shortString(raw.trigger),
    state: shortString(raw.state),
    waitReason: shortString(raw.waitReason),
    generation: optionalInt(raw.generation),
    checkpointRevision: optionalInt(raw.checkpointRevision),
    leaseKind: shortString(raw.leaseKind),
    round: optionalInt(raw.round),
    durationMilliseconds: optionalInt(raw.durationMilliseconds),
    errorCode: shortString(raw.errorCode),
    requestID: shortString(raw.requestID),
    promptRevision: optionalInt(raw.promptRevision),
    agentProtocolVersion: optionalInt(raw.agentProtocolVersion),
    toolSchemaVersion: optionalInt(raw.toolSchemaVersion),
    contractViolationCount: optionalInt(raw.contractViolationCount),
    contractRepairCount: optionalInt(raw.contractRepairCount),
  };
}

function resolveQuotaActionId(request, purpose) {
  const explicit = normalizedActionId(request.usageActionId);
  if (explicit) return explicit;
  if (purpose === "agent_loop") {
    const runId = normalizedActionId(request.runId);
    if (runId) return runId;
  }
  return randomUUID();
}

function normalizedActionId(value) {
  if (typeof value !== "string") return null;
  const normalized = value.trim();
  if (!normalized || normalized.length > 128) return null;
  return normalized;
}

function quotaExceededError(snapshot) {
  return new GatewayError("QUOTA_EXCEEDED", "Membership quota exceeded", 429, {
    quotaType: snapshot.quotaType,
    tier: snapshot.tier,
    limit: snapshot.limit,
    used: snapshot.used,
    remaining: snapshot.remaining,
    resetAt: snapshot.resetAt,
    period: snapshot.period,
    upgradeAvailable: snapshot.tier !== "plus",
  });
}

/// 成功结算。更新 0 行（预留已过期被清理 / 早已释放）时结果已交付但没扣到额度：如实记日志，
/// 不在新周期另起一笔补扣（2026-12-22 P1-02）。
function commitQuota(store, reservation) {
  if (!reservation) return;
  if (typeof store.commitChecked === "function") {
    const outcome = store.commitChecked(reservation);
    if (outcome.status === "absent") {
      console.log("[quota] commit no-op: reservation absent（结果已交付，预留已不在，不补扣）");
    }
    return;
  }
  store.commit(reservation);
}

/// 失败释放。带回预留归属标记：别的执行者用同一动作号新落的预留不会被这次迟到的释放删掉。
function releaseQuota(store, reservation) {
  if (!reservation) return;
  if (typeof store.releaseChecked === "function") {
    const outcome = store.releaseChecked(reservation);
    if (outcome.status === "foreign" || outcome.status === "absent") {
      console.log(`[quota] release no-op: ${outcome.status}`);
    }
    return;
  }
  store.release(reservation);
}

function validateAsrDuration(tier, durationSeconds) {
  if (durationSeconds === null) return;
  const maxSeconds = getQuotaRule(tier, QUOTA_TYPES.asr).maxSeconds;
  // 容差：客户端录音倒计时按 200ms 轮询，到点自动停止时实际录音文件
  // 常会比 maxSeconds 多出零点几秒。给 1 秒容差，避免 60.x 秒的抖动
  // 被判超时——这对用户是体验上限，不是物理硬约束。
  if (durationSeconds <= maxSeconds + 1) return;
  throw new GatewayError("ASR_DURATION_EXCEEDED", "Audio duration exceeded", 429, {
    quotaType: QUOTA_TYPES.asr,
    tier: tier === "plus" ? "plus" : "free",
    maxSeconds,
    actualSeconds: durationSeconds,
    upgradeAvailable: tier !== "plus",
  });
}

function resolveAudioDurationSeconds(rawDuration, audioBuffer) {
  if (rawDuration !== undefined) {
    const value = Number(rawDuration);
    if (Number.isFinite(value) && value >= 0) return value;
  }
  return wavDurationSeconds(audioBuffer);
}

function wavDurationSeconds(audioBuffer) {
  const bytes = new Uint8Array(audioBuffer);
  if (bytes.length < 44 || ascii(bytes, 0, 4) !== "RIFF" || ascii(bytes, 8, 4) !== "WAVE") {
    return null;
  }
  const view = new DataView(audioBuffer);
  let offset = 12;
  let byteRate = null;
  let dataSize = null;
  while (offset + 8 <= bytes.length) {
    const chunkId = ascii(bytes, offset, 4);
    const chunkSize = view.getUint32(offset + 4, true);
    if (chunkId === "fmt " && chunkSize >= 16 && offset + 16 <= bytes.length) {
      byteRate = view.getUint32(offset + 12, true);
    } else if (chunkId === "data") {
      dataSize = Math.min(chunkSize, bytes.length - offset - 8);
    }
    offset += 8 + chunkSize + (chunkSize % 2);
  }
  return byteRate && dataSize !== null ? dataSize / byteRate : null;
}

function ascii(bytes, offset, length) {
  return String.fromCharCode(...bytes.slice(offset, offset + length));
}

/// 「一个发现」闸门结论的日志摘要：只留布尔、原因枚举与是否重试；criteria 来自模型草稿，不进日志。
function insightGateSummary(gate) {
  return {
    accepted: gate.accepted === true,
    reason: gate.reason ?? null,
    noneReason: gate.noneReason ?? null,
    retried: gate.retried === true,
  };
}

/**
 * 后台入口中间件的有界读取（B2，AI4 模块 readBoundedBody 的接线层）。
 *
 * 入口中间件直接、有界地读原始请求体：Content-Length 超限直接 413，缺头时流式累计字节、
 * 超限即取消原始流（不再读完），内存占用对超大请求体同样有界。
 *
 * 读完后把结果放回 Hono 的请求体缓存（bodyCache.json / bodyCache.text）：入口中间件下面还有
 * 「一个发现」、想法整理等各自调用 context.req.json() / text() 的路由，它们不需要任何改动，
 * 拿到的就是同一份请求体（text 保留原始字节，路由自己的字节数检查口径不变）。
 *
 * 不能改用「读请求体副本」：副本是原始流的分叉，超限取消副本时要等另一份分叉被读完，
 * 而原始那份此刻无人读——会永久挂起（2026-12-19 接线实测，两条用例稳定复现）。
 */
async function readBoundedIngressBody(context, maxBytes) {
  let text;
  let byteLength;
  try {
    ({ text, byteLength } = await readBoundedBody(context.req.raw, maxBytes));
  } catch (error) {
    if (error instanceof GatewayError && error.code === "INPUT_TOO_LARGE") {
      throw new GatewayError("BACKGROUND_INPUT_TOO_LARGE", "Background context exceeds limit", 413);
    }
    throw error;
  }
  let body;
  try {
    body = JSON.parse(text);
  } catch {
    throw new GatewayError("INVALID_JSON", "Request body must be valid JSON", 400);
  }
  context.set("holoRequestBody", { body, byteLength });
  context.req.bodyCache.json = Promise.resolve(body);
  context.req.bodyCache.text = Promise.resolve(text);
  return body;
}

/**
 * 想法请求被守卫拒绝时记一条业务事件（B2 → C1），并输出一行结构化标签。
 * record 只含枚举与小整数：kind / reason / field（路径模板，下标写作 []）/ status /
 * schemaVersion / countBucket / build / platform。不含标题、正文、ref、设备号。
 */
function noteThoughtRequestRejection(businessEvents, record, context = null) {
  businessEvents.record({
    kind: "thought_request",
    name: "rejected",
    taskType: record.kind,
    stage: record.field,
    reason: record.reason,
    platform: record.platform,
    appVersion: record.build == null ? null : String(record.build),
    // 主体与输入只以带密钥摘要落库，用于重复拒绝率
    deviceId: context?.deviceId ?? null,
    inputFingerprint: context?.inputFingerprint ?? null,
  });
  console.info(JSON.stringify({
    category: "thought_request_rejected",
    timestamp: new Date().toISOString(),
    ...record,
  }));
}

/**
 * 请求内容的稳定指纹输入：键排序后的规范 JSON，剔除每次重新生成的操作号（它不参与内容相等判断）。
 * 只作为摘要的输入，本身不落库。无法序列化时返回 null（该次拒绝只进分布、不进重复率）。
 */
function canonicalRequestFingerprint(value) {
  const normalize = (node) => {
    if (Array.isArray(node)) return node.map(normalize);
    if (node && typeof node === "object") {
      return Object.fromEntries(
        Object.keys(node).sort()
          .filter((key) => key !== "operationId")
          .map((key) => [key, normalize(node[key])]),
      );
    }
    return node;
  };
  try {
    return JSON.stringify(normalize(value));
  } catch {
    return null;
  }
}

/** Apple 设备绑定观测（B1 → C1）：事件只有方法 / 动作来源 / 结果 / 原因 / 版本五个低基数标签。 */
function observeAppleLink(businessEvents, event) {
  businessEvents.record({
    kind: "apple_link",
    name: event.method === "DELETE" ? "unlink" : "link",
    taskType: event.action,
    stage: event.result,
    reason: event.reason,
    appVersion: event.appVersion,
  });
  console.info(JSON.stringify({ category: "apple_device_link", timestamp: new Date().toISOString(), ...event }));
}

/// 从 SSE 透传块提取上游结束原因（与 usage 同样的廉价命中判断，不进流式热路径解析整帧）。
function extractFinishReasonFromSseChunk(chunk) {
  const match = chunk.match(/"finish_reason"\s*:\s*"([a-z_]{1,32})"/);
  return match ? match[1] : null;
}

function resolveChatRequestLimits(config, route) {
  const routeLimits = route?.requestLimits ?? {};
  return {
    perMinute: Number(routeLimits.perMinute ?? config.limits.chatRequestsPerMinute),
    perDay: Number(routeLimits.perDay ?? config.limits.chatRequestsPerDay),
  };
}

function extractStreamChunkText(chunk) {
  return chunk?.choices
    ?.map((choice) => choice.delta?.content ?? choice.message?.content ?? "")
    .join("") ?? "";
}

function summarizeMessages(messages) {
  if (!Array.isArray(messages)) return "";
  return messages
    .map(m => {
      const content = m.content ?? "";
      return content.length > 120 ? content.substring(0, 120) + "…" : content;
    })
    .filter(Boolean)
    .join(" | ")
    .substring(0, 300);
}

function serializeError(error) {
  if (error instanceof GatewayError) {
    return {
      code: error.code,
      message: error.message,
      status: error.status,
    };
  }

  return {
    code: "UPSTREAM_ERROR",
    message: error instanceof Error ? error.message : "Unknown error",
  };
}

/**
 * 解析 agent_loop 的 step 幂等身份。
 * - 三字段（runId/stepId/requestHash）齐全 → 启用幂等
 * - 三字段全缺 → 旧客户端，返回 null（走原路径，无幂等）
 * - 部分缺失 → 协议错误，拒绝请求
 */
function resolveAgentStepIdentity(isAgentLoop, request) {
  if (!isAgentLoop) return null;

  const hasRunId = typeof request.runId === "string" && request.runId.length > 0;
  const hasStepId = typeof request.stepId === "string" && request.stepId.length > 0;
  const hasRequestHash = typeof request.requestHash === "string" && request.requestHash.length > 0;

  if (!hasRunId && !hasStepId && !hasRequestHash) return null;
  if (hasRunId && hasStepId && hasRequestHash) {
    return { runId: request.runId, stepId: request.stepId, requestHash: request.requestHash };
  }
  throw new GatewayError(
    "INVALID_REQUEST",
    "runId, stepId and requestHash must be provided together",
    400,
  );
}

/**
 * Agent step 结构化事件：只写技术 identity、状态和 token 计数。
 * 禁止传入 messages、requestHash、模型响应或用户业务内容。
 */
function logAgentStepEvent(event, identity, fields = {}) {
  console.info(JSON.stringify({
    category: "holo_agent",
    event,
    timestamp: new Date().toISOString(),
    runId: identity.runId,
    stepId: identity.stepId,
    ...fields,
  }));
}

/**
 * step 幂等门控：决定本次请求是直接返回缓存/错误，还是获得 provider 调用权。
 * 并发下 createProcessing/reacquireProcessing 可能因唯一约束或状态竞争失败，
 * 此时重读记录再判定；多次竞争未决兜底按 in_progress 处理（客户端退避重试）。
 */
function acquireAgentStep(store, identity, ttlSeconds) {
  for (let attempt = 0; attempt < 3; attempt += 1) {
    const existing = store.get(identity.runId, identity.stepId);
    if (!existing) {
      if (store.createProcessing(identity.runId, identity.stepId, identity.requestHash, ttlSeconds)) {
        return { type: "acquired" };
      }
      continue;
    }
    if (existing.requestHash !== identity.requestHash) {
      return { type: "conflict" };
    }
    if (existing.status === "completed") {
      return { type: "completed", record: existing };
    }
    if (existing.status === "processing") {
      return { type: "in_progress" };
    }
    if (existing.status === "failed_final") {
      return { type: "failed_final", record: existing };
    }
    // failed_retryable：受控重试，原子转回 processing
    if (store.reacquireProcessing(identity.runId, identity.stepId, identity.requestHash, ttlSeconds)) {
      return { type: "acquired" };
    }
  }
  return { type: "in_progress" };
}

/** 5xx/429 与非 GatewayError 视为可重试；其余 4xx 为终态失败 */
function isRetryableAgentStepError(error) {
  if (error instanceof GatewayError) {
    return error.code === "CLIENT_ABORTED" || error.status >= 500 || error.status === 429;
  }
  return true;
}

/** provider 调用失败后落幂等状态；存储失败不掩盖原始错误 */
function recordAgentStepFailure(store, identity, error) {
  try {
    store.markFailed(identity.runId, identity.stepId, {
      retryable: isRetryableAgentStepError(error),
      errorCode: error instanceof GatewayError ? error.code : "UPSTREAM_ERROR",
      errorStatus: error instanceof GatewayError ? error.status : 500,
    });
  } catch (storeError) {
    console.error(
      "[holo-backend] agent step 幂等状态写入失败:",
      storeError?.message ?? storeError,
    );
  }
}

/** 启动期 queued 孤儿扫描：进程重启后未执行的云端分析任务重新拉起 */
function resumeQueuedCloudAnalysisTasks(store, executor, limit = 50) {
  try {
    // R2：进程重启后执行中断的 running 任务先重置回队列（否则永久卡死无人接管）
    const orphaned = store.requeueOrphanRunning?.() ?? 0;
    if (orphaned > 0) {
      console.log(`[holo-backend] 云端分析重启恢复：重置 ${orphaned} 个中断 running 任务`);
    }
    const db = store.listQueued?.(limit);
    if (!db) return;
    for (const taskId of db) {
      executor.run(taskId).catch((error) => console.error("[holo-backend] 云端分析恢复执行异常:", taskId, describeError(error)));
    }
    if (db.length > 0) {
      console.log(`[holo-backend] 云端分析启动恢复 ${db.length} 个 queued 任务`);
    }
  } catch (error) {
    console.error("[holo-backend] 云端分析启动恢复失败:", describeError(error));
  }
}

/** 后台 TTL 清理；unref 避免阻止进程退出，返回可关闭句柄 */
function startAgentStepCleanupTimer(store, intervalMs) {
  if (!Number.isFinite(intervalMs) || intervalMs <= 0) {
    return { stop() {} };
  }
  const timer = setInterval(() => {
    try {
      const purged = store.purgeExpired(Date.now());
      if (purged > 0) {
        console.log(`[holo-backend] agent step 幂等记录清理 ${purged} 条`);
      }
    } catch (error) {
      console.error("[holo-backend] agent step 幂等清理失败:", describeError(error));
    }
  }, intervalMs);
  timer.unref?.();
  return {
    stop() {
      clearInterval(timer);
    },
  };
}

/**
 * 埋点 / 崩溃诊断上传的 429（2026-12-21 执行包 E · 5.1）：带上 Retry-After 响应头与 resetAt/原因，
 * 让客户端能按服务端节奏退避，而不是每次前台化都再撞一次。限流阈值本身不变。
 * 埋点与崩溃诊断共用同一用途额度（product_events）：诊断每次冲刷排在埋点之前，但额度被
 * 埋点占满时诊断仍会被推迟到下一分钟——客户端已加滚动一分钟上传预算（留 2 次余量）配合。
 */
function productUploadRateLimitError(context, usage) {
  const resetAtMs = Number.isFinite(Date.parse(usage.resetAt ?? "")) ? Date.parse(usage.resetAt) : null;
  if (resetAtMs != null) {
    context.header("Retry-After", String(Math.max(1, Math.ceil((resetAtMs - Date.now()) / 1000))));
  }
  return new GatewayError("RATE_LIMITED", "Device rate limit exceeded", 429, {
    reason: usage.reason === "daily_limit" ? "daily_limit" : "minute_limit",
    ...(resetAtMs != null ? { resetAt: new Date(resetAtMs).toISOString() } : {}),
  });
}

/** 想法预算悬挂预留的周期恢复；unref 避免阻止进程退出，返回可关闭句柄 */
export function startThoughtBudgetRecoveryTimer(store, intervalMs) {
  if (typeof store?.recoverStale !== "function" || !Number.isFinite(intervalMs) || intervalMs <= 0) {
    return { stop() {} };
  }
  const timer = setInterval(() => {
    try {
      const recovered = store.recoverStale();
      if (recovered > 0) {
        console.log(`[holo-backend] 想法预算悬挂预留恢复 ${recovered} 条`);
      }
    } catch (error) {
      console.error("[holo-backend] 想法预算悬挂预留恢复失败:", describeError(error));
    }
  }, intervalMs);
  timer.unref?.();
  return { stop() { clearInterval(timer); } };
}

/** 深度报告 C 方案灰度（2026-11-07 设计 §六）：开关开且设备在白名单（空=全部）时，
 * deep_analysis 改写为 deep_report 任务类型（新引擎在 executor 分支执行）；回滚=env 关闸。
 * 导出供单测锁定矩阵。 */
export function resolveRoutedTaskType(config, deviceId, taskType) {
  const gate = config.deepReportEngine;
  return gate?.enabled
    && taskType === "deep_analysis"
    && (!gate.deviceIds || gate.deviceIds.length === 0 || gate.deviceIds.includes(deviceId))
    ? "deep_report"
    : taskType;
}
