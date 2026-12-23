/**
 * Apple 内购交易验证器（/v1/subscription/sync）。
 *
 * - disabled（默认）：验单未配置，一切交易 503，绝不「装作成功」。
 * - test：调试/内部验收模式，只认字面量 "test-valid" 的合成交易。
 * - production：真实链路，两段验证：
 *     1) 离线验签：客户端上传的 StoreKit 2 交易 JWS（signedTransactionInfo），
 *        用苹果根证书链验签 + bundleId/appAppleId 绑定（SignedDataVerifier）；
 *     2) 在线对账：App Store Server API getTransactionInfo 取权威最新状态
 *        （续订/撤销/退款以苹果为准；Production 查不到回落 Sandbox，覆盖
 *        TestFlight 与 App Store 审核的沙盒购买）。对账通道故障时以离线验签
 *        结果放行（签名可信 + 过期由 entitlementStore 统一判定），不因苹果
 *        接口抖动拒绝刚完成的真实购买。
 *
 * 权益判定口径：productId 必须是 Plus 商品；expiresAt/revokedAt/purchaseDate 原样落
 * subscription_entitlements，过期与撤销的生效判断统一在 entitlementStore.get。
 *
 * 2026-12-22 P1-01：返回值带 purchaseDate（交易在购买链里的顺序依据），并在单笔查询后
 * 再查购买链的订阅状态取最新交易——客户端延迟送达的旧交易不会被当成当前权益。
 */

import { readFileSync } from "node:fs";
import { GatewayError, describeError } from "../errors.js";
import { tierForProductId } from "./productIds.js";
import {
  AppStoreServerAPIClient,
  SignedDataVerifier,
} from "@apple/app-store-server-library";

const ROOT_CERT_PATH = new URL("./certs/AppleRootCA-G3.cer", import.meta.url);

export function createAppleReceiptVerifier(config = {}, deps = {}) {
  const mode = config.appleVerificationMode ?? "disabled";

  if (mode === "test") {
    return {
      async verify(input) {
        return verifyTestTransaction(input);
      },
    };
  }

  if (mode === "production") {
    return createProductionVerifier(config.apple ?? {}, deps);
  }

  return {
    async verify() {
      throw new GatewayError(
        "SUBSCRIPTION_VERIFICATION_UNAVAILABLE",
        "Subscription verification is not configured",
        503,
      );
    },
  };
}

function verifyTestTransaction(input) {
  if (tierForProductId(input.productId) !== "plus") {
    throw new GatewayError("INVALID_PRODUCT_ID", "Product is not supported", 400);
  }
  if (input.signedTransactionInfo !== "test-valid") {
    throw new GatewayError("INVALID_TRANSACTION", "Transaction verification failed", 401);
  }
  if (!input.expiresAt || Number.isNaN(new Date(input.expiresAt).getTime())) {
    throw new GatewayError("INVALID_TRANSACTION", "expiresAt is required", 400);
  }
  return {
    tier: "plus",
    productId: input.productId,
    originalTransactionId: input.originalTransactionId,
    latestTransactionId: input.transactionId,
    environment: input.environment ?? "Sandbox",
    expiresAt: input.expiresAt,
    revokedAt: input.revokedAt ?? null,
    purchaseDate: input.purchaseDate ?? null,
  };
}

/** production 模式：在线验证组件懒加载（首次 verify 才构建），配置缺失表现为 503 而不是启动崩溃。 */
function createProductionVerifier(apple, deps = {}) {
  const allowedBundleIds = uniqueBundleIds(
    apple.bundleIds?.length ? apple.bundleIds : [apple.bundleId],
  );
  if (allowedBundleIds.length === 0) {
    allowedBundleIds.push("com.tangyuxuan.holo-app");
  }

  const makeVerifier =
    deps.makeVerifier ??
    ((environment, bundleId) => {
      const targetBundleId = bundleId || apple.bundleId;
      const targetAppAppleId =
        targetBundleId === "com.tangyuxuan.holo-app.mac"
          ? apple.macAppAppleId
          : apple.appAppleId;
      return new SignedDataVerifier(
        [readFileSync(ROOT_CERT_PATH)],
        true,
        environment,
        targetBundleId,
        targetAppAppleId > 0 ? targetAppAppleId : undefined,
      );
    });

  let verifiers = null;
  let clients = null;
  let clientFactory = null;

  function verifierFor(environment, bundleId) {
    const key = `${bundleId}:${environment}`;
    verifiers ??= {};
    verifiers[key] ??= makeVerifier(environment, bundleId);
    return verifiers[key];
  }

  function clientFor(environment, bundleId) {
    if (!clientFactory) {
      clientFactory = deps.makeClient
        ? deps.makeClient()
        : buildConfiguredClientFactory(apple);
    }
    const key = `${bundleId}:${environment}`;
    clients ??= {};
    clients[key] ??= clientFactory(environment, bundleId);
    return clients[key];
  }

  return {
    async verify(input) {
      const jws = input?.signedTransactionInfo;
      if (!jws || typeof jws !== "string") {
        throw new GatewayError("INVALID_TRANSACTION", "signedTransactionInfo is required", 400);
      }

      const { decoded, bundleId: verifiedBundleId } = await decodeTransaction(jws);
      if (decoded.bundleId && !allowedBundleIds.includes(decoded.bundleId)) {
        throw new GatewayError("INVALID_TRANSACTION", "Transaction verification failed", 401);
      }
      if (tierForProductId(decoded.productId ?? "") !== "plus") {
        throw new GatewayError("INVALID_PRODUCT_ID", "Product is not supported", 400);
      }

      const effectiveBundleId = decoded.bundleId || verifiedBundleId || allowedBundleIds[0];
      const environment = decoded.environment === "Sandbox" ? "Sandbox" : "Production";
      const appleTimeoutMs = positiveMs(deps.appleRequestTimeoutMs, DEFAULT_APPLE_REQUEST_TIMEOUT_MS);
      // client 构建即校验凭据：缺失/配置错误在这里抛 503，
      // 不落入下方「对账通道抖动」的容错兜底
      const primaryClient = clientFor(environment, effectiveBundleId);
      const sandboxFallbackClient =
        environment === "Sandbox" ? null : clientFor("Sandbox", effectiveBundleId);
      let authoritative = decoded;
      let chainClient = primaryClient;
      try {
        let signedInfo;
        try {
          signedInfo = await withAppleTimeout(primaryClient.getTransactionInfo(String(decoded.transactionId)), appleTimeoutMs);
        } catch (error) {
          if (!isNotFound(error) || environment === "Sandbox") {
            throw error;
          }
          // Production 查不到 → 回落 Sandbox（TestFlight / App Store 审核的沙盒购买）
          chainClient = sandboxFallbackClient;
          signedInfo = await withAppleTimeout(
            sandboxFallbackClient.getTransactionInfo(String(decoded.transactionId)),
            appleTimeoutMs,
          );
        }
        const reVerified = await decodeTransaction(signedInfo.signedTransactionInfo, effectiveBundleId);
        authoritative = reVerified.decoded;
      } catch (error) {
        if (isNotFound(error)) {
          // 苹果签名过的交易在两个环境都查不到：无法确认归属，拒绝
          throw new GatewayError("INVALID_TRANSACTION", "Transaction not found on App Store", 401);
        }
        // 对账通道抖动：以离线验签结果放行（过期/撤销的常规判定不受影响）
        // 日志最小化（A1 公共接入约定）：只输出受控描述，不输出原始错误文本
        console.log("[apple-verify] getTransactionInfo 不可用，按离线验签结果放行:", describeError(error));
      }

      // 客户端可能上传的是一条早已过期的旧交易（续费后延迟送达）。单笔查询只能确认
      // 这一条本身；再查整条购买链的订阅状态，取购买时间最新的那条，续费与退款以链为准。
      // 链状态查询失败不影响单笔结果（由 entitlementStore 的乱序比较兜底）。
      if (authoritative.originalTransactionId && typeof chainClient.getAllSubscriptionStatuses === "function") {
        try {
          const latest = await latestChainTransaction(
            chainClient,
            String(authoritative.originalTransactionId),
            effectiveBundleId,
            appleTimeoutMs,
          );
          if (latest) authoritative = latest;
        } catch (error) {
          console.log("[apple-verify] getAllSubscriptionStatuses 不可用，按单笔结果继续:", describeError(error));
        }
      }

      if (!authoritative.expiresDate) {
        throw new GatewayError("INVALID_TRANSACTION", "expiresAt is required", 400);
      }
      return {
        tier: "plus",
        productId: authoritative.productId,
        originalTransactionId: String(authoritative.originalTransactionId ?? decoded.originalTransactionId ?? ""),
        latestTransactionId: String(authoritative.transactionId ?? decoded.transactionId),
        environment: authoritative.environment ?? environment,
        expiresAt: new Date(authoritative.expiresDate).toISOString(),
        revokedAt: authoritative.revocationDate ? new Date(authoritative.revocationDate).toISOString() : null,
        purchaseDate: authoritative.purchaseDate ? new Date(authoritative.purchaseDate).toISOString() : null,
      };
    },
  };

  async function latestChainTransaction(client, originalTransactionId, bundleId, timeoutMs) {
    const status = await withAppleTimeout(client.getAllSubscriptionStatuses(originalTransactionId), timeoutMs);
    const candidates = [];
    for (const group of status?.data ?? []) {
      for (const last of group.lastTransactions ?? []) {
        if (typeof last?.signedTransactionInfo === "string") candidates.push(last.signedTransactionInfo);
      }
    }
    let latest = null;
    for (const jws of candidates) {
      const { decoded } = await decodeTransaction(jws, bundleId);
      if (!latest || Number(decoded.purchaseDate ?? 0) > Number(latest.purchaseDate ?? 0)) latest = decoded;
    }
    return latest;
  }

  async function decodeTransaction(jws, preferredBundleId = null) {
    const hintedBundleId = extractUnverifiedBundleId(jws);
    if (hintedBundleId && !allowedBundleIds.includes(hintedBundleId)) {
      throw new GatewayError("INVALID_TRANSACTION", "Transaction verification failed", 401);
    }
    const candidates = hintedBundleId
      ? [hintedBundleId]
      : (preferredBundleId && allowedBundleIds.includes(preferredBundleId)
          ? [preferredBundleId, ...allowedBundleIds.filter((id) => id !== preferredBundleId)]
          : allowedBundleIds);

    for (const bundleId of candidates) {
      try {
        return {
          decoded: await verifierFor("Production", bundleId).verifyAndDecodeTransaction(jws),
          bundleId,
        };
      } catch {
        try {
          return {
            decoded: await verifierFor("Sandbox", bundleId).verifyAndDecodeTransaction(jws),
            bundleId,
          };
        } catch {
          // 继续尝试下一个允许的 bundleId
        }
      }
    }
    throw new GatewayError("INVALID_TRANSACTION", "Transaction verification failed", 401);
  }
}

const DEFAULT_APPLE_REQUEST_TIMEOUT_MS = 8000;

function positiveMs(value, fallback) {
  const ms = Number(value);
  return Number.isFinite(ms) && ms > 0 ? ms : fallback;
}

/// 苹果接口只给有限等待：超时按「对账不可用」处理，不让一次同步无限挂着。
function withAppleTimeout(promise, timeoutMs) {
  let timer;
  const timeout = new Promise((_, reject) => {
    timer = setTimeout(() => reject(new Error(`APPLE_REQUEST_TIMEOUT after ${timeoutMs}ms`)), timeoutMs);
  });
  return Promise.race([promise, timeout]).finally(() => clearTimeout(timer));
}

function uniqueBundleIds(values) {
  return [...new Set((values ?? []).map((v) => String(v ?? "").trim()).filter(Boolean))];
}

function extractUnverifiedBundleId(jws) {
  const parts = String(jws).split(".");
  if (parts.length !== 3) return null;
  try {
    const json = Buffer.from(parts[1], "base64url").toString("utf8");
    const parsed = JSON.parse(json);
    return typeof parsed?.bundleId === "string" && parsed.bundleId.trim()
      ? parsed.bundleId.trim()
      : null;
  } catch {
    return null;
  }
}

function loadPrivateKey(apple) {
  if (apple.privateKeyPem) {
    return normalizeP8(apple.privateKeyPem);
  }
  if (apple.privateKeyPath) {
    return normalizeP8(readFileSync(apple.privateKeyPath, "utf8"));
  }
  return "";
}

/** 凭据齐备时返回 (environment, bundleId) → AppStoreServerAPIClient 的工厂；缺失时抛 503。 */
function buildConfiguredClientFactory(apple) {
  const privateKey = loadPrivateKey(apple);
  if (!privateKey || !apple.keyId || !apple.issuerId || !apple.bundleId) {
    throw new GatewayError(
      "SUBSCRIPTION_VERIFICATION_UNAVAILABLE",
      "Apple verification credentials are not configured",
      503,
    );
  }
  return (environment, targetBundleId) =>
    new AppStoreServerAPIClient(
      privateKey,
      apple.keyId,
      apple.issuerId,
      targetBundleId || apple.bundleId,
      environment,
    );
}

/** .p8 直接放入环境变量时换行常被转义成字面 \n */
function normalizeP8(pem) {
  return pem.includes("\\n") ? pem.replaceAll("\\n", "\n") : pem;
}

function isNotFound(error) {
  return (
    error?.httpStatusCode === 404 ||
    error?.status === 404 ||
    error?.response?.status === 404 ||
    /404|NOT_FOUND/i.test(error?.message ?? "")
  );
}
