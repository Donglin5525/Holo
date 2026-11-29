/**
 * 想法模型调用的总期限。下游收到原有的 AbortError，整理编排可区分
 * 自身超时和客户端取消。一次调用结束后清除计时器和客户端监听。
 */
export function startThoughtModelDeadline(clientSignal, deadlineMs) {
  const controller = new AbortController();
  const cancel = () => controller.abort();
  if (clientSignal?.aborted) {
    cancel();
  } else {
    clientSignal?.addEventListener("abort", cancel, { once: true });
  }
  let expired = false;
  const timer = setTimeout(() => {
    expired = true;
    cancel();
  }, deadlineMs);
  return {
    signal: controller.signal,
    get timedOut() {
      return expired && !clientSignal?.aborted;
    },
    stop() {
      clearTimeout(timer);
      clientSignal?.removeEventListener("abort", cancel);
    },
  };
}

/** 供应商 token 字段转成有限数值，具体业务的取整策略留给相应服务。 */
export function normalizeUpstreamUsage(usage) {
  const input = Number(usage?.prompt_tokens);
  const output = Number(usage?.completion_tokens);
  return {
    inputTokens: Number.isFinite(input) ? input : 0,
    outputTokens: Number.isFinite(output) ? output : 0,
  };
}

/** tokens × 每百万单价（元）即为微元，整次模型调用合计后取整。 */
export function costMicroForUsage(inputTokens, outputTokens, pricing) {
  return Math.round(inputTokens * pricing.inputPerMillionCNY + outputTokens * pricing.outputPerMillionCNY);
}

/**
 * 解析模型输出 JSON：只允许移除外层 markdown 代码围栏一次，然后严格 JSON.parse。
 */
export function parseModelJSON(content) {
  if (typeof content !== "string" || content.trim().length === 0) return null;
  let text = content.trim();
  const fence = text.match(/^```(?:json)?\s*([\s\S]*?)\s*```$/);
  if (fence) {
    text = fence[1].trim();
  }
  try {
    return JSON.parse(text);
  } catch {
    return null;
  }
}
