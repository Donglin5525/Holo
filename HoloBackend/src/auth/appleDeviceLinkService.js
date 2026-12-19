import { GatewayError } from "../errors.js";
import { AppleIdentityError } from "./appleIdentityVerifier.js";

/**
 * Apple 账号与设备绑定的路由处理模块（B1，2026-12-19）。
 *
 * 职责：把「设备会话校验 → Apple 身份校验 → 条件写入 → 观测计数」收敛到一处，
 * 供 app.js 的 link-device / register-revocation-token 路由各调用一行（接入归 AI1）。
 *
 * 兼容口径（不许顺带翻转）：
 * - 公开错误协议不变：设备会话拒绝原样透传现有 code 与状态；Apple 身份无效仍是
 *   401 INVALID_APPLE_IDENTITY。失败原因只进内部观测，不进响应。
 * - 仅新增两个受控分支：外部依赖故障 503 APPLE_IDENTITY_UNAVAILABLE（不能因此放行）、
 *   迟到旧代次写入 409 APPLE_LINK_STALE（附 currentGeneration 供客户端对齐）。
 * - 旧客户端不带新增请求头时，行为与改动前逐字一致。
 *
 * 日志最小化：观测事件只含低基数标签（方法 / 动作来源 / 结果 / 原因 / 版本）。
 * 禁止出现 identityToken、authorizationCode、refresh token、Apple sub、邮件、完整设备号、
 * 底层异常文本。
 */

/// 客户端声明的动作来源（请求头 x-holo-link-source）；不在表内一律归 unknown，不靠时间邻近猜。
export const APPLE_LINK_SOURCE = Object.freeze({
  NEW_AUTHORIZATION: "new_authorization",
  RESUME: "resume",
  USER_RESTORE: "user_restore",
  REVOCATION_INCIDENTAL: "revocation_incidental",
  SIGN_OUT: "sign_out",
  CREDENTIAL_REVOKED: "credential_revoked",
  ACCOUNT_DELETION: "account_deletion",
  UNKNOWN: "unknown",
});

/// 失败原因（低基数固定枚举）。unknown 保留：归不进既有类别的错误不猜。
export const APPLE_LINK_FAILURE_REASON = Object.freeze({
  DEVICE_SESSION_MISSING: "device_session_missing",
  DEVICE_SESSION_INVALID: "device_session_invalid",
  DEVICE_SESSION_MISMATCH: "device_session_mismatch",
  DEVICE_ATTEST_REQUIRED: "device_attest_required",
  AUTH_UNAVAILABLE: "auth_unavailable",
  APPLE_TOKEN_MISSING: "apple_token_missing",
  APPLE_TOKEN_MALFORMED: "apple_token_malformed",
  APPLE_TOKEN_EXPIRED: "apple_token_expired",
  APPLE_AUDIENCE_MISMATCH: "apple_audience_mismatch",
  APPLE_ISSUER_MISMATCH: "apple_issuer_mismatch",
  APPLE_SIGNATURE_INVALID: "apple_signature_invalid",
  APPLE_SUBJECT_MISSING: "apple_subject_missing",
  APPLE_KEY_UNAVAILABLE: "apple_key_unavailable",
  APPLE_IDENTITY_UNKNOWN: "apple_identity_unknown",
  LINK_WRITE_FAILED: "link_write_failed",
  STALE_GENERATION: "stale_generation",
  UNKNOWN: "unknown",
});

const GENERATION_HEADER = "x-holo-link-generation";
const SOURCE_HEADER = "x-holo-link-source";
const APP_VERSION_HEADER = "x-holo-app-version";
const SOURCE_VALUES = new Set(Object.values(APPLE_LINK_SOURCE));

/// 设备会话类错误码 → 原因。其余 GatewayError 不归类（保持 unknown）。
const DEVICE_SESSION_REASONS = new Map([
  ["DEVICE_SESSION_REQUIRED", APPLE_LINK_FAILURE_REASON.DEVICE_SESSION_MISSING],
  ["INVALID_DEVICE_SESSION", APPLE_LINK_FAILURE_REASON.DEVICE_SESSION_INVALID],
  ["DEVICE_SESSION_MISMATCH", APPLE_LINK_FAILURE_REASON.DEVICE_SESSION_MISMATCH],
  ["APP_ATTEST_REQUIRED", APPLE_LINK_FAILURE_REASON.DEVICE_ATTEST_REQUIRED],
  ["AUTH_UNAVAILABLE", APPLE_LINK_FAILURE_REASON.AUTH_UNAVAILABLE],
]);

const APP_VERSION_PATTERN = /^\d{1,5}(?:\.\d{1,5}){0,3}$/;

export function createAppleDeviceLinkService({
  appleIdentityVerifier,
  appleDeviceLinkStore,
  getDeviceId,
  observe = defaultObserver,
}) {
  /// 进程内低基数计数：键 = 方法|动作来源|结果|原因|版本。供管理端 / C1 指标导出。
  const counters = new Map();

  function emit(event) {
    const key = [event.method, event.action, event.result, event.reason ?? "", event.appVersion].join("|");
    counters.set(key, (counters.get(key) ?? 0) + 1);
    try {
      observe(event);
    } catch {
      // 观测出口失败不得影响绑定主流程
    }
  }

  /// POST /v1/auth/apple/link-device 的处理函数；抛出的 GatewayError 由 createErrorResponse 输出。
  async function handleLinkRequest(context, request) {
    const method = "POST";
    const action = sourceOf(context);
    const appVersion = appVersionOf(context);
    let deviceId;
    try {
      deviceId = await getDeviceId(context);
    } catch (error) {
      emit({ method, action, result: "rejected", reason: deviceSessionReasonOf(error), appVersion });
      throw error;
    }

    let identity;
    try {
      identity = await appleIdentityVerifier.verify(request?.identityToken);
    } catch (error) {
      const reason = identityReasonOf(error);
      if (error instanceof AppleIdentityError && error.isTransient) {
        emit({ method, action, result: "unavailable", reason, appVersion });
        throw new GatewayError(
          "APPLE_IDENTITY_UNAVAILABLE",
          "Apple identity service is temporarily unavailable",
          503,
        );
      }
      emit({ method, action, result: "rejected", reason, appVersion });
      throw new GatewayError("INVALID_APPLE_IDENTITY", "Apple identity token is invalid", 401);
    }

    let write;
    try {
      write = appleDeviceLinkStore.linkIfNewer(deviceId, identity.sub, generationOf(context));
    } catch {
      emit({ method, action, result: "error", reason: APPLE_LINK_FAILURE_REASON.LINK_WRITE_FAILED, appVersion });
      throw new GatewayError("LINK_WRITE_FAILED", "Device link could not be saved", 500);
    }

    if (write.stale) {
      emit({ method, action, result: "stale", reason: APPLE_LINK_FAILURE_REASON.STALE_GENERATION, appVersion });
      throw new GatewayError("APPLE_LINK_STALE", "Device link was superseded by a newer sign-in", 409, {
        currentGeneration: write.currentGeneration,
      });
    }

    emit({ method, action, result: "linked", appVersion });
    context.header("Cache-Control", "no-store");
    return context.json({ ok: true, linked: true });
  }

  /// DELETE /v1/auth/apple/link-device 的处理函数。不读请求体：代次与动作来源走请求头，
  /// 与旧客户端（无 body、无新头）完全兼容。
  async function handleUnlinkRequest(context) {
    const method = "DELETE";
    const action = sourceOf(context);
    const appVersion = appVersionOf(context);
    let deviceId;
    try {
      deviceId = await getDeviceId(context);
    } catch (error) {
      emit({ method, action, result: "rejected", reason: deviceSessionReasonOf(error), appVersion });
      throw error;
    }

    let write;
    try {
      write = appleDeviceLinkStore.unlinkIfNewer(deviceId, generationOf(context));
    } catch {
      emit({ method, action, result: "error", reason: APPLE_LINK_FAILURE_REASON.LINK_WRITE_FAILED, appVersion });
      throw new GatewayError("LINK_WRITE_FAILED", "Device link could not be removed", 500);
    }

    if (write.stale) {
      emit({ method, action, result: "stale", reason: APPLE_LINK_FAILURE_REASON.STALE_GENERATION, appVersion });
      throw new GatewayError("APPLE_LINK_STALE", "Device link was superseded by a newer sign-in", 409, {
        currentGeneration: write.currentGeneration,
      });
    }

    emit({ method, action, result: "unlinked", appVersion });
    context.header("Cache-Control", "no-store");
    return context.json({ ok: true, linked: false });
  }

  /**
   * register-revocation-token 的附带绑定：永不抛错。
   * 缺少或失效的设备会话只「跳过附带绑定」，不得阻断合法的撤销凭证登记；
   * 但跳过必须可见（观测 reason），且绝不作为绕过身份验证的补救路径——
   * identity 必须是调用方已经用同一 verifier 验过的结果。
   */
  async function linkIncidental(context, identity) {
    const method = "POST";
    const action = APPLE_LINK_SOURCE.REVOCATION_INCIDENTAL;
    const appVersion = appVersionOf(context);
    if (!identity?.sub) {
      emit({ method, action, result: "skipped", reason: APPLE_LINK_FAILURE_REASON.APPLE_SUBJECT_MISSING, appVersion });
      return { outcome: "skipped" };
    }
    let deviceId;
    try {
      deviceId = await getDeviceId(context);
    } catch (error) {
      emit({ method, action, result: "skipped", reason: deviceSessionReasonOf(error), appVersion });
      return { outcome: "skipped" };
    }
    let write;
    try {
      write = appleDeviceLinkStore.linkIfNewer(deviceId, identity.sub, generationOf(context));
    } catch {
      emit({ method, action, result: "error", reason: APPLE_LINK_FAILURE_REASON.LINK_WRITE_FAILED, appVersion });
      return { outcome: "error" };
    }
    if (write.stale) {
      emit({ method, action, result: "stale", reason: APPLE_LINK_FAILURE_REASON.STALE_GENERATION, appVersion });
      return { outcome: "stale" };
    }
    emit({ method, action, result: "linked", appVersion });
    return { outcome: "linked" };
  }

  return {
    handleLinkRequest,
    handleUnlinkRequest,
    linkIncidental,
    /// 计数快照：[{ method, action, result, reason, appVersion, count }]，按计数字段只读聚合。
    snapshotCounters() {
      return [...counters.entries()].map(([key, count]) => {
        const [method, action, result, reason, appVersion] = key.split("|");
        return { method, action, result, reason: reason || null, appVersion, count };
      });
    },
  };
}

/// 默认观测出口：一行结构化文本，只含标签。AI1 的公共安全日志接口就绪后替换为公共调用。
function defaultObserver(event) {
  const tags = [
    `method=${event.method}`,
    `action=${event.action}`,
    `result=${event.result}`,
    event.reason ? `reason=${event.reason}` : null,
    `app=${event.appVersion}`,
  ].filter(Boolean);
  console.info(`[apple-device-link] ${tags.join(" ")}`);
}

function sourceOf(context) {
  const value = context.req.header(SOURCE_HEADER);
  return SOURCE_VALUES.has(value) ? value : APPLE_LINK_SOURCE.UNKNOWN;
}

/// 写入代次：仅接受正整数；缺失或非法视作旧客户端（null → 无条件写入）。
function generationOf(context) {
  const raw = context.req.header(GENERATION_HEADER);
  if (raw == null || raw === "") return null;
  if (!/^\d{1,12}$/.test(raw)) return null;
  const value = Number(raw);
  return Number.isSafeInteger(value) && value >= 1 ? value : null;
}

/// 版本标签：只接受数字点分格式并限长，杜绝把任意字符串当标签写进日志。
function appVersionOf(context) {
  const raw = context.req.header(APP_VERSION_HEADER);
  if (typeof raw !== "string") return "unknown";
  const value = raw.trim().slice(0, 24);
  return APP_VERSION_PATTERN.test(value) ? value : "unknown";
}

function deviceSessionReasonOf(error) {
  if (!(error instanceof GatewayError)) return APPLE_LINK_FAILURE_REASON.UNKNOWN;
  return DEVICE_SESSION_REASONS.get(error.code) ?? APPLE_LINK_FAILURE_REASON.UNKNOWN;
}

function identityReasonOf(error) {
  if (error instanceof AppleIdentityError && Object.values(APPLE_LINK_FAILURE_REASON).includes(error.reason)) {
    return error.reason;
  }
  return APPLE_LINK_FAILURE_REASON.APPLE_IDENTITY_UNKNOWN;
}

export const APPLE_DEVICE_LINK_HEADERS = Object.freeze({
  generation: GENERATION_HEADER,
  source: SOURCE_HEADER,
  appVersion: APP_VERSION_HEADER,
});
