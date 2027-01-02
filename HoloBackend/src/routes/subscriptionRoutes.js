import { createErrorResponse, GatewayError } from "../errors.js";
import { requireInternalDiagnostics } from "../auth/internalDiagnosticsAuth.js";

export function registerSubscriptionRoutes(app, deps) {
  const {
    config,
    holoSessionService,
    entitlementStore,
    entitlementResolver,
    acceptanceStore,
    appleReceiptVerifier,
    quotaActionLedgerStore,
    subscriptionStatusFor,
    sharingGeneration,
    getDeviceId,
    readJson,
    resolveQuotaMode,
  } = deps;

  app.get("/v1/subscription/status", async (context) => {
    try {
      const deviceId = await getDeviceId(context, config);
      context.header("Cache-Control", "no-store");
      return context.json(subscriptionStatusFor(context, deviceId, resolveQuotaMode(context, config)));
    } catch (error) {
      return createErrorResponse(context, error);
    }
  });

  app.post("/v1/subscription/sync", async (context) => {
    try {
      const deviceId = await getDeviceId(context, config);
      const request = await readJson(context);
      const verified = await appleReceiptVerifier.verify(request);
      if (verified.tier === "plus" && verified.originalTransactionId) {
        const samePurchase = entitlementStore.ownsPurchase(deviceId, verified.originalTransactionId);
        if (!samePurchase) {
          const others = entitlementStore.countOtherActiveDevicesByOriginalTransaction(
            verified.originalTransactionId,
            deviceId,
          );
          if (others >= config.subscription.deviceLimit) {
            throw new GatewayError(
              "SUBSCRIPTION_DEVICE_LIMIT",
              "This subscription is already linked to the maximum number of devices",
              409,
              { deviceLimit: config.subscription.deviceLimit },
            );
          }
        }
      }
      const shadow = config.subscription.outOfOrderPolicy === "shadow";
      const outcome = entitlementStore.applyVerified(deviceId, verified, shadow ? { force: true } : undefined);
      context.header("Cache-Control", "no-store");
      return context.json({
        ...subscriptionStatusFor(context, deviceId, resolveQuotaMode(context, config)),
        syncResult: {
          applied: outcome.applied || (shadow && outcome.decision === "applied"),
          reason: outcome.detail ?? null,
          decision: outcome.decision,
        },
      });
    } catch (error) {
      return createErrorResponse(context, error);
    }
  });

  app.post("/v1/subscription/acceptance", async (context) => {
    try {
      await requireInternalDiagnostics(context, holoSessionService);
      const deviceId = await getDeviceId(context, config);
      const request = await readJson(context);
      if (request.mode === "followPurchase") {
        acceptanceStore.clear(deviceId);
      } else if (request.mode === "free" || request.mode === "plus") {
        acceptanceStore.set(deviceId, request.mode);
      } else {
        throw new GatewayError("INVALID_ACCEPTANCE_MODE", "Unsupported acceptance mode", 400);
      }
      context.header("Cache-Control", "no-store");
      return context.json(subscriptionStatusFor(context, deviceId, resolveQuotaMode(context, config)));
    } catch (error) {
      return createErrorResponse(context, error);
    }
  });

  app.post("/v1/subscription/acceptance/reset", async (context) => {
    try {
      await requireInternalDiagnostics(context, holoSessionService);
      const deviceId = await getDeviceId(context, config);
      const entitlement = entitlementResolver.resolve(deviceId, sharingGeneration(context));
      if (entitlement.source !== "acceptance") {
        throw new GatewayError(
          "ACCEPTANCE_MODE_REQUIRED",
          "Quota reset is only available in acceptance mode",
          400,
        );
      }
      quotaActionLedgerStore.reset(entitlement.usageSubjectId);
      context.header("Cache-Control", "no-store");
      return context.json(subscriptionStatusFor(context, deviceId, resolveQuotaMode(context, config)));
    } catch (error) {
      return createErrorResponse(context, error);
    }
  });
}
