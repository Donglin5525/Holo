import { randomUUID } from "node:crypto";
import { createErrorResponse, GatewayError } from "../errors.js";
import {
  buildVisionExtractionMessages,
  buildVisionCaptureMessages,
  buildVisionLineItemsMessages,
} from "../prompts/serverPromptPolicy.js";
import { QUOTA_TYPES } from "../usage/quotaPolicy.js";
import { extractJsonContent, normalizeUnderstanding, resolveVisionCapabilities } from "../vision/understandingContract.js";
import { normalizeReceiptDetail } from "../vision/receiptLineItemsContract.js";
import { normalizeCapture, resolveCaptureEnabledDomains } from "../vision/captureContract.js";
import {
  VISION_CLOSING_REMINDER,
  visionCaptionLine,
  visionCustomCategoriesLine,
  visionKnownItemsLine,
  visionLineItemsInstruction,
  visionLineItemsProbeInstruction,
  visionLineItemsContextSuffix,
  visionMultiImageInstruction,
} from "../vision/visionPromptParts.js";

export function registerVisionRoutes(app, deps) {
  const {
    config,
    providers,
    entitlementResolver,
    usageStore,
    quotaActionLedgerStore,
    adminLogStore,
    captureAiCallLogs,
    contentModeration,
    sharingGeneration,
    getDeviceId,
    getSessionId,
    readJson,
    resolveChatRequestLimits,
    resolveQuotaMode,
    normalizedActionId,
    quotaExceededError,
    commitQuota,
    releaseQuota,
    serializeError,
  } = deps;

  async function handleVisionRoute(context, { purpose, buildPromptMessages, handleOutput }) {
    let logId = null;
    let logFinished = false;
    let quotaReservation = null;
    const stageMs = {};
    let stageStartedAt = Date.now();
    const markStage = (name) => {
      const nowMs = Date.now();
      stageMs[name] = nowMs - stageStartedAt;
      stageStartedAt = nowMs;
    };
    let imageBytes = 0;
    const finishLog = (payload) => {
      if (logId && !logFinished) {
        logFinished = true;
        markStage("validate");
        const response = payload.response && typeof payload.response === "object" ? payload.response : {};
        adminLogStore.finishAiCall(logId, {
          ...payload,
          response: { ...response, stageMs: { ...stageMs }, imageBytes },
        });
      }
    };
    try {
      const route = config.routes[purpose];
      if (!route) {
        throw new GatewayError("SERVICE_DISABLED", `${purpose} is not configured`, 503);
      }
      const provider = providers.get(route.provider);
      if (!provider) {
        throw new GatewayError("MODEL_UNAVAILABLE", `Provider unavailable: ${route.provider}`, 503);
      }

      const deviceId = await getDeviceId(context, config);
      const entitlement = entitlementResolver.resolve(deviceId, sharingGeneration(context));
      const request = await readJson(context);
      const caption = typeof request.text === "string" ? request.text.trim().slice(0, 500) : "";
      markStage("receive");

      const rawImages = Array.isArray(request.images)
        ? request.images
        : (typeof request.image === "string" && request.image.length > 0 ? [request.image] : []);
      if (rawImages.length === 0) {
        throw new GatewayError("INVALID_REQUEST", "image (base64 JPEG) or images array is required", 400);
      }
      const maxVisionImages = config.limits.visionMaxImages ?? 4;
      if (rawImages.length > maxVisionImages) {
        throw new GatewayError("INVALID_REQUEST", `at most ${maxVisionImages} images are allowed`, 400);
      }
      const normalizedImages = [];
      for (const item of rawImages) {
        if (typeof item !== "string" || item.length === 0) {
          throw new GatewayError("INVALID_REQUEST", "each image must be base64 JPEG data", 400);
        }
        const imageBuffer = Buffer.from(item, "base64");
        if (imageBuffer.length < 4 || imageBuffer[0] !== 0xff || imageBuffer[1] !== 0xd8) {
          throw new GatewayError("INVALID_REQUEST", "image must be JPEG data", 400);
        }
        if (imageBuffer.length > config.limits.visionMaxImageBytes) {
          throw new GatewayError("IMAGE_TOO_LARGE", "image exceeds size limit", 413);
        }
        imageBytes += imageBuffer.length;
        normalizedImages.push(item);
      }
      markStage("preprocess");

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

      if (caption) {
        const moderationResult = await contentModeration.moderate(caption);
        if (!moderationResult.passed) {
          throw new GatewayError("CONTENT_BLOCKED", "Caption failed content moderation", 400);
        }
      }
      markStage("moderate");

      const quotaMode = resolveQuotaMode(context, config);
      if (quotaMode === "credits") {
        quotaReservation = {
          subjectId: entitlement.usageSubjectId,
          tier: entitlement.tier,
          quotaType: QUOTA_TYPES.vision,
          actionId: normalizedActionId(request.usageActionId) ?? randomUUID(),
          mode: quotaMode,
        };
        const reservation = quotaActionLedgerStore.reserve(quotaReservation);
        if (!reservation.allowed) {
          quotaReservation = null;
          throw quotaExceededError(reservation);
        }
        if (reservation.duplicate === true) {
          quotaReservation = null;
        } else {
          quotaReservation = {
            ...quotaReservation,
            actionId: reservation.actionId,
            cost: reservation.cost,
            periodKey: reservation.periodKey,
            ownerToken: reservation.ownerToken ?? null,
          };
        }
        context.header("X-Holo-Quota-Type", QUOTA_TYPES.vision);
      }

      const serverPrompt = buildPromptMessages({ request, caption, images: normalizedImages });
      logId = captureAiCallLogs
        ? adminLogStore.startAiCall({
            deviceId,
            purpose,
            sessionId: getSessionId(context),
            provider: route.provider,
            model: route.model,
            promptType: serverPrompt.promptType,
            promptVersion: serverPrompt.promptVersion,
            stream: false,
            request: {
              stage: purpose,
              messageCount: 1,
              messageRoles: ["user"],
              contentLength: caption.length,
              responseFormat: null,
            },
          })
        : null;
      if (logId) {
        context.header("X-Holo-Request-Id", logId);
      }

      let result;
      try {
        result = await provider.complete({
          purpose,
          messages: serverPrompt.messages,
          stream: false,
          model: route.model,
          temperature: route.temperature,
          maxTokens: route.maxTokens,
          reasoningEffort: route.reasoningEffort,
          ...(typeof route.enableThinking === "boolean" ? { enableThinking: route.enableThinking } : {}),
          clientSignal: context.req.raw.signal,
        });
      } catch (error) {
        if (error instanceof GatewayError) throw error;
        throw new GatewayError("UPSTREAM_ERROR", error?.message ?? "vision upstream failed", 502);
      }
      markStage("model");
      const content = result?.choices?.[0]?.message?.content ?? "";
      return handleOutput({
        content,
        request,
        result,
        imageCount: normalizedImages.length,
        finishLog,
        commitVisionQuota: () => commitQuota(quotaActionLedgerStore, quotaReservation),
        releaseVisionQuota: () => releaseQuota(quotaActionLedgerStore, quotaReservation),
      });
    } catch (error) {
      releaseQuota(quotaActionLedgerStore, quotaReservation);
      finishLog({ status: "error", error: serializeError(error) });
      return createErrorResponse(context, error);
    }
  }

  app.post("/v1/ai/vision/extract", (context) =>
    handleVisionRoute(context, {
      purpose: "vision_extraction",
      buildPromptMessages: ({ request, caption, images }) => {
        const captionLine = visionCaptionLine(caption);
        const customCategoriesLine = visionCustomCategoriesLine(request.customCategoriesHint);
        const knownItemsLine = visionKnownItemsLine(request.knownItemsHint);
        const { allowReceiptLineItems, allowReceiptLineItemsAsync } = resolveVisionCapabilities(request, {
          personalTransferEnabled: config.visionPersonalTransfer.enabled,
        });
        const lineItemsLine = allowReceiptLineItems
          ? visionLineItemsInstruction(true)
          : visionLineItemsProbeInstruction(allowReceiptLineItemsAsync);
        const multiImageLine = visionMultiImageInstruction(images.length);
        const serverPrompt = buildVisionExtractionMessages([
          { type: "text", text: VISION_CLOSING_REMINDER },
          ...images.map((base64) => ({ type: "image_url", image_url: { url: `data:image/jpeg;base64,${base64}` } })),
        ]);
        serverPrompt.messages[0].content[0].text += captionLine + customCategoriesLine + knownItemsLine + lineItemsLine + multiImageLine;
        return serverPrompt;
      },
      handleOutput: ({ content, request, result, imageCount, finishLog, commitVisionQuota, releaseVisionQuota }) => {
        const { allowPersonalTransfer, allowReceiptLineItems } = resolveVisionCapabilities(request, {
          personalTransferEnabled: config.visionPersonalTransfer.enabled,
        });
        let understanding;
        let guards;
        try {
          ({ understanding, guards } = normalizeUnderstanding(extractJsonContent(content), {
            allowPersonalTransfer,
            allowReceiptLineItems,
          }));
        } catch (error) {
          finishLog({ status: "error", error: serializeError(error) });
          throw new GatewayError(
            "UPSTREAM_INVALID_RESPONSE",
            "Vision model returned unparseable output",
            502,
          );
        }
        if (understanding.imageType === "unrelated") {
          releaseVisionQuota();
        } else {
          commitVisionQuota();
        }
        finishLog({
          status: "success",
          response: {
            stage: "vision_extraction",
            outcome: understanding.imageType,
            imageType: understanding.imageType,
            unrelatedCategory: understanding.unrelatedCategory,
            imageCount,
            confidence: understanding.confidence,
            paymentStatus: understanding.paymentStatus,
            transactionCount: understanding.transactions.length,
          },
          usage: result?.usage ?? null,
        });
        return context.json({
          ok: true,
          understanding,
          guards,
          automationPolicy: {
            autoCommitAllowed: config.visionAutomation.autoCommitAllowed,
            policyVersion: config.visionAutomation.policyVersion,
          },
        });
      },
    }),
  );

  app.post("/v1/ai/vision/extract-line-items", (context) =>
    handleVisionRoute(context, {
      purpose: "vision_line_items",
      buildPromptMessages: ({ request, caption, images }) => {
        const captionLine = visionCaptionLine(caption);
        const customCategoriesLine = visionCustomCategoriesLine(request.customCategoriesHint);
        const contextSuffix = visionLineItemsContextSuffix({
          paidTotal: request.paidTotal,
          merchant: request.merchant,
          imageCount: images.length,
        });
        const serverPrompt = buildVisionLineItemsMessages(
          images.map((base64) => ({ type: "image_url", image_url: { url: `data:image/jpeg;base64,${base64}` } })),
        );
        serverPrompt.messages[0].content[0].text += contextSuffix + captionLine + customCategoriesLine;
        return serverPrompt;
      },
      handleOutput: ({ content, request, result, imageCount, finishLog, commitVisionQuota, releaseVisionQuota }) => {
        let parsed;
        try {
          parsed = extractJsonContent(content);
        } catch (error) {
          finishLog({ status: "error", error: serializeError(error) });
          throw new GatewayError(
            "UPSTREAM_INVALID_RESPONSE",
            "Vision line items model returned unparseable output",
            502,
          );
        }
        const paidTotalNum = Number(request.paidTotal);
        const authoritativePaidTotal = Number.isFinite(paidTotalNum) && paidTotalNum > 0
          ? paidTotalNum
          : (parsed?.pt ?? parsed?.paidTotal);
        const merchantFallback = typeof request.merchant === "string" && request.merchant.trim()
          ? request.merchant.trim().slice(0, 120)
          : null;
        const receiptDetail = normalizeReceiptDetail(parsed, {
          transactionAmount: authoritativePaidTotal,
          transactionType: "expense",
          isTransfer: false,
          merchantFallback,
        });
        if (receiptDetail) {
          commitVisionQuota();
        } else {
          releaseVisionQuota();
        }
        finishLog({
          status: "success",
          response: {
            stage: "vision_line_items",
            outcome: receiptDetail ? "extracted" : "empty",
            imageCount,
            itemCount: receiptDetail?.items?.length ?? 0,
            allocationMode: receiptDetail?.allocationMode ?? null,
          },
          usage: result?.usage ?? null,
        });
        return context.json({
          ok: true,
          receiptDetail,
        });
      },
    }),
  );

  app.post("/v1/ai/vision/capture", (context) =>
    handleVisionRoute(context, {
      purpose: "vision_capture",
      buildPromptMessages: ({ request, caption, images }) => {
        const captionLine = visionCaptionLine(caption);
        const customCategoriesLine = visionCustomCategoriesLine(request.customCategoriesHint);
        const knownItemsLine = visionKnownItemsLine(request.knownItemsHint);
        const enabledDomains = resolveCaptureEnabledDomains(request);
        const domainLine = `\n\n本次启用识别范围：${enabledDomains.join("、")}。`;
        const { allowReceiptLineItems, allowReceiptLineItemsAsync } = resolveVisionCapabilities(request, {
          personalTransferEnabled: config.visionPersonalTransfer.enabled,
        });
        const lineItemsLine = allowReceiptLineItems
          ? visionLineItemsInstruction(true)
          : visionLineItemsProbeInstruction(allowReceiptLineItemsAsync);
        const multiImageLine = visionMultiImageInstruction(images.length);
        const serverPrompt = buildVisionCaptureMessages([
          { type: "text", text: VISION_CLOSING_REMINDER },
          ...images.map((base64) => ({ type: "image_url", image_url: { url: `data:image/jpeg;base64,${base64}` } })),
        ]);
        serverPrompt.messages[0].content[0].text += domainLine + captionLine + customCategoriesLine + knownItemsLine + lineItemsLine + multiImageLine;
        return serverPrompt;
      },
      handleOutput: ({ content, request, result, imageCount, finishLog, commitVisionQuota, releaseVisionQuota }) => {
        const { allowPersonalTransfer, allowReceiptLineItems } = resolveVisionCapabilities(request, {
          personalTransferEnabled: config.visionPersonalTransfer.enabled,
        });
        const enabledDomains = resolveCaptureEnabledDomains(request);
        let capture;
        let guards;
        try {
          ({ capture, guards } = normalizeCapture(extractJsonContent(content), {
            allowPersonalTransfer,
            allowReceiptLineItems,
            enabledDomains,
          }));
        } catch (error) {
          finishLog({ status: "error", error: serializeError(error) });
          throw new GatewayError(
            "UPSTREAM_INVALID_RESPONSE",
            "Vision capture model returned unparseable output",
            502,
          );
        }
        if (capture.captureIntent === "reject") {
          releaseVisionQuota();
        } else {
          commitVisionQuota();
        }
        finishLog({
          status: "success",
          response: {
            stage: "vision_capture",
            outcome: capture.captureIntent,
            captureIntent: capture.captureIntent,
            imageType: capture.imageType,
            imageCount,
            confidence: capture.confidence,
            transactionCount: capture.billing.transactions.length,
            taskCount: capture.tasks.length,
            hasThought: capture.thought !== null,
          },
          usage: result?.usage ?? null,
        });
        return context.json({
          ok: true,
          capture,
          guards,
          automationPolicy: {
            autoCommitAllowed: config.visionAutomation.autoCommitAllowed,
            policyVersion: config.visionAutomation.policyVersion,
          },
        });
      },
    }),
  );
}
