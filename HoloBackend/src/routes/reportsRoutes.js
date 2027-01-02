import { createErrorResponse, GatewayError } from "../errors.js";

export function registerReportsRoutes(app, deps) {
  const { config, usageStore, contentReportStore, getDeviceId, readJson } = deps;

  // AI 内容举报（App Store Guideline 1.2）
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
}
