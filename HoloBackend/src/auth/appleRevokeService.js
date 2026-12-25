import { SignJWT, importPKCS8 } from "jose";

const APPLE_REVOKE_URL = "https://appleid.apple.com/auth/revoke";
const APPLE_TOKEN_URL = "https://appleid.apple.com/auth/oauth2/token";
const APPLE_AUDIENCE = "https://appleid.apple.com";
// client_secret 有效期上限 6 个月
const CLIENT_SECRET_TTL_SECONDS = 15777000;
// 单次调用 Apple 的总时限。超时抛 APPLE_REQUEST_TIMEOUT，由路由转成 502，客户端据此提示重试。
const DEFAULT_REQUEST_TIMEOUT_MS = 8000;

export function createAppleRevokeService(options = {}) {
  const teamId = options.teamId ?? "";
  const keyId = options.keyId ?? "";
  const clientId = options.clientId ?? "";
  const privateKeyPem = normalizePem(options.privateKeyPem ?? "");
  const fetchImpl = options.fetch ?? fetch;
  // 换取与撤销都是删除账号时用户在等的一步：到点即失败，不让请求无限挂着
  const requestTimeoutMs = Number.isFinite(options.requestTimeoutMs) && options.requestTimeoutMs > 0
    ? options.requestTimeoutMs
    : DEFAULT_REQUEST_TIMEOUT_MS;

  function isConfigured() {
    return Boolean(teamId && keyId && clientId && privateKeyPem);
  }

  async function buildClientSecret(now = new Date(), overrideClientId = "") {
    const effectiveClientId = overrideClientId || clientId;
    if (!teamId || !keyId || !effectiveClientId || !privateKeyPem) {
      throw new Error("Apple revoke credentials are not configured");
    }
    const key = await importPKCS8(privateKeyPem, "ES256");
    const issuedAt = Math.floor(now.getTime() / 1000);
    return new SignJWT({})
      .setProtectedHeader({ alg: "ES256", kid: keyId })
      .setIssuer(teamId)
      .setIssuedAt(issuedAt)
      .setExpirationTime(issuedAt + CLIENT_SECRET_TTL_SECONDS)
      .setAudience(APPLE_AUDIENCE)
      .setSubject(effectiveClientId)
      .sign(key);
  }

  // P02（2026-10-04 体检）：撤销接口只认 access/refresh token——此前误传
  // identity token + id_token hint，撤销从未真正生效。现在撤销一律用
  // 登录时授权码换来的 refresh token（见 exchangeAuthorizationCode）。
  async function revoke(refreshToken, options = {}) {
    if (typeof refreshToken !== "string" || refreshToken.length === 0) {
      throw new Error("Apple refresh token is required");
    }
    const effectiveClientId = options.clientId || clientId;
    if (!teamId || !keyId || !effectiveClientId || !privateKeyPem) {
      throw new Error("APPLE_REVOKE_NOT_CONFIGURED");
    }
    const clientSecret = await buildClientSecret(new Date(), effectiveClientId);
    const body = new URLSearchParams({
      client_id: effectiveClientId,
      client_secret: clientSecret,
      token: refreshToken,
      token_type_hint: "refresh_token",
    });
    const response = await fetchApple(APPLE_REVOKE_URL, body);
    if (!response.ok) {
      throw new Error(`Apple revoke failed with status ${response.status}`);
    }
    return { ok: true };
  }

  // 登录时用授权码换 token 对（TN3194：账号删除撤销链路的凭证来源）。
  // refresh_token 长期有效且可撤销，由 appleTokenStore 加密留存。
  async function exchangeAuthorizationCode(authorizationCode, options = {}) {
    if (typeof authorizationCode !== "string" || authorizationCode.length === 0) {
      throw new Error("Apple authorization code is required");
    }
    const effectiveClientId = options.clientId || clientId;
    if (!teamId || !keyId || !effectiveClientId || !privateKeyPem) {
      throw new Error("APPLE_REVOKE_NOT_CONFIGURED");
    }
    const clientSecret = await buildClientSecret(new Date(), effectiveClientId);
    const body = new URLSearchParams({
      grant_type: "authorization_code",
      code: authorizationCode,
      client_id: effectiveClientId,
      client_secret: clientSecret,
    });
    const response = await fetchApple(APPLE_TOKEN_URL, body);
    if (!response.ok) {
      throw new Error(`Apple token exchange failed with status ${response.status}`);
    }
    const payload = await response.json();
    if (typeof payload.refresh_token !== "string" || payload.refresh_token.length === 0) {
      throw new Error("Apple token exchange returned no refresh token");
    }
    return { refreshToken: payload.refresh_token };
  }

  /// 总时限由本服务自己兜底：既给 fetch 传中止信号，也用计时器兜住不认信号的实现。
  async function fetchApple(url, body) {
    let timer;
    const deadline = new Promise((_, reject) => {
      timer = setTimeout(() => reject(Object.assign(new Error("APPLE_REQUEST_TIMEOUT"), { code: "APPLE_REQUEST_TIMEOUT" })), requestTimeoutMs);
    });
    try {
      return await Promise.race([
        fetchImpl(url, {
          method: "POST",
          headers: { "Content-Type": "application/x-www-form-urlencoded" },
          body: body.toString(),
          signal: AbortSignal.timeout(requestTimeoutMs),
        }),
        deadline,
      ]);
    } finally {
      clearTimeout(timer);
    }
  }

  return { revoke, exchangeAuthorizationCode, buildClientSecret, isConfigured };
}

// .p8 的 PEM 存环境变量时换行常被转成字面 \n，这里还原成真实换行
function normalizePem(value) {
  return value.replace(/\\n/g, "\n").trim();
}
