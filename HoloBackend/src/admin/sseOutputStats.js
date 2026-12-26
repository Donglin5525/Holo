/// 流式输出的脱敏观测量（2026-12-25 Qwen 关闭思考后正文混入内部分析的调查）。
/// 只统计正文与思考各多少字、发起了几次工具调用，不保留任何内容、工具参数或习惯名。
/// 随 ai_call_logs 独立列落库（迁移 44）。注意：思考字段「不存在」与「存在但 0 字」都记 0，
/// 只有大于 0 才是「模型输出了思考内容」的可靠信号。

export function createSseStats() {
  return { contentLength: 0, reasoningLength: 0, sawReasoningField: false, toolCallCount: 0 };
}

/**
 * 累加一个 delta 分片。工具调用以带 id 的分片计一次（后续参数分片不带 id）。
 * countContent=false 时正文字数交由调用方另行统计（同一份正文不能两边各加一次）。
 */
export function accumulateSseStats(stats, delta, { countContent = true } = {}) {
  if (!delta || typeof delta !== "object") return;
  if (countContent && typeof delta.content === "string") stats.contentLength += delta.content.length;
  if ("reasoning_content" in delta) stats.sawReasoningField = true;
  if (typeof delta.reasoning_content === "string") stats.reasoningLength += delta.reasoning_content.length;
  if (Array.isArray(delta.tool_calls)) {
    stats.toolCallCount += delta.tool_calls.filter((call) => typeof call?.id === "string" && call.id).length;
  }
}

/** 累加一个 SSE 透传块（一块可能含多个 data: 帧；半截帧或非 JSON 行跳过，不影响透传）。 */
export function measureSseChunk(stats, chunk) {
  for (const frame of chunk.split("\n\n")) {
    const dataLine = frame.split("\n").find((line) => line.startsWith("data:"));
    if (!dataLine || dataLine.includes("[DONE]")) continue;
    try {
      accumulateSseStats(stats, JSON.parse(dataLine.slice("data:".length).trim())?.choices?.[0]?.delta);
    } catch {
      // 半截帧或非 JSON 行：跳过
    }
  }
}
