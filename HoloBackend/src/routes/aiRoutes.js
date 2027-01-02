import { createErrorResponse, GatewayError } from "../errors.js";
import { validateAgentLoopContent } from "../agentResponseValidator.js";
import { insightAllowedNumbers, insightHasHealth, validatedInsight } from "../agent/insightDelivery.js";
import { messageContentLength } from "../admin/aiCallLogProjection.js";
import { injectServerPrompt } from "../prompts/serverPromptPolicy.js";
import { buildDeterministicIntentCompletion } from "../intentResponseStabilizer.js";
import { completionReplayKey, REPLAYABLE_COMPLETION_PURPOSES } from "../usage/completionReplayCache.js";
import { DISCOVERY_PURPOSES } from "../discovery/discoveryController.js";

export function registerAiRoutes(app, deps) {
  const {
    config,
    providers,
    entitlementResolver,
    usageStore,
    quotaActionLedgerStore,
    adminLogStore,
    captureAiCallLogs,
    contentModeration,
    insightDeliveryStore,
    stepIdempotencyStore,
    completionReplayCache,
    TOOL_CALLING_PURPOSES,
    INTERNAL_STREAM_COMPLETION_PURPOSES,
    MODERATION_REFUSAL_MESSAGE,
    sharingGeneration,
    readJson,
    validateChatRequest,
    rejectClientRouting,
    getDeviceId,
    getSessionId,
    quotaTypeForPurpose,
    resolveQuotaActionId,
    resolveChatRequestLimits,
    resolveQuotaMode,
    quotaExceededError,
    commitQuota,
    releaseQuota,
    serializeError,
    resolveAgentStepIdentity,
    extractLastUserText,
    extractMessageText,
    streamModerationBlocked,
    moderationRefusalCompletion,
    handleInsightV2Completion,
    streamChat,
    acquireAgentStep,
    logAgentStepEvent,
    completeInsightWithRetry,
    recordAgentStepFailure,
  } = deps;

  app.post("/v1/ai/chat/completions", async (context) => {
    let quotaReservation = null;
    try {
      const request = await readJson(context);
      validateChatRequest(request, { profileBriefMaxBytes: config.limits?.profileBriefMaxBytes });
      rejectClientRouting(request);

      const purpose = request.purpose ?? "chat";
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
          periodKey: reservation.periodKey,
          ownerToken: reservation.ownerToken ?? null,
        };
        context.header("X-Holo-Quota-Type", quotaType);
      }

      const isToolCallingPurpose = TOOL_CALLING_PURPOSES.has(purpose);
      const serverPrompt = injectServerPrompt(purpose, request.messages, {
        language: context.req.header("x-holo-language"),
        intentQuantityVersion: context.req.header("x-holo-intent-quantity"),
        profileBrief: request.profileBrief,
        profileChannelEnabled: config.profileChannel?.enabled,
        profileBriefMaxBytes: config.limits?.profileBriefMaxBytes,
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
        clientSignal: isAgentLoop || REPLAYABLE_COMPLETION_PURPOSES.has(purpose)
          ? undefined
          : context.req.raw.signal,
      };
      const stepIdentity = resolveAgentStepIdentity(isAgentLoop, request);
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
            response: replay && replay.source !== "upstream"
              ? { status: `replay_${replay.source}` }
              : result,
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
}
