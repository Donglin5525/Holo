import { readFileSync } from "node:fs";
import { createErrorResponse, GatewayError } from "../errors.js";
import { requireInternalDiagnostics } from "../auth/internalDiagnosticsAuth.js";
import { getPrompt, listPrompts, listPromptMetadata } from "../prompts/promptRegistry.js";
import { getFinanceCategoryCatalog } from "../catalog/financeCategoryCatalog.js";

const WEB_HIT_ALLOWED_ORIGINS = ["https://holoapp.cn", "https://www.holoapp.cn"];

export function registerSystemRoutes(app, deps) {
  const {
    overrides,
    holoSessionService,
    adminLogStore,
    webAnalytics,
    buildPublicReleaseStatus,
    readJson,
    clientIp,
  } = deps;

  app.get("/v1/health", (context) => {
    return context.json({
      ok: true,
      service: "holo-ai-gateway",
    });
  });

  // 公网法律文档页（App Store 审核与用户浏览器入口；内容与 App 内
  // LegalDocumentSheet 同源，更新法务文案时两处同步改）
  const legalDocCache = {
    "privacy-zh-Hans": readFileSync(new URL("../legal/privacy-zh-Hans.html", import.meta.url), "utf8"),
    "privacy-zh-Hant": readFileSync(new URL("../legal/privacy-zh-Hant.html", import.meta.url), "utf8"),
    "privacy-en": readFileSync(new URL("../legal/privacy-en.html", import.meta.url), "utf8"),
    "terms-zh-Hans": readFileSync(new URL("../legal/terms-zh-Hans.html", import.meta.url), "utf8"),
    "terms-zh-Hant": readFileSync(new URL("../legal/terms-zh-Hant.html", import.meta.url), "utf8"),
    "terms-en": readFileSync(new URL("../legal/terms-en.html", import.meta.url), "utf8"),
  };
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
  app.get("/privacy", legalDoc("privacy"));
  app.get("/terms", legalDoc("terms"));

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
}
