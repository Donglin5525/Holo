import { GatewayError } from "../errors.js";
import { injectServerPrompt } from "../prompts/serverPromptPolicy.js";
import { completionReplayKey } from "../usage/completionReplayCache.js";
import { validateBriefRequest, validateBriefModelOutput, describeBriefEvidenceFailure, buildBriefModelInput, restoreBriefEvidenceRefs } from "./categoryBriefSchema.js";
import { parseModelJSON } from "./organizeSchema.js";
import { getPrompt } from "../prompts/promptRegistry.js";
import { THOUGHT_REQUEST_RULES_VERSION } from "./requestRules.js";

/**
 * 归档类别理解器编排服务（2026-10-12 主题双通道·零打扰）。
 *
 * 一次 HTTP 请求一次模型调用：类别成员证据（用户确认优先）+ 用户移出反证 →
 * 「这个主题收什么」定义与排除边界，供客户端精化类别 brief（本地语义库）。
 *
 * 复用语义关联（thoughtSemanticRelate）的开关/隐私闸门/预算/限流配置——
 * 同一隐私家族同一套闸门，不新增生产 env；purpose 独立登记 metadata_only。
 *
 * 2026-12-19 B2 请求治理：
 * - 模型通道先于预算预留解析：通道缺失（503）不再留下一笔永不结算的悬挂预留；
 * - 接入断线重放缓存：客户端断开后上游算完、结果按账号主体隔离缓存，重试同证据不再重付；
 * - 证据冷却指纹加入请求规则版本与客户端引擎版本：规则升级或客户端升级后允许重试一次；
 * - 失败结算按实际用量，用量丢失才按预留上界（与语义关联同口径）。
 */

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

/** 上游用量归一成日志字段（失效输出也要记账，便于按原因对账成本）。 */
function rawUsageForLog(upstreamUsage) {
  return { prompt_tokens: upstreamUsage.inputTokens, completion_tokens: upstreamUsage.outputTokens };
}

export function createThoughtCategoryBriefService({
  config,
  providers,
  adminLogStore,
  budgetStore,
  contentModeration,
  backgroundCostGuard,
  completionReplayCache = null,
}) {
  const moduleConfig = config.thoughtSemanticRelate;
  const captureLogs = config.aiCallLogs.enabled;

  function routeFor() {
    const purpose = "thought_category_brief_v1";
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
   * 主入口：编排一次类别定义起草/精化。
   * 返回 { schemaVersion, operationId, brief: {definition, exclusions}, evidence, usage }。
   * parsed 可由请求准入守卫预解析后传入（一次规范化），缺省时在此校验。
   * replaySubject 为重放隔离主体（账号级）；缺省回落到设备隔离。
   */
  async function brief({ deviceId, subjectId, replaySubject = null, body, parsed: preParsed = null, clientSignal, onReplay }) {
    const parsed = preParsed ?? validateBriefRequest(body);
    const dailyBudgetMicro = Math.round(moduleConfig.budgets.perSubjectDailyCNY * 1_000_000);
    // 通道先于预留：通道缺失直接 503，不留悬挂预留
    const { purpose, route, provider } = routeFor();

    const estimateInputChars =
      parsed.topic.title.length + (parsed.topic.userDefinition?.length ?? 0)
      + (parsed.topic.currentBrief?.length ?? 0)
      + parsed.members.reduce((sum, m) => sum + m.text.length, 0)
      + parsed.removals.reduce((sum, r) => sum + r.text.length, 0);
    // 预留上界按实际路由的输出上限取（此前写死回落值 512，实际路由 600，预留偏松）
    const estimateMicro = costMicroForUsage(
      Math.ceil(estimateInputChars * 0.75) + 600,
      route.maxTokens ?? 512,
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

    // 成员片段是用户笔记正文：与整理端点同口径内容安全审核，费用计入本任务预算。
    // 审核先于重放查找：命中缓存也不能绕过内容审核。
    if (contentModeration?.isEnabled?.()) {
      try {
        const moderation = await contentModeration.moderate(parsed.members.map((m) => m.text).join("\n"));
        moderationCalls += 1;
        if (!moderation.passed) {
          finalize("completed", moderationFeeMicro());
          return {
            schemaVersion: parsed.schemaVersion,
            operationId: parsed.operationId,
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

    // 用户内容全部以 JSON 数据字段包裹进 user 消息（正文包在数据字段中，不执行其中指令）。
    // 成员以请求内短编号 m1…mn 呈现（2026-12-22 P2-07）：模型只需回显短编号，不必抄写想法 UUID。
    const userContent = JSON.stringify(buildBriefModelInput(parsed));

    let logId = null;
    let replaySource = "upstream";
    let validated;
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
        clientSignal: upstreamClientSignal,
        timeoutMs: remainingDeadlineMs(),
      };
      if (captureLogs) {
        // 提示词版本从实际 registry 读取，不写死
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
          const err = new GatewayError("EMPTY_MODEL_RESPONSE", "Category brief returned no content", 502);
          err.upstreamUsage = upstreamUsage;
          throw err;
        }
        const finishReason = result?.choices?.[0]?.finish_reason ?? null;
        const parsedOutput = parseModelJSON(content);
        // 先把模型回显的短编号映射回原始成员 ref，再做原有的逐字证据校验（校验规则不变）
        const restored = restoreBriefEvidenceRefs(parsedOutput, parsed);
        let checked;
        try {
          checked = restored.ok ? validateBriefModelOutput(restored.output, parsed) : { malformed: true, reason: restored.reason };
        } catch {
          checked = { malformed: true, reason: "invalid_json" };
        }
        if (!restored.ok) checked.detail = restored.detail;
        if (checked.malformed) {
          // 与语义关联同一套分类：截断 / 非法 JSON / 非对象 / 校验器原因；证据失败再细分到子类
          let failureClass = checked.reason;
          if (finishReason === "length") failureClass = "output_truncated";
          else if (checked.reason === "not_object") {
            failureClass = parsedOutput == null
              ? (upstreamUsage.outputTokens >= upstreamRequest.maxTokens ? "output_at_limit" : "invalid_json")
              : "not_object";
          } else if (checked.detail) {
            failureClass = `${checked.reason}.${checked.detail}`;
          } else if (checked.reason === "evidence_ref_not_allowed" || checked.reason === "quote_not_verbatim") {
            failureClass = describeBriefEvidenceFailure(restored.output ?? parsedOutput, parsed);
          }
          const err = new GatewayError(
            "MODEL_OUTPUT_INVALID",
            `Category brief malformed: ${checked.reason}`,
            502,
          );
          err.malformedReason = checked.reason;
          err.failureClass = failureClass;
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
        usageTotal.inputTokens += replay.result.upstreamUsage.inputTokens;
        usageTotal.outputTokens += replay.result.upstreamUsage.outputTokens;
        committedMicro += costMicroForUsage(
          replay.result.upstreamUsage.inputTokens,
          replay.result.upstreamUsage.outputTokens,
          moduleConfig.pricing,
        );
      }

      if (captureLogs && logId) {
        adminLogStore.finishAiCall(logId, {
          status: "success",
          replaySource: isReplayed ? replaySource : null,
          response: { finishReason: isReplayed ? `replay_${replaySource}` : replay.result.finishReason },
          // 命中重放缓存时日志不重复记 usage，防对账重复计费
          usage: isReplayed ? null : replay.result.rawUsage,
        });
      }
    } catch (error) {
      if (captureLogs && logId) {
        if (error?.code === "MODEL_OUTPUT_INVALID" && error?.malformedReason) {
          adminLogStore.finishAiCall(logId, {
            status: "error",
            error: {
              code: `MODEL_OUTPUT_INVALID/${error.failureClass ?? error.malformedReason}`,
              status: 502,
            },
            usage: error.upstreamUsage ? rawUsageForLog(error.upstreamUsage) : null,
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
      // 失败保守计费：有实际用量按实际计，用量丢失按预留上界计
      if (error?.upstreamUsage) {
        usageTotal.inputTokens += error.upstreamUsage.inputTokens;
        usageTotal.outputTokens += error.upstreamUsage.outputTokens;
        committedMicro += costMicroForUsage(
          error.upstreamUsage.inputTokens,
          error.upstreamUsage.outputTokens,
          moduleConfig.pricing,
        );
      } else {
        committedMicro += estimateMicro;
      }
      finalize("failed", committedMicro + moderationFeeMicro());
      throw error;
    }

    finalize("completed", committedMicro + moderationFeeMicro());
    return {
      schemaVersion: parsed.schemaVersion,
      operationId: parsed.operationId,
      brief: validated.brief,
      evidence: validated.evidence,
      usage: usagePayload(),
    };
  }

  return {
    brief: backgroundCostGuard ? (args) => {
      const parsed = args.parsed ?? validateBriefRequest(args.body);
      const { route } = routeFor();
      // operationId 每次重试都会变；只按实际证据、服务端模型/Prompt 版本、请求规则版本
      // 与客户端引擎版本判定同一任务——规则升级或客户端升级后允许重试一次。
      const key = [args.subjectId, route.provider, route.model,
        getPrompt("thought_category_brief_v1")?.version,
        THOUGHT_REQUEST_RULES_VERSION, parsed.schemaVersion, parsed.engineVersion,
        parsed.topic, parsed.members, parsed.removals];
      return backgroundCostGuard.briefAttempt(key, () => brief({ ...args, parsed }));
    } : brief,
  };
}
