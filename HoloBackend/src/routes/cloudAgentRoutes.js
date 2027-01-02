import { randomUUID } from "node:crypto";
import { createErrorResponse, describeError, GatewayError } from "../errors.js";
import { classifyDomainScope } from "../agent/deepReport/domainRouter.js";
import { normalizeGoalScope, MAX_GOAL_REVIEW_BYTES } from "../agent/goalScopeContract.js";

export function registerCloudAgentRoutes(app, deps) {
  const {
    config,
    providers,
    usageStore,
    adminLogStore,
    captureAiCallLogs,
    businessEvents,
    cloudAnalysisTaskStore,
    cloudAnalysisExecutor,
    deviceTokenStore,
    agentTelemetryStore,
    sharingGeneration,
    getDeviceId,
    readJson,
    resolveQuotaMode,
    resolveRoutedTaskType,
    normalizeAgentTelemetryEvent,
  } = deps;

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
      const taskType = typeof request.taskType === "string" ? request.taskType : "deep_analysis";
      if (!["deep_analysis", "period_replay", "replay_digest", "context_plan"].includes(taskType)) {
        throw new GatewayError("INVALID_REQUEST", `Unsupported taskType: ${taskType}`, 400);
      }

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
      let parsed;
      try {
        parsed = JSON.parse(raw);
      } catch {
        throw new GatewayError("INVALID_REQUEST", "Snapshot must be valid JSON", 400);
      }
      if (!parsed || typeof parsed !== "object" || Array.isArray(parsed)) {
        throw new GatewayError("INVALID_REQUEST", "Snapshot must be a JSON object", 400);
      }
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
        body.result = JSON.parse(task.result);
        businessEvents.record({ kind: "cloud_task", name: "fetched", taskId: task.id, taskType: task.task_type ?? null });
      } else if (task.status === "failed" && task.failureReason) {
        body.failureReason = task.failureReason;
      }
      return context.json(body);
    } catch (error) {
      return createErrorResponse(context, error);
    }
  });

  app.post("/v1/ai/agent/cloud/:id/ack", async (context) => {
    try {
      const store = requireCloudAnalysisStore();
      const deviceId = await getDeviceId(context, config);
      const task = store.get(context.req.param("id"));
      if (!task || task.device_id !== deviceId) {
        throw new GatewayError("NOT_FOUND", "Task not found", 404);
      }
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
}
