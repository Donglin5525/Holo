import { createErrorResponse, GatewayError } from "../errors.js";
import { backgroundSubject } from "../usage/backgroundCostGuard.js";
import { replayAccountSubject } from "../usage/completionReplayCache.js";
import { readThoughtRequestBody, THOUGHT_REQUEST_KINDS } from "../thoughts/thoughtRequestGate.js";
import { FOLLOWUP_LIMITS, organizationCapabilities } from "../thoughts/followupSchema.js";
import { ORGANIZE_LIMITS } from "../thoughts/organizeSchema.js";

const THOUGHT_INSIGHT_LIMITS = { requestBodyMaxBytes: 64 * 1024 };

export function registerThoughtsRoutes(app, deps) {
  const {
    config,
    entitlementStore,
    entitlementResolver,
    appleDeviceLinkStore,
    usageStore,
    backgroundCostGuard,
    admitThoughtRequest,
    thoughtOrganizeService,
    thoughtSemanticRelateService,
    thoughtCategoryBriefService,
    thoughtTopicInsightService,
    thoughtFollowupService,
    thoughtInsightService,
    sharingGeneration,
    getDeviceId,
    readJson,
  } = deps;

  app.post("/v1/thoughts/organize", async (context) => {
    try {
      if (!config.thoughtOrganize?.enabled) {
        throw new GatewayError("THOUGHT_ORGANIZE_DISABLED", "Thought organize is disabled", 503);
      }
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

      const body = await readThoughtRequestBody(context, THOUGHT_REQUEST_KINDS.semantic_relate.maxBytes);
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
}
