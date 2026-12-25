// 想法后台入口错误响应的导出模块（B3，2026-12-19）。被两处调用：
//   scripts/export-thought-error-responses.mjs      生成 Swift 契约夹具
//   tests/thought-error-fixture-drift.test.js        防漂移：重放后与已导出的夹具逐条比对
//
// 每条响应都标注产出方式（producedBy）：
//   thoughtRequestGate  —— 真实入口闸（契约校验失败 / 分钟限频 / 入口字节上限），运行后端函数得到
//   budgetStore+service —— 恢复时间取自真实预算存储，错误对象按 categoryBriefService 同一构造组装
//   service-shape       —— 只在业务层内部产生的错误，按 service 源码同一构造组装
//   legacy-shape        —— 旧后端的 429（没有原因与恢复时间字段）
// 响应体一律经真实的 createErrorResponse 输出。维护者：AI3。
import { Hono } from "hono";

import { createErrorResponse, GatewayError } from "../../src/errors.js";
import { createThoughtRequestGate, readThoughtRequestBody } from "../../src/thoughts/thoughtRequestGate.js";
import { createThoughtOrganizeBudgetStore } from "../../src/thoughts/thoughtOrganizeBudgetStore.js";
import { createSqliteUsageStore } from "../../src/usage/sqliteUsageStore.js";
import { createBackgroundCostGuard } from "../../src/usage/backgroundCostGuard.js";
import { loadConfig } from "../../src/config.js";
import { createDatabase } from "../../src/db/database.js";

/// 固定「现在」：分钟窗口结束于 09:07:00Z，与恢复时间的断言对齐
export const FIXTURE_NOW = new Date("2026-12-19T09:06:30.000Z");
const han = (count) => "字".repeat(count);

export function validBriefBody(overrides = {}) {
  return {
    schemaVersion: 1,
    operationId: "00000000-0000-4000-8000-000000000001",
    engineVersion: "thought_semantic_v3.2",
    topic: { title: "标题", userDefinition: null, currentBrief: null },
    members: [
      { ref: "aaaaaaaa-0000-4000-8000-000000000001", text: "片段一", source: "user" },
      { ref: "aaaaaaaa-0000-4000-8000-000000000002", text: "片段二", source: "ai" },
      { ref: "aaaaaaaa-0000-4000-8000-000000000003", text: "片段三", source: "legacy" },
    ],
    removals: [],
    ...overrides,
  };
}

const overlongTitleBody = () => validBriefBody({
  topic: { title: han(31) + "📝", userDefinition: null, currentBrief: null },
});

async function render(error) {
  const app = new Hono();
  app.all("/x", (context) => createErrorResponse(context, error));
  const response = await app.request("/x");
  return { status: response.status, body: await response.text() };
}

/// 期望客户端把它识别成什么（与 Swift 契约测试共用的同一份期望）
function expectation(status, payload) {
  const error = payload?.error ?? {};
  if (status === 429) {
    return ["thoughtRateLimited", error.code, error.reason ?? "nil", error.scope ?? "nil"].join("|");
  }
  if (status >= 500 && error.code) return ["backendError", status, error.code].join("|");
  return ["httpError", status].join("|");
}

export async function buildThoughtErrorResponses() {
  const database = createDatabase({ dbPath: ":memory:" });
  const gate = createThoughtRequestGate({
    usageStore: createSqliteUsageStore(database.db),
    now: () => FIXTURE_NOW.getTime(),
  });
  const budgetStore = createThoughtOrganizeBudgetStore(database.db, { now: () => FIXTURE_NOW.getTime() });
  const limits = { perMinute: 20, perDay: 0 };
  const admitError = (deviceId, body) => {
    const result = gate.admit({ kind: "category_brief", deviceId, body, limits });
    return result.ok ? null : result.error;
  };

  const items = [];
  const push = async (name, producedBy, note, error) => {
    const rendered = await render(error);
    const payload = JSON.parse(rendered.body);
    items.push({
      name, producedBy, note,
      status: rendered.status,
      body: rendered.body,
      resetAtEpochMs: payload?.error?.resetAt ? Date.parse(payload.error.resetAt) : null,
      expect: expectation(rendered.status, payload),
    });
  };

  // —— 真实入口闸 ——
  await push("invalid_request_title_too_long", "thoughtRequestGate",
    "旧客户端按字素截断留下的 33 单位标题：契约校验失败，只消耗非法上限", admitError("device-invalid", overlongTitleBody()));

  let burst = null;
  for (let attempt = 0; attempt < 11; attempt += 1) burst = admitError("device-burst", overlongTitleBody());
  await push("rate_limited_invalid_request_burst", "thoughtRequestGate", "同一设备一分钟内第 11 次非法请求", burst);

  let minute = null;
  for (let attempt = 0; attempt < 21; attempt += 1) minute = admitError("device-minute", validBriefBody());
  await push("rate_limited_minute_window", "thoughtRequestGate", "同一设备一分钟内第 21 次合法请求", minute);

  {
    const app = new Hono();
    app.post("/x", async (context) => {
      try {
        await readThoughtRequestBody(context, 64);
        return context.text("ok");
      } catch (error) {
        return createErrorResponse(context, error);
      }
    });
    const response = await app.request("/x", {
      method: "POST", headers: { "content-type": "application/json" }, body: JSON.stringify({ pad: han(200) }),
    });
    const body = await response.text();
    const payload = JSON.parse(body);
    items.push({ name: "input_too_large", producedBy: "thoughtRequestGate", note: "请求体超过入口字节上限（此处上限设为 64 字节）",
      status: response.status, body, resetAtEpochMs: null, expect: expectation(response.status, payload) });
  }

  // —— 恢复时间取自真实预算存储；错误对象按 categoryBriefService 同一构造 ——
  const exceeded = budgetStore.beginOperation({
    subjectId: "fixture-subject", operationId: "fixture-op", estimateMicro: 10_000_000, dailyBudgetMicro: 1,
  });
  await push("budget_subject_day", "budgetStore+service", "想法整理主体的日预算用完：上海次日零点恢复",
    new GatewayError("BUDGET_EXCEEDED", "Daily semantic relate budget exceeded", 429, {
      resetAt: exceeded.resetAt, dailyBudgetCNY: 0, scope: "subject_day",
    }));

  // 两种用途分别触发真守卫，确认第四个新输入拿到用途级暂停，不消费模型。
  const guard = createBackgroundCostGuard(database.db, loadConfig().backgroundCost, () => FIXTURE_NOW.getTime());
  for (const [kind, attempt] of [["semantic_relate", guard.relateAttempt], ["category_brief", guard.briefAttempt]]) {
    for (let i = 0; i < 3; i++) {
      await attempt(["fixture", i], async () => { throw new GatewayError("MODEL_OUTPUT_INVALID", "Invalid", 502); })
        .catch(error => { if (error.code !== "MODEL_OUTPUT_INVALID") throw error; });
    }
    const blocked = await attempt(["fixture", 3], async () => null).catch(error => error);
    if (blocked?.details?.scope !== kind) throw new Error("未按预期暂停想法整理用途");
    await push("pause_" + kind, "backgroundCostGuard", "连续无效输出只暂停当前用途", blocked);
  }

  // —— 只在业务层内部产生的错误，按 service 同一构造 ——
  const iso = "2026-12-20T16:00:00.000Z";
  await push("budget_background_day", "service-shape", "后台维护总预算（日）",
    new GatewayError("BACKGROUND_BUDGET_EXCEEDED", "Background budget exceeded", 429, { resetAt: iso, scope: "subject_day" }));
  await push("budget_background_month", "service-shape", "后台维护总预算（月）",
    new GatewayError("BACKGROUND_BUDGET_EXCEEDED", "Background budget exceeded", 429, { resetAt: "2027-01-01T00:00:00+08:00", scope: "subject_month" }));
  await push("evidence_cooldown", "service-shape", "同一证据冷却：只影响这一个对象",
    new GatewayError("BACKGROUND_RETRY_DEFERRED", "Unchanged brief is cooling down", 429, { resetAt: "2026-12-20T09:22:45.924Z" }));
  await push("operation_in_progress", "service-shape", "同一证据并发到达：等原任务，不另起付费任务",
    new GatewayError("OPERATION_IN_PROGRESS", "This operation is already running", 409));
  await push("model_output_invalid", "service-shape", "模型输出不合约：钱已花，没有可落库的结果",
    new GatewayError("MODEL_OUTPUT_INVALID", "Model output is invalid", 502));
  await push("semantic_disabled", "service-shape", "服务端总开关关闭：等开关，不是内容问题",
    new GatewayError("THOUGHT_SEMANTIC_DISABLED", "Thought semantic relate is disabled", 503));
  await push("client_update_required", "service-shape", "构建号低于服务端下限：必须升级",
    new GatewayError("BACKGROUND_CLIENT_UPDATE_REQUIRED", "Client update required", 426));

  // —— 旧后端的 429：没有原因与恢复时间 ——
  await push("legacy_rate_limited", "legacy-shape", "旧后端：只有 code 与文案",
    new GatewayError("RATE_LIMITED", "Too many requests", 429));

  return items;
}
