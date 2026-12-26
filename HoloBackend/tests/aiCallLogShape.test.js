import test from "node:test";
import assert from "node:assert/strict";
import { createDatabase } from "../src/db/database.js";
import { createAdminLogStore } from "../src/admin/adminLogStore.js";
import { projectResponseMeta } from "../src/admin/aiCallLogProjection.js";
import { accumulateSseStats, createSseStats, measureSseChunk } from "../src/admin/sseOutputStats.js";

// 2026-12-25 脱敏观测：排查「关闭思考后正文混入内部分析」「没调工具却说已记录」时，
// ai_call_logs 需要能按请求回答——思考内容有多少字（大于 0 才说明模型输出了思考内容）、正文多少字、发起了几次工具调用。
// 这些量只记数量，不保留任何内容、工具参数或习惯名。
// 生产默认不开正文采集，response_summary 不落库，所以这三个量走独立列（迁移 44）。

function makeStore() {
  const database = createDatabase({ dbPath: ":memory:" });
  const store = createAdminLogStore({ db: database.db, contentCaptureEnabled: false });
  return { store, db: database.db };
}

test("输出形态走独立列落库：重启后（热缓存为空）仍能按行读出", () => {
  const { store, db } = makeStore();
  const id = store.startAiCall({
    deviceId: "d1",
    purpose: "chat_agent",
    provider: "dashscope",
    model: "qwen3.8-flash",
    stream: true,
    messages: null,
  });
  store.finishAiCall(id, {
    status: "success",
    response: { finishReason: "tool_calls", contentLength: 625, reasoningLength: 0, toolCallCount: 2 },
    usage: { prompt_tokens: 9354, completion_tokens: 625 },
  });

  const row = db.prepare("SELECT id, content_chars, reasoning_chars, tool_call_count, response_summary FROM ai_call_logs ORDER BY id DESC LIMIT 1").get();
  assert.equal(row.content_chars, 625);
  assert.equal(row.reasoning_chars, 0);
  assert.equal(row.tool_call_count, 2);
  assert.equal(row.response_summary, null, "不开正文采集时响应摘要不落库");

  // 新实例的热缓存是空的：只能从库里读
  const restarted = createAdminLogStore({ db, contentCaptureEnabled: false });
  const detail = restarted.get(String(row.id));
  assert.equal(detail.response.contentLength, 625);
  assert.equal(detail.response.reasoningLength, 0);
  assert.equal(detail.response.toolCallCount, 2);
  assert.equal(JSON.stringify(detail).includes("维生素"), false);
});

test("历史行：三列为空时保留响应摘要里自带的字数，不被空值盖掉", () => {
  const { store, db } = makeStore();
  const id = store.startAiCall({ deviceId: "d1", purpose: "chat_agent", provider: "dashscope", model: "m", messages: null });
  store.finishAiCall(id, { status: "success", response: null });
  // 迁移 44 之前写入、或写入时开着正文采集的行：摘要有形态字段，三列为空
  db.prepare("UPDATE ai_call_logs SET response_summary = ?, content_chars = NULL, reasoning_chars = NULL, tool_call_count = NULL")
    .run(JSON.stringify({ status: "success", finishReason: "stop", contentLength: 50, reasoningLength: 12 }));
  const rowId = db.prepare("SELECT id FROM ai_call_logs ORDER BY id DESC LIMIT 1").get().id;
  const detail = createAdminLogStore({ db, contentCaptureEnabled: false }).get(String(rowId));
  assert.equal(detail.response.contentLength, 50);
  assert.equal(detail.response.reasoningLength, 12);
  assert.equal(detail.response.toolCallCount, undefined);
});

test("非流式完整响应里推导工具调用数与思考字数", () => {
  const meta = projectResponseMeta({
    choices: [{
      finish_reason: "tool_calls",
      message: {
        content: "已为「维生素」打卡。",
        reasoning_content: "先看用户做了什么",
        tool_calls: [{ id: "a", type: "function", function: { name: "manage_life_records", arguments: "{}" } }],
      },
    }],
  });
  assert.equal(meta.toolCallCount, 1);
  assert.equal(meta.reasoningLength, "先看用户做了什么".length);
  assert.equal(meta.contentLength, "已为「维生素」打卡。".length);
  // 正文与思考内容本身不进投影
  assert.equal(JSON.stringify(meta).includes("维生素"), false);
  assert.equal(JSON.stringify(meta).includes("先看用户"), false);
});

test("没有工具调用与思考字段时记 0，与流式口径一致", () => {
  const meta = projectResponseMeta({
    choices: [{ finish_reason: "stop", message: { content: "好的。" } }],
  });
  assert.equal(meta.toolCallCount, 0);
  assert.equal(meta.reasoningLength, 0);
});

test("流式透传块：思考字段、正文字数、工具调用次数只数不存", () => {
  const stats = createSseStats();
  // 一块里两帧：半截思考 + 正文开头
  measureSseChunk(stats, [
    'data: {"choices":[{"index":0,"delta":{"reasoning_content":"The user is telling"}}]}',
    "",
    'data: {"choices":[{"index":0,"delta":{"content":"已为「维","reasoning_content":""}}]}',
    "",
    "data: [DONE]",
    "",
  ].join("\n"));
  // 工具调用：首片带 id，后续参数片不带 id，只计一次
  measureSseChunk(stats, 'data: {"choices":[{"index":0,"delta":{"tool_calls":[{"index":0,"id":"call_a","function":{"name":"manage_life_records","arguments":"{\\"action\\":"}}]}}]}\n\n'
    + 'data: {"choices":[{"index":0,"delta":{"tool_calls":[{"index":0,"function":{"arguments":"\\"check_in_habit\\"}"}}]}}]}\n\n'
    + 'data: not-json\n\n');
  // 对象分片（非透传）走同一个累加器，但正文字数由调用方另行统计，这里不重复加
  accumulateSseStats(stats, { content: "生素」打卡。", tool_calls: [{ index: 1, id: "call_b" }] });
  const objectOnly = createSseStats();
  accumulateSseStats(objectOnly, { content: "已为「维生素」打卡。", tool_calls: [{ index: 0, id: "call_c" }] }, { countContent: false });
  assert.equal(objectOnly.contentLength, 0);
  assert.equal(objectOnly.toolCallCount, 1);

  assert.equal(stats.sawReasoningField, true);
  assert.equal(stats.reasoningLength, "The user is telling".length);
  assert.equal(stats.contentLength, "已为「维".length + "生素」打卡。".length);
  assert.equal(stats.toolCallCount, 2);
  assert.equal(JSON.stringify(stats).includes("check_in_habit"), false);
  assert.equal(JSON.stringify(stats).includes("维生素"), false);
});
