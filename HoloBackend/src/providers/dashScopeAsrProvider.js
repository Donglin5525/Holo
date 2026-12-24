import WebSocket from "ws";
import { randomUUID } from "node:crypto";

import { GatewayError } from "../errors.js";

export function createDashScopeAsrProvider(config) {
  return {
    async transcribe(input) {
      if (!config.dashscopeApiKey) {
        throw new GatewayError("UPSTREAM_AUTH_FAILED", "DashScope API key is not configured", 503);
      }

      const rawBuffer = Buffer.from(input.audio);
      const pcm = extractPCM(rawBuffer);
      if (pcm.byteLength === 0) {
        throw new GatewayError("EMPTY_TRANSCRIPT", "Audio is empty", 400);
      }

      const options = {
        signal: input.signal ?? null,
        timeoutMs: input.timeoutMs ?? 60_000,
        contextHint: sanitizeContextHint(input.contextHint),
      };

      const modelName = String(config.model ?? "");
      const useHttp = Boolean(config.dashscopeHttpURL) && !modelName.includes("realtime");
      const transcript = useHttp
        ? await transcribeWithHttp(config, rawBuffer, input.locale, options)
        : await transcribeWithWebSocket(config, pcm, input.locale, options);

      return {
        text: transcript,
        provider: "dashscope",
        duration: null,
        confidence: null,
      };
    },
  };
}

/**
 * 走 DashScope 原生多模态生成 HTTP 接口（qwen3-asr-flash 非实时高精度版）。
 * - 老版本客户端若上传裸 PCM，自动补 44 字节标准 WAV 头再 base64 编码；
 * - 默认开启 enable_itn + enable_lid（不强锁纯中文以支持中英自然混说）；
 * - 可选 contextHint 作为 system 上下文提示词偏置专有名词；
 * - 客户端取消信号与超时统一通过 AbortController 传给 fetch，确保及时释放连接与额度预留。
 */
async function transcribeWithHttp(config, rawBuffer, locale, { signal = null, timeoutMs = 60_000, contextHint = null } = {}) {
  if (signal?.aborted) {
    throw abortError(signal);
  }

  const wavBuffer = ensureWavBuffer(rawBuffer, Number(config.sampleRate ?? 16_000));
  const dataUri = `data:audio/wav;base64,${wavBuffer.toString("base64")}`;

  const messages = [];
  if (contextHint) {
    messages.push({
      role: "system",
      content: [{ text: contextHint }],
    });
  }
  messages.push({
    role: "user",
    content: [{ audio: dataUri }],
  });

  const asrOptions = {
    enable_itn: config.enableItn !== false,
  };
  const autoLanguage = config.autoLanguage !== false;
  if (autoLanguage) {
    asrOptions.enable_lid = true;
  } else {
    asrOptions.language = normalizedLanguage(locale ?? config.language);
  }

  const controller = new AbortController();
  let timedOut = false;
  const timeout = setTimeout(() => {
    timedOut = true;
    controller.abort();
  }, timeoutMs);
  const onClientAbort = () => controller.abort(signal.reason);
  signal?.addEventListener("abort", onClientAbort, { once: true });

  try {
    const response = await fetch(config.dashscopeHttpURL, {
      method: "POST",
      headers: {
        authorization: `Bearer ${config.dashscopeApiKey}`,
        "content-type": "application/json",
      },
      body: JSON.stringify({
        model: config.model,
        input: { messages },
        parameters: { asr_options: asrOptions },
      }),
      signal: controller.signal,
    });

    const payload = await response.json().catch(() => null);
    if (!response.ok) {
      if (response.status === 401 || response.status === 403) {
        throw new GatewayError("UPSTREAM_AUTH_FAILED", payload?.message ?? "DashScope ASR auth failed", 503);
      }
      if (response.status === 429) {
        throw new GatewayError("RATE_LIMITED", payload?.message ?? "DashScope ASR rate limited", 429);
      }
      throw new GatewayError("MODEL_UNAVAILABLE", payload?.message ?? `DashScope ASR error (${response.status})`, 503);
    }

    const transcript = extractHttpTranscript(payload);
    if (!transcript) {
      throw new GatewayError("EMPTY_TRANSCRIPT", "Empty transcript", 422);
    }
    return transcript;
  } catch (error) {
    if (error instanceof GatewayError) throw error;
    if (signal?.aborted) throw abortError(signal);
    if (timedOut) throw new GatewayError("UPSTREAM_TIMEOUT", "DashScope ASR timed out", 504);
    throw new GatewayError("MODEL_UNAVAILABLE", "DashScope ASR network error", 503);
  } finally {
    clearTimeout(timeout);
    signal?.removeEventListener("abort", onClientAbort);
  }
}

function extractHttpTranscript(payload) {
  const content = payload?.output?.choices?.[0]?.message?.content;
  if (typeof content === "string") {
    return content.trim();
  }
  if (Array.isArray(content)) {
    return content
      .map((part) => (typeof part?.text === "string" ? part.text : ""))
      .join("")
      .trim();
  }
  return "";
}

function sanitizeContextHint(raw) {
  if (typeof raw !== "string") return null;
  const cleaned = raw.trim().replaceAll(/\s+/g, " ");
  if (!cleaned) return null;
  return cleaned.slice(0, 600);
}

function ensureWavBuffer(buffer, sampleRate = 16_000, channels = 1, bitsPerSample = 16) {
  if (buffer.length > 44 && buffer.subarray(0, 4).toString("ascii") === "RIFF") {
    return buffer;
  }
  const pcmByteCount = buffer.length;
  const byteRate = sampleRate * channels * (bitsPerSample / 8);
  const blockAlign = channels * (bitsPerSample / 8);
  const header = Buffer.alloc(44);
  header.write("RIFF", 0, "ascii");
  header.writeUInt32LE((pcmByteCount + 36) >>> 0, 4);
  header.write("WAVE", 8, "ascii");
  header.write("fmt ", 12, "ascii");
  header.writeUInt32LE(16, 16);
  header.writeUInt16LE(1, 20);
  header.writeUInt16LE(channels, 22);
  header.writeUInt32LE(sampleRate, 24);
  header.writeUInt32LE(byteRate, 28);
  header.writeUInt16LE(blockAlign, 32);
  header.writeUInt16LE(bitsPerSample, 34);
  header.write("data", 36, "ascii");
  header.writeUInt32LE(pcmByteCount >>> 0, 40);
  return Buffer.concat([header, buffer]);
}

/**
 * 走 DashScope 实时语音识别 WebSocket。
 *
 * 2026-12-22 P2-09：接入客户端取消信号（signal）。此前客户端断开后服务端照旧把整段音频
 * 推给上游并等到结果或 60 秒超时——连接、计时器都在白等。现在：
 * - 连接前已取消：直接结束，不建连接；
 * - 发送中 / 等结果时取消：立即关闭连接、清计时器、移除监听；
 * - 结果与取消同时发生：只结算一次（先到者生效），连接照样归零；
 * - 供应商异常关闭：按上游不可用结束，不留悬挂的 Promise。
 */
function transcribeWithWebSocket(config, audio, locale, { signal = null, timeoutMs = 60_000 } = {}) {
  return new Promise((resolve, reject) => {
    if (signal?.aborted) {
      reject(abortError(signal));
      return;
    }

    const url = `${config.dashscopeWebSocketURL}?model=${encodeURIComponent(config.model)}`;
    const socket = new WebSocket(url, {
      headers: {
        authorization: `Bearer ${config.dashscopeApiKey}`,
      },
    });
    let isResolved = false;
    const timeout = setTimeout(() => {
      finish(new GatewayError("UPSTREAM_TIMEOUT", "DashScope ASR timed out", 504), null, { terminate: true });
    }, timeoutMs);

    function cleanup() {
      clearTimeout(timeout);
      signal?.removeEventListener("abort", onAbort);
      socket.removeAllListeners();
    }

    function finish(error, value, { terminate = false } = {}) {
      if (isResolved) return;
      isResolved = true;
      cleanup();
      if (socket.readyState === WebSocket.CLOSED) return void (error ? reject(error) : resolve(value));
      // 连接关闭是收尾的一部分：等 close 事件（或直接 terminate）后再结束 Promise
      const done = () => (error ? reject(error) : resolve(value));
      if (terminate && socket.readyState === WebSocket.OPEN) {
        socket.once("close", done);
        socket.terminate();
      } else {
        socket.once("close", done);
        socket.close();
      }
    }

    function onAbort() {
      finish(abortError(signal), null, { terminate: true });
    }
    signal?.addEventListener("abort", onAbort, { once: true });

    socket.on("open", () => {
      // Wait for session.created before sending session.update.
    });

    socket.on("message", (data) => {
      let event;
      try {
        event = JSON.parse(data.toString("utf8"));
      } catch {
        return;
      }

      if (event.type === "error") {
        finish(new GatewayError("MODEL_UNAVAILABLE", event.error?.message ?? "DashScope ASR error", 503));
        return;
      }

      if (event.type === "session.created") {
        socket.send(JSON.stringify(sessionUpdatePayload(config, locale)));
        return;
      }

      if (event.type === "session.updated") {
        for (const chunk of chunkAudio(audio)) {
          if (isResolved) return;
          socket.send(JSON.stringify({
            event_id: eventID(),
            type: "input_audio_buffer.append",
            audio: Buffer.from(chunk).toString("base64"),
          }));
        }
        socket.send(JSON.stringify(eventPayload("input_audio_buffer.commit")));
        socket.send(JSON.stringify(eventPayload("session.finish")));
        return;
      }

      if (event.type === "conversation.item.input_audio_transcription.completed") {
        const transcript = String(event.transcript ?? "").trim();
        if (!transcript) {
          finish(new GatewayError("EMPTY_TRANSCRIPT", "Empty transcript", 422));
          return;
        }
        finish(null, transcript);
        return;
      }

      if (event.type === "conversation.item.input_audio_transcription.failed") {
        finish(new GatewayError("MODEL_UNAVAILABLE", event.error?.message ?? "DashScope ASR failed", 503));
        return;
      }

      if (event.type === "session.finished") {
        finish(new GatewayError("EMPTY_TRANSCRIPT", "No transcript returned", 422));
      }
    });

    socket.on("error", () => {
      finish(new GatewayError("MODEL_UNAVAILABLE", "DashScope ASR network error", 503));
    });

    // 供应商异常关闭（没拿到结果连接就断了）：不留悬挂的 Promise
    socket.on("close", () => {
      if (!isResolved) finish(new GatewayError("MODEL_UNAVAILABLE", "DashScope ASR connection closed", 503));
    });
  });
}

/** 客户端取消统一成受控错误码：与客户端断开的口径一致，额度预留据此释放。 */
function abortError(signal) {
  const error = new GatewayError("CLIENT_ABORTED", "Speech recognition was cancelled by the client", 499);
  error.name = signal?.reason?.name ?? "AbortError";
  return error;
}

function sessionUpdatePayload(config, locale) {
  const autoLanguage = config.autoLanguage === true;
  const normalized = normalizedLanguage(locale ?? config.language);
  const transcription = autoLanguage && (normalized === "zh" || normalized === "en")
    ? {}
    : { language: normalized };
  return {
    event_id: eventID(),
    type: "session.update",
    session: {
      input_audio_format: "pcm",
      sample_rate: config.sampleRate,
      input_audio_transcription: transcription,
      turn_detection: null,
    },
  };
}

function eventPayload(type) {
  return {
    event_id: eventID(),
    type,
  };
}

function normalizedLanguage(locale) {
  const value = String(locale ?? "zh").trim().toLowerCase();
  if (value.startsWith("zh")) return "zh";
  if (value.startsWith("en")) return "en";
  return value || "zh";
}

function chunkAudio(audio, chunkSize = 3200) {
  const chunks = [];
  for (let offset = 0; offset < audio.byteLength; offset += chunkSize) {
    chunks.push(audio.slice(offset, Math.min(offset + chunkSize, audio.byteLength)));
  }
  return chunks;
}

function extractPCM(arrayBuffer) {
  const buffer = Buffer.from(arrayBuffer);
  if (buffer.length <= 44 || buffer.subarray(0, 4).toString("ascii") !== "RIFF") {
    return buffer;
  }

  let index = 12;
  while (index + 8 <= buffer.length) {
    const chunkID = buffer.subarray(index, index + 4).toString("ascii");
    const chunkSize = buffer.readUInt32LE(index + 4);
    const dataStart = index + 8;
    const dataEnd = dataStart + chunkSize;

    if (chunkID === "data" && dataEnd <= buffer.length) {
      return buffer.subarray(dataStart, dataEnd);
    }

    index = dataEnd + (chunkSize % 2);
  }

  return buffer.subarray(44);
}

function eventID() {
  return `event_${randomUUID().replaceAll("-", "")}`;
}
