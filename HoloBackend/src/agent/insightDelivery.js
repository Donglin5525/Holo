import { GatewayError } from "../errors.js";
import { extractSSEData } from "../providers/openAICompatibleProvider.js";
import { checkInsightOutput, healthDataAvailable, extractAllowedNumbersFromMaterial } from "./insightOutputValidator.js";

// 直连回放与云任务使用同一校验器。素材来自原始用户消息，不从模型回复推断授权。
export function insightHasHealth(messages) {
  const material = messages.findLast(message => message.role === "user")?.content;
  try {
    return healthDataAvailable(JSON.parse(material)?.health);
  } catch {
    return false;
  }
}

export function insightAllowedNumbers(messages) {
  const material = messages.findLast(message => message.role === "user")?.content;
  if (!material) return null;
  const nums = extractAllowedNumbersFromMaterial(material);
  return nums.length > 0 ? nums : null;
}

function invalid(code = "INVALID_INSIGHT_JSON") {
  throw new GatewayError(code, code, 502);
}

export function validatedInsight(content, finishReason, healthAvailable, allowedNumbers = null) {
  if (finishReason === "length") invalid("TRUNCATED_MODEL_RESPONSE");
  if (finishReason && finishReason !== "stop") invalid();
  const verdict = checkInsightOutput(content, { healthAvailable, allowedNumbers });
  if (!verdict.ok) invalid();
  return verdict.output;
}

// 仅用于直连回放。原始帧不透传、不落盘；限制整条流（含推理、元数据）和最终正文。
export async function collectInsight(provider, request, healthAvailable, recordUsage, allowedNumbers = null) {
  const parts = [];
  let pending = "";
  let scanFrom = 0;
  let bytes = 0;
  let contentBytes = 0;
  let finishReason = null;
  let raw = false;
  let done = false;

  function consume(chunk) {
    if (!chunk || chunk.error || done) invalid();
    if (chunk.usage) recordUsage(chunk.usage);
    const choice = chunk.choices?.[0];
    if (!choice) return;
    const text = choice.delta?.content;
    if (text != null) {
      if (typeof text !== "string" || (finishReason && text)) invalid();
      contentBytes += Buffer.byteLength(text);
      if (contentBytes > 512 * 1024) invalid("TRUNCATED_MODEL_RESPONSE");
      if (text) parts.push(text);
    }
    if (choice.finish_reason) {
      if (finishReason) invalid();
      finishReason = choice.finish_reason;
    }
  }

  function consumeFrame(frame) {
    const payload = extractSSEData(frame);
    if (payload == null) return;
    if (payload === "[DONE]") { done = true; return; }
    let chunk;
    try { chunk = JSON.parse(payload); } catch { invalid(); }
    consume(chunk);
  }

  for await (const chunk of provider.stream(request)) {
    request.clientSignal?.throwIfAborted();
    bytes += Buffer.byteLength(typeof chunk === "string" ? chunk : JSON.stringify(chunk));
    if (bytes > 8 * 1024 * 1024) invalid("TRUNCATED_MODEL_RESPONSE");
    if (typeof chunk !== "string") {
      consume(chunk);
      continue;
    }
    raw = true;
    // 兼容 CRLF 跨块；只有完整事件才交给 JSON 解析。
    pending += chunk;
    const boundary = /\r?\n\r?\n/g;
    boundary.lastIndex = scanFrom;
    let start = 0;
    let match;
    while ((match = boundary.exec(pending))) {
      consumeFrame(pending.slice(start, match.index));
      start = boundary.lastIndex;
    }
    pending = pending.slice(start);
    // 最长分隔符四个字符，保留末尾三位供下一块继续匹配。
    scanFrom = Math.max(0, pending.length - 3);
    if (pending.length > 1024 * 1024) invalid();
  }
  request.clientSignal?.throwIfAborted();
  if (pending.trim()) consumeFrame(pending);
  // 透传上游需收到 DONE；对象型供应商用 finish_reason 标识结束。
  if (raw ? !done : !finishReason) invalid("TRUNCATED_MODEL_RESPONSE");
  return validatedInsight(parts.join(""), finishReason, healthAvailable, allowedNumbers);
}
