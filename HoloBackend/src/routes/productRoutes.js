import { createErrorResponse, GatewayError } from "../errors.js";

export function registerProductRoutes(app, deps) {
  const {
    config,
    usageStore,
    productEventStore,
    crashReportStore,
    CRASH_REPORT_BATCH_MAX_BYTES,
    getDeviceId,
    readJson,
    productUploadRateLimitError,
    normalizeProductEvent,
    normalizeCrashReport,
  } = deps;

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
}
