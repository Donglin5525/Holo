import { createHash } from "node:crypto";

// 后台萃取类请求的「断开不白付」重放缓存（2026-11-27 降本）。
//
// 背景：情境萃取/核验、领域萃取是 iOS 后台批处理，App 切后台或被系统回收时连接断开（nginx 499）。
// 此前断开即取消上游，已处理的输入 token 照付、结果丢弃，游标不动 → 下次同一包原样重发再付一次
//（近 14 天萃取 9%、领域萃取 14% 的调用如此作废）。
// 现在：这些 purpose 断开后让上游算完，成功结果按「设备 + purpose + 模型 + 完整请求」指纹缓存；
// 客户端重发同一包直接命中，不再调模型。同指纹并发请求合并为一次上游调用。
//
// 只放进程内存（含用户内容，不落盘）；TTL 内有效，进程重启即清空——丢缓存只退化为原行为。

export const REPLAYABLE_COMPLETION_PURPOSES = new Set([
  "personal_context_extraction",
  "personal_context_verification",
  "memory_domain_extraction",
]);

const DEFAULT_TTL_MS = 6 * 60 * 60 * 1000;
const DEFAULT_MAX_ENTRIES = 500;

/**
 * 重放缓存的「账号主体」（2026-12-09 想法语义跨设备复用）。
 * 同一主体下的设备共享缓存；不同主体永不互相命中（各前缀不会撞串）。
 * 优先级：apple_sub（同一 Apple ID 的设备互认）→ iCloud 账号哈希（客户端上报）→
 * 已验证购买（originalTransactionId）→ 设备。
 * iCloud 哈希来自客户端请求头 X-Holo-Account-Hint，是未经认证的自报值：只用来分桶，
 * 且命中必须请求内容逐字相同（等于请求者本就持有该内容），伪造它拿不到任何自己没有的数据。
 * apple_sub 排在购买之前，保证「不同 Apple 账号绝不互相命中」：同一张购买凭证若被不同
 * Apple 账号的设备兑换，它们各自按自己的 apple_sub 隔离。
 * entitlement 须是 entitlementResolver.resolve() 的结果（共享会员的设备也带着购买方交易号）。
 */
const ACCOUNT_HINT_PATTERN = /^[0-9a-f]{64}$/;

export function replayAccountSubject({ deviceId, entitlement, appleDeviceLinkStore = null, accountHint = null, sharingGeneration = null }) {
  const appleSub = appleDeviceLinkStore?.getAppleSub(deviceId, sharingGeneration);
  if (appleSub) return `apple:${appleSub}`;
  if (typeof accountHint === "string" && ACCOUNT_HINT_PATTERN.test(accountHint)) {
    return `icloud:${accountHint}`;
  }
  if (entitlement?.originalTransactionId) {
    return `purchase:${entitlement.environment ?? ""}:${entitlement.originalTransactionId}`;
  }
  return `device:${deviceId}`;
}

/**
 * 重放键 = 账号主体 + 用途 + 模型与采样参数 + 完整消息（含服务端 Prompt，即隐含 Prompt 版本）。
 * operationId、时间戳、客户端修订号都不进键：同一证据换 operationId 重发仍命中。
 * namespace（可选）用于把「规则版本」或「试验版本」隔离进键——校验规则或引用机制一变，
 * 旧结果不与新结果互相命中；不传时键值与引入前完全一致。
 */
export function completionReplayKey({ deviceId, subject = null, request, namespace = null }) {
  const parts = [
    subject ?? `device:${deviceId}`,
    request.purpose,
    request.model,
    request.temperature ?? null,
    request.maxTokens ?? null,
    request.reasoningEffort ?? null,
    request.responseFormat ?? null,
    request.messages,
  ];
  if (namespace) parts.push(`namespace:${namespace}`);
  return createHash("sha256").update(JSON.stringify(parts)).digest("hex");
}

export function createCompletionReplayCache({
  ttlMs = DEFAULT_TTL_MS,
  maxEntries = DEFAULT_MAX_ENTRIES,
  now = () => Date.now(),
} = {}) {
  const completed = new Map(); // key → { result, expiresAt, deviceId }；Map 插入序即 LRU 淘汰序
  const inflight = new Map(); // key → { promise, deviceId }

  function readCompleted(key) {
    const entry = completed.get(key);
    if (!entry) return null;
    if (entry.expiresAt <= now()) {
      completed.delete(key);
      return null;
    }
    return entry;
  }

  function store(key, result, deviceId) {
    completed.delete(key);
    completed.set(key, { result, expiresAt: now() + ttlMs, deviceId });
    while (completed.size > maxEntries) {
      completed.delete(completed.keys().next().value);
    }
  }

  /// 返回 { result, source }：source = "upstream" | "cache" | "inflight" | "cross_device"。
  /// 调用方传 deviceId 时，命中「另一台设备」算出的结果（缓存或并发合并）记为 "cross_device"；
  /// 不传则沿用 cache/inflight 两种标签（旧调用口径不变）。
  /// 返回的 result 是深拷贝，调用方可就地修改（输出审核会改写 content）。
  async function run(key, compute, { deviceId = null } = {}) {
    const labelFor = (ownerDeviceId, fallback) =>
      deviceId && ownerDeviceId && ownerDeviceId !== deviceId ? "cross_device" : fallback;

    const cached = readCompleted(key);
    if (cached) {
      return { result: structuredClone(cached.result), source: labelFor(cached.deviceId, "cache") };
    }

    const pending = inflight.get(key);
    if (pending) {
      return {
        result: structuredClone(await pending.promise),
        source: labelFor(pending.deviceId, "inflight"),
      };
    }

    const promise = compute();
    inflight.set(key, { promise, deviceId });
    try {
      const result = await promise;
      store(key, result, deviceId);
      return { result: structuredClone(result), source: "upstream" };
    } finally {
      inflight.delete(key);
    }
  }

  return { run, size: () => completed.size };
}
