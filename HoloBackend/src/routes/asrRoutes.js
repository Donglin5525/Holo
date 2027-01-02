import { randomUUID } from "node:crypto";
import { createErrorResponse, GatewayError } from "../errors.js";
import { normalizeChineseNumbers } from "../chineseNumberConverter.js";
import { QUOTA_TYPES } from "../usage/quotaPolicy.js";

export function registerAsrRoutes(app, deps) {
  const {
    config,
    entitlementResolver,
    usageStore,
    quotaActionLedgerStore,
    adminLogStore,
    captureAiCallLogs,
    asrProvider,
    sharingGeneration,
    getDeviceId,
    getSessionId,
    isUploadedFile,
    resolveAudioDurationSeconds,
    validateAsrDuration,
    normalizedActionId,
    resolveQuotaMode,
    quotaExceededError,
    commitQuota,
    releaseQuota,
    serializeError,
  } = deps;

  app.post("/v1/asr/transcriptions", async (context) => {
    let quotaReservation = null;
    try {
      const deviceId = await getDeviceId(context, config);
      const formData = await context.req.formData();
      const audio = formData.get("audio");
      if (!isUploadedFile(audio)) {
        throw new GatewayError("INVALID_REQUEST", "audio file is required", 400);
      }

      if (audio.size > config.limits.asrMaxBytes) {
        throw new GatewayError("AUDIO_TOO_LARGE", "Audio file is too large", 413);
      }

      const audioBuffer = await audio.arrayBuffer();
      const entitlement = entitlementResolver.resolve(deviceId, sharingGeneration(context));
      const durationSeconds = resolveAudioDurationSeconds(
        formData.get("durationSeconds")?.toString(),
        audioBuffer,
      );
      validateAsrDuration(entitlement.tier, durationSeconds);

      const usage = usageStore.consume({
        deviceId,
        purpose: "asr",
        minuteLimit: config.limits.asrRequestsPerMinute,
        dailyLimit: config.limits.asrRequestsPerDay,
      });
      if (!usage.allowed) {
        throw new GatewayError("RATE_LIMITED", "Device rate limit exceeded", 429);
      }

      quotaReservation = {
        subjectId: entitlement.usageSubjectId,
        tier: entitlement.tier,
        quotaType: QUOTA_TYPES.asr,
        actionId: normalizedActionId(formData.get("usageActionId")?.toString()) ?? randomUUID(),
        durationSeconds,
        mode: resolveQuotaMode(context, config),
      };
      const reservation = quotaActionLedgerStore.reserve(quotaReservation);
      if (!reservation.allowed) {
        quotaReservation = null;
        throw quotaExceededError(reservation);
      }
      quotaReservation = {
        ...quotaReservation,
        actionId: reservation.actionId,
        cost: reservation.cost,
        periodKey: reservation.periodKey,
        ownerToken: reservation.ownerToken ?? null,
      };
      context.header("X-Holo-Quota-Type", QUOTA_TYPES.asr);

      const logId = captureAiCallLogs
        ? adminLogStore.startAiCall({
            deviceId,
            purpose: "asr_transcription",
            sessionId: getSessionId(context),
            provider: "dashscope",
            model: config.asr.model,
            stream: false,
            asrFileType: audio.type,
            request: { asr: true },
          })
        : null;

      try {
        const rawContextHint = formData.get("contextHint")?.toString()?.trim() ?? "";
        const contextHint = rawContextHint ? rawContextHint.slice(0, 600) : null;
        const result = await asrProvider.transcribe({
          audio: audioBuffer,
          fileName: audio.name,
          mimeType: audio.type,
          locale: formData.get("locale")?.toString() ?? null,
          contextHint,
          signal: context.req.raw.signal,
        });
        const asrSource = formData.get("source")?.toString() ?? null;
        const preservesQuantityInput = asrSource === "chat" && context.req.header("x-holo-intent-quantity") === "1";
        if (
          config.asr.chineseNumberConversionEnabled &&
          (asrSource === null || asrSource === "chat") &&
          !preservesQuantityInput &&
          typeof result.text === "string"
        ) {
          result.text = normalizeChineseNumbers(result.text);
        }
        if (logId) {
          const transcriptText = result.text ?? JSON.stringify(result);
          adminLogStore.finishAiCall(logId, {
            status: "success",
            response: result,
            asrResultLength: transcriptText.length,
          });
        }
        commitQuota(quotaActionLedgerStore, quotaReservation);
        return context.json(result);
      } catch (error) {
        if (logId) {
          adminLogStore.finishAiCall(logId, {
            status: "error",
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
}
