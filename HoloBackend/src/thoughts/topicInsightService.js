import { GatewayError } from "../errors.js";
import { injectServerPrompt } from "../prompts/serverPromptPolicy.js";
import { completionReplayKey } from "../usage/completionReplayCache.js";
import {
  validateTopicNameRequest,
  validateTopicNameOutput,
  validateTopicSummaryRequest,
  validateTopicSummaryOutput,
} from "./topicInsightSchema.js";
import { parseModelJSON } from "./organizeSchema.js";
import { THOUGHT_REQUEST_RULES_VERSION } from "./requestRules.js";

/**
 * 想法主题洞察 V3 编排服务（主方案 §4.4 新主题命名 / §4.5 主题摘要）。
 *
 * 两个端点共用同一模块配置与预算池（都是 Phase 5 低频事件）：
 * - topic-name：候选簇 ≤8 条代表想法 → 一个主题名（用户可改名，titleSource=user 后 AI 永不改名）；
 * - topic-summary：主题 ≤12 条代表想法 → 一段摘要 + ≤4 个可溯源的反复观点。
 *
 * 隐私与日志：purpose thought_topic_name_v1 / thought_topic_summary_v1 在
 * adminLogStore 的 metadata_only 强制集内，日志只保留元数据；请求/响应正文
 * 不入任何持久化。预算挂靠 thoughtOrganizeBudgetStore（operationId 幂等），
 * 上限独立（不占对话与整理额度，方案 §21）。
 *
 * 2026-12-19 B2 请求治理：模型通道先于预算预留解析（通道缺失不再留悬挂预留）；
 * 一次任务只结算一次；空请求体按 400 拒绝而不是 500。
 */

function combineSignals(signals) {
  const controller = new AbortController();
  for (const signal of signals) {
    if (!signal) continue;
    if (signal.aborted) {
      controller.abort();
      break;
    }
    signal.addEventListener("abort", () => controller.abort(), { once: true });
  }
  return controller.signal;
}

function normalizeUpstreamUsage(usage) {
  const input = Number(usage?.prompt_tokens);
  const output = Number(usage?.completion_tokens);
  return {
    inputTokens: Number.isFinite(input) ? input : 0,
    outputTokens: Number.isFinite(output) ? output : 0,
  };
}

function costMicroForUsage(inputTokens, outputTokens, pricing) {
  return Math.round(
    inputTokens * pricing.inputPerMillionCNY + outputTokens * pricing.outputPerMillionCNY,
  );
}

export function createThoughtTopicInsightService({
  config,
  providers,
  adminLogStore,
  budgetStore,
  contentModeration,
  completionReplayCache = null,
}) {
  const moduleConfig = config.thoughtTopicInsight;

  function routeFor(purpose) {
    const route = config.routes[purpose];
    if (!route) {
      throw new GatewayError("MODEL_UNAVAILABLE", `Route missing for ${purpose}`, 503);
    }
    const provider = providers.get(route.provider);
    if (!provider || typeof provider.complete !== "function") {
      throw new GatewayError("MODEL_UNAVAILABLE", `Provider unavailable: ${route.provider}`, 503);
    }
    return { purpose, route, provider };
  }

  /**
   * 共用编排：校验 → 通道 → 预算 → 审核 → 单次模型调用 → 契约校验。
   * kind = "name" | "summary"，各字段差异用 spec 描述。
   * parsed 可由请求准入守卫预解析后传入（一次规范化），缺省时在此校验。
   * replaySubject 为重放隔离主体（账号级）；缺省回落到设备隔离。
   */
  async function run({ kind, purpose, deviceId, subjectId, replaySubject = null, body, parsed: preParsed = null, clientSignal, onReplay, parseRequest, validateOutput, userPayload, estimateOutputTokens }) {
    const parsed = preParsed ?? parseRequest(body);
    const dailyBudgetMicro = Math.round(moduleConfig.budgets.perSubjectDailyCNY * 1_000_000);
    // 通道先于预留解析：路由或供应商缺失直接 503，不留下一笔永不结算的悬挂预留
    const { route, provider } = routeFor(purpose);

    const inputChars = kind === "name"
      ? parsed.representatives.reduce((sum, r) => sum + r.text.length, 0)
      : parsed.topic.title.length + parsed.representatives.reduce((sum, r) => sum + r.text.length, 0);
    const estimateMicro = costMicroForUsage(
      Math.ceil(inputChars * 0.75) + 400,
      estimateOutputTokens(parsed),
      moduleConfig.pricing,
    );

    const beginResult = budgetStore.beginOperation({
      subjectId,
      operationId: parsed.operationId,
      estimateMicro,
      dailyBudgetMicro,
    });
    if (!beginResult.allowed) {
      if (beginResult.reason === "in_progress") {
        throw new GatewayError("OPERATION_IN_PROGRESS", "This operation is already running", 409);
      }
      throw new GatewayError("BUDGET_EXCEEDED", "Daily topic insight budget exceeded", 429, {
        resetAt: beginResult.resetAt,
        dailyBudgetCNY: moduleConfig.budgets.perSubjectDailyCNY,
        scope: "subject_day",
      });
    }

    const deadlineController = new AbortController();
    const deadlineTimer = setTimeout(() => deadlineController.abort(), moduleConfig.deadlineMs);
    const clearDeadline = () => clearTimeout(deadlineTimer);
    const signal = completionReplayCache
      ? deadlineController.signal
      : combineSignals([clientSignal, deadlineController.signal]);

    let settled = false;
    const finalize = (status, actualMicro) => {
      // 一次任务只结算一次：任何路径重复调用都直接返回
      if (settled) return;
      settled = true;
      budgetStore.settleOperation({
        operationId: parsed.operationId,
        estimateMicro,
        actualMicro: actualMicro ?? estimateMicro,
        status,
      });
    };

    const usageTotal = { inputTokens: 0, outputTokens: 0 };
    let committedMicro = 0;
    let moderationCalls = 0;
    const moderationFeeMicro = () =>
      moderationCalls * Math.round(moduleConfig.budgets.moderationPerCallCNY * 1_000_000);

    // 用户正文做与整理端点同口径的内容安全审核；费用计入本任务预算
    if (contentModeration?.isEnabled?.()) {
      const moderationInput = kind === "name"
        ? parsed.representatives.map((r) => r.text).join("\n")
        : `${parsed.topic.title}\n${parsed.representatives.map((r) => r.text).join("\n")}`;
      try {
        const moderation = await contentModeration.moderate(moderationInput);
        moderationCalls += 1;
        if (!moderation.passed) {
          finalize("completed", moderationFeeMicro());
          clearDeadline();
          return {
            schemaVersion: parsed.schemaVersion,
            operationId: parsed.operationId,
            outcome: "deferred",
            reasonCode: "moderation_blocked",
            ...(kind === "name" ? {} : { summary: null, viewpoints: [] }),
            usage: usagePayload(),
          };
        }
      } catch (error) {
        finalize("failed", moderationFeeMicro());
        clearDeadline();
        throw error;
      }
    }

    function usagePayload() {
      return {
        inputTokens: usageTotal.inputTokens,
        outputTokens: usageTotal.outputTokens,
        estimatedCostCNY: Number(((committedMicro + moderationFeeMicro()) / 1_000_000).toFixed(6)),
        dailyBudgetCNY: moduleConfig.budgets.perSubjectDailyCNY,
      };
    }

    // 用户内容全部以 JSON 数据字段包裹进 user 消息（§5.4：正文包在数据字段中，不执行其中指令）
    const userContent = JSON.stringify(userPayload(parsed));

    let logId = null;
    let replaySource = "upstream";
    let validated;
    let usage = { inputTokens: 0, outputTokens: 0 };
    try {
      const serverPrompt = injectServerPrompt(purpose, [{ role: "user", content: userContent }]);
      const upstreamRequest = {
        purpose,
        messages: serverPrompt.messages,
        stream: false,
        model: route.model,
        temperature: route.temperature,
        maxTokens: route.maxTokens,
        responseFormat: { type: "json_object" },
        reasoningEffort: route.reasoningEffort,
        clientSignal: signal,
      };
      if (config.aiCallLogs.enabled) {
        logId = adminLogStore.startAiCall({
          deviceId,
          purpose,
          provider: route.provider,
          model: route.model,
          promptType: purpose,
          promptVersion: serverPrompt.promptVersion,
          stream: false,
          request: { contentLength: userContent.length, responseFormat: "json_object" },
        });
      }

      const executeUpstream = async () => {
        const result = await provider.complete(upstreamRequest);
        const content = result?.choices?.[0]?.message?.content;
        const upstreamUsage = normalizeUpstreamUsage(result?.usage);
        if (typeof content !== "string" || content.trim().length === 0) {
          throw new GatewayError("EMPTY_MODEL_RESPONSE", "Topic insight returned no content", 502);
        }
        const checked = validateOutput(parseModelJSON(content), parsed);
        if (checked.malformed) {
          const err = new GatewayError(
            "MODEL_OUTPUT_INVALID",
            `Topic insight output malformed: ${checked.reason}`,
            502,
          );
          err.malformedReason = checked.reason;
          err.upstreamUsage = upstreamUsage;
          throw err;
        }
        return {
          validated: checked,
          rawUsage: result?.usage ?? null,
          upstreamUsage,
          finishReason: result?.choices?.[0]?.finish_reason ?? null,
        };
      };

      const replay = completionReplayCache
        ? await completionReplayCache.run(
            completionReplayKey({
              deviceId, subject: replaySubject, request: upstreamRequest,
              // 校验规则版本进键：规则升级后旧缓存结果不与新规则下的结果互相命中
              namespace: THOUGHT_REQUEST_RULES_VERSION,
            }),
            executeUpstream,
            { deviceId },
          )
        : { result: await executeUpstream(), source: "upstream" };

      replaySource = replay.source;
      validated = replay.result.validated;
      const isReplayed = replaySource !== "upstream";
      if (isReplayed) {
        onReplay?.(replaySource);
      } else {
        usage = replay.result.upstreamUsage;
      }

      if (config.aiCallLogs.enabled && logId) {
        adminLogStore.finishAiCall(logId, {
          status: "success",
          replaySource: isReplayed ? replaySource : null,
          response: {
            finishReason: isReplayed ? `replay_${replaySource}` : replay.result.finishReason,
          },
          // 命中重放缓存时日志不重复记 usage，防对账重复计费
          usage: isReplayed ? null : replay.result.rawUsage,
        });
      }
    } catch (error) {
      if (config.aiCallLogs.enabled && logId) {
        if (error?.code === "MODEL_OUTPUT_INVALID" && error?.malformedReason) {
          adminLogStore.finishAiCall(logId, {
            status: "error",
            error: { code: `MODEL_OUTPUT_INVALID/${error.malformedReason}`, status: 502 },
            usage: error.upstreamUsage
              ? {
                  prompt_tokens: error.upstreamUsage.inputTokens,
                  completion_tokens: error.upstreamUsage.outputTokens,
                }
              : null,
          });
        } else {
          adminLogStore.finishAiCall(logId, {
            status: "error",
            error: error instanceof GatewayError
              ? { code: error.code, status: error.status }
              : { code: "UPSTREAM_ERROR" },
          });
        }
      }
      if (error?.upstreamUsage) {
        usageTotal.inputTokens += error.upstreamUsage.inputTokens;
        usageTotal.outputTokens += error.upstreamUsage.outputTokens;
        committedMicro += costMicroForUsage(
          error.upstreamUsage.inputTokens,
          error.upstreamUsage.outputTokens,
          moduleConfig.pricing,
        );
      } else {
        committedMicro += estimateMicro; // usage 丢失按预留上界计
      }
      finalize("failed", committedMicro + moderationFeeMicro());
      clearDeadline();
      throw error;
    }

    clearDeadline();
    if (replaySource === "upstream") {
      usageTotal.inputTokens += usage.inputTokens;
      usageTotal.outputTokens += usage.outputTokens;
      committedMicro += costMicroForUsage(usage.inputTokens, usage.outputTokens, moduleConfig.pricing);
    }

    finalize("completed", committedMicro + moderationFeeMicro());
    if (kind === "name") {
      return {
        schemaVersion: parsed.schemaVersion,
        operationId: parsed.operationId,
        name: validated.name,
        ...(parsed.schemaVersion === 2 ? { outcome: validated.outcome, definition: validated.definition, members: validated.members } : {}),
        usage: usagePayload(),
      };
    }
    return {
      schemaVersion: parsed.schemaVersion,
      operationId: parsed.operationId,
      summary: validated.summary,
      viewpoints: validated.viewpoints,
      usage: usagePayload(),
    };
  }

  async function nameTopic({ deviceId, subjectId, replaySubject, body, parsed = null, clientSignal, onReplay }) {
    return run({
      kind: "name",
      purpose: "thought_topic_name_v1",
      deviceId,
      subjectId,
      replaySubject,
      body,
      parsed,
      clientSignal,
      onReplay,
      parseRequest: validateTopicNameRequest,
      validateOutput: validateTopicNameOutput,
      userPayload: (parsed) => ({ schemaVersion: parsed.schemaVersion, representatives: parsed.representatives }),
      // 输出预留按协议版本取；只依赖已通过校验的 parsed（body 为空时不再抛 TypeError）
      estimateOutputTokens: (parsed) => (parsed.schemaVersion === 2 ? 1200 : 200),
    });
  }

  async function summarizeTopic({ deviceId, subjectId, replaySubject, body, parsed = null, clientSignal, onReplay }) {
    return run({
      kind: "summary",
      purpose: "thought_topic_summary_v1",
      deviceId,
      subjectId,
      replaySubject,
      body,
      parsed,
      clientSignal,
      onReplay,
      parseRequest: validateTopicSummaryRequest,
      validateOutput: validateTopicSummaryOutput,
      userPayload: (parsed) => ({
        topic: parsed.topic,
        representatives: parsed.representatives,
      }),
      estimateOutputTokens: () => 800,
    });
  }

  return { nameTopic, summarizeTopic };
}
