import { GatewayError } from "../errors.js";

/**
 * 上游失败分类（2026-12-19 后端优化 A2）：适配器是唯一知道「上游到底回了什么」的地方。
 * 此前所有非成功响应一律压成 MODEL_UNAVAILABLE，调用方分不清「模型不存在」（重发多少次
 * 都一样，白烧钱）和「路上抖了一下」（重发一次就好）——线上周期回放连续三轮 400 重试
 * 就是这样来的。
 *
 * 分类只挂在错误对象上：不进 details（不随公开错误协议下发）、不读不存上游响应体。
 * 公开错误码与状态码维持不变。
 */
export const UPSTREAM_FAILURE = Object.freeze({
  DETERMINISTIC: "deterministic", // 请求被上游拒绝（400/404/参数不兼容等），重发无意义
  AUTH: "auth", // 上游鉴权失败（401/403、密钥未配置）
  RATE_LIMITED: "rate_limited", // 上游限流（429），仅在服务端等待时间允许时重试
  TRANSIENT: "transient", // 上游临时故障（5xx、408/409），可有限退避重试
  TIMEOUT: "timeout", // 本端请求超时中止：请求已发出、结果不明
  NETWORK: "network", // 传输层失败（连接被拒/重置、DNS 等），未拿到上游响应
  CLIENT_ABORT: "client_abort", // 调用方（客户端）断开导致的中止
  MALFORMED: "malformed_response", // 上游 200 但响应体不可用
});

/** 非流式调用的默认总上限（从发起到读完正文） */
const TOTAL_TIMEOUT_MS = 60_000;
/** 流式调用未显式给 timeoutMs 时：连续无数据的空闲上限 + 从不重置的宽松总上限 */
const IDLE_TIMEOUT_MS = 60_000;
const STREAM_TOTAL_TIMEOUT_MS = 10 * 60_000;

/** 调用方进入前已取消时用于归一的 AbortError 形状 */
const ABORT_ERROR = Object.assign(new Error("Aborted"), { name: "AbortError" });

/** Retry-After 解析上限：异常超大值不照单全收，交由调用方按自己的等待上限裁决 */
const RETRY_AFTER_CAP_MS = 10 * 60 * 1000;

/** 按上游 HTTP 状态归类（非 2xx）。401/403 与其余状态沿用既有公开错误码。 */
export function classifyUpstreamStatus(status) {
  if (status === 401 || status === 403) {
    return { code: "UPSTREAM_AUTH_FAILED", failureClass: UPSTREAM_FAILURE.AUTH, retryable: false };
  }
  if (status === 429) {
    return { code: "MODEL_UNAVAILABLE", failureClass: UPSTREAM_FAILURE.RATE_LIMITED, retryable: true };
  }
  if (status === 408 || status === 409 || (status >= 500 && status <= 504)) {
    return { code: "MODEL_UNAVAILABLE", failureClass: UPSTREAM_FAILURE.TRANSIENT, retryable: true };
  }
  // 400/402/404/405/413/422…：请求或配置本身有问题，重发多少次结果都一样
  return { code: "MODEL_UNAVAILABLE", failureClass: UPSTREAM_FAILURE.DETERMINISTIC, retryable: false };
}

/** 日志用安全摘要：只含受控枚举与数值。记日志请用它，不要直接记录 error.message。 */
export function describeUpstreamFailure(error) {
  if (!error || typeof error !== "object") return { code: "UPSTREAM_ERROR" };
  const summary = { code: typeof error.code === "string" ? error.code : "UPSTREAM_ERROR" };
  if (Number.isFinite(error.status)) summary.status = error.status;
  if (Number.isInteger(error.upstreamStatus)) summary.upstreamStatus = error.upstreamStatus;
  if (typeof error.failureClass === "string") summary.failureClass = error.failureClass;
  return summary;
}

/** 带分类元数据的网关错误：元数据只在对象属性上，不进 details */
function upstreamError({ code, status, failureClass, retryable, upstreamStatus, retryAfterMs, outcomeUnknown }, message) {
  return Object.assign(new GatewayError(code, message, status), {
    failureClass,
    retryable,
    ...(upstreamStatus !== undefined ? { upstreamStatus } : {}),
    ...(retryAfterMs !== undefined ? { retryAfterMs } : {}),
    ...(outcomeUnknown ? { outcomeUnknown: true } : {}),
  });
}

/** Retry-After：秒数或 HTTP 日期 → 毫秒；无法解析返回 undefined */
function parseRetryAfter(value) {
  if (!value) return undefined;
  const text = String(value).trim();
  if (/^\d+$/.test(text)) return Math.min(Number(text) * 1000, RETRY_AFTER_CAP_MS);
  const at = Date.parse(text);
  if (!Number.isFinite(at)) return undefined;
  return Math.min(Math.max(at - Date.now(), 0), RETRY_AFTER_CAP_MS);
}

/** 供应商能力：显式声明优先；未声明时沿用既有推断（模型名含 qwen → enable_thinking） */
function providerCapabilities(config) {
  const declared = config.capabilities && typeof config.capabilities === "object" ? config.capabilities : {};
  return {
    thinking: typeof declared.thinking === "string" ? declared.thinking : null,
    jsonMode: declared.jsonMode !== false,
  };
}

export function createOpenAICompatibleProvider(config) {
  const capabilities = providerCapabilities(config);
  return {
    passesThroughSSE: true,

    // P2：OpenAI 兼容 /embeddings 端点（DashScope compatible-mode / 通义 text-embedding-v3）
    // 返回 { model, vectors }；向量只作客户端候选召回输入，不直接面向用户。
    async embed(request) {
      // 客户端协议允许 16 条；供应商可能更小（通义 V3 最多 10 条），适配器负责拆批。
      const batchSize = config.embeddingBatchSize ?? 16;
      const vectors = [];
      for (let offset = 0; offset < request.texts.length; offset += batchSize) {
        const texts = request.texts.slice(offset, offset + batchSize);
        const scope = openRequestScope(request.clientSignal, { totalMs: 60_000 });
        try {
          const response = await requestUpstream(config, "/embeddings", scope, {
            model: request.model,
            input: texts,
            ...(request.dimensions ? { dimensions: request.dimensions } : {}),
            encoding_format: "float",
          });
          const json = await readJsonBody(response, scope);
          if (!Array.isArray(json?.data) || json.data.length !== texts.length) {
            throw upstreamError({ code: "MODEL_UNAVAILABLE", status: 503, failureClass: UPSTREAM_FAILURE.MALFORMED, retryable: true }, "Upstream embeddings response malformed");
          }
          const ordered = [...json.data].sort((a, b) => a.index - b.index);
          for (const item of ordered) {
            if (!Array.isArray(item?.embedding) || !item.embedding.every(Number.isFinite)
                || (request.dimensions && item.embedding.length !== request.dimensions)) {
              throw upstreamError({ code: "MODEL_UNAVAILABLE", status: 503, failureClass: UPSTREAM_FAILURE.MALFORMED, retryable: true }, "Upstream embedding vector malformed");
            }
            vectors.push(item.embedding);
          }
        } finally {
          scope.close();
        }
      }
      return {
        model: request.model,
        vectors,
      };
    },

    async complete(request) {
      const scope = openRequestScope(request.clientSignal, { totalMs: request.timeoutMs ?? TOTAL_TIMEOUT_MS });
      try {
        const response = await requestUpstream(config, "/chat/completions", scope, {
          ...buildUpstreamBody(request, capabilities),
          stream: false,
        });
        return await readJsonBody(response, scope);
      } finally {
        scope.close();
      }
    },

    async *stream(request) {
      const upstreamBody = {
        ...buildUpstreamBody(request, capabilities),
        stream: true,
        ...(request.includeUsage ? { stream_options: { include_usage: true } } : {}),
      };
      const scope = openRequestScope(request.clientSignal, streamTimeouts(request.timeoutMs));
      try {
        const response = await requestUpstream(config, "/chat/completions", scope, upstreamBody);

        if (!response.body) {
          throw new GatewayError("MODEL_UNAVAILABLE", "Upstream response has no body", 503);
        }

        const reader = response.body.getReader();
        const decoder = new TextDecoder();
        try {
          while (true) {
            const { done, value } = await readUpstreamChunk(reader, scope);
            if (done) {
              break;
            }
            scope.touch();
            yield decoder.decode(value, { stream: true });
          }
        } finally {
          // 调用方提前 break、抛错或不再拉取：取消 reader 释放上游连接（幂等）
          await releaseReader(reader);
        }
      } finally {
        scope.close();
      }
    },

    /// 用流式从上游拉取，收集完整响应后拼成与非流式 complete 相同的结构返回；时限见 streamTimeouts（覆盖到读完正文）。
    /// 解决非流式请求因长时间无数据传输被中间网络设备在 30s 切断的问题（中国 ECS → deepseek）。
    /// 调用方（app.js）对返回值无感——结构和 complete() 一致。
    async completeViaStream(request) {
      const scope = openRequestScope(request.clientSignal, streamTimeouts(request.timeoutMs));
      let reader = null;
      try {
        const response = await requestUpstream(config, "/chat/completions", scope, {
          ...buildUpstreamBody(request, capabilities),
          // stream_options 让上游在最后一个 chunk 返回 usage，与非流式行为一致
          stream: true,
          stream_options: { include_usage: true },
        });

        if (!response.body) {
          throw new GatewayError("MODEL_UNAVAILABLE", "Upstream response has no body", 503);
        }

        reader = response.body.getReader();
        const decoder = new TextDecoder();
        let buffer = "";
        let contentParts = [];
        let reasoningParts = [];
        const toolCallsByIndex = new Map();
        let finishReason = null;
        let usage = null;
        let sawDone = false;
        // P0-D SSE 可观测性：记录坏帧、空帧、残余 buffer 等异常，不静默吞掉
        let sseStats = {
          totalFrames: 0,
          badFrames: 0,
          emptyFrames: 0,
          hasRemainingBuffer: false,
          doneReceived: false,
          finishReasonReceived: false,
          usageReceived: false,
        };

        while (true) {
          const { done, value } = await readUpstreamChunk(reader, scope);
          if (done) {
            break;
          }
          scope.touch();
          buffer += decoder.decode(value, { stream: true });
          // SSE 按 \n\n 分帧（兼容 CRLF：先统一换行）
          const normalizedBuffer = buffer.replace(/\r\n/g, "\n");
          const frames = normalizedBuffer.split("\n\n");
          buffer = frames.pop(); // 最后一段可能不完整，留到下次
          for (const frame of frames) {
            sseStats.totalFrames++;
            if (!frame.trim()) {
              sseStats.emptyFrames++;
              continue;
            }
            // 一个 SSE event 可以同时包含注释与多行 data；按规范拼接 data 后再解析。
            const payload = extractSSEData(frame);
            if (payload == null) continue;
            if (payload === "[DONE]") {
              sawDone = true;
              sseStats.doneReceived = true;
              continue;
            }
            if (!payload) {
              sseStats.emptyFrames++;
              continue;
            }
            let parsed;
            try {
              parsed = JSON.parse(payload);
            } catch {
              sseStats.badFrames++;
              throw new GatewayError(
                "UPSTREAM_SSE_INVALID_FRAME",
                "Upstream SSE contained an invalid JSON frame",
                502
              );
            }
            const delta = parsed.choices?.[0]?.delta;
            if (delta?.content) contentParts.push(delta.content);
            if (delta?.reasoning_content) reasoningParts.push(delta.reasoning_content);
            if (Array.isArray(delta?.tool_calls)) {
              accumulateToolCallDeltas(toolCallsByIndex, delta.tool_calls);
            }
            if (parsed.choices?.[0]?.finish_reason) {
              finishReason = parsed.choices[0].finish_reason;
              sseStats.finishReasonReceived = true;
            }
            if (parsed.usage) {
              usage = parsed.usage;
              sseStats.usageReceived = true;
            }
          }
        }

        // P0-D：流结束时 flush decoder 并处理残余 buffer，不静默丢弃多字节 UTF-8 尾字节
        const remainingDecoded = decoder.decode(); // flush=true 默认
        if (remainingDecoded) {
          buffer += remainingDecoded;
        }
        // 处理残余 buffer 中可能完整的最后一帧
        const remainingFrame = buffer.trim();
        const remainingPayload = extractSSEData(remainingFrame);
        if (remainingPayload != null) {
          sseStats.hasRemainingBuffer = true;
          if (remainingPayload === "[DONE]") {
            sawDone = true;
            sseStats.doneReceived = true;
          } else if (remainingPayload) {
            try {
              const parsed = JSON.parse(remainingPayload);
              const delta = parsed.choices?.[0]?.delta;
              if (delta?.content) contentParts.push(delta.content);
              if (delta?.reasoning_content) reasoningParts.push(delta.reasoning_content);
              if (Array.isArray(delta?.tool_calls)) {
                accumulateToolCallDeltas(toolCallsByIndex, delta.tool_calls);
              }
              if (parsed.choices?.[0]?.finish_reason) {
                finishReason = parsed.choices[0].finish_reason;
                sseStats.finishReasonReceived = true;
              }
              if (parsed.usage) {
                usage = parsed.usage;
                sseStats.usageReceived = true;
              }
            } catch {
              sseStats.badFrames++;
              throw new GatewayError(
                "UPSTREAM_SSE_INVALID_FRAME",
                "Upstream SSE ended with an invalid JSON frame",
                502
              );
            }
          }
        } else if (remainingFrame) {
          sseStats.hasRemainingBuffer = true;
        }

        // P0-D：内容完整性不确定时返回明确 upstream incomplete/error，
        // 不合成 finish_reason=stop 掩盖异常。
        // 只有在确实收到 finishReason 或 [DONE] 且有内容时才算正常完成。
        const assembledToolCalls = finalizeAccumulatedToolCalls(toolCallsByIndex);
        const hasContent =
          contentParts.length > 0 ||
          reasoningParts.length > 0 ||
          assembledToolCalls.length > 0;
        const streamCompletedNormally =
          (request.purpose === "insight" ? sawDone : finishReason !== null || sawDone) &&
          hasContent &&
          sseStats.badFrames === 0;

        if (finishReason === "length") {
          throw new GatewayError(
            "TRUNCATED_MODEL_RESPONSE",
            "Upstream response hit the output token limit",
            502
          );
        }

        if (!streamCompletedNormally) {
          // 流未正常结束：可能是网络截断、上游坏帧过多、或无内容
          const reasons = [];
          if (!hasContent) reasons.push("no content received");
          if (finishReason === null && !sawDone) reasons.push("no finish_reason or [DONE]");
          if (sseStats.badFrames > 0) reasons.push(`${sseStats.badFrames} bad frames`);
          if (sseStats.hasRemainingBuffer) reasons.push("unprocessed remaining buffer");

          // 即使已有部分内容也不得返回 200：半截 JSON 偶尔恰好可解析，
          // 会把不完整计划伪装成正常完成并永久写入 step 幂等缓存。
          throw new GatewayError(
            "UPSTREAM_SSE_INCOMPLETE",
            `SSE stream incomplete: ${reasons.join(", ")}`,
            502
          );
        }

        return {
          choices: [{
            index: 0,
            message: {
              role: "assistant",
              content: contentParts.length > 0 ? contentParts.join("") : (assembledToolCalls.length > 0 ? null : ""),
              ...(reasoningParts.length > 0 ? { reasoning_content: reasoningParts.join("") } : {}),
              ...(assembledToolCalls.length > 0 ? { tool_calls: assembledToolCalls } : {}),
            },
            finish_reason: finishReason ?? "stop",
          }],
          usage: usage ?? {
            prompt_tokens: 0,
            completion_tokens: 0,
            total_tokens: 0,
          },
          // P0-D 可观测性元数据（非敏感，仅在异常时附加）
          ...(sseStats.badFrames > 0 || sseStats.hasRemainingBuffer ? {
            _sseStats: sseStats,
          } : {}),
        };
      } finally {
        if (reader) await releaseReader(reader);
        scope.close();
      }
    },
  };
}

export function extractSSEData(frame) {
  if (!frame) return null;
  const dataLines = frame
    .replace(/\r\n/g, "\n")
    .split("\n")
    .filter((line) => line.startsWith("data:"))
    .map((line) => line.slice("data:".length).replace(/^ /, ""));
  if (dataLines.length === 0) return null;
  return dataLines.join("\n").trim();
}

/**
 * 读取上游流时区分「客户端已断开」和「本端超时中止」。fetch 在收到响应头后已经返回，
 * 后续 reader.read() 的 AbortError 不经过 requestUpstream 的 catch；若不在这里归一，
 * iOS 系统回收后台任务会被错误统计成 UPSTREAM_ERROR，本端超时也会被误记为断线。
 */
async function readUpstreamChunk(reader, scope) {
  try {
    return await raceScope(reader.read(), scope, "Upstream stream was aborted");
  } catch (error) {
    throw normalizeBodyError(error, scope, "Upstream stream was aborted");
  }
}

/// 让读体与 scope 的中止赛跑：真实 fetch 在中止时会让 read()/json() 拒绝，
/// 这里兜住不响应中止的实现（自定义供应商、桩），保证中止后调用方一定及时得到结果。
/// 迟到的原始结果被吞掉且不会产生未处理 rejection。
function raceScope(promise, scope, timeoutMessage) {
  const signal = scope.signal;
  if (signal.aborted) {
    promise.then(() => {}, () => {});
    throw normalizeBodyError(ABORT_ERROR, scope, timeoutMessage);
  }
  return new Promise((resolve, reject) => {
    const onAbort = () => reject(normalizeBodyError(ABORT_ERROR, scope, timeoutMessage));
    signal.addEventListener("abort", onAbort, { once: true });
    promise.then(
      (value) => { signal.removeEventListener("abort", onAbort); resolve(value); },
      (error) => { signal.removeEventListener("abort", onAbort); reject(error); },
    );
  });
}

/// 取消 reader 并释放锁：幂等；取消失败（流已关闭/出错）不影响调用方的错误归类
async function releaseReader(reader) {
  try {
    await reader.cancel();
  } catch {
    // 流已关闭或已出错：无需再取消
  }
  try {
    reader.releaseLock();
  } catch {
    // 已释放
  }
}

/// 流式请求的时限组合：显式 timeoutMs = 严格总预算（周期回放的任务级 deadline 走这里），
/// 不再另设更短的空闲上限（推理模型首帧前的静默可能较长，不能比调用方给的预算更严）；
/// 未显式给出时 = 60 秒空闲（连续无数据）+ 宽松总上限，避免把「长时间正常输出」误杀。
/// 空闲计时每收到一块数据重置，总预算从不重置。
function streamTimeouts(timeoutMs) {
  if (Number.isFinite(timeoutMs) && timeoutMs > 0) {
    return { totalMs: timeoutMs, idleMs: timeoutMs };
  }
  return { totalMs: STREAM_TOTAL_TIMEOUT_MS, idleMs: IDLE_TIMEOUT_MS };
}

/**
 * 一次上游请求的资源所有者：计时器、外部取消监听、AbortController 都归它管，
 * 由最外层消费者在「消费完毕 / 取消 / 异常退出」时 close()，幂等。
 * - 计时从发起请求起，覆盖到整个响应消费结束；收到响应头不清计时器。
 * - 记录首个中止来源（client / timeout），相撞时先到者决定错误分类。
 * - close() 清定时器、摘监听器，并中止请求以释放未读完的连接。
 */
function openRequestScope(clientSignal, { totalMs, idleMs = null }) {
  const controller = new AbortController();
  let reason = null;
  let closed = false;
  let idleTimer = null;
  let onClientAbort = null;

  const abortWith = (cause) => {
    if (closed || reason) return;
    reason = cause;
    controller.abort();
  };
  if (clientSignal) {
    if (clientSignal.aborted) {
      abortWith("client");
    } else {
      onClientAbort = () => abortWith("client");
      clientSignal.addEventListener("abort", onClientAbort, { once: true });
    }
  }
  const armIdle = () => {
    if (!idleMs) return;
    if (idleTimer) clearTimeout(idleTimer);
    idleTimer = setTimeout(() => abortWith("timeout"), idleMs);
  };
  armIdle();
  const totalTimer = setTimeout(() => abortWith("timeout"), totalMs);

  return {
    signal: controller.signal,
    cause: () => reason,
    touch: armIdle,
    close() {
      if (closed) return;
      closed = true;
      clearTimeout(totalTimer);
      if (idleTimer) clearTimeout(idleTimer);
      if (onClientAbort) clientSignal.removeEventListener("abort", onClientAbort);
      // 已读完的响应上无副作用；未读完时释放连接
      controller.abort();
    },
  };
}

/// 把 fetch / 读体阶段的异常归一为带分类的网关错误。只有 scope 确实被中止时才归中止类，
/// 其余（连接被拒、DNS 等）原样交给调用处归 NETWORK。
function normalizeBodyError(error, scope, timeoutMessage) {
  if (error?.name === "AbortError" || scope.signal.aborted) {
    if (scope.cause() === "client") {
      return upstreamError({ code: "CLIENT_ABORTED", status: 499, failureClass: UPSTREAM_FAILURE.CLIENT_ABORT, retryable: false }, "Client disconnected before completion");
    }
    return upstreamError({ code: "UPSTREAM_TIMEOUT", status: 504, failureClass: UPSTREAM_FAILURE.TIMEOUT, retryable: true, outcomeUnknown: true }, timeoutMessage);
  }
  return error;
}

/// 把流式分片里的 tool_calls 增量按 index 累加成完整调用。
function accumulateToolCallDeltas(toolCallsByIndex, deltas) {
  for (const item of deltas) {
    const idx = Number.isInteger(item?.index) ? item.index : toolCallsByIndex.size;
    let entry = toolCallsByIndex.get(idx);
    if (!entry) {
      entry = {
        id: "",
        type: "function",
        function: { name: "", arguments: "" },
      };
      toolCallsByIndex.set(idx, entry);
    }
    if (typeof item?.id === "string" && item.id) entry.id = item.id;
    if (typeof item?.type === "string" && item.type) entry.type = item.type;
    if (typeof item?.function?.name === "string") entry.function.name += item.function.name;
    if (typeof item?.function?.arguments === "string") entry.function.arguments += item.function.arguments;
  }
}

function finalizeAccumulatedToolCalls(toolCallsByIndex) {
  return [...toolCallsByIndex.entries()]
    .sort((a, b) => a[0] - b[0])
    .map(([, entry]) => entry);
}

/// 构建上游请求体的公共字段。思考档参数按供应商能力构造：providerConfig.capabilities.thinking
/// 可声明 "enable_thinking" | "reasoning_effort" | "none"（none 关闭推理模式，响应从
/// 60-120 秒降到 2-5 秒）；未声明时沿用既有推断——模型名含 qwen 走 enable_thinking，
/// 其余走 reasoning_effort。超时不是请求字段，由 requestUpstream 作为运输参数处理。
function buildUpstreamBody(request, capabilities) {
  const body = {
    model: request.model,
    messages: request.messages,
    temperature: request.temperature,
    max_tokens: request.maxTokens,
  };
  // 按供应商能力构造：声明了不支持 JSON 模式的供应商不带 response_format（不强塞 json_object）
  if (request.responseFormat && capabilities.jsonMode) {
    body.response_format = request.responseFormat;
  }
  const isQwenModel = typeof request.model === "string" && request.model.toLowerCase().includes("qwen");
  const thinking = capabilities.thinking ?? (isQwenModel ? "enable_thinking" : "reasoning_effort");
  if (thinking === "enable_thinking" && typeof request.enableThinking === "boolean") {
    body.enable_thinking = request.enableThinking;
    // 关闭 Qwen 长思维链时不再附带冲突的 reasoning_effort
    if (request.enableThinking && request.reasoningEffort) {
      body.reasoning_effort = request.reasoningEffort;
    }
  } else if (request.reasoningEffort && thinking !== "none") {
    body.reasoning_effort = request.reasoningEffort;
  }
  if (Array.isArray(request.tools) && request.tools.length > 0) {
    body.tools = request.tools;
  }
  if (request.toolChoice !== undefined) {
    body.tool_choice = request.toolChoice;
  }
  if (typeof request.parallelToolCalls === "boolean") {
    body.parallel_tool_calls = request.parallelToolCalls;
  }
  return body;
}

/**
 * 上游请求的唯一出口（chat/completions 与 embeddings 共用）。
 * - timeoutMs 是运输参数，只用于本端计时，不进请求体（此前它被当作 JSON 字段一并发给上游，
 *   严格校验参数的供应商会直接 400）。
 * - 计时与取消由调用方传入的 scope 持有，本函数只负责发起并归一「拿到响应之前」的错误；
 *   响应头返回后 scope 继续存活，直到调用方消费完正文后 close()。
 * - 非成功响应只取状态码与 Retry-After 归类；响应体不读不存，立即取消释放连接。
 */
async function requestUpstream(config, path, scope, body) {
  if (!config.apiKey) {
    throw upstreamError({ code: "UPSTREAM_AUTH_FAILED", status: 503, failureClass: UPSTREAM_FAILURE.AUTH, retryable: false }, "Provider API key is not configured");
  }
  // 调用方进入前已取消：不发请求
  if (scope.signal.aborted && scope.cause() === "client") {
    throw normalizeBodyError(ABORT_ERROR, scope, "Client disconnected before completion");
  }

  try {
    const response = await fetch(`${config.baseURL.replace(/\/$/, "")}${path}`, {
      method: "POST",
      headers: {
        "authorization": `Bearer ${config.apiKey}`,
        "content-type": "application/json",
      },
      body: JSON.stringify(body),
      signal: scope.signal,
    });

    if (!response.ok) {
      const status = response.status;
      const retryAfterMs = status === 429 ? parseRetryAfter(response.headers.get("retry-after")) : undefined;
      // 错误响应体可能回显请求内容：不读不存，取消以释放连接
      try {
        void response.body?.cancel().catch(() => {});
      } catch {
        // 连接释放失败不影响错误归类
      }
      const verdict = classifyUpstreamStatus(status);
      throw upstreamError({
        code: verdict.code,
        status: 503,
        failureClass: verdict.failureClass,
        retryable: verdict.retryable,
        upstreamStatus: status,
        ...(retryAfterMs !== undefined ? { retryAfterMs } : {}),
      }, `Upstream returned ${status}`);
    }

    return response;
  } catch (error) {
    if (error instanceof GatewayError) {
      throw error;
    }
    const normalized = normalizeBodyError(error, scope, "Upstream request timed out");
    if (normalized !== error) throw normalized;
    throw upstreamError({ code: "MODEL_UNAVAILABLE", status: 503, failureClass: UPSTREAM_FAILURE.NETWORK, retryable: true }, "Upstream request failed");
  }
}

/** 上游 200 但响应体不是合法 JSON（网关异常页、空响应等）：归类为可重试的响应异常。
 *  读体途中被本端超时或调用方取消中止的，归中止类，不算格式错。 */
async function readJsonBody(response, scope) {
  try {
    return await raceScope(response.json(), scope, "Upstream body read timed out");
  } catch (error) {
    const normalized = normalizeBodyError(error, scope, "Upstream body read timed out");
    if (normalized !== error) throw normalized;
    throw upstreamError({ code: "MODEL_UNAVAILABLE", status: 502, failureClass: UPSTREAM_FAILURE.MALFORMED, retryable: true }, "Upstream returned a malformed JSON body");
  }
}
