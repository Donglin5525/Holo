import test from "node:test";
import assert from "node:assert/strict";
import Database from "better-sqlite3";
import { createHash } from "node:crypto";
import { Hono } from "hono";
import { createBackgroundCostGuard, backgroundSubject, backgroundPathPurpose } from "../src/usage/backgroundCostGuard.js";
import { createCompletionReplayCache, completionReplayKey } from "../src/usage/completionReplayCache.js";
import { createSqliteUsageStore, rateLimitMinuteReset, rateLimitDayReset } from "../src/usage/sqliteUsageStore.js";
import { createInMemoryUsageStore } from "../src/usage/inMemoryUsageStore.js";
import { createThoughtOrganizeBudgetStore } from "../src/thoughts/thoughtOrganizeBudgetStore.js";
import { createThoughtCategoryBriefService } from "../src/thoughts/categoryBriefService.js";
import { createThoughtSemanticRelateService } from "../src/thoughts/semanticRelateService.js";
import { createThoughtTopicInsightService } from "../src/thoughts/topicInsightService.js";
import {
  createThoughtRequestGate,
  readBoundedBody,
  readBoundedJsonRequest,
  readThoughtRequestBody,
  THOUGHT_REQUEST_KINDS,
} from "../src/thoughts/thoughtRequestGate.js";
import {
  THOUGHT_REJECT_REASONS as R,
  THOUGHT_REQUEST_RULES_VERSION,
} from "../src/thoughts/requestRules.js";
import { validateBriefRequest, BRIEF_LIMITS } from "../src/thoughts/categoryBriefSchema.js";
import { validateTopicNameRequest } from "../src/thoughts/topicInsightSchema.js";
import { validateRelateRequest } from "../src/thoughts/semanticRelateSchema.js";
import { createErrorResponse } from "../src/errors.js";
import { loadConfig } from "../src/config.js";

// 想法三入口请求治理（2026-12-19 B2）：
// 边界一致性、分层计数（入口总量 / 非法上限 / 业务桶）、有界读取、重放隔离、预算不泄漏。
// 全部使用合成输入；SENTINEL 用来断言用户内容不出现在日志与错误里。

const SENTINEL = "SENTINEL-用户内容-9f3a";
const han = (n) => "汉".repeat(n);

function briefBody(over = {}) {
  return {
    schemaVersion: 1, operationId: "op-00000000-0000-4000-8000-000000000001", engineVersion: "thought_semantic_v3.2",
    topic: { title: "碎碎念", userDefinition: null, currentBrief: null },
    members: [0, 1, 2].map((i) => ({ ref: `R${i}`, text: `片段${i}`, source: "user" })),
    removals: [], ...over,
  };
}
function relateBody(over = {}) {
  return {
    schemaVersion: 2, operationId: "rel-00000000-0000-4000-8000-000000000001", textRevision: "rev-1", engineVersion: "v3",
    target: { ref: "t1", text: "今晚跑步五公里感觉配速稳了很多" },
    candidates: [{ ref: "c1", title: "跑步训练", representatives: [{ ref: "r1", text: "上周开始记录每次跑步配速" }] }],
    ...over,
  };
}
function nameBody(over = {}) {
  return {
    schemaVersion: 1, operationId: "name-00000000-0000-4000-8000-000000000001", engineVersion: "thought_semantic_v3.2",
    representatives: [{ ref: "R0", text: "今天跑了五公里" }, { ref: "R1", text: "配速比上周快" }], ...over,
  };
}
const OK_BRIEF = JSON.stringify({ brief: { definition: "日常片段与即时感受。", exclusions: ["纯转载"] }, evidence: [{ ref: "R0", quote: "片段0" }] });
const OK_RELATE = JSON.stringify({ decisions: [{
  candidateRef: "c1", relation: "same_thread", quote: "今晚跑步五公里感觉配速稳了很多", rangeUTF16: [0, 15],
  representativeRef: "r1", representativeQuote: "上周开始记录每次跑步配速", sharedSubject: "跑步配速",
}] });
const OK_NAME = JSON.stringify({ name: "跑步训练" });
const completion = (content, usage = { prompt_tokens: 300, completion_tokens: 80 }) => ({
  choices: [{ index: 0, message: { role: "assistant", content }, finish_reason: "stop" }], usage,
});

// ─────────────────────────── A. 校验器边界与原因枚举 ───────────────────────────

function reasonOf(fn) {
  try { fn(); return null; } catch (error) { return error; }
}

test("B23-01 类别定义标题：32/33、emoji、组合字符、CJK 扩展字均按 UTF-16 判定", () => {
  assert.equal(validateBriefRequest(briefBody({ topic: { title: han(32) } })).topic.title.length, 32);
  for (const title of [han(33), han(31) + "📝", han(16) + "👨‍👩‍👧".repeat(16), han(31) + "e\u0301", han(31) + "𠀀"]) {
    const error = reasonOf(() => validateBriefRequest(briefBody({ topic: { title } })));
    assert.equal(error?.status, 400, `应拒绝 u16=${title.length}`);
    assert.equal(error.code, "INVALID_REQUEST");
    assert.equal(error.rejectReason, R.titleLength);
    assert.equal(error.rejectField, "topic.title");
  }
});

test("B23-01 类别定义成员正文：240/241 与 239+emoji", () => {
  const withText = (text) => briefBody({ members: [{ ref: "R0", text, source: "user" }, { ref: "R1", text: "b", source: "user" }, { ref: "R2", text: "c", source: "ai" }] });
  validateBriefRequest(withText(han(240)));
  for (const text of [han(241), han(239) + "📝"]) {
    const error = reasonOf(() => validateBriefRequest(withText(text)));
    assert.equal(error?.status, 400);
    assert.equal(error.rejectReason, R.memberTextLength);
    assert.equal(error.rejectField, "members[].text");
  }
});

test("B23-01 控制字符：拒绝的与允许的口径不变", () => {
  const withText = (text) => briefBody({ members: [{ ref: "R0", text, source: "user" }, { ref: "R1", text: "b", source: "user" }, { ref: "R2", text: "c", source: "ai" }] });
  for (const ch of ["\u0000", "\u0001", "\u0008", "\u000b", "\u000c", "\u000e", "\u001f", "\u007f"]) {
    const error = reasonOf(() => validateBriefRequest(withText(`a${ch}b`)));
    assert.equal(error?.status, 400, JSON.stringify(ch));
    assert.equal(error.rejectReason, R.textControlChar);
  }
  for (const ch of ["\t", "\n", "\r"]) validateBriefRequest(withText(`a${ch}b`));
});

test("B23-01 空串、纯空白、脱敏后只剩空白一律拒绝并归为空内容", () => {
  for (const text of ["", "   ", "\t\n", "\u00a0\u3000"]) {
    const error = reasonOf(() => validateBriefRequest(briefBody({
      members: [{ ref: "R0", text, source: "user" }, { ref: "R1", text: "b", source: "user" }, { ref: "R2", text: "c", source: "ai" }],
    })));
    assert.equal(error?.status, 400, JSON.stringify(text));
    assert.equal(error.rejectReason, text === "" ? R.memberTextLength : R.textEmpty);
  }
  const error = reasonOf(() => validateBriefRequest(briefBody({ topic: { title: "   " } })));
  assert.equal(error?.rejectReason, R.titleLength);
});

test("B23-01 孤立代理项拒绝，成对 emoji 通过", () => {
  const withText = (text) => briefBody({ members: [{ ref: "R0", text, source: "user" }, { ref: "R1", text: "b", source: "user" }, { ref: "R2", text: "c", source: "ai" }] });
  validateBriefRequest(withText("开头📝结尾"));
  for (const text of ["a\ud83c", "a\ude00", "\ud83cb"]) {
    const error = reasonOf(() => validateBriefRequest(withText(text)));
    assert.equal(error?.status, 400);
    assert.equal(error.rejectReason, R.textControlChar);
  }
});

test("重复 ref、非法 source、数量越界、封套错误都带受控原因，且消息不含 ref 值", () => {
  const cases = [
    [briefBody({ members: [{ ref: SENTINEL, text: "a", source: "user" }, { ref: SENTINEL, text: "b", source: "user" }, { ref: "R2", text: "c", source: "ai" }] }), R.refDuplicate, "members[].ref"],
    [briefBody({ members: [{ ref: "R0", text: "a", source: "User" }, { ref: "R1", text: "b", source: "user" }, { ref: "R2", text: "c", source: "ai" }] }), R.sourceInvalid, "members[].source"],
    [briefBody({ members: [{ ref: "R0", text: "a" }, { ref: "R1", text: "b", source: "user" }, { ref: "R2", text: "c", source: "ai" }] }), R.sourceInvalid, "members[].source"],
    [briefBody({ members: [{ ref: "R0", text: "a", source: "user" }] }), R.countOutOfRange, "members"],
    [briefBody({ members: Array.from({ length: 11 }, (_, i) => ({ ref: `R${i}`, text: "a", source: "user" })) }), R.countOutOfRange, "members"],
    [briefBody({ removals: [0, 1, 2, 3].map((i) => ({ ref: `X${i}`, text: "a" })) }), R.countOutOfRange, "removals"],
    [briefBody({ schemaVersion: 2 }), R.envelope, "schemaVersion"],
    [briefBody({ operationId: "o".repeat(65) }), R.operationId, "operationId"],
    [briefBody({ engineVersion: "e\vb" }), R.engineVersion, "engineVersion"],
    [briefBody({ topic: { title: "t", currentBrief: han(241) } }), R.definitionLength, "topic.currentBrief"],
    [briefBody({ members: [{ ref: "R0", text: 42, source: "user" }, { ref: "R1", text: "b", source: "user" }, { ref: "R2", text: "c", source: "ai" }] }), R.textType, "members[].text"],
    [[], R.envelope, "body"],
  ];
  for (const [body, reason, field] of cases) {
    const error = reasonOf(() => validateBriefRequest(body));
    assert.equal(error?.status, 400);
    assert.equal(error.rejectReason, reason, `期望 ${reason}，实际 ${error?.rejectReason}`);
    assert.equal(error.rejectField, field);
    assert.ok(!error.message.includes("SENTINEL"), "错误消息不得拼接 ref 值");
    assert.equal(error.details, null, "400 不附带原因字段，旧客户端响应结构不变");
  }
});

test("B23-01 主题命名：v1 240/241 与 emoji；v2 8000/8001；版本间限制互不串用", () => {
  validateTopicNameRequest(nameBody({ representatives: [{ ref: "R0", text: han(240) }] }));
  for (const text of [han(241), han(239) + "📝"]) {
    assert.equal(reasonOf(() => validateTopicNameRequest(nameBody({ representatives: [{ ref: "R0", text }] })))?.rejectReason, R.representativeTextLength);
  }
  validateTopicNameRequest(nameBody({ schemaVersion: 2, representatives: [{ ref: "R0", text: han(8000) }] }));
  validateTopicNameRequest(nameBody({ schemaVersion: 2, representatives: [{ ref: "R0", text: han(241) }] }), "v2 收 241");
  for (const text of [han(8001), han(7999) + "📝"]) {
    assert.equal(reasonOf(() => validateTopicNameRequest(nameBody({ schemaVersion: 2, representatives: [{ ref: "R0", text }] })))?.rejectReason, R.representativeTextLength);
  }
  assert.equal(reasonOf(() => validateTopicNameRequest(nameBody({ schemaVersion: 3 })))?.rejectReason, R.envelope);
  assert.equal(reasonOf(() => validateTopicNameRequest(nameBody({ representatives: [{ ref: "R0", text: "a" }, { ref: "R0", text: "b" }] })))?.rejectReason, R.refDuplicate);
  assert.equal(reasonOf(() => validateTopicNameRequest(nameBody({ representatives: Array(9).fill({ ref: "R", text: "a" }) })))?.rejectReason, R.countOutOfRange);
  assert.equal(reasonOf(() => validateTopicNameRequest(nameBody({ representatives: [{ ref: "R0", text: "  " }] })))?.rejectReason, R.textEmpty);
});

test("B23-01 语义关联：目标 4000/4001、标题 32/33、摘要 240/241、候选数量按版本", () => {
  validateRelateRequest(relateBody({ target: { ref: "t1", text: han(4000) } }));
  for (const text of [han(4001), han(3999) + "📝"]) {
    const error = reasonOf(() => validateRelateRequest(relateBody({ target: { ref: "t1", text } })));
    assert.equal(error?.rejectReason, R.targetTextLength);
    assert.equal(error.rejectField, "target.text");
  }
  const candidate = (over) => relateBody({ candidates: [{ ref: "c1", title: "跑步训练", representatives: [{ ref: "r1", text: "代表" }], ...over }] });
  assert.equal(reasonOf(() => validateRelateRequest(candidate({ title: han(33) })))?.rejectReason, R.titleLength);
  validateRelateRequest(candidate({ title: han(32) }));
  assert.equal(reasonOf(() => validateRelateRequest(candidate({ summary: han(241) })))?.rejectReason, R.summaryLength);
  assert.equal(reasonOf(() => validateRelateRequest(candidate({ definition: han(241) })))?.rejectReason, R.definitionLength);
  const many = (n, over = {}) => relateBody({ candidates: Array.from({ length: n }, (_, i) => ({ ref: `c${i}`, title: "标题", representatives: [{ ref: `r${i}`, text: "代表" }], ...over })) });
  validateRelateRequest(many(3));
  assert.equal(reasonOf(() => validateRelateRequest(many(4)))?.rejectReason, R.countOutOfRange);
  const v3Many = (n) => ({ schemaVersion: 3, operationId: "op", textRevision: "rev", engineVersion: "v",
    target: { ref: "t1", text: "目标" },
    candidates: Array.from({ length: n }, (_, i) => ({ ref: `c${i}`, title: "标题", representatives: [], kind: "thread" })) });
  validateRelateRequest(v3Many(12));
  assert.equal(reasonOf(() => validateRelateRequest(v3Many(13)))?.rejectReason, R.countOutOfRange);
  assert.equal(reasonOf(() => validateRelateRequest(relateBody({ candidates: [{ ref: "t1", title: "标题", representatives: [] }] })))?.rejectReason, R.refDuplicate);
  const v4 = relateBody({ schemaVersion: 4, candidates: [{ ref: "c1", title: "标题", representatives: [] }] });
  assert.equal(reasonOf(() => validateRelateRequest(v4))?.rejectReason, R.kindInvalid);
  assert.equal(reasonOf(() => validateRelateRequest({ ...v4, candidates: [{ ref: "c1", title: "标题", representatives: [], kind: "category" }] }))?.rejectReason, R.definitionSourceInvalid);
  assert.equal(reasonOf(() => validateRelateRequest({ ...v4, candidates: [{ ref: "c1", title: "标题", representatives: [], kind: "category", definitionSource: "user" }] }))?.rejectReason, R.relationCrossField);
});

test("原因全集是封闭枚举，请求规则版本非空", () => {
  assert.ok(Object.values(R).every((value) => typeof value === "string" && /^[a-z_]+$/.test(value)));
  assert.equal(new Set(Object.values(R)).size, Object.values(R).length);
  assert.match(THOUGHT_REQUEST_RULES_VERSION, /^[a-z0-9.]+$/);
});

// ─────────────────────────── B. 限流存储的恢复时间 ───────────────────────────

test("限流存储被拒时返回窗口结束时间；分钟与 UTC 日窗口算法确定", () => {
  const db = new Database(":memory:");
  db.exec(`CREATE TABLE rate_limits (id INTEGER PRIMARY KEY AUTOINCREMENT, key TEXT NOT NULL UNIQUE,
    count INTEGER NOT NULL DEFAULT 1, created_at TEXT NOT NULL DEFAULT (datetime('now')), expires_at TEXT)`);
  const store = createSqliteUsageStore(db);
  assert.deepEqual(store.consume({ deviceId: "d", purpose: "p", minuteLimit: 1, dailyLimit: 0 }), { allowed: true, resetAt: rateLimitMinuteReset(Date.now()) });
  const denied = store.consume({ deviceId: "d", purpose: "p", minuteLimit: 1, dailyLimit: 0 });
  assert.equal(denied.allowed, false);
  assert.equal(denied.reason, "minute_limit");
  assert.equal(denied.resetAt, rateLimitMinuteReset(Date.now()));
  assert.equal(rateLimitMinuteReset(Date.parse("2026-12-19T09:07:59.999Z")), "2026-12-19T09:08:00.000Z");
  assert.equal(rateLimitDayReset(Date.parse("2026-12-19T23:59:59.999Z")), "2026-12-20T00:00:00.000Z");
  assert.equal(rateLimitDayReset(Date.parse("2026-12-31T12:00:00.000Z")), "2027-01-01T00:00:00.000Z");
});

test("A1 日志收口：限流存储的失败出口只输出受控描述，不含原始错误文本", () => {
  const original = console.error;
  const lines = [];
  console.error = (...args) => lines.push(args.map(String).join(" "));
  try {
    // 会抛错的语句替身：原始 message 里带哨兵，不得出现在任何输出里
    const boom = Object.assign(new Error("SQLITE_CORRUPT: db=/Users/someone/private/SENTINEL-用户内容-9f3a.db"), { code: "SQLITE_CORRUPT" });
    const store = createSqliteUsageStore({
      prepare: () => ({ run() { throw boom; }, get() { throw boom; }, all() { throw boom; } }),
    }, { failClosed: true });
    store.cleanup();
    assert.deepEqual(store.consume({ deviceId: "d", purpose: "p", minuteLimit: 1, dailyLimit: 0 }), { allowed: false, reason: "storage_error" }, "fail-closed 不变");
  } finally {
    console.error = original;
  }
  assert.equal(lines.length, 3, "创建时清理一次 + 显式清理一次 + consume 一次");
  for (const line of lines) {
    assert.ok(!line.includes("SENTINEL"), `输出不得含原始 message: ${line}`);
    assert.ok(!line.includes("/Users/"), `输出不得含路径: ${line}`);
    assert.match(line, /^\[SqliteUsageStore\] (清理失败|consume 失败): Error SQLITE_CORRUPT/, line);
  }
});

// AI1 公共接入约定 §1.2 的元数据键白名单（2026-12-19）。日志只允许这些键，正文一律不采集。
const LOG_REQUEST_KEYS = new Set(["stage", "messageCount", "messageRoles", "contentLength", "responseFormat", "temperature", "maxTokens",
  "runId", "stepId", "taskId", "requestId", "round", "catalogSize", "anchorCount",
  // 2026-12-21 执行包 A：语义关联的候选数与协议版本（整数元数据，无用户内容）
  "candidateCount", "schemaVersion"]);
const LOG_RESPONSE_KEYS = new Set(["stage", "outcome", "status", "finishReason", "contentLength", "reasoningLength", "anchorCount",
  "assignmentCount", "catalogSize", "resultCount", "transactionCount", "taskCount", "idempotencyHit", "hasThought", "upgradeAvailable",
  "moderationBlocked", "runId", "stepId", "labels", "riskLevel", "imageType", "captureIntent", "confidence", "gate"]);

// 入口侧：三个服务交给日志组件的对象里只能有白名单键（AI1 约定 1.1「调用方入口只传元数据」）
test("A1 日志收口：三个想法服务交给日志组件的只有白名单键，不含任何用户内容", async () => {
  const captured = [];
  const recordingStore = {
    startAiCall(meta) { captured.push({ side: "start", meta }); return `log-${captured.length}`; },
    finishAiCall(id, payload) { captured.push({ side: "finish", id, payload }); },
  };
  const badBrief = JSON.stringify({ brief: { definition: "SENTINEL-定义", exclusions: [] }, evidence: [{ ref: "R0", quote: "SENTINEL-伪造引用" }] });
  const config = {
    aiCallLogs: { enabled: true },
    thoughtScopeRules: { enabled: true },
    thoughtSemanticRelate: { enabled: true, privacyVerified: true, deadlineMs: 5_000,
      budgets: { perSubjectDailyCNY: 0, moderationPerCallCNY: 0 }, pricing: { inputPerMillionCNY: 3, outputPerMillionCNY: 9 } },
    thoughtTopicInsight: { enabled: true, privacyVerified: true, deadlineMs: 5_000,
      budgets: { perSubjectDailyCNY: 0, moderationPerCallCNY: 0 }, pricing: { inputPerMillionCNY: 3, outputPerMillionCNY: 9 } },
    routes: {
      thought_category_brief_v1: { provider: "stub", model: "m", maxTokens: 600 },
      thought_semantic_relate_v1: { provider: "stub", model: "m", maxTokens: 1400 },
      thought_topic_name_v1: { provider: "stub", model: "m", maxTokens: 1600 },
    },
  };
  const providersOf = (content) => new Map([["stub", { async complete() { return completion(content); } }]]);
  const args = { deviceId: "d", subjectId: "s", clientSignal: null };
  const tagged = {
    brief: briefBody({ operationId: "SENTINEL-op", topic: { title: "SENTINEL-标题", userDefinition: "SENTINEL-用户定义", currentBrief: "SENTINEL-旧定义" },
      members: [{ ref: "R0", text: "SENTINEL-成员正文", source: "user" }, { ref: "R1", text: "SENTINEL-片段一", source: "user" }, { ref: "R2", text: "SENTINEL-片段二", source: "ai" }],
      removals: [{ ref: "X1", text: "SENTINEL-移出反证" }] }),
    relate: relateBody({ operationId: "SENTINEL-rev", textRevision: "SENTINEL-rev2", target: { ref: "SENTINEL-tref", text: "今晚跑步五公里感觉配速稳了很多" },
      candidates: [{ ref: "c1", title: "SENTINEL-候选标题", representatives: [{ ref: "r1", text: "上周开始记录每次跑步配速" }] }] }),
    name: nameBody({ operationId: "SENTINEL-name", representatives: [{ ref: "SENTINEL-nref", text: "SENTINEL-代表片段" }] }),
  };
  // 成功与失败两种收尾都要覆盖（成功输出的引用取自上面带哨兵的成员正文）
  const okBrief = JSON.stringify({ brief: { definition: "SENTINEL-模型定义", exclusions: ["SENTINEL-排除项"] }, evidence: [{ ref: "R0", quote: "SENTINEL-成员正文" }] });
  await createThoughtCategoryBriefService({ config, providers: providersOf(okBrief), adminLogStore: recordingStore, budgetStore: simpleBudgetStore(), contentModeration: null })
    .brief({ ...args, body: tagged.brief });
  await createThoughtCategoryBriefService({ config, providers: providersOf(badBrief), adminLogStore: recordingStore, budgetStore: simpleBudgetStore(), contentModeration: null })
    .brief({ ...args, body: tagged.brief }).catch(() => {});
  await createThoughtSemanticRelateService({ config, providers: providersOf(OK_RELATE), adminLogStore: recordingStore, budgetStore: simpleBudgetStore(), contentModeration: null })
    .relate({ ...args, body: tagged.relate });
  await createThoughtTopicInsightService({ config, providers: providersOf(JSON.stringify({ name: "跑步训练" })), adminLogStore: recordingStore, budgetStore: simpleBudgetStore(), contentModeration: null })
    .nameTopic({ ...args, body: tagged.name });
  assert.ok(captured.length >= 6, "每次调用各有开始与收尾");
  for (const entry of captured) {
    const serialized = JSON.stringify(entry);
    assert.ok(!serialized.includes("SENTINEL"), `日志组件收到的对象含用户内容: ${serialized}`);
    if (entry.side === "start") {
      for (const key of Object.keys(entry.meta.request ?? {})) assert.ok(LOG_REQUEST_KEYS.has(key), `request 侧出现白名单外的键 ${key}`);
      // 开始记录的其余字段都是标识与枚举：用途、供应商、模型、提示词类型与版本、是否流式
      for (const key of Object.keys(entry.meta)) assert.ok(["deviceId", "purpose", "provider", "model", "promptType", "promptVersion", "stream", "request"].includes(key), `开始记录出现未约定的字段 ${key}`);
      assert.match(String(entry.meta.promptVersion), /^\d+$/, "提示词版本取自实际登记表（登记表存的是版本号数字，不带 v 前缀）");
    } else {
      for (const key of Object.keys(entry.payload)) assert.ok(["status", "response", "usage", "error", "replaySource"].includes(key), `收尾记录出现未约定的字段 ${key}`);
      for (const key of Object.keys(entry.payload.response ?? {})) assert.ok(LOG_RESPONSE_KEYS.has(key), `response 侧出现白名单外的键 ${key}`);
      for (const key of Object.keys(entry.payload.error ?? {})) assert.ok(["code", "status"].includes(key), `错误侧只允许 code / status，出现 ${key}`);
    }
  }
  // 用量按独立参数落 token，不经响应摘要
  const finishes = captured.filter((entry) => entry.side === "finish");
  assert.ok(finishes.some((entry) => entry.payload.usage?.prompt_tokens === 300));
  // 2026-12-21 执行包 A：证据失败码细分为「原因.子类」（受控枚举）；原保护意图不变：不含用户内容
  assert.ok(finishes.some((entry) => entry.payload.error?.code?.startsWith("MODEL_OUTPUT_INVALID/quote_not_verbatim")));
});

function simpleBudgetStore() {
  const seen = new Set();
  return {
    beginOperation({ operationId }) { if (seen.has(operationId)) return { allowed: false, reason: "in_progress" }; seen.add(operationId); return { allowed: true }; },
    settleOperation() {},
  };
}

// 落库侧：真实服务 + 真实日志表。存储层对想法用途不落请求 / 响应摘要，错误列只有原因码与状态码。
test("A1 日志收口：想法三接口的真实落库不含任何用户内容", async () => {
  const badBrief = JSON.stringify({ brief: { definition: "SENTINEL-定义", exclusions: [] }, evidence: [{ ref: "SENTINEL-ref", quote: "SENTINEL-伪造引用" }] });
  const { post, db } = await productionApp({
    aiCallLogs: { enabled: true },
    providerOverrides: new Map([["stub", { async complete(request) {
      return completion({
        thought_category_brief_v1: badBrief,
        thought_semantic_relate_v1: OK_RELATE,
        thought_topic_name_v1: JSON.stringify({ name: "跑步训练" }),
      }[request.purpose]);
    } }]]),
  });
  const header = { "x-holo-device-id": "log-probe-device" };
  assert.equal((await post("/v1/thoughts/category-brief", briefBody({
    operationId: "SENTINEL-op", topic: { title: "SENTINEL-标题", userDefinition: "SENTINEL-用户定义", currentBrief: "SENTINEL-旧定义" },
    members: [{ ref: "SENTINEL-ref", text: "SENTINEL-成员正文", source: "user" }, { ref: "R1", text: "片段一", source: "user" }, { ref: "R2", text: "片段二", source: "ai" }],
    removals: [{ ref: "X1", text: "SENTINEL-移出反证" }],
  }), header)).status, 502);
  assert.equal((await post("/v1/thoughts/semantic-relate", relateBody(), header)).status, 200);
  assert.equal((await post("/v1/thoughts/topic-name", nameBody({ representatives: [{ ref: "SENTINEL-nref", text: "SENTINEL-代表片段" }] }), header)).status, 200);
  const rows = db.prepare("SELECT * FROM ai_call_logs").all();
  assert.equal(rows.length, 3, "三次模型调用各一行");
  for (const row of rows) {
    for (const [column, value] of Object.entries(row)) {
      if (typeof value !== "string" || ["id", "created_at", "device_id"].includes(column)) continue;
      assert.ok(!value.includes("SENTINEL"), `${row.purpose}.${column} 不得含用户内容`);
    }
    for (const [column, allowed] of [["request_summary", LOG_REQUEST_KEYS], ["response_summary", LOG_RESPONSE_KEYS]]) {
      const summary = row[column];
      if (!summary || summary === "null") continue;          // 想法用途不落摘要
      for (const key of Object.keys(JSON.parse(summary))) assert.ok(allowed.has(key), `${column} 出现白名单外的键 ${key}`);
    }
    assert.equal(row.content_capture_enabled, 0, "默认不采集正文");
  }
  const failed = rows.find((row) => row.purpose === "thought_category_brief_v1");
  assert.deepEqual(Object.keys(JSON.parse(failed.error_message)).sort(), ["code", "status"]);
  assert.match(JSON.parse(failed.error_message).code, /^MODEL_OUTPUT_INVALID\/quote_not_verbatim(\.[a-z_]+)?$/);
});

// ─────────────────────────── C. 准入守卫：分层计数 ───────────────────────────

function gateWith({ perMinute = 20, perDay = 0, invalidPerMinute, admittedPerMinute, clock = Date.now, onRejected } = {}) {
  const store = createInMemoryUsageStore(() => new Date(clock()));
  const gate = createThoughtRequestGate({ usageStore: store, now: clock, onRejected });
  return { gate, limits: { perMinute, perDay, invalidPerMinute, admittedPerMinute } };
}

test("分层计数：坏类别请求只进非法桶，合法关联仍有业务次数", () => {
  const { gate, limits } = gateWith();
  const bad = briefBody({ topic: { title: han(31) + "📝" } });
  for (let i = 0; i < 10; i++) assert.equal(gate.admit({ kind: "category_brief", deviceId: "d", body: bad, limits }).ok, false);
  // 第 11 个坏请求触发非法上限保护（默认总量的一半）
  const burst = gate.admit({ kind: "category_brief", deviceId: "d", body: bad, limits });
  assert.equal(burst.ok, false);
  assert.equal(burst.error.status, 429);
  assert.equal(burst.error.code, "RATE_LIMITED");
  assert.equal(burst.error.details.reason, "invalid_request_limit");
  // 入口总量此刻 0/20：合法关联照常放行
  const good = gate.admit({ kind: "semantic_relate", deviceId: "d", body: relateBody(), limits });
  assert.equal(good.ok, true);
  assert.deepEqual(good.parsed.target, { ref: "t1", text: "今晚跑步五公里感觉配速稳了很多" });
  // 回归（2026-12-19 接入验收实锤）：此前实现「先记总量、再校验」，10 个坏请求会先占掉 10 个总量名额，
  // 合法请求只能再放行 10 个。现在坏请求一个总量名额都不占——上面 1 个加下面 19 个共 20 个合法请求全部放行，
  // 第 21 个才撞入口总量。
  for (let i = 0; i < 19; i++) {
    assert.equal(gate.admit({ kind: "semantic_relate", deviceId: "d", body: relateBody({ operationId: `ok-${i}` }), limits }).ok, true, `合法请求第 ${i + 2} 个应放行`);
  }
  const full = gate.admit({ kind: "semantic_relate", deviceId: "d", body: relateBody({ operationId: "overflow" }), limits });
  assert.equal(full.ok, false);
  assert.equal(full.error.details.reason, "minute_limit");
  assert.equal(full.error.details.scope, undefined, "撞的是入口总量，不带业务桶 scope");
});

test("分层计数：入口总量封顶不变——合法请求合计仍受每分钟 20 次约束", () => {
  const { gate, limits } = gateWith();
  const results = [];
  for (let i = 0; i < 25; i++) {
    results.push(gate.admit({ kind: "category_brief", deviceId: "d", body: briefBody({ operationId: `op-${i}` }), limits }));
  }
  assert.equal(results.filter((r) => r.ok).length, 20);
  const denied = results[20].error;
  assert.equal(denied.status, 429);
  assert.equal(denied.details.reason, "minute_limit");
  assert.equal(denied.details.scope, undefined, "入口总量拒绝不带 scope");
  assert.match(denied.details.resetAt, /^\d{4}-\d{2}-\d{2}T\d{2}:\d{2}:00\.000Z$/);
});

test("分层计数：类别与语义关联的业务桶互相独立", () => {
  const { gate, limits } = gateWith({ admittedPerMinute: 3 });
  for (let i = 0; i < 3; i++) assert.equal(gate.admit({ kind: "category_brief", deviceId: "d", body: briefBody({ operationId: `op-${i}` }), limits }).ok, true);
  const fourth = gate.admit({ kind: "category_brief", deviceId: "d", body: briefBody({ operationId: "op-4" }), limits });
  assert.equal(fourth.ok, false);
  assert.equal(fourth.error.details.reason, "minute_limit");
  assert.equal(fourth.error.details.scope, "category_brief");
  // 关联自己的业务桶仍是 0
  assert.equal(gate.admit({ kind: "semantic_relate", deviceId: "d", body: relateBody(), limits }).ok, true);
  assert.equal(gate.admit({ kind: "semantic_relate", deviceId: "d", body: relateBody({ operationId: "r2" }), limits }).ok, true);
});

test("分层计数：恢复时间等于下一分钟边界；跨分钟后放行；日限按 UTC 日", () => {
  let time = Date.parse("2026-12-19T09:07:30.000Z");
  const { gate, limits } = gateWith({ perMinute: 1, clock: () => time });
  assert.equal(gate.admit({ kind: "semantic_relate", deviceId: "d", body: relateBody(), limits }).ok, true);
  const denied = gate.admit({ kind: "semantic_relate", deviceId: "d", body: relateBody({ operationId: "r2" }), limits });
  assert.equal(denied.error.details.resetAt, "2026-12-19T09:08:00.000Z");
  time = Date.parse("2026-12-19T09:07:59.999Z");
  assert.equal(gate.admit({ kind: "semantic_relate", deviceId: "d", body: relateBody({ operationId: "r3" }), limits }).ok, false, "恢复前零放行");
  time = Date.parse("2026-12-19T09:08:00.000Z");
  assert.equal(gate.admit({ kind: "semantic_relate", deviceId: "d", body: relateBody({ operationId: "r4" }), limits }).ok, true, "恢复后放行");
  assert.equal(gate.admit({ kind: "semantic_relate", deviceId: "d", body: relateBody({ operationId: "r5" }), limits }).ok, false, "恢复后只跑一次");

  let day = Date.parse("2026-12-19T23:59:00.000Z");
  const daily = gateWith({ perMinute: 100, perDay: 1, clock: () => day });
  assert.equal(daily.gate.admit({ kind: "topic_name", deviceId: "d", body: nameBody(), limits: daily.limits }).ok, true);
  const dayDenied = daily.gate.admit({ kind: "topic_name", deviceId: "d", body: nameBody({ operationId: "n2" }), limits: daily.limits });
  assert.equal(dayDenied.error.details.reason, "daily_limit");
  assert.equal(dayDenied.error.details.resetAt, "2026-12-20T00:00:00.000Z");
  day = Date.parse("2026-12-20T00:00:00.000Z");
  assert.equal(daily.gate.admit({ kind: "topic_name", deviceId: "d", body: nameBody({ operationId: "n3" }), limits: daily.limits }).ok, true);
});

test("分层计数：按设备隔离，一台设备的坏请求不影响另一台", () => {
  const { gate, limits } = gateWith({ perMinute: 2 });
  const bad = briefBody({ topic: { title: han(40) } });
  for (let i = 0; i < 2; i++) gate.admit({ kind: "category_brief", deviceId: "a", body: bad, limits });
  assert.equal(gate.admit({ kind: "category_brief", deviceId: "a", body: bad, limits }).ok, false);
  assert.equal(gate.admit({ kind: "semantic_relate", deviceId: "b", body: relateBody(), limits }).ok, true);
});

test("并发：同时到达 25 个合法请求恰好放行 20 个（计数原子）", async () => {
  const db = new Database(":memory:");
  db.exec(`CREATE TABLE rate_limits (id INTEGER PRIMARY KEY AUTOINCREMENT, key TEXT NOT NULL UNIQUE,
    count INTEGER NOT NULL DEFAULT 1, created_at TEXT NOT NULL DEFAULT (datetime('now')), expires_at TEXT)`);
  const gate = createThoughtRequestGate({ usageStore: createSqliteUsageStore(db) });
  const limits = { perMinute: 20, perDay: 0 };
  const results = await Promise.all(Array.from({ length: 25 }, (_, i) => Promise.resolve().then(() =>
    gate.admit({ kind: "semantic_relate", deviceId: "d", body: relateBody({ operationId: `r${i}` }), limits }))));
  assert.equal(results.filter((r) => r.ok).length, 20);
  // rate_limits 每个 purpose 有分钟桶与日桶两行；被拒的请求不计数，所以入口桶也是 20
  const byPurpose = new Map();
  for (const row of db.prepare("SELECT key, count FROM rate_limits WHERE key LIKE 'd:thought_%'").all()) {
    const purpose = row.key.split(":")[1];
    byPurpose.set(purpose, Math.max(byPurpose.get(purpose) ?? 0, row.count));
  }
  assert.deepEqual(Object.fromEntries(byPurpose), { thought_semantic_relate: 20, thought_semantic_relate_admitted: 20 });
});

test("拒绝回调只含枚举与小整数，不含任何用户内容", () => {
  const records = [];
  const { gate, limits } = gateWith({ onRejected: (r) => records.push(r) });
  gate.admit({ kind: "category_brief", deviceId: SENTINEL, body: briefBody({ topic: { title: `${SENTINEL}${han(31)}📝` } }), limits, userAgent: "Holo/68 CFNetwork/test Darwin/24 iPhone" });
  gate.admit({ kind: "category_brief", deviceId: SENTINEL, body: briefBody({ members: [{ ref: SENTINEL, text: "a", source: "weird" }, { ref: "R1", text: "b", source: "user" }, { ref: "R2", text: "c", source: "ai" }] }), limits, userAgent: "Holo/31 CFNetwork/test Macintosh" });
  assert.equal(records.length, 2);
  assert.deepEqual(records[0], { kind: "category_brief", schemaVersion: 1, reason: "title_length", field: "topic.title",
    status: 400, countBucket: "members:3-4", build: 68, platform: "ios" });
  assert.deepEqual(records[1], { kind: "category_brief", schemaVersion: 1, reason: "source_invalid", field: "members[].source",
    status: 400, countBucket: "members:3-4", build: 31, platform: "mac" });
  assert.ok(!JSON.stringify(records).includes("SENTINEL"));
  assert.deepEqual(gate.snapshot(), {
    "category_brief|400|source_invalid": 1,
    "category_brief|400|title_length": 1,
  });
});

test("日志出口抛错不影响准入结论", () => {
  const { gate, limits } = gateWith({ onRejected: () => { throw new Error("日志故障"); } });
  assert.equal(gate.admit({ kind: "category_brief", deviceId: "d", body: briefBody({ topic: { title: han(40) } }), limits }).ok, false);
  assert.equal(gate.admit({ kind: "category_brief", deviceId: "d", body: briefBody(), limits }).ok, true);
});

// ─────────────────────────── D. 请求体有界读取 ───────────────────────────

function requestOf(chunks, headers = {}) {
  const stream = new ReadableStream({
    start(controller) { for (const chunk of chunks) controller.enqueue(chunk); controller.close(); },
  });
  return new Request("http://localhost/v1/thoughts/category-brief", { method: "POST", body: stream, headers, duplex: "half" });
}

test("有界读取：Content-Length 超限直接 413，不读流", async () => {
  let pulled = 0;
  const stream = new ReadableStream({ pull(controller) { pulled++; controller.enqueue(new Uint8Array(1024)); } });
  const request = new Request("http://localhost/x", { method: "POST", body: stream, headers: { "content-length": "99999" }, duplex: "half" });
  await assert.rejects(readBoundedBody(request, 65536), (e) => e.code === "INPUT_TOO_LARGE" && e.status === 413);
  assert.equal(request.body.locked, false, "声明长度超限时不应读取请求体流");
});

test("有界读取：缺少 Content-Length 时按实际字节拦，且超限即止、不读完", async () => {
  let produced = 0;
  const stream = new ReadableStream({ pull(controller) { produced++; controller.enqueue(new Uint8Array(16 * 1024).fill(120)); } });
  const request = new Request("http://localhost/x", { method: "POST", body: stream, duplex: "half" });
  await assert.rejects(readBoundedBody(request, 64 * 1024), (e) => e.code === "INPUT_TOO_LARGE");
  assert.ok(produced <= 6, `超限后应立即中止，实际拉取 ${produced} 块`);
});

test("有界读取：恰好等于上限通过；UTF-8 多字节按字节计", async () => {
  const body = JSON.stringify({ text: "汉".repeat(100) });
  const bytes = new TextEncoder().encode(body);
  const { text, byteLength } = await readBoundedBody(requestOf([bytes]), bytes.length);
  assert.equal(byteLength, bytes.length);
  assert.ok(bytes.length > body.length, "汉字 UTF-8 占 3 字节");
  assert.deepEqual(JSON.parse(text), { text: "汉".repeat(100) });
  await assert.rejects(readBoundedBody(requestOf([bytes]), bytes.length - 1), (e) => e.code === "INPUT_TOO_LARGE");
});

test("有界读取：非法 JSON 与非法 UTF-8 返回 400；空请求体 400", async () => {
  const app = new Hono();
  app.post("/x", async (c) => {
    try {
      const body = await readBoundedJsonRequest(c, 4096);
      const routeBody = await readThoughtRequestBody(c, 2048);
      return c.json({ body, routeBody, cached: c.get("holoRequestBody").byteLength });
    } catch (error) { return createErrorResponse(c, error); }
  });
  const post = (chunks, headers) => app.request("/x", { method: "POST", body: requestOf(chunks).body, headers, duplex: "half" });
  let res = await post([new TextEncoder().encode('{"a":"汉"}')], { "content-type": "application/json" });
  assert.equal(res.status, 200);
  assert.deepEqual(await res.json(), { body: { a: "汉" }, routeBody: { a: "汉" }, cached: Buffer.byteLength('{"a":"汉"}') });
  res = await post([new TextEncoder().encode("{not json")]);
  assert.equal(res.status, 400);
  assert.equal((await res.json()).error.code, "INVALID_JSON");
  res = await post([new Uint8Array([0xc3, 0x28])]);
  assert.equal(res.status, 400);
  assert.equal((await res.json()).error.code, "INVALID_JSON");
  res = await post([]);
  assert.equal(res.status, 400);
  const midBytes = new TextEncoder().encode(JSON.stringify({ t: "汉".repeat(800) }));
  assert.ok(midBytes.byteLength > 2048 && midBytes.byteLength < 4096, "请求体落在路由上限与入口上限之间");
  res = await post([midBytes]);
  assert.equal(res.status, 413, "路由上限 2048 小于入口上限 4096：复用入口读取结果并按路由上限拒绝");
  assert.equal((await res.json()).error.code, "INPUT_TOO_LARGE");
});

test("有界读取（中间件用）：读完必须回填请求体缓存，下游自行读 body 的路由零改动", async () => {
  const app = new Hono();
  app.use("/v1/*", async (c, next) => {
    if (c.req.method !== "POST") return next();
    try { await readBoundedJsonRequest(c, 4096); } catch (error) { return createErrorResponse(c, error); }
    return next();
  });
  // 下游三类读法：json() / text() / readThoughtRequestBody（路由上限检查）
  app.post("/v1/downstream/json", async (c) => c.json({ got: await c.req.json() }));
  app.post("/v1/downstream/text", async (c) => c.json({ got: await c.req.text() }));
  app.post("/v1/downstream/route", async (c) => {
    try { return c.json({ got: await readThoughtRequestBody(c, 2048), cached: c.get("holoRequestBody").byteLength }); }
    catch (error) { return createErrorResponse(c, error); }
  });
  const raw = '{"a":"汉","b":[1,2]}';
  const post = (path) => app.request(path, { method: "POST", body: raw, headers: { "content-type": "application/json" } });
  assert.deepEqual(await (await post("/v1/downstream/json")).json(), { got: { a: "汉", b: [1, 2] } });
  assert.deepEqual(await (await post("/v1/downstream/text")).json(), { got: raw });
  assert.deepEqual(await (await post("/v1/downstream/route")).json(), { got: { a: "汉", b: [1, 2] }, cached: Buffer.byteLength(raw) });
  // 入口有界读取超限：413，下游不被触达
  const big = await app.request("/v1/downstream/json", { method: "POST", body: "x".repeat(5000), headers: { "content-type": "application/json" } });
  assert.equal(big.status, 413);
  assert.equal((await big.json()).error.code, "BACKGROUND_INPUT_TOO_LARGE");
});

test("有界读取（路由用）：原始流已被读过但没人留下字节数时退回框架缓存，仍按路由上限拒绝", async () => {
  const app = new Hono();
  const post = (path, raw) => app.request(path, { method: "POST", body: raw, headers: { "content-type": "application/json" } });
  app.post("/read-first", async (c) => {
    const firstText = await c.req.text();        // 有人先把原始流读了（只消费，不解析）
    try {
      const body = await readThoughtRequestBody(c, 2048);
      return c.json({ firstText, body });
    } catch (error) { return createErrorResponse(c, error); }
  });
  const small = await (await post("/read-first", '{"a":1}')).json();
  assert.deepEqual(small, { firstText: '{"a":1}', body: { a: 1 } });
  const mid = new TextEncoder().encode(JSON.stringify({ t: "汉".repeat(800) }));
  const big = await post("/read-first", JSON.stringify({ t: "汉".repeat(800) }));
  assert.equal(big.status, 413, `${mid.byteLength} 字节超过路由上限 2048`);
  const bad = await post("/read-first", "{not json");
  assert.equal(bad.status, 400);
  assert.equal((await bad.json()).error.code, "INVALID_JSON");
});

// ─────────────────────────── E. 目标装配下的端到端行为 ───────────────────────────
// 以下装配 = AI1 接入后 app.js 的目标形态（入口有界读取中间件 + 路由内守卫 + 服务）。

function buildTargetApp({
  complete = () => completion(OK_BRIEF), now = Date.now, usageStore: usageStoreOption = null,
  backgroundCost = {}, semantic = {}, topic = {}, routes: routeOverrides = {}, onRejected = null,
  withReplay = true, replaySubjectOf = () => null, subjectOf = (deviceId) => `usage:${deviceId}`,
  includeIngress = true, providers: providerOverrides = null, isDevSubject = undefined,
} = {}) {
  const db = new Database(":memory:");
  db.exec(`CREATE TABLE rate_limits (id INTEGER PRIMARY KEY AUTOINCREMENT, key TEXT NOT NULL UNIQUE,
    count INTEGER NOT NULL DEFAULT 1, created_at TEXT NOT NULL DEFAULT (datetime('now')), expires_at TEXT)`);
  const costConfig = loadConfig({ backgroundCost }).backgroundCost;
  const config = {
    aiCallLogs: { enabled: false },
    thoughtScopeRules: { enabled: true },
    thoughtSemanticRelate: {
      enabled: true, privacyVerified: true, deadlineMs: 5_000,
      budgets: { perSubjectDailyCNY: 0, moderationPerCallCNY: 0 },
      pricing: { inputPerMillionCNY: 3, outputPerMillionCNY: 9 },
      requestLimits: { perMinute: 20, perDay: 0 }, ...semantic,
    },
    thoughtTopicInsight: {
      enabled: true, privacyVerified: true, deadlineMs: 5_000,
      budgets: { perSubjectDailyCNY: 0, moderationPerCallCNY: 0 },
      pricing: { inputPerMillionCNY: 3, outputPerMillionCNY: 9 },
      requestLimits: { perMinute: 20, perDay: 0 }, ...topic,
    },
    routes: {
      thought_category_brief_v1: { provider: "stub", model: "m", temperature: 0, maxTokens: 600 },
      thought_semantic_relate_v1: { provider: "stub", model: "m", temperature: 0, maxTokens: 1400 },
      thought_topic_name_v1: { provider: "stub", model: "m", temperature: 0.3, maxTokens: 1600 },
      thought_topic_summary_v1: { provider: "stub", model: "m", temperature: 0, maxTokens: 800 },
      ...routeOverrides,
    },
    backgroundCost: costConfig,
  };
  const usageStore = usageStoreOption ?? createSqliteUsageStore(db);
  const guard = createBackgroundCostGuard(db, costConfig, now, isDevSubject ? { isDevSubject } : {});
  const seen = [];
  const stub = providerOverrides ?? { async complete(request) { seen.push(request); return complete(request); } };
  const wrappedProviders = guard.wrapProviders(new Map([["stub", stub]]));
  const budgetStore = createThoughtOrganizeBudgetStore(db, { now });
  const replayCache = withReplay ? createCompletionReplayCache({ now }) : null;
  const services = {
    brief: createThoughtCategoryBriefService({ config, providers: wrappedProviders, adminLogStore: null, budgetStore, contentModeration: null, backgroundCostGuard: guard, completionReplayCache: replayCache }),
    relate: createThoughtSemanticRelateService({ config, backgroundCostGuard: guard, providers: wrappedProviders, adminLogStore: null, budgetStore, contentModeration: null, completionReplayCache: replayCache }),
    insight: createThoughtTopicInsightService({ config, providers: wrappedProviders, adminLogStore: null, budgetStore, contentModeration: null, completionReplayCache: replayCache }),
  };
  const gate = createThoughtRequestGate({ usageStore, now, onRejected });
  const app = new Hono();
  if (includeIngress) {
    app.use("/v1/*", async (c, next) => {
      if (c.req.method !== "POST") return next();
      if (!backgroundPathPurpose(c.req.path)) return next();
      try {
        const body = await readBoundedJsonRequest(c, config.backgroundCost.maxInputBytes);
        const subject = backgroundSubject(c.req.header("x-holo-device-id") ?? "anon", null);
        guard.checkIngress({ subject, userAgent: c.req.header("user-agent"), body });
        return await guard.run(subject, next);
      } catch (error) { return createErrorResponse(c, error); }
    });
  }
  const register = (path, kind, run) => app.post(path, async (c) => {
    try {
      const body = await readThoughtRequestBody(c, THOUGHT_REQUEST_KINDS[kind].maxBytes);
      const deviceId = c.req.header("x-holo-device-id") ?? "anon";
      const admitted = gate.admit({
        kind, deviceId, body, userAgent: c.req.header("user-agent"),
        limits: kind.startsWith("topic") ? config.thoughtTopicInsight.requestLimits : config.thoughtSemanticRelate.requestLimits,
      });
      if (!admitted.ok) throw admitted.error;
      const result = await run({
        deviceId, subjectId: subjectOf(deviceId), replaySubject: replaySubjectOf(deviceId), body, parsed: admitted.parsed,
        clientSignal: c.req.raw.signal, onReplay: (source) => c.header("X-Holo-Replay", source),
      });
      c.header("Cache-Control", "no-store");
      return c.json(result);
    } catch (error) { return createErrorResponse(c, error); }
  });
  register("/v1/thoughts/category-brief", "category_brief", (args) => services.brief.brief(args));
  register("/v1/thoughts/semantic-relate", "semantic_relate", (args) => services.relate.relate(args));
  register("/v1/thoughts/topic-name", "topic_name", (args) => services.insight.nameTopic(args));
  register("/v1/thoughts/topic-summary", "topic_summary", (args) => services.insight.summarizeTopic(args));
  const post = (path, body, headers = {}) => app.request(path, {
    method: "POST", body: typeof body === "string" ? body : JSON.stringify(body),
    headers: { "content-type": "application/json", "user-agent": "Holo/68 CFNetwork/test", "x-holo-device-id": "dev-1", ...headers },
  });
  return { app, post, db, seen, guard, services };
}

test("端到端：同一主体先发 10 个坏类别请求，合法关联照常调模型", async () => {
  const s = buildTargetApp({ complete: (r) => completion(r.purpose === "thought_semantic_relate_v1" ? OK_RELATE : OK_BRIEF) });
  const bad = briefBody({ topic: { title: han(31) + "📝" } });
  for (let i = 0; i < 10; i++) assert.equal((await s.post("/v1/thoughts/category-brief", bad)).status, 400);
  const burst = await s.post("/v1/thoughts/category-brief", bad);
  assert.equal(burst.status, 429);
  assert.deepEqual((await burst.json()).error.reason, "invalid_request_limit");
  const good = await s.post("/v1/thoughts/semantic-relate", relateBody());
  assert.equal(good.status, 200);
  assert.equal(s.seen.length, 1, "模型只被合法请求调用一次");
  assert.equal(s.seen[0].purpose, "thought_semantic_relate_v1");
});

test("端到端：短时间连续非法输入触发入口保护，模型调用为零", async () => {
  const s = buildTargetApp();
  let denied = 0;
  for (let i = 0; i < 60; i++) {
    const res = await s.post("/v1/thoughts/category-brief", briefBody({ topic: { title: han(40) }, operationId: `op-${i}` }));
    if (res.status === 429) denied++;
  }
  assert.equal(s.seen.length, 0);
  assert.ok(denied >= 50);
  // rate_limits 每个 purpose 有分钟桶与日桶两行，按 purpose 聚合取最大计数
  const byPurpose = new Map();
  for (const row of s.db.prepare("SELECT key, count FROM rate_limits WHERE key LIKE 'dev-1:%'").all()) {
    const purpose = row.key.split(":")[1];
    byPurpose.set(purpose, Math.max(byPurpose.get(purpose) ?? 0, row.count));
  }
  assert.equal(denied, 50, "前 10 个坏请求 400，之后 50 个全部 429");
  assert.equal(byPurpose.has("thought_semantic_relate"), false, "坏请求不进入口总量桶（此前实现会把它记满 20）");
  assert.equal(byPurpose.get("thought_semantic_relate_invalid"), 10, "非法桶到上限即止");
  assert.equal(byPurpose.has("thought_category_brief_admitted"), false, "坏请求不进业务桶");
});

// 模型替身：按请求里的目标正文逐字回引用（内容各不相同的合法请求才不会互相命中重放）
function relateOutputFor(request) {
  const { target } = JSON.parse(request.messages.at(-1).content);
  return JSON.stringify({ decisions: [{ candidateRef: "c1", relation: "same_thread", quote: target.text, rangeUTF16: [0, target.text.length],
    representativeRef: "r1", representativeQuote: "上周开始记录每次跑步配速", sharedSubject: "跑步配速" }] });
}

test("端到端：坏请求风暴之后合法请求的入口总量额度一个不少（接入验收实锤的回归）", async () => {
  const s = buildTargetApp({ complete: (r) => completion(r.purpose === "thought_semantic_relate_v1" ? relateOutputFor(r) : OK_BRIEF) });
  const bad = briefBody({ topic: { title: han(31) + "📝" } });
  let bad400 = 0;
  let bad429 = 0;
  for (let i = 0; i < 20; i++) {
    const status = (await s.post("/v1/thoughts/category-brief", { ...bad, operationId: `bad-${i}` })).status;
    if (status === 400) bad400++;
    if (status === 429) bad429++;
  }
  assert.deepEqual([bad400, bad429], [10, 10]);
  assert.equal(s.seen.length, 0);
  // 20 个坏请求之后，合法关联照常执行，模型被调用
  const good = await s.post("/v1/thoughts/semantic-relate", relateBody());
  assert.equal(good.status, 200);
  assert.equal(s.seen.length, 1);
  // 合法请求的入口总量额度仍是完整的 20 个（上面已用 1 个，这里再用 19 个；内容不同以免命中重放）
  for (let i = 0; i < 19; i++) {
    const res = await s.post("/v1/thoughts/semantic-relate", relateBody({ target: { ref: "t1", text: `第 ${i} 条合法笔记` } }));
    assert.equal(res.status, 200, `合法请求第 ${i + 2} 个`);
  }
  const overflow = await s.post("/v1/thoughts/semantic-relate", relateBody({ target: { ref: "t1", text: "第二十一个合法请求" } }));
  assert.equal(overflow.status, 429);
  assert.equal((await overflow.json()).error.reason, "minute_limit");
  const byPurpose = new Map();
  for (const row of s.db.prepare("SELECT key, count FROM rate_limits WHERE key LIKE 'dev-1:%'").all()) {
    const purpose = row.key.split(":")[1];
    byPurpose.set(purpose, Math.max(byPurpose.get(purpose) ?? 0, row.count));
  }
  assert.equal(byPurpose.get("thought_semantic_relate"), 20, "入口总量桶只记了 20 个合法请求");
  assert.equal(byPurpose.get("thought_semantic_relate_invalid"), 10);
});

test("端到端：429 响应体带 reason 与 resetAt（分钟限频）", async () => {
  const s = buildTargetApp({ semantic: { requestLimits: { perMinute: 2, perDay: 0 } } });
  await s.post("/v1/thoughts/semantic-relate", relateBody({ operationId: "a" }));
  await s.post("/v1/thoughts/semantic-relate", relateBody({ operationId: "b" }));
  const res = await s.post("/v1/thoughts/semantic-relate", relateBody({ operationId: "c" }));
  assert.equal(res.status, 429);
  const { error } = await res.json();
  assert.equal(error.code, "RATE_LIMITED");
  assert.equal(error.reason, "minute_limit");
  assert.match(error.resetAt, /^\d{4}-\d{2}-\d{2}T\d{2}:\d{2}:00\.000Z$/);
  assert.ok(Date.parse(error.resetAt) > Date.now() - 1000 && Date.parse(error.resetAt) <= Date.now() + 60_000);
});

test("端到端：类别定义同证据换 operationId 重发命中重放缓存，不再调模型", async () => {
  const s = buildTargetApp({ replaySubjectOf: () => "apple:account-1" });
  const first = await s.post("/v1/thoughts/category-brief", briefBody({ operationId: "op-first" }));
  assert.equal(first.status, 200);
  assert.equal(first.headers.get("x-holo-replay"), null);
  const second = await s.post("/v1/thoughts/category-brief", briefBody({ operationId: "op-second", engineVersion: "thought_semantic_v3.2" }));
  assert.equal(second.status, 200);
  assert.equal(second.headers.get("x-holo-replay"), "cache");
  const b1 = await first.json();
  const b2 = await second.json();
  assert.equal(b1.operationId, "op-first");
  assert.equal(b2.operationId, "op-second", "重放结果重建调用方自己的封套");
  assert.deepEqual(b2.brief, b1.brief);
  assert.equal(b2.usage.inputTokens, 0, "重放不重复计模型用量");
  assert.equal(s.seen.length, 1);
  const settled = s.db.prepare("SELECT status, committed_micro FROM thought_organize_operations ORDER BY rowid").all();
  assert.equal(settled.length, 2, "两次请求各结算一次");
  assert.ok(settled.every((r) => r.status === "completed"));
  assert.equal(settled[1].committed_micro, 0, "重放那次没有模型费");
  assert.equal(s.db.prepare("SELECT COUNT(*) AS n FROM background_cost_calls").get().n, 1, "总成本只预留一次");
});

test("端到端：重放按主体隔离——不同账号不互相命中；缺主体时按设备隔离", async () => {
  const subjects = new Map();
  const s = buildTargetApp({ replaySubjectOf: (d) => subjects.get(d) ?? null,
    complete: (r) => completion(r.purpose === "thought_semantic_relate_v1" ? OK_RELATE : OK_BRIEF) });
  subjects.set("dev-1", "apple:a");
  await s.post("/v1/thoughts/semantic-relate", relateBody());
  subjects.set("dev-2", "apple:b");
  const other = await s.post("/v1/thoughts/semantic-relate", relateBody(), { "x-holo-device-id": "dev-2" });
  assert.equal(other.headers.get("x-holo-replay"), null, "不同账号同内容不命中");
  assert.equal(s.seen.length, 2);
  subjects.set("dev-3", "apple:a");
  const sameAccount = await s.post("/v1/thoughts/semantic-relate", relateBody({ operationId: "x" }), { "x-holo-device-id": "dev-3" });
  assert.equal(sameAccount.headers.get("x-holo-replay"), "cross_device");
  assert.equal(s.seen.length, 2, "同账号另一台设备命中");
  // 缺主体：只按设备隔离
  subjects.delete("dev-4");
  subjects.delete("dev-5");
  await s.post("/v1/thoughts/semantic-relate", relateBody(), { "x-holo-device-id": "dev-4" });
  const noSubject = await s.post("/v1/thoughts/semantic-relate", relateBody(), { "x-holo-device-id": "dev-5" });
  assert.equal(noSubject.headers.get("x-holo-replay"), null, "无可靠主体时不跨设备复用");
  assert.equal(s.seen.length, 4);
});

test("端到端：重放键不含 operationId，但含规则命名空间与证据", () => {
  const request = { purpose: "p", model: "m", messages: [{ role: "user", content: "证据" }] };
  const base = { deviceId: "d", subject: "s", request };
  assert.equal(completionReplayKey(base), completionReplayKey({ ...base, request: { ...request, operationId: "另一个" } }));
  assert.notEqual(completionReplayKey(base), completionReplayKey({ ...base, request: { ...request, messages: [{ role: "user", content: "不同证据" }] } }));
  assert.notEqual(completionReplayKey(base), completionReplayKey({ ...base, namespace: "c2.1" }));
  assert.notEqual(completionReplayKey({ ...base, namespace: "a" }), completionReplayKey({ ...base, namespace: "b" }));
});

test("端到端：模型输出无效（502）不进成功缓存，重试重新调用", async () => {
  const outputs = [JSON.stringify({ brief: { definition: "日常", exclusions: [] }, evidence: [{ ref: "R0", quote: "不在原文的引用" }] }), OK_BRIEF];
  let i = 0;
  const s = buildTargetApp({ complete: () => completion(outputs[i++]) });
  const first = await s.post("/v1/thoughts/category-brief", briefBody({ topic: { title: "主题甲" } }));
  assert.equal(first.status, 502);
  assert.equal((await first.json()).error.code, "MODEL_OUTPUT_INVALID");
  // 同证据已进入 24 小时冷却：不会再调模型
  const cooled = await s.post("/v1/thoughts/category-brief", briefBody({ topic: { title: "主题甲" }, operationId: "op-2" }));
  assert.equal(cooled.status, 429);
  const cooledBody = await cooled.json();
  assert.equal(cooledBody.error.code, "BACKGROUND_RETRY_DEFERRED");
  assert.ok(Date.parse(cooledBody.error.resetAt) > Date.now());
  assert.equal(s.seen.length, 1);
  // 证据变化（引擎版本升级）后允许再试一次
  const retried = await s.post("/v1/thoughts/category-brief", briefBody({ topic: { title: "主题甲" }, operationId: "op-3", engineVersion: "thought_semantic_v3.3" }));
  assert.equal(retried.status, 200);
  assert.equal(s.seen.length, 2);
});

const BAD_RELATE = OK_RELATE.replace("今晚跑步五公里感觉配速稳了很多", "完全不同的正文");
const BAD_BRIEF = OK_BRIEF.replace("片段0", "成员没有写过的内容");

test("关联冷却越过重启，证据变化可重试，过期后只放行一次并重用成功结果", async () => {
  let time = Date.now();
  const s = buildTargetApp({ now: () => time, complete: () => completion(s.seen.length === 1 ? BAD_RELATE : OK_RELATE) });
  const path = "/v1/thoughts/semantic-relate";
  const post = (op, extra) => s.post(path, relateBody({ operationId: op, ...extra }));
  assert.equal((await post("a")).status, 502);
  const row = s.db.prepare("SELECT * FROM background_brief_attempts").get();
  assert.equal(row.retry_at, time + 86400_000);
  assert.match(row.fingerprint, /^[a-f0-9]{64}$/);
  const afterRestart = createBackgroundCostGuard(s.db, loadConfig().backgroundCost, () => time);
  // 重新创建守卫并接入同一服务，验证 SQLite 中的失败记录。
  s.guard.relateAttempt = (key, action) => afterRestart.run(backgroundSubject("dev-1"), () => afterRestart.relateAttempt(key, action));
  assert.equal((await post("b")).status, 429);
  const candidates = relateBody().candidates;
  candidates[0].title = "训练日志";
  assert.equal((await post("c", { candidates })).status, 200);
  assert.equal((await post("d")).status, 429);
  time = row.retry_at;
  assert.equal((await post("e")).status, 200);
  assert.equal((await post("f")).headers.get("x-holo-replay"), "cache");
  assert.equal(s.seen.length, 3);
});

for (const kind of ["semantic_relate", "category_brief"]) {
  test(kind + "：不同输入连续失败暂停 15 分钟，其他用途和主体不受影响", async () => {
    let time = Date.now();
    const relate = kind === "semantic_relate";
    const s = buildTargetApp({ now: () => time, complete: r =>
      completion(r.purpose === "thought_semantic_relate_v1" ? BAD_RELATE : BAD_BRIEF) });
    const send = (i, device = "dev-1") => s.post("/v1/thoughts/" + kind.replace("_", "-"),
      relate ? relateBody({ operationId: "r" + i, target: { ref: "t", text: "跑步记录" + i } })
        : briefBody({ operationId: "b" + i, topic: { title: "生活记录" + i } }), { "x-holo-device-id": device });
    for (const i of [1, 2, 3]) {
      time += 45_000;
      assert.equal((await send(i)).status, 502);
    }
    const resetAt = time + 900_000;
    time += 45_000;
    const fourth = await send(4);
    assert.equal(fourth.status, 429);
    assert.deepEqual((await fourth.json()).error, { code: "BACKGROUND_RETRY_DEFERRED",
      message: "这批内容暂时无法整理，已暂停重复尝试", scope: kind, resetAt: new Date(resetAt).toISOString() });
    assert.equal(s.seen.length, 3);
    assert.equal(s.db.prepare("SELECT COUNT(*) n FROM background_cost_calls").get().n, 3);
    assert.equal((await send(5, "dev-2")).status, 502);
    assert.equal((await (relate ? s.post("/v1/thoughts/category-brief", briefBody())
      : s.post("/v1/thoughts/semantic-relate", relateBody()))).status, 502);
    time = resetAt;
    assert.equal((await send(4)).status, 502);
  });
}

test("关联同证据在途只发一份，晚到失败不能冲掉刚进入的暂停", async () => {
  let release;
  const pending = new Promise(resolve => { release = () => resolve(completion(BAD_RELATE)); });
  const s = buildTargetApp({ complete: () => s.seen.length === 1 ? pending : completion(BAD_RELATE) });
  const send = i => s.post("/v1/thoughts/semantic-relate", relateBody({
    operationId: "op-" + i, target: { ref: "t1", text: "跑步记录" + i },
  }));
  const slow = send(1);
  await new Promise(resolve => setImmediate(resolve));
  assert.equal((await send(1)).status, 409);
  for (const i of [2, 3, 4]) assert.equal((await send(i)).status, 502);
  release();
  assert.equal((await slow).status, 502);
  assert.equal((await send(5)).status, 429);
  assert.equal(s.seen.length, 4);
});

test("一次成功或超过五分钟打断连续失败，旧证据仍冷却", async () => {
  let time = Date.now();
  const s = buildTargetApp({ now: () => time, complete: r => {
    assert.ok(r.messages[0].content.startsWith("你是 Holo 归档类别理解器"));
    assert.match(r.messages[0].content, /逐条按 ref 回查/);
    return completion(s.seen.length === 3 ? OK_BRIEF : BAD_BRIEF);
  } });
  const send = i => s.post("/v1/thoughts/category-brief", briefBody({ operationId: "b" + i, topic: { title: "生活" + i } }));
  for (const i of [1, 2, 3, 4, 5, 6]) {
    if (i === 6) time += 301_000;
    assert.equal((await send(i)).status, i === 3 ? 200 : 502);
  }
  assert.equal((await send(1)).status, 429);
  assert.equal(s.seen.length, 6);
});

test("端到端：客户端断开不中断上游，结果留给重试命中", async () => {
  let release;
  const s = buildTargetApp({ complete: () => new Promise((resolve) => { release = () => resolve(completion(OK_BRIEF)); }) });
  const controller = new AbortController();
  const first = s.post("/v1/thoughts/category-brief", briefBody(), { signal: controller.signal }).catch((error) => error);
  await new Promise((resolve) => setTimeout(resolve, 20));
  controller.abort();
  await new Promise((resolve) => setTimeout(resolve, 20));
  assert.equal(s.seen.length, 1);
  // 2026-12-21 执行包 E · 5.2：客户端断开与服务端截止分开表达——接入重放缓存时上游不带客户端信号，
  // 服务端截止改由 timeoutMs 下传（到点归 UPSTREAM_TIMEOUT，不再被记成 499 客户端取消）。
  // 原保护意图不变：客户端断开不传到上游。
  assert.ok(s.seen[0].clientSignal == null || s.seen[0].clientSignal.aborted === false, "客户端断开不传到上游");
  assert.ok(Number.isFinite(s.seen[0].timeoutMs) && s.seen[0].timeoutMs > 0, "服务端截止以 timeoutMs 下传给适配器");
  release();
  await first.catch(() => {});
  const second = await s.post("/v1/thoughts/category-brief", briefBody({ operationId: "op-after-reconnect" }));
  assert.equal(second.status, 200);
  assert.equal(second.headers.get("x-holo-replay"), "cache");
  assert.equal(s.seen.length, 1);
});

test("端到端：同证据并发到达——第二个得到 409「处理中」，不是 24 小时冷却；随后重试命中重放", async () => {
  let release;
  const s = buildTargetApp({ complete: () => new Promise((resolve) => { release = () => resolve(completion(OK_BRIEF)); }) });
  const first = s.post("/v1/thoughts/category-brief", briefBody({ operationId: "op-1" }));
  await new Promise((resolve) => setTimeout(resolve, 15));
  const second = await s.post("/v1/thoughts/category-brief", briefBody({ operationId: "op-2" }));
  assert.equal(second.status, 409, "并发重复是「处理中」，不能报成冷却");
  const body = await second.json();
  assert.equal(body.error.code, "OPERATION_IN_PROGRESS");
  assert.equal(body.error.resetAt, undefined, "处理中不携带冷却时间，客户端只需短暂退避");
  assert.equal(s.seen.length, 1, "并发重复不触发第二次模型调用");
  release();
  assert.equal((await first).status, 200);
  // 在途结束后重试：命中重放缓存，仍只调过一次模型
  const third = await s.post("/v1/thoughts/category-brief", briefBody({ operationId: "op-3" }));
  assert.equal(third.status, 200);
  assert.equal(third.headers.get("x-holo-replay"), "cache");
  assert.equal(s.seen.length, 1);
});

test("端到端：模型失败后才是真冷却——429 的 resetAt 等于真实冷却到期", async () => {
  let time = Date.parse("2026-12-19T10:00:00+08:00");
  const s = buildTargetApp({ now: () => time,
    complete: () => completion(JSON.stringify({ brief: { definition: "日常", exclusions: [] }, evidence: [{ ref: "R0", quote: "伪造" }] })) });
  assert.equal((await s.post("/v1/thoughts/category-brief", briefBody({ operationId: "op-1" }))).status, 502);
  const row = s.db.prepare("SELECT retry_at, acquired_at FROM background_brief_attempts").get();
  assert.equal(row.acquired_at, null, "失败后占位清空，进入冷却态");
  assert.equal(row.retry_at, time + 86400_000, "无效输出冷却 24 小时");
  time += 1000;
  const cooled = await s.post("/v1/thoughts/category-brief", briefBody({ operationId: "op-2" }));
  assert.equal(cooled.status, 429);
  const { error } = await cooled.json();
  assert.equal(error.code, "BACKGROUND_RETRY_DEFERRED");
  assert.equal(error.resetAt, new Date(time + 86400_000 - 1000).toISOString(), "resetAt 是真实冷却到期时刻");
  // 冷却到期后放行一次
  time = row.retry_at + 1;
  s.seen.length = 0;
  const after = await s.post("/v1/thoughts/category-brief", briefBody({ operationId: "op-3" }));
  assert.notEqual(after.status, 429);
  assert.equal(s.seen.length, 1);
});

test("端到端：在途占位超过判定窗口（崩溃残留）按冷却处理", () => {
  let time = Date.parse("2026-12-19T10:00:00+08:00");
  const db = new Database(":memory:");
  const config = loadConfig({ backgroundCost: { monthlyCNY: 10, globalDailyCNY: 10, globalMonthlyCNY: 60 } }).backgroundCost;
  const guard = createBackgroundCostGuard(db, config, () => time);
  const never = () => new Promise(() => {});
  const running = guard.briefAttempt(["u1", "证据"], never);
  return (async () => {
    await assert.rejects(guard.briefAttempt(["u1", "证据"], never), (e) => e.code === "OPERATION_IN_PROGRESS" && e.status === 409);
    // 模拟进程崩溃：90 秒判定窗口过后重启，占位仍在
    time += 91_000;
    const restarted = createBackgroundCostGuard(db, config, () => time);
    await assert.rejects(restarted.briefAttempt(["u1", "证据"], never), (e) => e.code === "BACKGROUND_RETRY_DEFERRED" && e.status === 429);
    // 旧表（升级前写入、无 acquired_at 列）保持原行为：启动补列后旧行直接视为冷却
    const legacy = new Database(":memory:");
    legacy.exec(`CREATE TABLE background_brief_attempts (fingerprint TEXT PRIMARY KEY, retry_at INTEGER NOT NULL)`);
    const legacyFingerprint = createHash("sha256").update(JSON.stringify(["u1", "证据"])).digest("hex");
    legacy.prepare("INSERT INTO background_brief_attempts VALUES (?, ?)").run(legacyFingerprint, time + 3600_000);
    const upgraded = createBackgroundCostGuard(legacy, config, () => time);
    assert.deepEqual(legacy.prepare("PRAGMA table_info(background_brief_attempts)").all().map((c) => c.name), ["fingerprint", "retry_at", "acquired_at"]);
    await assert.rejects(upgraded.briefAttempt(["u1", "证据"], never), (e) => e.code === "BACKGROUND_RETRY_DEFERRED" && e.status === 429);
    // 其他主体不受影响
    let ran = false;
    await restarted.briefAttempt(["u2", "证据"], async () => { ran = true; return 1; });
    assert.equal(ran, true);
  })();
});

test("端到端：服务端超时（取消）不入成功缓存，下次重新调用", async () => {
  let calls = 0;
  const seenTimeouts = [];
  const s = buildTargetApp({
    semantic: { deadlineMs: 30 },
    // 2026-12-21 执行包 E · 5.2：服务端截止不再混进 clientSignal，而是以 timeoutMs 下传；
    // 桩供应商按新契约「到 timeoutMs 即中止」模拟上游被服务端截止取消
    complete: (request) => new Promise((resolve, reject) => {
      calls++;
      seenTimeouts.push(request.timeoutMs);
      const timer = setTimeout(() => reject(Object.assign(new Error("aborted"), { name: "AbortError" })), request.timeoutMs ?? 30);
      request.clientSignal?.addEventListener("abort", () => { clearTimeout(timer); reject(Object.assign(new Error("aborted"), { name: "AbortError" })); }, { once: true });
    }),
  });
  const first = await s.post("/v1/thoughts/semantic-relate", relateBody());
  assert.equal(first.status, 500, "上游被服务端 deadline 取消");
  assert.ok(seenTimeouts[0] > 0 && seenTimeouts[0] <= 30, `服务端截止应以 timeoutMs 下传：${seenTimeouts[0]}`);
  const second = await s.post("/v1/thoughts/semantic-relate", relateBody({ operationId: "after-timeout" }));
  assert.equal(second.headers.get("x-holo-replay"), null, "被取消的调用不能留下可重放的结果");
  assert.equal(calls, 2, "重试重新触达上游，证明缓存里没有被取消的那次");
});

test("端到端：模型通道缺失（503）不留悬挂预留", async () => {
  const s = buildTargetApp({ routes: { thought_semantic_relate_v1: { provider: "ghost", model: "m", maxTokens: 1400 } } });
  const res = await s.post("/v1/thoughts/semantic-relate", relateBody());
  assert.equal(res.status, 503);
  assert.equal((await res.json()).error.code, "MODEL_UNAVAILABLE");
  assert.equal(s.seen.length, 0);
  assert.equal(s.db.prepare("SELECT COUNT(*) AS n FROM thought_organize_operations").get().n, 0,
    "通道缺失时不应产生任何预算操作记录");
  const brief = buildTargetApp({ routes: { thought_category_brief_v1: { provider: "ghost", model: "m", maxTokens: 600 } } });
  assert.equal((await brief.post("/v1/thoughts/category-brief", briefBody())).status, 503);
  assert.equal(brief.db.prepare("SELECT COUNT(*) AS n FROM thought_organize_operations").get().n, 0);
});

test("端到端：空请求体 / 非对象 JSON 返回 400 而不是 500", async () => {
  const records = [];
  const s = buildTargetApp({ onRejected: (r) => records.push(r) });
  for (const raw of ["null", "[1,2]", '"x"', "{}", "0"]) {
    const res = await s.post("/v1/thoughts/topic-name", raw);
    assert.equal(res.status, 400, `topic-name body=${raw}`);
    assert.equal((await res.json()).error.code, "INVALID_REQUEST");
  }
  for (const raw of ["null", "[1,2]", "{}"]) {
    const res = await s.post("/v1/thoughts/semantic-relate", raw);
    assert.equal(res.status, 400, `semantic-relate body=${raw}`);
    assert.equal((await res.json()).error.code, "INVALID_REQUEST");
  }
  assert.deepEqual(records.map((r) => `${r.kind}:${r.reason}`), [
    "topic_name:envelope", "topic_name:envelope", "topic_name:envelope", "topic_name:envelope", "topic_name:envelope",
    "semantic_relate:envelope", "semantic_relate:envelope", "semantic_relate:envelope",
  ]);
  assert.equal(s.seen.length, 0);
});

test("端到端：请求体超过路由字节上限返回 413，且不消耗业务桶", async () => {
  const s = buildTargetApp();
  const padding = "x".repeat(BRIEF_LIMITS.requestBodyMaxBytes);
  const res = await s.post("/v1/thoughts/category-brief", JSON.stringify({ ...briefBody(), padding }));
  assert.equal(res.status, 413);
  assert.equal((await res.json()).error.code, "INPUT_TOO_LARGE");
  assert.equal(s.seen.length, 0);
  assert.equal(s.db.prepare("SELECT COUNT(*) AS n FROM rate_limits WHERE key LIKE '%admitted'").get().n, 0);
});

test("端到端：主题命名 v2 超 96KiB 入口上限返回 413（现状契约，提示语待 AI1 调整）", async () => {
  const s = buildTargetApp({ complete: () => completion(JSON.stringify({ outcome: "no_topic" })) });
  const big = nameBody({ schemaVersion: 2, representatives: Array.from({ length: 8 }, (_, i) => ({ ref: `R${i}`, text: han(5000) })) });
  assert.ok(Buffer.byteLength(JSON.stringify(big)) < THOUGHT_REQUEST_KINDS.topic_name.maxBytes, "仍在 256KiB 协议内");
  const res = await s.post("/v1/thoughts/topic-name", big);
  assert.equal(res.status, 413);
  assert.equal((await res.json()).error.code, "BACKGROUND_INPUT_TOO_LARGE");
  assert.equal(s.seen.length, 0);
});

test("端到端：后台总预算 429 带 scope，区分主体日与主体月", async () => {
  let time = Date.parse("2026-12-19T10:00:00+08:00");
  const daily = buildTargetApp({ now: () => time, backgroundCost: { dailyCNY: 0.000001, monthlyCNY: 1, globalDailyCNY: 1, globalMonthlyCNY: 60 } });
  const res = await daily.post("/v1/thoughts/category-brief", briefBody());
  assert.equal(res.status, 429);
  const { error } = await res.json();
  assert.equal(error.code, "BACKGROUND_BUDGET_EXCEEDED");
  assert.equal(error.scope, "subject_day");
  assert.equal(error.resetAt, "2026-12-19T16:00:00.000Z", "主体日预算按北京时间次日 0 点重置");
  const monthly = buildTargetApp({ now: () => time, backgroundCost: { dailyCNY: 1, monthlyCNY: 0.000001, globalDailyCNY: 1, globalMonthlyCNY: 60 } });
  const mres = await monthly.post("/v1/thoughts/category-brief", briefBody());
  assert.equal(mres.status, 429);
  const merr = (await mres.json()).error;
  assert.equal(merr.code, "BACKGROUND_BUDGET_EXCEEDED");
  assert.equal(merr.scope, "subject_month");
  assert.equal(merr.resetAt, "2026-12-31T16:00:00.000Z", "主体月预算按下月 1 日 0 点（北京时间）重置");
});

test("端到端：主体日预算 429 带 scope=subject_day 与上海日 resetAt", async () => {
  const s = buildTargetApp({ now: () => Date.parse("2026-12-19T10:00:00+08:00"), semantic: { budgets: { perSubjectDailyCNY: 0.000001, moderationPerCallCNY: 0 } } });
  const res = await s.post("/v1/thoughts/semantic-relate", relateBody());
  assert.equal(res.status, 429);
  const { error } = await res.json();
  assert.equal(error.code, "BUDGET_EXCEEDED");
  assert.equal(error.scope, "subject_day");
  assert.equal(error.resetAt, "2026-12-20T00:00:00+08:00");
});

test("端到端：开发设备池与真实用户池隔离不变；未注入开发判定时全部按真实用户池", async () => {
  const caps = { dailyCNY: 0.000001, monthlyCNY: 1, globalDailyCNY: 1, globalMonthlyCNY: 60,
    dev: { dailyCNY: 1, monthlyCNY: 20, discoveryDailyCNY: 1, discoveryMonthlyCNY: 5, globalDailyCNY: 3, globalMonthlyCNY: 40 } };
  const devSubjects = new Set([backgroundSubject("dev-device", null)]);
  const pooled = buildTargetApp({ backgroundCost: caps, isDevSubject: (subject) => devSubjects.has(subject) });
  // 真实用户池：日预算极小，立即撞墙
  const user = await pooled.post("/v1/thoughts/category-brief", briefBody(), { "x-holo-device-id": "user-device" });
  assert.equal(user.status, 429);
  assert.equal((await user.json()).error.scope, "subject_day");
  // 开发设备：走开发池的放宽额度，照常放行，且记入 dev 池
  const dev = await pooled.post("/v1/thoughts/category-brief", briefBody(), { "x-holo-device-id": "dev-device" });
  assert.equal(dev.status, 200);
  assert.deepEqual(pooled.db.prepare("SELECT pool FROM background_cost_calls").all().map((r) => r.pool), ["dev"]);
  // 未注入开发判定：开发设备同样按真实用户池记账，不放宽
  const unpooled = buildTargetApp({ backgroundCost: caps });
  assert.equal((await unpooled.post("/v1/thoughts/category-brief", briefBody(), { "x-holo-device-id": "dev-device" })).status, 429);
  assert.equal(unpooled.db.prepare("SELECT COUNT(*) AS n FROM background_cost_calls WHERE pool = 'dev'").get().n, 0);
});

test("端到端：业务预算台账每次任务只结算一次，失败按实际用量计", async () => {
  const s = buildTargetApp({ semantic: { budgets: { perSubjectDailyCNY: 0, moderationPerCallCNY: 0 } },
    complete: () => completion(JSON.stringify({ brief: { definition: "日常", exclusions: [] }, evidence: [{ ref: "R0", quote: "伪造" }] }), { prompt_tokens: 123, completion_tokens: 45 }) });
  const res = await s.post("/v1/thoughts/category-brief", briefBody({ operationId: "op-fail" }));
  assert.equal(res.status, 502);
  const row = s.db.prepare("SELECT status, reserved_micro, committed_micro FROM thought_organize_operations WHERE operation_id = 'op-fail'").get();
  assert.deepEqual(row, { status: "failed", reserved_micro: 0, committed_micro: Math.round(123 * 3 + 45 * 9) },
    "失败按实际用量结算一次，预留清零");
  const day = s.db.prepare("SELECT reserved_micro, committed_micro FROM thought_organize_budget").get();
  assert.deepEqual(day, { reserved_micro: 0, committed_micro: Math.round(123 * 3 + 45 * 9) });
});

// ─────────────────── F. 生产路由接入验收（常驻） ───────────────────
// 断言的是真实 app.js 上的 B2 行为。2026-12-19 AI1 已把守卫接入 app.js，以下三条从「集成待验」
// 转为常驻用例：接线一旦被后续改动碰坏，这里会立刻变红。

async function productionApp(options = {}) {
  const { createApp } = await import("../src/app.js");
  const { createDatabase } = await import("../src/db/database.js");
  const database = createDatabase({ dbPath: ":memory:" });
  let calls = 0;
  const app = createApp({
    database,
    auth: { enforceAppAttest: false, enforceDeviceSession: false },
    aiCallLogs: { enabled: false },
    thoughtSemanticRelate: { enabled: true, privacyVerified: true },
    thoughtTopicInsight: { enabled: true, privacyVerified: true },
    routes: {
      thought_category_brief_v1: { provider: "stub", model: "m", maxTokens: 600 },
      thought_semantic_relate_v1: { provider: "stub", model: "m", maxTokens: 1400 },
      thought_topic_name_v1: { provider: "stub", model: "m", maxTokens: 1600 },
    },
    providerOverrides: new Map([["stub", { async complete(request) {
      calls++;
      return completion(request.purpose === "thought_semantic_relate_v1" ? OK_RELATE : OK_BRIEF);
    } }]]),
    ...options,
  });
  const post = (path, body, headers = {}) => app.request(path, {
    method: "POST", body: typeof body === "string" ? body : JSON.stringify(body),
    headers: { "content-type": "application/json", "user-agent": "Holo/68 CFNetwork/test", "x-holo-device-id": "prod-route-dev", ...headers },
  });
  return { post, calls: () => calls, db: database.db };
}

test("【生产路由】坏类别请求风暴不消耗合法关联的名额", async () => {
  const { post, calls } = await productionApp();
  const bad = briefBody({ topic: { title: han(31) + "📝" } });
  // 旧路由：20 个坏请求占满入口桶，合法关联被 429；
  // 新路由：第 11 个坏请求起被非法上限挡住（入口桶只到 10），合法关联照常放行。
  let bad400 = 0;
  let bad429 = 0;
  for (let i = 0; i < 20; i++) {
    const status = (await post("/v1/thoughts/category-brief", { ...bad, operationId: `bad-${i}` })).status;
    if (status === 400) bad400++;
    if (status === 429) bad429++;
  }
  const res = await post("/v1/thoughts/semantic-relate", relateBody());
  assert.equal(res.status, 200, `坏请求 400×${bad400} / 429×${bad429} 之后，合法关联应仍可执行`);
  assert.equal(calls(), 1);
});

test("【生产路由】分钟限频 429 带 resetAt", async () => {
  const { post } = await productionApp({ thoughtSemanticRelate: { enabled: true, privacyVerified: true, requestLimits: { perMinute: 1, perDay: 0 } } });
  await post("/v1/thoughts/semantic-relate", relateBody({ operationId: "a" }));
  const res = await post("/v1/thoughts/semantic-relate", relateBody({ operationId: "b" }));
  assert.equal(res.status, 429);
  assert.match((await res.json()).error.resetAt, /^\d{4}-\d{2}-\d{2}T\d{2}:\d{2}:00\.000Z$/);
});

test("【生产路由】类别定义同证据换 operationId 重发命中重放", async () => {
  const { post, calls } = await productionApp();
  await post("/v1/thoughts/category-brief", briefBody({ operationId: "one" }));
  const second = await post("/v1/thoughts/category-brief", briefBody({ operationId: "two" }));
  assert.equal(second.status, 200);
  assert.equal(second.headers.get("x-holo-replay"), "cache");
  assert.equal(calls(), 1);
});
