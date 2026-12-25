import {
  assertAdminAuthorized,
  clearAdminSessionCookie,
  createAdminSessionCookie,
  isPasswordLoginEnabled,
  validateAdminLogin,
} from "./adminAuth.js";
import { readFile } from "node:fs/promises";
import { join } from "node:path";
import { renderAdminLoginPage, renderAdminLogsPage, renderAdminTestChatResultPage } from "./adminLogsPage.js";
import { renderAdminPromptEditorPage, renderAdminPromptsPage, renderAdminPromptHistoryPage } from "./adminPromptsPage.js";
import { renderAdminReportsPage } from "./adminReportsPage.js";
import { renderAdminFeedbackPage } from "./adminFeedbackPage.js";
import { renderAdminFeatureFlagsPage } from "./adminFeatureFlagsPage.js";
import { renderAdminAiMetricsPage } from "./adminAiMetricsPage.js";
import { buildEntitlementOverview, renderAdminEntitlementsPage } from "./adminEntitlementsPage.js";
import { getPrompt, getPromptHistory, getPromptVersionEntry, listPrompts, resetPrompt, rollbackPrompt, updatePrompt } from "../prompts/promptRegistry.js";

// 每次调用返回新对象，避免 @hono/node-server 写入 Content-Length 时污染共享引用
function htmlHeaders({ allowImages = false } = {}) {
  const csp = allowImages
    ? "default-src 'none'; style-src 'unsafe-inline'; img-src 'self'; base-uri 'none'; frame-ancestors 'none'; form-action 'self'"
    : "default-src 'none'; style-src 'unsafe-inline'; base-uri 'none'; frame-ancestors 'none'; form-action 'self'";
  return {
    "content-type": "text/html; charset=UTF-8",
    "cache-control": "no-store",
    "content-security-policy": csp,
    "x-content-type-options": "nosniff",
  };
}

export function registerAdminRoutes(app, { config, logStore, runTestChat, getReleaseStatus, reportStore, feedbackStore, featureFlagStore, db, acceptanceStore, entitlementResolver, getBusinessMetrics = null }) {
  app.get("/admin/login", (context) => {
    if (!isPasswordLoginEnabled(config)) {
      return adminJson(
        context,
        { error: { code: "ADMIN_PASSWORD_LOGIN_DISABLED", message: "Admin password login is disabled" } },
        404,
      );
    }

    return new Response(renderAdminLoginPage(), { headers: htmlHeaders() });
  });

  app.post("/admin/login", async (context) => {
    if (!isPasswordLoginEnabled(config)) {
      return adminJson(
        context,
        { error: { code: "ADMIN_PASSWORD_LOGIN_DISABLED", message: "Admin password login is disabled" } },
        404,
      );
    }

    const body = new URLSearchParams(await context.req.text());
    const ok = validateAdminLogin(config, {
      username: body.get("username") ?? "",
      password: body.get("password") ?? "",
    });
    if (!ok) {
      return new Response(renderAdminLoginPage({ error: "账号或密码不正确" }), {
        status: 401,
        headers: htmlHeaders(),
      });
    }

    return redirect("/admin/logs", {
      "set-cookie": createAdminSessionCookie(config),
    });
  });

  app.get("/admin/logout", () => {
    return redirect("/admin/login", {
      "set-cookie": clearAdminSessionCookie(),
    });
  });

  app.get("/admin", (context) => {
    const auth = assertAdminAuthorized(context, config);
    if (!auth.ok) {
      return redirect("/admin/login");
    }

    return redirect("/admin/logs");
  });

  // 服务端功能开关（P2 路由急停）：GET 列表 + POST 单个切换，修改即经订阅状态下发生效
  app.get("/admin/feature-flags", (context) => {
    const auth = assertAdminAuthorized(context, config);
    if (!auth.ok) {
      return redirect("/admin/login");
    }
    return new Response(
      renderAdminFeatureFlagsPage({
        flags: featureFlagStore.listWithMeta(),
        notice: context.req.query("notice") ?? null,
        error: context.req.query("error") ?? null,
      }),
      { headers: htmlHeaders() },
    );
  });

  app.post("/admin/feature-flags/:flag", async (context) => {
    const auth = assertAdminAuthorized(context, config);
    if (!auth.ok) {
      return redirect("/admin/login");
    }
    const flag = context.req.param("flag");
    const body = new URLSearchParams(await context.req.text());
    const value = body.get("value") === "true";
    try {
      featureFlagStore.set(flag, value);
      console.log(`[Admin] feature flag ${flag} → ${value}`);
      return redirect(`/admin/feature-flags?notice=${encodeURIComponent(`已将 ${flag} 设为${value ? "开启" : "关闭"}`)}`);
    } catch (err) {
      return redirect(`/admin/feature-flags?error=${encodeURIComponent(err.message)}`);
    }
  });

  // AI 调用指标聚合（P2 仪表盘）：按 purpose 汇总 30 天 + 近 14 日趋势
  app.get("/admin/ai-metrics", (context) => {
    const auth = assertAdminAuthorized(context, config);
    if (!auth.ok) {
      return redirect("/admin/login");
    }
    return new Response(
      renderAdminAiMetricsPage(buildAiMetrics({ db })),
      { headers: htmlHeaders() },
    );
  });

  app.get("/admin/prompts", (context) => {
    const auth = assertAdminAuthorized(context, config);
    if (!auth.ok) {
      return redirect("/admin/login");
    }

    return new Response(
      renderAdminPromptsPage({
        prompts: listPrompts(),
        notice: context.req.query("notice") ?? null,
        error: context.req.query("error") ?? null,
      }),
      { headers: htmlHeaders() },
    );
  });

  app.get("/admin/prompts/:type", (context) => {
    const auth = assertAdminAuthorized(context, config);
    if (!auth.ok) {
      return redirect("/admin/login");
    }

    const prompt = getPrompt(context.req.param("type"));
    if (!prompt) {
      return redirect("/admin/prompts?error=prompt_not_found");
    }

    return new Response(
      renderAdminPromptEditorPage({
        prompt,
        notice: context.req.query("notice") ?? null,
        error: context.req.query("error") ?? null,
      }),
      { headers: htmlHeaders() },
    );
  });

  // Prompt 版本历史页面
  app.get("/admin/prompts/:type/history", (context) => {
    const auth = assertAdminAuthorized(context, config);
    if (!auth.ok) {
      return redirect("/admin/login");
    }

    const type = context.req.param("type");
    const history = getPromptHistory(type);
    const currentPrompt = getPrompt(type);

    return new Response(
      renderAdminPromptHistoryPage({
        type,
        history,
        currentVersion: currentPrompt?.version ?? 0,
        notice: context.req.query("notice") ?? null,
        error: context.req.query("error") ?? null,
      }),
      { headers: htmlHeaders() },
    );
  });

  // Prompt 版本 Diff 查看
  app.get("/admin/prompts/:type/diff/:version", (context) => {
    const auth = assertAdminAuthorized(context, config);
    if (!auth.ok) {
      return adminJson(context, auth.body, auth.status);
    }

    const type = context.req.param("type");
    const version = Number(context.req.param("version"));
    const entry = getPromptVersionEntry(type, version);

    if (!entry) {
      return adminJson(context, { error: { code: "VERSION_NOT_FOUND" } }, 404);
    }

    return adminJson(context, {
      type,
      version: entry.version,
      content: entry.content,
      diff: entry.diff_from_prev,
      source: entry.source,
      createdAt: entry.created_at,
    });
  });

  // Prompt 回滚
  app.post("/admin/prompts/:type/rollback", async (context) => {
    const auth = assertAdminAuthorized(context, config);
    if (!auth.ok) {
      return redirect("/admin/login");
    }

    const type = context.req.param("type");
    const body = new URLSearchParams(await context.req.text());
    const targetVersion = Number(body.get("version"));

    if (!targetVersion) {
      return redirect(`/admin/prompts/${encodeURIComponent(type)}/history?error=invalid_version`);
    }

    const result = rollbackPrompt(type, targetVersion);
    if (!result) {
      return redirect(`/admin/prompts/${encodeURIComponent(type)}/history?error=rollback_failed`);
    }

    return redirect(`/admin/prompts/${encodeURIComponent(type)}/history?notice=rolled_back_to_v${targetVersion}`);
  });

  app.post("/admin/prompts/:type", async (context) => {
    const auth = assertAdminAuthorized(context, config);
    if (!auth.ok) {
      return redirect("/admin/login");
    }

    const type = context.req.param("type");
    const body = new URLSearchParams(await context.req.text());
    if (body.get("action") === "reset") {
      // resetPrompt 内部 SQLite 写失败会抛出（不再吞错），必须兜底成错误 redirect 而非 500
      try {
        const prompt = resetPrompt(type);
        if (!prompt) {
          return redirect("/admin/prompts?error=prompt_not_found");
        }
        return redirect(`/admin/prompts/${encodeURIComponent(type)}?notice=prompt_reset`);
      } catch (err) {
        console.error(`[Admin] reset prompt ${type} 失败:`, err.message);
        return redirect(`/admin/prompts/${encodeURIComponent(type)}?error=prompt_reset_failed`);
      }
    }

    const content = body.get("content") ?? "";
    if (!content.trim()) {
      return redirect(`/admin/prompts/${encodeURIComponent(type)}?error=content_required`);
    }

    const changeNote = (body.get("change_note") ?? "").trim() || null;
    let prompt;
    try {
      prompt = updatePrompt(type, content, changeNote);
    } catch (err) {
      console.error(`[Admin] save prompt ${type} 失败:`, err.message);
      return redirect(`/admin/prompts/${encodeURIComponent(type)}?error=prompt_save_failed`);
    }
    if (!prompt) {
      return redirect("/admin/prompts?error=prompt_not_found");
    }

    return redirect(`/admin/prompts/${encodeURIComponent(type)}?notice=prompt_saved`);
  });

  app.post("/admin/test-chat", async (context) => {
    const auth = assertAdminAuthorized(context, config);
    if (!auth.ok) {
      return redirect("/admin/login");
    }

    const body = new URLSearchParams(await context.req.text());
    const message = (body.get("message") ?? "").trim();
    const purpose = normalizePurpose(body.get("purpose") ?? "chat", config);
    if (!message) {
      return redirect("/admin/logs?error=message_required");
    }
    const testMessage = message.slice(0, 2_000);

    // 结果直接返回给管理员（业务响应）；日志只留元数据（2026-12-19 后端优化 A1），
    // 不再靠日志页面回看测试正文。失败只展示受控错误码。
    try {
      const { logId, result } = await runTestChat({ message: testMessage, purpose });
      return new Response(
        renderAdminTestChatResultPage({
          purpose,
          message: testMessage,
          responseText: testChatResponseText(result),
          errorCode: null,
          logId,
        }),
        { headers: htmlHeaders() },
      );
    } catch (err) {
      return new Response(
        renderAdminTestChatResultPage({
          purpose,
          message: testMessage,
          responseText: null,
          errorCode: typeof err?.code === "string" ? err.code : "UPSTREAM_ERROR",
          logId: null,
        }),
        { status: 502, headers: htmlHeaders() },
      );
    }
  });

  // Prompt 测试 — 使用当前编辑中的 Prompt 作为 system message
  app.post("/admin/prompts/:type/test", async (context) => {
    const auth = assertAdminAuthorized(context, config);
    if (!auth.ok) {
      return adminJson(context, { error: "未授权" }, 401);
    }

    const type = context.req.param("type");
    const prompt = getPrompt(type);
    if (!prompt) {
      return adminJson(context, { error: "Prompt 不存在" }, 404);
    }

    const body = new URLSearchParams(await context.req.text());
    const message = (body.get("message") ?? "").trim();
    const purpose = normalizePurpose(body.get("purpose") ?? "chat", config);
    if (!message) {
      return adminJson(context, { error: "消息内容不能为空" }, 400);
    }

    try {
      const result = await runTestChat({
        message: message.slice(0, 2_000),
        purpose,
        systemPrompt: prompt.content,
      });
      const responseText = result?.result?.choices?.[0]?.message?.content ?? JSON.stringify(result?.result ?? result, null, 2);
      return adminJson(context, { result: responseText });
    } catch (err) {
      return adminJson(context, { error: `测试失败: ${err.message}` }, 500);
    }
  });

  app.get("/v1/admin/logs", (context) => {
    const auth = assertAdminAuthorized(context, config);
    if (!auth.ok) {
      return adminJson(context, auth.body, auth.status);
    }

    return adminJson(context, {
      logs: logStore.list(),
    });
  });

  // 业务指标快照（2026-12-19 后端优化 C1）：只返回聚合结果与告警，不含任务号、设备号或任何用户内容。
  // hours 取 1–720；复用管理员鉴权。
  app.get("/v1/admin/business-metrics", (context) => {
    const auth = assertAdminAuthorized(context, config);
    if (!auth.ok) {
      return adminJson(context, auth.body, auth.status);
    }
    if (!getBusinessMetrics) {
      return adminJson(context, { error: { code: "METRICS_UNAVAILABLE" } }, 503);
    }
    const requested = Number(context.req.query("hours"));
    const hours = Number.isFinite(requested) && requested > 0 ? Math.min(720, Math.max(1, Math.round(requested))) : 24;
    return adminJson(context, getBusinessMetrics({ hours }));
  });

  app.get("/v1/admin/release/status", (context) => {
    const auth = assertAdminAuthorized(context, config);
    if (!auth.ok) {
      return adminJson(context, auth.body, auth.status);
    }
    return adminJson(context, getReleaseStatus());
  });

  app.get("/v1/admin/reports", (context) => {
    const auth = assertAdminAuthorized(context, config);
    if (!auth.ok) {
      return adminJson(context, auth.body, auth.status);
    }
    return adminJson(context, { reports: reportStore ? reportStore.list() : [] });
  });

  app.get("/v1/admin/logs/:id", (context) => {
    const auth = assertAdminAuthorized(context, config);
    if (!auth.ok) {
      return adminJson(context, auth.body, auth.status);
    }

    const log = logStore.get(context.req.param("id"));
    if (!log) {
      return adminJson(
        context,
        { error: { code: "ADMIN_LOG_NOT_FOUND", message: "Log entry was not found" } },
        404,
      );
    }

    return adminJson(context, { log });
  });

  app.get("/admin/logs", (context) => {
    const auth = assertAdminAuthorized(context, config);
    if (!auth.ok) {
      return redirect("/admin/login");
    }

    return new Response(
      renderAdminLogsPage({
        logs: logStore.list().map((log) => logStore.get(log.id) ?? log),
        notice: context.req.query("notice") ?? null,
        error: context.req.query("error") ?? null,
        token: context.req.query("token") ?? "",
      }),
      { headers: htmlHeaders() },
    );
  });

  // 权益管理：运营手动给设备开/撤 Plus 覆盖（测试期补偿、种子用户），写入即经订阅状态下发生效
  app.get("/admin/entitlements", (context) => {
    const auth = assertAdminAuthorized(context, config);
    if (!auth.ok) {
      return redirect("/admin/login");
    }
    const { devices } = buildEntitlementOverview({ db, acceptanceStore, entitlementResolver });
    return new Response(
      renderAdminEntitlementsPage({
        overrides: acceptanceStore.list(),
        devices,
        notice: context.req.query("notice") ?? null,
        error: context.req.query("error") ?? null,
      }),
      { headers: htmlHeaders() },
    );
  });

  app.post("/admin/entitlements/override", async (context) => {
    const auth = assertAdminAuthorized(context, config);
    if (!auth.ok) {
      return redirect("/admin/login");
    }
    const body = new URLSearchParams(await context.req.text());
    const deviceId = (body.get("deviceId") ?? "").trim();
    const tier = body.get("tier") ?? "plus";
    const days = body.get("days");
    try {
      if (!deviceId) throw new Error("设备 ID 不能为空");
      if (tier !== "free" && tier !== "plus") throw new Error("权益只能是 plus 或 free");
      let expiresAt = null;
      if (days !== null && days !== "") {
        const count = Number(days);
        if (!Number.isInteger(count) || count < 1 || count > 3650) {
          throw new Error("有效天数须为 1~3650 的整数");
        }
        expiresAt = new Date(Date.now() + count * 86400000).toISOString();
      }
      acceptanceStore.set(deviceId, tier, expiresAt);
      // 控制台只留设备号前 8 位，完整设备标识不进日志（A1）
      console.log(`[Admin] entitlement override ${deviceId.slice(0, 8)}… → ${tier}${expiresAt ? ` until ${expiresAt}` : " (永久)"}`);
      return redirect(`/admin/entitlements?notice=${encodeURIComponent(`已将 ${deviceId.slice(0, 8)}… 设为 ${tier}${expiresAt ? `，${days} 天后到期` : "（永久）"}`)}`);
    } catch (err) {
      return redirect(`/admin/entitlements?error=${encodeURIComponent(err.message)}`);
    }
  });

  app.post("/admin/entitlements/override/remove", async (context) => {
    const auth = assertAdminAuthorized(context, config);
    if (!auth.ok) {
      return redirect("/admin/login");
    }
    const body = new URLSearchParams(await context.req.text());
    const deviceId = (body.get("deviceId") ?? "").trim();
    acceptanceStore.clear(deviceId);
    console.log(`[Admin] entitlement override removed for ${deviceId.slice(0, 8)}…`);
    return redirect(`/admin/entitlements?notice=${encodeURIComponent(`已撤销 ${deviceId.slice(0, 8)}… 的覆盖，回退到按购买记录判定`)}`);
  });

  app.get("/admin/reports", (context) => {
    const auth = assertAdminAuthorized(context, config);
    if (!auth.ok) {
      return redirect("/admin/login");
    }

    return new Response(
      renderAdminReportsPage({
        reports: reportStore ? reportStore.list() : [],
        notice: context.req.query("notice") ?? null,
        error: context.req.query("error") ?? null,
      }),
      { headers: htmlHeaders() },
    );
  });

  // 用户反馈（设置页「反馈给开发者」）：HTML 列表页 + JSON 对称接口 + 状态流转 + 截图文件
  app.get("/admin/feedback", (context) => {
    const auth = assertAdminAuthorized(context, config);
    if (!auth.ok) {
      return redirect("/admin/login");
    }

    const category = context.req.query("category") ?? "";
    const status = context.req.query("status") ?? "";
    const active = {
      category: ["suggestion", "issue", "other"].includes(category) ? category : "",
      status: ["new", "done"].includes(status) ? status : "",
    };
    const all = feedbackStore ? feedbackStore.list() : [];
    const feedbackList = all.filter(
      (item) =>
        (!active.category || item.category === active.category) &&
        (!active.status || item.status === active.status),
    );

    return new Response(
      renderAdminFeedbackPage({
        feedbackList,
        active,
        notice: context.req.query("notice") ?? null,
        error: context.req.query("error") ?? null,
      }),
      { headers: htmlHeaders({ allowImages: true }) },
    );
  });

  app.get("/v1/admin/feedback", (context) => {
    const auth = assertAdminAuthorized(context, config);
    if (!auth.ok) {
      return adminJson(context, auth.body, auth.status);
    }
    return adminJson(context, { feedback: feedbackStore ? feedbackStore.list() : [] });
  });

  app.post("/admin/feedback/:id/status", async (context) => {
    const auth = assertAdminAuthorized(context, config);
    if (!auth.ok) {
      return redirect("/admin/login");
    }

    const id = Number(context.req.param("id"));
    const body = new URLSearchParams(await context.req.text());
    const status = body.get("status") ?? "";
    const back = body.get("back") ?? "/admin/feedback";
    if (!Number.isInteger(id) || id < 1 || !["new", "done"].includes(status)) {
      return redirect("/admin/feedback?error=" + encodeURIComponent("无效的状态变更请求"));
    }
    feedbackStore.markStatus(id, status);
    console.log(`[Admin] feedback #${id} → ${status}`);
    const notice = status === "done" ? `反馈 #${id} 已标记处理` : `反馈 #${id} 已恢复未处理`;
    const joiner = back.includes("?") ? "&" : "?";
    return redirect(`${back}${joiner}notice=${encodeURIComponent(notice)}`);
  });

  app.get("/admin/feedback/images/:name", async (context) => {
    const auth = assertAdminAuthorized(context, config);
    if (!auth.ok) {
      return redirect("/admin/login");
    }

    const name = context.req.param("name");
    if (!/^[0-9]+-[0-9]+\.jpg$/.test(name)) {
      return new Response("Not found", { status: 404 });
    }
    try {
      const data = await readFile(join(config.feedbackImagesDir, name));
      return new Response(data, {
        headers: {
          "content-type": "image/jpeg",
          "cache-control": "private, max-age=86400",
        },
      });
    } catch {
      return new Response("Not found", { status: 404 });
    }
  });
}

function normalizePurpose(value, config) {
  if (value && Object.prototype.hasOwnProperty.call(config.routes, value)) {
    return value;
  }
  return "chat";
}

function testChatResponseText(result) {
  return result?.choices?.[0]?.message?.content ?? JSON.stringify(result ?? null, null, 2);
}

function adminJson(context, body, status = 200) {
  context.header("cache-control", "no-store");
  context.header("x-content-type-options", "nosniff");
  return context.json(body, status);
}

/** ai_call_logs 聚合：30 天按 purpose 汇总（p50/p90 在 JS 内算分位）+ 近 14 日趋势 */
function buildAiMetrics({ db }) {
  const rows = db
    .prepare(
      `SELECT purpose, duration_ms, error_message, prompt_tokens, completion_tokens, cached_tokens, reasoning_tokens FROM ai_call_logs
       WHERE created_at >= datetime('now', '-30 days')`
    )
    .all();

  const byPurposeMap = new Map();
  for (const row of rows) {
    const purpose = row.purpose ?? "(unknown)";
    const entry = byPurposeMap.get(purpose)
      ?? { durations: [], errors: 0, calls: 0, promptTokens: 0, completionTokens: 0, cachedTokens: 0, reasoningTokens: 0 };
    entry.calls += 1;
    if (row.error_message) {
      entry.errors += 1;
    } else if (row.duration_ms != null) {
      entry.durations.push(row.duration_ms);
    }
    entry.promptTokens += row.prompt_tokens ?? 0;
    entry.completionTokens += row.completion_tokens ?? 0;
    entry.cachedTokens += row.cached_tokens ?? 0;
    entry.reasoningTokens += row.reasoning_tokens ?? 0;
    byPurposeMap.set(purpose, entry);
  }

  const byPurpose = [...byPurposeMap.entries()]
    .map(([purpose, entry]) => {
      const sorted = [...entry.durations].sort((a, b) => a - b);
      const sum = sorted.reduce((acc, value) => acc + value, 0);
      return {
        purpose,
        calls: entry.calls,
        errors: entry.errors,
        errorRate: entry.calls > 0 ? ((entry.errors / entry.calls) * 100).toFixed(1) : "0.0",
        avgMs: sorted.length > 0 ? Math.round(sum / sorted.length) : null,
        p50Ms: sorted.length > 0 ? percentile(sorted, 0.5) : null,
        p90Ms: sorted.length > 0 ? percentile(sorted, 0.9) : null,
        maxMs: sorted.length > 0 ? sorted[sorted.length - 1] : null,
        promptTokens: entry.promptTokens,
        completionTokens: entry.completionTokens,
        cachedTokenRate: entry.promptTokens > 0 ? Math.round((entry.cachedTokens / entry.promptTokens) * 100) : null,
        reasoningTokenRate: entry.completionTokens > 0 ? Math.round((entry.reasoningTokens / entry.completionTokens) * 100) : null,
      };
    })
    .sort((a, b) => (b.promptTokens + b.completionTokens) - (a.promptTokens + a.completionTokens));

  // 近 14 日趋势（UTC 日期）
  const dailyRows = db
    .prepare(
      `SELECT date(created_at) as date, purpose, COUNT(*) as calls,
              AVG(CASE WHEN error_message IS NULL THEN duration_ms END) as avg_ms,
              SUM(CASE WHEN error_message IS NOT NULL THEN 1 ELSE 0 END) as errors
       FROM ai_call_logs
       WHERE created_at >= datetime('now', '-14 days')
       GROUP BY date(created_at), purpose
       ORDER BY date(created_at) ASC`
    )
    .all();

  const purposes = [...new Set(dailyRows.map((row) => row.purpose ?? "(unknown)"))];
  const byDate = new Map();
  for (const row of dailyRows) {
    const purpose = row.purpose ?? "(unknown)";
    const day = byDate.get(row.date) ?? { date: row.date, cells: new Map() };
    day.cells.set(purpose, {
      calls: row.calls,
      avgMs: row.avg_ms != null ? Math.round(row.avg_ms) : null,
      errors: row.errors ?? 0,
    });
    byDate.set(row.date, day);
  }

  const dailyTrend = {
    headers: purposes,
    days: [...byDate.values()].map((day) => ({
      date: day.date,
      cells: purposes.map((purpose) => day.cells.get(purpose) ?? null),
    })),
  };

  return { byPurpose, dailyTrend };
}

function percentile(sortedValues, ratio) {
  if (sortedValues.length === 0) return null;
  const index = Math.min(sortedValues.length - 1, Math.floor(ratio * sortedValues.length));
  return sortedValues[index];
}

function redirect(location, headers = {}) {
  return new Response(null, {
    status: 302,
    headers: {
      location,
      "cache-control": "no-store",
      ...headers,
    },
  });
}
