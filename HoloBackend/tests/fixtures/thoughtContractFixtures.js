// 想法三接口 · 跨端契约响应夹具生成器（2026-12-19，AI3 提出）
//
// 用途：让客户端的契约测试解码「后端真实产出」的 JSON，而不是手抄文档样例。
//   - `generateThoughtContractFixtures()`：用真实 createApp（生产路由）+ 内存库 + 替身模型，
//     把每个场景真实打一遍，采集状态码、响应头与响应体。全部合成输入。
//   - `exportThoughtContractFixtures.mjs`：调用它并落盘 `thoughtContractResponses.json`。
//   - `tests/thought-contract-fixtures.test.js`：实时生成并与落盘文件逐字节比对（防漂移）——
//     后端响应形状一变就变红，提醒同步客户端夹具。
//
// 时间字段归一化：生产装配的时钟不可注入，429 里的 resetAt 是真实时刻。夹具里按格式替换为固定示例值，
// 并另记 resetAtFormat（utc-millis | shanghai-offset），客户端据此断言「两种 ISO 格式都能解析」。
//
// 纪律：夹具不含任何真实用户内容；请求体与模型输出都是本文件里的合成文本。

import { createApp } from "../../src/app.js";
import { createDatabase } from "../../src/db/database.js";

export const FIXTURE_GENERATOR_VERSION = "thought-contract-fixtures/2026-12-19.2";

const han = (n) => "汉".repeat(n);
const ROUTES = {
  thought_category_brief_v1: { provider: "stub", model: "stub-model", maxTokens: 600 },
  thought_semantic_relate_v1: { provider: "stub", model: "stub-model", maxTokens: 1400 },
  thought_topic_name_v1: { provider: "stub", model: "stub-model", maxTokens: 1600 },
};
const BASE = {
  auth: { enforceAppAttest: false, enforceDeviceSession: false },
  aiCallLogs: { enabled: false },
  thoughtSemanticRelate: { enabled: true, privacyVerified: true },
  thoughtTopicInsight: { enabled: true, privacyVerified: true },
  thoughtScopeRules: { enabled: true },
  routes: ROUTES,
  runtimeEnvironment: "test",
};

// ───────────────────────────── 合成请求与模型输出 ─────────────────────────────

export const SYNTHETIC = Object.freeze({
  briefRequest: {
    schemaVersion: 1, operationId: "11111111-2222-4333-8444-555555555555", engineVersion: "thought_semantic_v3.2",
    topic: { title: "跑步训练", userDefinition: null, currentBrief: null },
    members: [
      { ref: "aaaa0000-0000-4000-8000-000000000001", text: "今天跑了五公里。", source: "user" },
      { ref: "aaaa0000-0000-4000-8000-000000000002", text: "配速比上周快了一点。", source: "user" },
      { ref: "aaaa0000-0000-4000-8000-000000000003", text: "周三想休息一天。", source: "ai" },
    ],
    removals: [],
  },
  briefOutput: { brief: { definition: "围绕跑步训练的记录与配速反思。", exclusions: ["纯转载"] },
    evidence: [{ ref: "aaaa0000-0000-4000-8000-000000000001", quote: "今天跑了五公里。" }] },
  briefInvalidOutput: { brief: { definition: "围绕跑步训练的记录。", exclusions: [] },
    evidence: [{ ref: "aaaa0000-0000-4000-8000-000000000001", quote: "原文里没有的引用" }] },
  relateRequest: {
    schemaVersion: 3, operationId: "66666666-7777-4888-9999-000000000000", textRevision: "rev-1", engineVersion: "thought_semantic_v3.2",
    target: { ref: "bbbb0000-0000-4000-8000-000000000001", text: "今晚跑步五公里感觉配速稳了很多" },
    candidates: [{ ref: "cccc0000-0000-4000-8000-000000000001", title: "跑步训练", kind: "thread",
      representatives: [{ ref: "dddd0000-0000-4000-8000-000000000001", text: "上周开始记录每次跑步配速" }] }],
  },
  relateOutput: { decisions: [{ candidateRef: "cccc0000-0000-4000-8000-000000000001", relation: "same_thread",
    quote: "今晚跑步五公里感觉配速稳了很多", rangeUTF16: [0, 16], representativeRef: "dddd0000-0000-4000-8000-000000000001",
    representativeQuote: "上周开始记录每次跑步配速", sharedSubject: "个人跑步配速" }] },
  nameV1Request: { schemaVersion: 1, operationId: "88888888-9999-4aaa-8bbb-000000000000", engineVersion: "thought_semantic_v3.2",
    representatives: [{ ref: "eeee0000-0000-4000-8000-000000000001", text: "今天跑了五公里" }, { ref: "eeee0000-0000-4000-8000-000000000002", text: "配速比上周快" }] },
  nameV1Output: { name: "跑步训练" },
  nameV2Request: { schemaVersion: 2, operationId: "99999999-aaaa-4bbb-8ccc-000000000000", engineVersion: "thought_semantic_v3.2",
    representatives: [
      { ref: "eeee0000-0000-4000-8000-000000000001", text: "今天跑了五公里。" },
      { ref: "eeee0000-0000-4000-8000-000000000002", text: "配速比上周快了一点。" },
      { ref: "eeee0000-0000-4000-8000-000000000003", text: "下周想试试六公里。" },
    ] },
  nameV2NoTopicOutput: { outcome: "no_topic" },
  nameV2TopicOutput: { outcome: "topic", name: "跑步训练", definition: "围绕跑步训练的记录与反思。",
    members: [
      { ref: "eeee0000-0000-4000-8000-000000000001", quote: "今天跑了五公里。" },
      { ref: "eeee0000-0000-4000-8000-000000000002", quote: "配速比上周快了一点。" },
      { ref: "eeee0000-0000-4000-8000-000000000003", quote: "下周想试试六公里。" },
    ] },
});

const completion = (content) => ({
  choices: [{ index: 0, message: { role: "assistant", content }, finish_reason: "stop" }],
  usage: { prompt_tokens: 300, completion_tokens: 80 },
});

/** 把响应归一成夹具条目：状态、相关响应头、JSON 体；resetAt 换成固定示例并标注格式。 */
async function capture(response) {
  const text = await response.text();
  let body;
  try { body = JSON.parse(text); } catch { body = { raw: text }; }
  const entry = { status: response.status, body };
  const replay = response.headers.get("x-holo-replay");
  if (replay) entry.replayHeader = replay;
  const cacheControl = response.headers.get("cache-control");
  if (cacheControl) entry.cacheControl = cacheControl;
  const error = body?.error;
  if (error && typeof error.resetAt === "string") {
    if (/^\d{4}-\d{2}-\d{2}T\d{2}:\d{2}:\d{2}\.\d{3}Z$/.test(error.resetAt)) {
      entry.resetAtFormat = "utc-millis";
      error.resetAt = "2026-12-19T09:07:00.000Z";
    } else if (/^\d{4}-\d{2}-\d{2}T\d{2}:\d{2}:\d{2}\+08:00$/.test(error.resetAt)) {
      entry.resetAtFormat = "shanghai-offset";
      error.resetAt = "2026-12-20T00:00:00+08:00";
    } else {
      throw new Error(`未知的 resetAt 格式：${error.resetAt}`);
    }
  }
  return entry;
}

/** 建一个真实服务实例；model 是替身模型的 complete。一律用内存库，绝不触碰默认的数据目录。 */
function makeApp(options, model) {
  return createApp({
    database: createDatabase({ dbPath: ":memory:" }),
    ...BASE,
    ...options,                       // 调用方传入的字面量配置（可能含函数，不做深拷贝）
    providerOverrides: new Map([["stub", { async complete(request) { return model(request); } }]]),
  });
}

const post = (app, path, body, headers = {}) => app.request(path, {
  method: "POST",
  body: typeof body === "string" ? body : JSON.stringify(body),
  headers: { "content-type": "application/json", "user-agent": "Holo/68 CFNetwork/test", "x-holo-device-id": "fixture-device", ...headers },
});

const withOperationId = (request, operationId) => ({ ...structuredClone(request), operationId });

/** 全部场景。每个场景自带一个服务实例，互不串计数。 */
export async function generateThoughtContractFixtures() {
  const fixtures = {};
  const json = (value) => JSON.stringify(value);

  // ── 成功 ──
  {
    const app = makeApp({}, () => completion(json(SYNTHETIC.briefOutput)));
    fixtures["brief.success.200"] = { request: SYNTHETIC.briefRequest, path: "/v1/thoughts/category-brief",
      note: "类别定义成功；evidence.ref 必来自 members，quote 为该成员原文逐字子串", ...(await capture(await post(app, "/v1/thoughts/category-brief", SYNTHETIC.briefRequest))) };
  }
  {
    const app = makeApp({ contentModeration: { isEnabled: () => true, moderate: async () => ({ passed: false }) } }, () => completion(json(SYNTHETIC.briefOutput)));
    fixtures["brief.moderation_blocked.200"] = { request: SYNTHETIC.briefRequest, path: "/v1/thoughts/category-brief",
      note: "内容审核未通过：HTTP 200、outcome=deferred，不是错误", ...(await capture(await post(app, "/v1/thoughts/category-brief", SYNTHETIC.briefRequest))) };
  }
  {
    const app = makeApp({}, () => completion(json(SYNTHETIC.relateOutput)));
    fixtures["relate.success.200"] = { request: SYNTHETIC.relateRequest, path: "/v1/thoughts/semantic-relate",
      note: "语义关联成功；rangeUTF16 是半开区间，由服务端从原文计算", ...(await capture(await post(app, "/v1/thoughts/semantic-relate", SYNTHETIC.relateRequest))) };
  }
  {
    const app = makeApp({}, () => completion(json(SYNTHETIC.nameV1Output)));
    fixtures["name.v1.success.200"] = { request: SYNTHETIC.nameV1Request, path: "/v1/thoughts/topic-name",
      ...(await capture(await post(app, "/v1/thoughts/topic-name", SYNTHETIC.nameV1Request))) };
  }
  {
    const app = makeApp({}, () => completion(json(SYNTHETIC.nameV2NoTopicOutput)));
    fixtures["name.v2.no_topic.200"] = { request: SYNTHETIC.nameV2Request, path: "/v1/thoughts/topic-name",
      note: "证据不足是有效结果：outcome=no_topic，不要重发同一簇", ...(await capture(await post(app, "/v1/thoughts/topic-name", SYNTHETIC.nameV2Request))) };
  }
  {
    const app = makeApp({}, () => completion(json(SYNTHETIC.nameV2TopicOutput)));
    fixtures["name.v2.topic.200"] = { request: SYNTHETIC.nameV2Request, path: "/v1/thoughts/topic-name",
      note: "自动成题；成员引用由服务端从原文计算 rangeUTF16", ...(await capture(await post(app, "/v1/thoughts/topic-name", SYNTHETIC.nameV2Request))) };
  }

  // ── 400 输入不合法（响应体不带原因，原因只进服务端日志）──
  {
    const app = makeApp({}, () => completion(json(SYNTHETIC.briefOutput)));
    fixtures["brief.title_length.400"] = { request: { ...structuredClone(SYNTHETIC.briefRequest), topic: { title: `${han(31)}📝` } },
      path: "/v1/thoughts/category-brief", note: "标题 31 个汉字 + 1 个 emoji = 33 个 UTF-16 单位，超过上限 32",
      ...(await capture(await post(app, "/v1/thoughts/category-brief", { ...structuredClone(SYNTHETIC.briefRequest), topic: { title: `${han(31)}📝` } }))) };
    fixtures["any.invalid_json.400"] = { request: "{not json", path: "/v1/thoughts/category-brief",
      ...(await capture(await post(app, "/v1/thoughts/category-brief", "{not json"))) };
    fixtures["any.not_object.400"] = { request: "[1,2]", path: "/v1/thoughts/topic-name",
      ...(await capture(await post(app, "/v1/thoughts/topic-name", "[1,2]"))) };
  }

  // ── 409 同证据并发在途 ──
  {
    let release;
    const app = makeApp({}, () => new Promise((resolve) => { release = () => resolve(completion(json(SYNTHETIC.briefOutput))); }));
    const first = post(app, "/v1/thoughts/category-brief", SYNTHETIC.briefRequest);
    await new Promise((resolve) => setTimeout(resolve, 15));
    const second = await capture(await post(app, "/v1/thoughts/category-brief", withOperationId(SYNTHETIC.briefRequest, "11111111-2222-4333-8444-555555555556")));
    release();
    await first;
    fixtures["brief.operation_in_progress.409"] = { request: withOperationId(SYNTHETIC.briefRequest, "11111111-2222-4333-8444-555555555556"),
      path: "/v1/thoughts/category-brief", note: "同证据并发：第二个请求 409，不带 resetAt，短暂退避后重试即命中重放", ...second };
  }

  // ── 429 分钟限频：入口总量 ──
  {
    const app = makeApp({ thoughtSemanticRelate: { ...BASE.thoughtSemanticRelate, requestLimits: { perMinute: 2, perDay: 0 } } }, () => completion(json(SYNTHETIC.relateOutput)));
    await post(app, "/v1/thoughts/semantic-relate", SYNTHETIC.relateRequest);
    await post(app, "/v1/thoughts/semantic-relate", withOperationId(SYNTHETIC.relateRequest, "66666666-7777-4888-9999-000000000001"));
    fixtures["relate.minute_limit.429"] = { request: withOperationId(SYNTHETIC.relateRequest, "66666666-7777-4888-9999-000000000002"),
      path: "/v1/thoughts/semantic-relate", note: "入口总量分钟限频：reason=minute_limit，无 scope", resetAtKind: "minute",
      ...(await capture(await post(app, "/v1/thoughts/semantic-relate", withOperationId(SYNTHETIC.relateRequest, "66666666-7777-4888-9999-000000000002")))) };
  }
  // ── 429 非法请求保护 ──
  {
    const app = makeApp({}, () => completion(json(SYNTHETIC.briefOutput)));
    const bad = { ...structuredClone(SYNTHETIC.briefRequest), topic: { title: han(40) } };
    for (let i = 0; i < 10; i++) await post(app, "/v1/thoughts/category-brief", { ...bad, operationId: `bad-${i}` });
    fixtures["brief.invalid_request_limit.429"] = { request: { ...bad, operationId: "bad-10" }, path: "/v1/thoughts/category-brief",
      note: "每分钟第 11 个校验失败的请求：reason=invalid_request_limit；只推迟该设备，合法请求的名额不受影响", resetAtKind: "minute",
      ...(await capture(await post(app, "/v1/thoughts/category-brief", { ...bad, operationId: "bad-10" }))) };
  }
  // ── 429 业务桶（单类收紧）──
  {
    const app = makeApp({ thoughtSemanticRelate: { ...BASE.thoughtSemanticRelate, requestLimits: { perMinute: 20, perDay: 0, admittedPerMinute: 1 } } }, () => completion(json(SYNTHETIC.relateOutput)));
    await post(app, "/v1/thoughts/semantic-relate", SYNTHETIC.relateRequest);
    fixtures["relate.admitted_minute_limit.429"] = { request: withOperationId(SYNTHETIC.relateRequest, "66666666-7777-4888-9999-000000000003"),
      path: "/v1/thoughts/semantic-relate", note: "业务桶（运维单独收紧语义关联时才出现）：reason=minute_limit + scope=semantic_relate", resetAtKind: "minute",
      ...(await capture(await post(app, "/v1/thoughts/semantic-relate", withOperationId(SYNTHETIC.relateRequest, "66666666-7777-4888-9999-000000000003")))) };
  }
  // ── 429 入口总量日上限 ──
  {
    const app = makeApp({ thoughtTopicInsight: { ...BASE.thoughtTopicInsight, requestLimits: { perMinute: 50, perDay: 1 } } }, () => completion(json(SYNTHETIC.nameV1Output)));
    await post(app, "/v1/thoughts/topic-name", SYNTHETIC.nameV1Request);
    fixtures["name.daily_limit.429"] = { request: withOperationId(SYNTHETIC.nameV1Request, "88888888-9999-4aaa-8bbb-000000000001"),
      path: "/v1/thoughts/topic-name", note: "入口总量日上限：reason=daily_limit，按 UTC 自然日重置", resetAtKind: "day-utc",
      ...(await capture(await post(app, "/v1/thoughts/topic-name", withOperationId(SYNTHETIC.nameV1Request, "88888888-9999-4aaa-8bbb-000000000001")))) };
  }

  // ── 429 主体日预算（想法整理专用台账，+08:00 格式）──
  {
    const app = makeApp({ thoughtSemanticRelate: { ...BASE.thoughtSemanticRelate, budgets: { perSubjectDailyCNY: 0.000001, moderationPerCallCNY: 0 } } }, () => completion(json(SYNTHETIC.relateOutput)));
    fixtures["relate.budget_exceeded.subject_day.429"] = { request: SYNTHETIC.relateRequest, path: "/v1/thoughts/semantic-relate",
      note: "主体日预算：今天的整理额度用完，明天恢复——不是会员月度积分", resetAtKind: "day-shanghai",
      ...(await capture(await post(app, "/v1/thoughts/semantic-relate", SYNTHETIC.relateRequest))) };
  }
  // ── 429 后台总预算四档（UTC 格式）──
  const costCase = async (id, caps, note, resetAtKind) => {
    const app = makeApp({ backgroundCost: caps }, () => completion(json(SYNTHETIC.briefOutput)));
    fixtures[id] = { request: SYNTHETIC.briefRequest, path: "/v1/thoughts/category-brief", note, resetAtKind,
      ...(await capture(await post(app, "/v1/thoughts/category-brief", SYNTHETIC.briefRequest))) };
  };
  await costCase("brief.background_budget.subject_day.429",
    { dailyCNY: 0.000001, monthlyCNY: 1, globalDailyCNY: 1, globalMonthlyCNY: 60 }, "后台总预算·主体日", "day-shanghai");
  await costCase("brief.background_budget.subject_month.429",
    { dailyCNY: 1, monthlyCNY: 0.000001, globalDailyCNY: 1, globalMonthlyCNY: 60 }, "后台总预算·主体月：等到下月 1 日", "month-shanghai");
  await costCase("brief.background_budget.global_day.429",
    { dailyCNY: 1, monthlyCNY: 1, globalDailyCNY: 0.000001, globalMonthlyCNY: 60 }, "后台总预算·全站日", "day-shanghai");
  await costCase("brief.background_budget.global_month.429",
    { dailyCNY: 1, monthlyCNY: 1, globalDailyCNY: 1, globalMonthlyCNY: 0.000001 }, "后台总预算·全站月", "month-shanghai");

  // ── 502 模型输出无效 → 同证据冷却 429 ──
  {
    const app = makeApp({}, () => completion(json(SYNTHETIC.briefInvalidOutput)));
    fixtures["brief.model_output_invalid.502"] = { request: SYNTHETIC.briefRequest, path: "/v1/thoughts/category-brief",
      note: "模型输出不合约：钱已花、无可落库结果；具体原因只在服务端", ...(await capture(await post(app, "/v1/thoughts/category-brief", SYNTHETIC.briefRequest))) };
    fixtures["brief.retry_deferred.429"] = { request: withOperationId(SYNTHETIC.briefRequest, "11111111-2222-4333-8444-555555555557"),
      path: "/v1/thoughts/category-brief", note: "同证据冷却中：只推迟这一个对象，24 小时后或证据变化后恢复", resetAtKind: "evidence-cooldown",
      ...(await capture(await post(app, "/v1/thoughts/category-brief", withOperationId(SYNTHETIC.briefRequest, "11111111-2222-4333-8444-555555555557")))) };
  }
  {
    const app = makeApp({}, () => completion("   "));
    fixtures["brief.empty_model_response.502"] = { request: SYNTHETIC.briefRequest, path: "/v1/thoughts/category-brief",
      ...(await capture(await post(app, "/v1/thoughts/category-brief", SYNTHETIC.briefRequest))) };
  }

  // ── 503 / 426 / 413 ──
  {
    const app = makeApp({ thoughtSemanticRelate: { enabled: false } }, () => completion(json(SYNTHETIC.briefOutput)));
    fixtures["brief.semantic_disabled.503"] = { request: SYNTHETIC.briefRequest, path: "/v1/thoughts/category-brief",
      ...(await capture(await post(app, "/v1/thoughts/category-brief", SYNTHETIC.briefRequest))) };
  }
  {
    const app = makeApp({ thoughtSemanticRelate: { privacyVerified: false } }, () => completion(json(SYNTHETIC.briefOutput)));
    fixtures["brief.privacy_unverified.503"] = { request: SYNTHETIC.briefRequest, path: "/v1/thoughts/category-brief",
      ...(await capture(await post(app, "/v1/thoughts/category-brief", SYNTHETIC.briefRequest))) };
  }
  {
    const app = makeApp({ thoughtScopeRules: { enabled: false } }, () => completion(json(SYNTHETIC.relateOutput)));
    const request = { ...structuredClone(SYNTHETIC.relateRequest), schemaVersion: 4 };
    fixtures["relate.scope_rules_disabled.503"] = { request, path: "/v1/thoughts/semantic-relate",
      note: "schema 4 灰度关闭：任何 schema 4 请求（不论字段是否合法）同一个 503", ...(await capture(await post(app, "/v1/thoughts/semantic-relate", request))) };
  }
  {
    const app = makeApp({ routes: { ...ROUTES, thought_category_brief_v1: { provider: "ghost", model: "m", maxTokens: 600 } } }, () => completion("{}"));
    fixtures["brief.model_unavailable.503"] = { request: SYNTHETIC.briefRequest, path: "/v1/thoughts/category-brief",
      ...(await capture(await post(app, "/v1/thoughts/category-brief", SYNTHETIC.briefRequest))) };
  }
  {
    const app = makeApp({}, () => completion(json(SYNTHETIC.briefOutput)));
    fixtures["brief.client_update_required.426"] = { request: SYNTHETIC.briefRequest, path: "/v1/thoughts/category-brief",
      requestHeaders: { "user-agent": "Holo/31 CFNetwork/test" },
      ...(await capture(await post(app, "/v1/thoughts/category-brief", SYNTHETIC.briefRequest, { "user-agent": "Holo/31 CFNetwork/test" }))) };
    fixtures["name.background_input_too_large.413"] = {
      request: { ...structuredClone(SYNTHETIC.nameV2Request), representatives: Array.from({ length: 8 }, (_, i) => ({ ref: `eeee0000-0000-4000-8000-0000000000${String(i + 1).padStart(2, "0")}`, text: han(5000) })) },
      path: "/v1/thoughts/topic-name", note: "v2 协议允许 256 KiB，但后台入口只放 96 KiB：结构合法的大请求在此被拦",
      ...(await capture(await post(app, "/v1/thoughts/topic-name", { ...structuredClone(SYNTHETIC.nameV2Request), representatives: Array.from({ length: 8 }, (_, i) => ({ ref: `eeee0000-0000-4000-8000-0000000000${String(i + 1).padStart(2, "0")}`, text: han(5000) })) }))) };
  }

  return {
    generator: FIXTURE_GENERATOR_VERSION,
    synthetic: true,
    resetAtExamples: { "utc-millis": "2026-12-19T09:07:00.000Z", "shanghai-offset": "2026-12-20T00:00:00+08:00" },
    note: "每条 = 合成请求 + 真实后端的状态码 / 响应头 / 响应体。resetAt 已按格式替换为固定示例，见 resetAtFormat。落盘后由防漂移测试锁定。",
    fixtures,
  };
}
