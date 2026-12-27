import { GatewayError } from "../errors.js";
import { getPrompt } from "../prompts/promptRegistry.js";
import { injectServerPrompt } from "../prompts/serverPromptPolicy.js";
import { completionReplayKey } from "../usage/completionReplayCache.js";
import { validateRelateRequest, validateRelateModelOutput } from "./semanticRelateSchema.js";
import { parseModelJSON } from "./organizeSchema.js";
import { THOUGHT_REQUEST_RULES_VERSION } from "./requestRules.js";
import { resolveRelateMaxTokens } from "./semanticRelateOutputBudget.js";

/**
 * 模型输出不合格的原因细分（2026-12-21 执行包 A · 3.1）。
 * 此前所有解析失败都折叠成 not_object，86 次「恰好 1400 token」的线上失败无法判断是截断还是结构错。
 * 分类口径（互斥，按序判定）：
 *   output_truncated   模型明确报告 finish_reason=length（输出被上限截断）
 *   output_at_limit    结束原因未知，但输出 token 数触顶（极可能截断）
 *   invalid_json       未触顶，且不是合法 JSON（排除截断后的结构错）
 *   not_object         合法 JSON 但不是对象（数组/标量）
 *   其余                校验器的受控原因（decisions_missing / candidate_ref_not_allowed / quote_not_verbatim …）
 */
export function classifyRelateFailure(validated, { finishReason, outputTokens, maxTokens, parsedOutput }) {
  if (!validated?.malformed) return null;
  if (finishReason === "length") return "output_truncated";
  if (validated.reason !== "not_object") return validated.reason;
  if (parsedOutput !== null && parsedOutput !== undefined) return "not_object";
  if (Number.isFinite(outputTokens) && Number.isFinite(maxTokens) && maxTokens > 0 && outputTokens >= maxTokens) {
    return "output_at_limit";
  }
  return "invalid_json";
}

/**
 * 想法语义关联 V3 编排服务（主方案 §9.2 步骤 7 / §16.2）。
 *
 * 一次 HTTP 请求内完成单次模型调用：目标想法 + ≤3 个候选 Topic 的最小上下文，
 * 让模型给出离散关系判断与逐字证据；客户端据独立信号决策（§10.1 不信任自报置信度）。
 *
 * 隐私与日志：purpose thought_semantic_relate_v1 在 adminLogStore 的
 * metadata_only 强制集内，日志只保留元数据；请求/响应正文不入任何持久化。
 * 预算挂靠 thoughtOrganizeBudgetStore 记账（operationId 维度幂等），
 * 上限用本模块独立配置（不占对话与整理额度，方案 §21）。
 *
 * 2026-12-19 B2 请求治理：模型通道先于预算预留解析（通道缺失不再留悬挂预留）；
 * 一次任务只结算一次；重放主体由调用方显式传入（账号级隔离，缺省回落设备隔离）。
 */

export const THOUGHT_SEMANTIC_RELATE_POLICY_VERSION = "thought_semantic_v3.0";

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

export function createThoughtSemanticRelateService({
  config,
  providers,
  adminLogStore,
  budgetStore,
  contentModeration,
  backgroundCostGuard = null,
  completionReplayCache = null,
}) {
  const moduleConfig = config.thoughtSemanticRelate;
  const captureLogs = config.aiCallLogs.enabled;

  function routeFor(schemaVersion) {
    // 路由/预算/隐私挂靠始终用 v1 purpose（metadata_only 强制集、独立预算不变）；
    // schema 3（2026-10-12 主题双通道）只换 Prompt 模板：类别候选走双规则判定。
    // schema 4（2026-11-16 类别规则层）换用 v3 模板：用户定义优先 + excludes_category。
    const purpose = "thought_semantic_relate_v1";
    const promptPurpose = {
      1: "thought_semantic_relate_v1",
      2: "thought_semantic_relate_v1",
      3: "thought_semantic_relate_v2",
      4: "thought_semantic_relate_v3",
    }[schemaVersion] ?? "thought_semantic_relate_v1";
    const route = config.routes[purpose];
    if (!route) {
      throw new GatewayError("MODEL_UNAVAILABLE", `Route missing for ${purpose}`, 503);
    }
    const provider = providers.get(route.provider);
    if (!provider || typeof provider.complete !== "function") {
      throw new GatewayError("MODEL_UNAVAILABLE", `Provider unavailable: ${route.provider}`, 503);
    }
    return { purpose, promptPurpose, route, provider };
  }

  /**
   * 主入口：编排一次语义关联判断。
   * 返回 { schemaVersion, operationId, textRevision, decisions, usage }；
   * 模型输出无法通过契约校验时抛 502（不二次调用模型修补）。
   * parsed 可由请求准入守卫预解析后传入（一次规范化），缺省时在此校验。
   * replaySubject 为重放隔离主体（账号级）；缺省回落到设备隔离。
   */
  async function relate(args) {
    const { body } = args;
    // 类别规则层灰度闸（2026-11-16 方案 §4 A2/W1）：env 默认关闭。放在契约校验之前，
    // 关闭态下任何 schema 4 请求（无论字段是否合法）都拿到同一个稳定错误码；
    // schema 1/2/3 不读此开关，行为完全不变。
    if (body?.schemaVersion === 4 && !config.thoughtScopeRules?.enabled) {
      throw new GatewayError("THOUGHT_SCOPE_RULES_DISABLED", "Thought scope rules are disabled", 503);
    }
    const parsed = args.parsed ?? validateRelateRequest(body);
    const channel = routeFor(parsed.schemaVersion);
    const execute = () => runRelate(args, parsed, channel);
    if (!backgroundCostGuard) return execute();

    // 以实际送审的目标、候选和版本为准，重建 operationId 或 textRevision 不重复付费。
    const { route, promptPurpose } = channel;
    const key = [args.subjectId, route.provider, route.model, promptPurpose, getPrompt(promptPurpose)?.version,
      THOUGHT_REQUEST_RULES_VERSION, parsed.schemaVersion, parsed.engineVersion, parsed.target, parsed.candidates];
    return backgroundCostGuard.relateAttempt(key, execute);
  }

  async function runRelate({ deviceId, subjectId, replaySubject = null, clientSignal, onReplay }, parsed, channel) {
    const dailyBudgetMicro = Math.round(moduleConfig.budgets.perSubjectDailyCNY * 1_000_000);
    // 通道先于预留解析：路由或供应商缺失直接 503，不留下一笔永不结算的悬挂预留
    const { purpose, promptPurpose, route, provider } = channel;

    const estimateInputChars =
      parsed.target.text.length
      + parsed.candidates.reduce((sum, c) => sum + c.title.length + (c.summary?.length ?? 0)
        + (c.definition?.length ?? 0)
        + c.representatives.reduce((s, r) => s + r.text.length, 0), 0);
    // 输出上限按候选数有界解析（schema 1 零变化；schema ≥2 在路由上限与硬顶之间按候选数放宽）
    const outputBudget = resolveRelateMaxTokens({
      routeMaxTokens: route.maxTokens,
      candidateCount: parsed.candidates.length,
      schemaVersion: parsed.schemaVersion,
      budget: moduleConfig.outputBudget,
    });
    const maxTokens = outputBudget.maxTokens;
    // 预留上界按本次实际使用的输出上限取（2026-10-30 审计 D5：此前写死回落值 512，实际路由 1400，偏松）
    const estimateMicro = costMicroForUsage(
      Math.ceil(estimateInputChars * 0.75) + 600,
      maxTokens,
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
      throw new GatewayError("BUDGET_EXCEEDED", "Daily semantic relate budget exceeded", 429, {
        resetAt: beginResult.resetAt,
        dailyBudgetCNY: moduleConfig.budgets.perSubjectDailyCNY,
        scope: "subject_day",
      });
    }

    // 客户端断开与服务端业务截止分开表达（2026-12-21 执行包 E · 5.2）：此前把两者合成一个信号
    // 传给供应商，截止一到就被适配器归类为「客户端断开」（CLIENT_ABORTED / 499），线上分不清
    // 「用户退出了页面」还是「服务端自己到点停了」。现在 clientSignal 只放真正的客户端断开；
    // 截止走适配器自己的 timeoutMs（到点归 UPSTREAM_TIMEOUT / 504）。
    // 接入断线重放缓存时，上游不因客户端切后台而中断，算完后存入重放缓存（客户端重试同内容直接命中）。
    const upstreamClientSignal = completionReplayCache ? undefined : (clientSignal ?? undefined);
    const startedAtMs = Date.now();
    const remainingDeadlineMs = () => Math.max(moduleConfig.deadlineMs - (Date.now() - startedAtMs), 1);

    const budgetHandle = beginResult.handle;
    let settled = false;
    const finalize = (status, actualMicro) => {
      // 一次任务只结算一次：任何路径重复调用都直接返回
      if (settled) return;
      settled = true;
      // 带上本次尝试的句柄：迟到的旧尝试、重复结算、主体不符都在存储层被拒且不动账
      budgetStore.settleOperation({
        handle: budgetHandle,
        status,
        actualMicro: actualMicro ?? undefined,
      });
    };

    const usageTotal = { inputTokens: 0, outputTokens: 0 };
    let committedMicro = 0;
    let moderationCalls = 0;
    const moderationFeeMicro = () =>
      moderationCalls * Math.round(moduleConfig.budgets.moderationPerCallCNY * 1_000_000);

    // 用户正文做与整理端点同口径的内容安全审核；费用计入本任务预算
    if (contentModeration?.isEnabled?.()) {
      try {
        const moderation = await contentModeration.moderate(parsed.target.text);
        moderationCalls += 1;
        if (!moderation.passed) {
          finalize("completed", moderationFeeMicro());
          return {
            schemaVersion: parsed.schemaVersion,
            operationId: parsed.operationId,
            textRevision: parsed.textRevision,
            decisions: [],
            outcome: "deferred",
            reasonCode: "moderation_blocked",
            usage: usagePayload(),
          };
        }
      } catch (error) {
        finalize("failed", moderationFeeMicro());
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
    const userContent = JSON.stringify({
      schemaVersion: parsed.schemaVersion,
      target: { ref: parsed.target.ref, text: parsed.target.text },
      candidates: parsed.candidates,
    });

    let logId = null;
    let replaySource = "upstream";
    let decisions;
    let usage = { inputTokens: 0, outputTokens: 0 };
    try {
      const serverPrompt = injectServerPrompt(promptPurpose, [{ role: "user", content: userContent }]);
      const upstreamRequest = {
        purpose,
        messages: serverPrompt.messages,
        stream: false,
        model: route.model,
        temperature: route.temperature,
        maxTokens,
        responseFormat: { type: "json_object" },
        reasoningEffort: route.reasoningEffort,
        clientSignal: upstreamClientSignal,
        timeoutMs: remainingDeadlineMs(),
      };
      // Prompt 版本从实际 registry 读取（2026-11-16 方案 §4 A2：日志不得写死一个误导版本）
      if (captureLogs) {
        logId = adminLogStore.startAiCall({
          deviceId,
          purpose,
          provider: route.provider,
          model: route.model,
          promptType: promptPurpose,
          promptVersion: serverPrompt.promptVersion,
          stream: false,
          // 只记元数据：输入长度、本次输出上限、候选数与分桶、协议版本（无任何用户内容）
          request: {
            contentLength: userContent.length,
            responseFormat: "json_object",
            maxTokens,
            candidateCount: parsed.candidates.length,
            schemaVersion: parsed.schemaVersion,
          },
        });
      }

      const executeUpstream = async () => {
        const result = await provider.complete(upstreamRequest);
        const choice = result?.choices?.[0];
        const content = choice?.message?.content;
        // 结束原因在消费响应体之前取出：校验失败时它决定「截断」还是「结构错」
        const finishReason = choice?.finish_reason ?? null;
        const upstreamUsage = normalizeUpstreamUsage(result?.usage);
        if (typeof content !== "string" || content.trim().length === 0) {
          const empty = new GatewayError("EMPTY_MODEL_RESPONSE", "Relate returned no content", 502);
          empty.upstreamUsage = upstreamUsage;
          throw empty;
        }
        const parsedOutput = parseModelJSON(content);
        const validated = validateRelateModelOutput(parsedOutput, parsed);
        if (validated.malformed) {
          const failureClass = classifyRelateFailure(validated, {
            finishReason, outputTokens: upstreamUsage.outputTokens, maxTokens, parsedOutput,
          });
          const err = new GatewayError(
            "MODEL_OUTPUT_INVALID",
            `Relate output malformed: ${validated.reason}`,
            502,
          );
          err.malformedReason = validated.reason;
          err.failureClass = failureClass;
          err.upstreamUsage = upstreamUsage;
          throw err;
        }
        return {
          decisions: validated.decisions,
          downgrades: validated.downgrades ?? { quoteNotVerbatim: 0, missingDecisions: 0 },
          rawUsage: result?.usage ?? null,
          upstreamUsage,
          finishReason,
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
      decisions = replay.result.decisions;
      const isReplayed = replaySource !== "upstream";
      if (isReplayed) {
        onReplay?.(replaySource);
      } else {
        usage = replay.result.upstreamUsage;
      }

      if (captureLogs && logId) {
        const downgrades = replay.result.downgrades;
        adminLogStore.finishAiCall(logId, {
          status: "success",
          replaySource: isReplayed ? replaySource : null,
          response: {
            finishReason: isReplayed ? `replay_${replaySource}` : replay.result.finishReason,
            ...(downgrades?.quoteNotVerbatim > 0 ? { quoteDowngrades: downgrades.quoteNotVerbatim } : {}),
            ...(downgrades?.missingDecisions > 0 ? { missingDecisionDowngrades: downgrades.missingDecisions } : {}),
          },
          // 命中重放缓存时日志不重复记 usage，防对账重复计费
          usage: isReplayed ? null : replay.result.rawUsage,
        });
      }
    } catch (error) {
      if (captureLogs && logId) {
        if (error?.code === "MODEL_OUTPUT_INVALID" && error?.malformedReason) {
          adminLogStore.finishAiCall(logId, {
            status: "error",
            // 受控分类进错误码：截断 / 触顶 / 非法 JSON / 非对象 / 校验器原因（均无用户内容）
            error: {
              code: `MODEL_OUTPUT_INVALID/${error.failureClass ?? error.malformedReason}`,
              status: 502,
            },
            usage: error.upstreamUsage
              ? {
                  prompt_tokens: error.upstreamUsage.inputTokens,
                  completion_tokens: error.upstreamUsage.outputTokens,
                }
              : null,
          });
        } else {
          // 空输出：同样带上已发生的用量（此前失败分支丢失实际用量）
          adminLogStore.finishAiCall(logId, {
            status: "error",
            error: error instanceof GatewayError
              ? { code: error.code, status: error.status, ...(error.failureClass ? { failureClass: error.failureClass } : {}) }
              : { code: "UPSTREAM_ERROR" },
            usage: error?.upstreamUsage
              ? { prompt_tokens: error.upstreamUsage.inputTokens, completion_tokens: error.upstreamUsage.outputTokens }
              : null,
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
      throw error;
    }

    if (replaySource === "upstream") {
      usageTotal.inputTokens += usage.inputTokens;
      usageTotal.outputTokens += usage.outputTokens;
      committedMicro += costMicroForUsage(usage.inputTokens, usage.outputTokens, moduleConfig.pricing);
    }

    finalize("completed", committedMicro + moderationFeeMicro());
    return {
      schemaVersion: parsed.schemaVersion,
      operationId: parsed.operationId,
      textRevision: parsed.textRevision,
      decisions,
      usage: usagePayload(),
    };
  }

  return { relate };
}
