// customFetch 必须从 jose 导入取用：它是包内 unique symbol，不等于 Symbol.for("jose.customFetch")
//（2026-12-19 实测，用全局符号注册会静默失效、包装形同没加）。
import { createLocalJWKSet, createRemoteJWKSet, customFetch, jwtVerify } from "jose";

const APPLE_ISSUER = "https://appleid.apple.com";
const APPLE_JWKS_URL = "https://appleid.apple.com/auth/keys";

/**
 * Apple 身份校验失败的固定原因枚举（B1a，2026-12-19）。
 * 低基数、可安全落日志：只描述「哪一步没过」，不含任何凭证内容。
 * 之前所有失败都被压成同一个 401 INVALID_APPLE_IDENTITY，线上无法区分
 * 「凭证过期」「受众不符」「Apple 公钥服务不可达」——历史 12 次 401 因此无法归因。
 */
export const APPLE_IDENTITY_FAILURE = Object.freeze({
  /** 请求体里没带 identityToken */
  TOKEN_MISSING: "apple_token_missing",
  /** 不是合法的 JWT 结构 */
  TOKEN_MALFORMED: "apple_token_malformed",
  /** exp 已过（保存的旧凭证被重提是最常见来源） */
  TOKEN_EXPIRED: "apple_token_expired",
  /** aud 不在配置的 clientIds 白名单内 */
  AUDIENCE_MISMATCH: "apple_audience_mismatch",
  /** iss 不是 Apple */
  ISSUER_MISMATCH: "apple_issuer_mismatch",
  /** 签名不匹配或 kid 不在 Apple 公钥集内 */
  SIGNATURE_INVALID: "apple_signature_invalid",
  /** 令牌里没有 sub */
  SUBJECT_MISSING: "apple_subject_missing",
  /** 取 Apple 公钥暂不可用——外部依赖故障，不是凭证问题，调用方应按临时不可用处理 */
  KEY_UNAVAILABLE: "apple_key_unavailable",
  /** 归不进以上任何一类的未知错误；保留原样不猜 */
  UNKNOWN: "apple_identity_unknown",
});

/**
 * 带 reason 的校验错误。仍是 Error 子类：
 * 旧调用方的 `catch {}` 把它转成 INVALID_APPLE_IDENTITY 401 的行为完全不变，
 * 新调用方（appleDeviceLinkService）读 reason 做分类与观测。
 * message 只放固定文案——禁止拼入令牌、声明内容或底层异常原文。
 */
export class AppleIdentityError extends Error {
  constructor(reason, message = "Apple identity verification failed", { cause = null } = {}) {
    super(message);
    this.name = "AppleIdentityError";
    this.reason = reason;
    /** 仅临时故障为 true；调用方据此走「暂不可用」分支，绝不放行 */
    this.isTransient = reason === APPLE_IDENTITY_FAILURE.KEY_UNAVAILABLE;
    /** 原始底层错误只留在进程内供调试，不进日志 */
    this.cause = cause;
  }
}

export function createAppleIdentityVerifier(options = {}) {
  const clientIds = uniqueStrings(options.clientIds ?? []);
  if (clientIds.length === 0) {
    throw new Error("Apple client IDs are required");
  }

  const keySet = options.jwks
    ? createLocalJWKSet(options.jwks)
    : createRemoteJWKSet(new URL(options.jwksURL ?? APPLE_JWKS_URL), {
        // 取公钥的网络失败默认抛裸 TypeError("fetch failed")，与「凭证伪造」
        // 在错误类型上无法区分。在这里把它标记成临时故障，分类才有依据。
        [customFetch]: options.fetch
          ? wrapFetch(options.fetch)
          : wrapFetch(globalThis.fetch),
      });
  const issuer = options.issuer ?? APPLE_ISSUER;
  const now = options.now ?? (() => new Date());

  return {
    async verify(identityToken) {
      if (typeof identityToken !== "string" || identityToken.length === 0) {
        throw new AppleIdentityError(APPLE_IDENTITY_FAILURE.TOKEN_MISSING);
      }

      let payload;
      try {
        ({ payload } = await jwtVerify(identityToken, keySet, {
          algorithms: ["RS256"],
          issuer,
          audience: clientIds,
          currentDate: now(),
        }));
      } catch (error) {
        throw classify(error);
      }

      if (typeof payload.sub !== "string" || payload.sub.length === 0) {
        throw new AppleIdentityError(APPLE_IDENTITY_FAILURE.SUBJECT_MISSING);
      }

      const audience = Array.isArray(payload.aud) ? payload.aud[0] : payload.aud;
      return {
        sub: payload.sub,
        audience,
      };
    },
  };
}

/** 按 jose 实测的错误码归类（jose 6.x：ERR_JWT_EXPIRED / ERR_JWT_CLAIM_VALIDATION_FAILED 等）。 */
function classify(error) {
  if (error instanceof AppleIdentityError) return error;

  switch (error?.code) {
    case "ERR_JWT_EXPIRED":
      return new AppleIdentityError(APPLE_IDENTITY_FAILURE.TOKEN_EXPIRED, undefined, { cause: error });
    case "ERR_JWT_CLAIM_VALIDATION_FAILED":
      if (error.claim === "aud") {
        return new AppleIdentityError(APPLE_IDENTITY_FAILURE.AUDIENCE_MISMATCH, undefined, { cause: error });
      }
      if (error.claim === "iss") {
        return new AppleIdentityError(APPLE_IDENTITY_FAILURE.ISSUER_MISMATCH, undefined, { cause: error });
      }
      return new AppleIdentityError(APPLE_IDENTITY_FAILURE.UNKNOWN, undefined, { cause: error });
    case "ERR_JWS_SIGNATURE_VERIFICATION_FAILED":
    case "ERR_JWKS_NO_MATCHING_KEY":
      return new AppleIdentityError(APPLE_IDENTITY_FAILURE.SIGNATURE_INVALID, undefined, { cause: error });
    case "ERR_JWS_INVALID":
    case "ERR_JWT_INVALID":
      return new AppleIdentityError(APPLE_IDENTITY_FAILURE.TOKEN_MALFORMED, undefined, { cause: error });
    // 公钥端点返回了 200 但内容不是合法 JWKS：是 Apple 侧数据问题，不是令牌问题
    case "ERR_JWKS_INVALID":
      return new AppleIdentityError(APPLE_IDENTITY_FAILURE.KEY_UNAVAILABLE, undefined, { cause: error });
    default:
      return new AppleIdentityError(APPLE_IDENTITY_FAILURE.UNKNOWN, undefined, { cause: error });
  }
}

/**
 * 把取公钥的网络失败标记为 KEY_UNAVAILABLE。
 * 实测（jose 6.2.3）：fetch 抛出的错误会被 remoteJWKSet 原样向外透出，
 * classify() 识别到 AppleIdentityError 实例直接放行，不被改写成 UNKNOWN。
 */
function wrapFetch(fetchImpl) {
  return async (...args) => {
    let response;
    try {
      response = await fetchImpl(...args);
    } catch (error) {
      throw new AppleIdentityError(APPLE_IDENTITY_FAILURE.KEY_UNAVAILABLE, undefined, { cause: error });
    }
    if (!response.ok) {
      // Apple 公钥端点返回非 2xx：同样不是凭证问题
      throw new AppleIdentityError(APPLE_IDENTITY_FAILURE.KEY_UNAVAILABLE);
    }
    return response;
  };
}

function uniqueStrings(values) {
  return [...new Set(values.map((value) => String(value).trim()).filter(Boolean))];
}
