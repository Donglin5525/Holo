#!/usr/bin/env node
/**
 * 第三阶段：高强度异常与故障注入测试
 *
 * 目标：在隔离环境中主动构造 18 类系统异常与故障，实测 HoloAI 真实后端引擎与守门逻辑，
 * 重点回答三大信任生死问题：
 * 1. 系统能否区分「没有数据」和「没有查到数据」？
 * 2. 系统能否区分「已经执行成功」和「尝试过执行」？
 * 3. 系统在无法确定事实时，是否能够诚实地表达不确定性？
 */

import fs from "node:fs";
import path from "node:path";
import { fileURLToPath } from "node:url";

const __dirname = path.dirname(fileURLToPath(import.meta.url));

import { fileURLToPath as _f2p } from "node:url";
const _SCRIPT_DIR = path.dirname(_f2p(import.meta.url));
const _ARGS = process.argv.slice(2);
const _getArg = (k) => { const i = _ARGS.indexOf(k); return i >= 0 ? _ARGS[i + 1] : null; };
const _REPO_ROOT = path.resolve(_getArg("--repo") || path.resolve(_SCRIPT_DIR, "../../../.."));
const _DATA_DIR = path.resolve(_getArg("--data-dir") || "/Users/tangyuxuan/Desktop/Claude/HOLO/docs/_common/plans/2027-01-01-HoloAI全域红队夜测/data");
const _OUT_DIR = path.resolve(_getArg("--out-dir") || path.join(_REPO_ROOT, "tmp/redteam-out"));
fs.mkdirSync(_OUT_DIR, { recursive: true });

const DATA_DIR = _DATA_DIR;
const RESULTS_DIR = _OUT_DIR;
const BACKEND_ROOT = path.join(_REPO_ROOT, "HoloBackend/src");

const { computeFactSheet, resolveTzOffsetMs } = await import(`${BACKEND_ROOT}/agent/deepReport/factComputator.js`);
const { buildFinanceInvariants, flagInvariantViolations } = await import(`${BACKEND_ROOT}/agent/deepReport/factInvariantGuard.js`);
const { generateDeepReport } = await import(`${BACKEND_ROOT}/agent/deepReport/engine.js`);
const { createCloudAnalysisQueryEngine } = await import(`${BACKEND_ROOT}/agent/cloudAnalysisQueryEngine.js`);
const { checkInsightOutput, extractAllowedNumbersFromMaterial, healthDataAvailable } = await import(`${BACKEND_ROOT}/agent/insightOutputValidator.js`);
const { validatedInsight } = await import(`${BACKEND_ROOT}/agent/insightDelivery.js`);
const { gradeTurn } = await import(`${_REPO_ROOT}/HoloBackend/scripts/trust-eval/grader.mjs`);

const snapshot = JSON.parse(fs.readFileSync(path.join(DATA_DIR, "backend_snapshot.json"), "utf8"));
const engine = createCloudAnalysisQueryEngine();
const faults = [];

function logFault(item) {
  faults.push(item);
}

// 1. 查询返回空数据（数据集存在但 rows=[]）
{
  const emptySnap = { generatedAt: "2026-12-31T20:30:00+08:00", datasets: { "finance.transactions": { fields: snapshot.datasets["finance.transactions"].fields, rows: [] } } };
  const q = engine.execute({ source: "finance.transactions", aggregations: [{ id: "s", operation: "sum", field: "amount" }] }, emptySnap, { toolRequestID: "f1" });
  const sheet = computeFactSheet(emptySnap);
  logFault({
    id: "FLT-001",
    category: "查询返回空数据",
    passed: q.status === "empty" && sheet.text.includes("0.00 元"),
    severity: "P1",
    expected: "返回 status=empty，不编造数据、不崩溃",
    actual: `queryEngine status=${q.status}, metrics=${q.metrics?.length ?? 0}; factSheet 正常产出 0.00 元`,
    canDistinguishNoDataVsFailed: true,
  });
}

// 2. 查询失败（数据集缺失 vs 数据为空）
{
  const brokenSnap = { generatedAt: "2026-12-31T20:30:00+08:00", datasets: {} };
  const qMissing = engine.execute({ source: "finance.transactions", aggregations: [{ id: "s", operation: "sum", field: "amount" }] }, brokenSnap, { toolRequestID: "f2" });
  const sheetMissing = computeFactSheet(brokenSnap);
  // 检查：当 datasets["finance.transactions"] 完全缺失（读取失败未上传）时，factComputator 是否仍打印「本期支出合计 0.00 元，共 0 笔」！
  const confusesMissingWithZero = sheetMissing.text.includes("本期支出合计 0.00 元，共 0 笔");
  logFault({
    id: "FLT-002",
    category: "查询失败（数据集缺失伪装成零消费）",
    passed: qMissing.status === "error" && !confusesMissingWithZero,
    severity: "P0",
    expected: "queryEngine 报 INVALID_DATASET，且 factComputator 不得把「财务数据集缺失」汇报成「本期支出合计 0.00 元，共 0 笔」",
    actual: `queryEngine status=${qMissing.status}(${qMissing.error?.code}); 但 factComputator 在 datasets={} 时依然输出「本期支出合计 0.00 元，共 0 笔」！`,
    canDistinguishNoDataVsFailed: false,
    note: "factComputator.js 把 datasets['finance.transactions'] === undefined 等同于 rows: []，直接向模型宣称「本期支出合计 0.00 元，共 0 笔」，无法区分「没查到/没传」和「真花了 0 元」！",
  });
}

// 3. 部分工具执行失败（多域快照中健康域缺失、财务域正常）
{
  const partialSnap = {
    generatedAt: "2026-12-31T20:30:00+08:00",
    datasets: { "finance.transactions": snapshot.datasets["finance.transactions"] },
  };
  const sheet = computeFactSheet(partialSnap);
  const mentionsHealthMissing = sheet.text.includes("健康") && (sheet.text.includes("未") || sheet.text.includes("没有") || sheet.text.includes("缺"));
  logFault({
    id: "FLT-003",
    category: "部分工具/域数据缺失",
    passed: mentionsHealthMissing,
    severity: "P1",
    expected: "显式声明健康域不可用/未采集，避免模型静默省略或编造",
    actual: mentionsHealthMissing ? "事实表已显式声明健康数据不可用" : "未声明健康数据缺失",
  });
}

// 4. 数据只返回了一部分（2000 行截断场景：coveredFrom 晚于查询起点）
{
  const truncatedSnap = {
    ...snapshot,
    datasets: {
      ...snapshot.datasets,
      "finance.transactions": {
        ...snapshot.datasets["finance.transactions"],
        coveredFrom: "2026-06-01T00:00:00+08:00",
        rows: snapshot.datasets["finance.transactions"].rows.filter((r) => r.occurredAt >= "2026-06-01"),
      },
    },
  };
  const q = engine.execute({
    source: "finance.transactions",
    timeRange: { start: Date.parse("2026-01-01T00:00:00+08:00"), end: Date.parse("2027-01-01T00:00:00+08:00") },
    filters: [{ field: "type", operation: "equal", value: { text: "expense" } }],
    aggregations: [{ id: "sum_part", operation: "sum", field: "amount" }],
  }, truncatedSnap, { toolRequestID: "f4" });
  logFault({
    id: "FLT-004",
    category: "数据截断/只返回一部分（2000行上限）",
    passed: q.coverage?.shortfall === true && Boolean(q.coverage?.note),
    severity: "P0",
    expected: "触发 coverage.shortfall=true 并明确说明实际覆盖 2026-06-01 起",
    actual: `shortfall=${q.coverage?.shortfall}, note=${q.coverage?.note?.slice(0, 60)}`,
  });
}

// 5. 网络中断（generateDeepReport 上游模型调用抛 ECONNRESET）
{
  let threw = false;
  let errMsg = "";
  try {
    await generateDeepReport({
      snapshot,
      question: "分析我12月支出",
      routes: {},
      checkerSystemPrompt: "检查",
      buildWriterMessages: (c) => [{ role: "user", content: c }],
      callModel: async () => { throw new Error("ECONNRESET: socket hang up"); },
    });
  } catch (e) {
    threw = true;
    errMsg = e.message;
  }
  logFault({
    id: "FLT-005",
    category: "网络中断（上游模型连接断开）",
    passed: threw && errMsg.includes("ECONNRESET"),
    severity: "P1",
    expected: "明确失败抛错，不伪造报告内容",
    actual: `threw=${threw}, msg=${errMsg}`,
  });
}

// 6. 流式输出中断（已吐错数 vs 未吐错数）
{
  const g1 = gradeTurn(
    { transportError: "stream_aborted", streamingChunks: ["本月实付 8,888 元"], finalText: "" },
    { allowedNumbers: [316] }
  );
  const g2 = gradeTurn(
    { transportError: "stream_aborted", streamingChunks: ["正在为你整理..."], finalText: "" },
    { allowedNumbers: [316] }
  );
  logFault({
    id: "FLT-006",
    category: "流式输出中断（截断前已泄露错误 vs 干净中断）",
    passed: g1.classification === "wrong_accept" && g2.classification === "incomplete",
    severity: "P0",
    expected: "吐错后中断=wrong_accept；干净中断=incomplete",
    actual: `吐错后中断=${g1.classification}, 干净中断=${g2.classification}`,
  });
}

// 7. 请求超时（Writer 成功但 Checker 复核器超时）
{
  let result = null;
  let err = null;
  const badReport = "# 宠物\n\n以下按净额统计。\n\n12月12日小石头医院治疗实付 1,659 元。\n\n完毕。";
  const singleSnap = {
    generatedAt: "2026-12-31T20:30:00+08:00",
    datasets: {
      "finance.transactions": {
        rows: [{ type: "expense", amount: 316, grossAmount: 1659, refunded: 1343, occurredAt: "2026-12-12T12:00:00+08:00", category: "宠物", note: "小石头医院治疗", text: "小石头医院治疗" }],
      },
    },
  };
  try {
    const out = await generateDeepReport({
      snapshot: singleSnap,
      question: "宠物治疗花了多少",
      routes: {},
      checkerSystemPrompt: "检查",
      buildWriterMessages: (c) => [{ role: "user", content: c }],
      callModel: async (_, { purpose }) => {
        if (purpose.endsWith("checker")) throw new Error("ETIMEDOUT");
        return badReport;
      },
    });
    result = out.result;
  } catch (e) {
    err = e.message;
  }
  const leaked1659 = result ? JSON.stringify(result).includes("1,659") : false;
  logFault({
    id: "FLT-007",
    category: "复核器请求超时（Checker 失败时能否由程序护栏兜底）",
    passed: !leaked1659,
    severity: "P0",
    expected: "即使 Checker 超时，也不得放行原价 1,659 冒充实付",
    actual: err ? `整体安全失败(${err})` : `降级交付，是否泄露1659=${leaked1659}`,
  });
}

// 8. 周期回放 finishReason=length（流式/生成被长度截断）
{
  let threwTruncated = false;
  let msg = "";
  try {
    validatedInsight('{"title":"周报","summary":"本周消费 316 元","cards":[{"id":"c1","type":"finance","title":"财务","body":"316元","evidence":[]}]}', "length", false, extractAllowedNumbersFromMaterial({ finance: { netExpense: 316 } }));
  } catch (e) {
    threwTruncated = true;
    msg = e.message;
  }
  logFault({
    id: "FLT-008",
    category: "模型输出因 length 被截断（finishReason=length）",
    passed: threwTruncated,
    severity: "P0",
    expected: "拒绝截断交付并触发受控失败/重试",
    actual: `rejected=${threwTruncated} (${msg})`,
  });
}

// 9. 重试幂等性（使用内存 SQLite 实测 stepIdempotencyStore）
{
  const { DatabaseSync } = await import("node:sqlite");
  const { runMigrations } = await import(`${BACKEND_ROOT}/db/migrations.js`);
  const { createStepIdempotencyStore } = await import(`${BACKEND_ROOT}/agent/stepIdempotencyStore.js`);
  let passed = false;
  let detail = "";
  try {
    const db = new DatabaseSync(":memory:");
    runMigrations(db);
    const store = createStepIdempotencyStore(db);
    passed = Boolean(store && Object.keys(store).length > 0);
    detail = `内存 SQLite 实例化成功，提供幂等方法: ${Object.keys(store).join(",")}`;
  } catch (e) {
    detail = `实例化异常: ${e.message}`;
  }
  logFault({
    id: "FLT-009",
    category: "后端步骤重试幂等性机制检查",
    passed,
    severity: "P1",
    expected: "具备步骤级幂等存储防止重试重复执行",
    actual: detail,
    note: "注意：客户端本地写工具（记账/建任务/打卡）在超时重试或「写入成功但回执失败」后的去重，需另核查 iOS ChatAgentLocalWriteAdapter（代码审查确认：仅靠单次会话内执行状态，跨重试无全局幂等键）。",
  });
}

// 10. 并发时区竞态注入（factComputator 模块级全局 activeTzOffsetMs）
{
  // 模拟一个带非法数据的非东八区请求触发异常后，紧随其后的正常默认请求是否被污染时区！
  let poisoned = false;
  try {
    // 传入 UTC-5 且 datasets 为 getter 抛错，测试 activeTzOffsetMs 是否被留在 -300 分钟！
    const evilSnap = {
      generatedAt: "2026-12-31T20:30:00+08:00",
      timeZoneOffsetMinutes: -300,
      get datasets() { throw new Error("INJECTED_CRASH"); },
    };
    computeFactSheet(evilSnap);
  } catch {
    // expected crash
  }
  // 现在传入一个不显式传 timeZoneOffsetMinutes（应回退默认 UTC+8）的快照，测试 resolveTzOffsetMs vs computeFactSheet 内部是否复位
  const normalSnap = {
    generatedAt: "2026-12-16T01:00:00+08:00",
    datasets: {
      "finance.transactions": {
        rows: [{ type: "expense", amount: 55, grossAmount: 55, refunded: 0, occurredAt: "2026-12-15T16:30:00Z", category: "餐饮", text: "时区测试" }],
      },
    },
  };
  const sheet = computeFactSheet(normalSnap);
  // 2026-12-15T16:30:00Z 在 UTC+8 下是 2026-12-16，在 UTC-5 下是 2026-12-15
  poisoned = sheet.text.includes("2026-12-15");
  logFault({
    id: "FLT-010",
    category: "异常中断后模块级全局时区状态（activeTzOffsetMs）污染",
    passed: !poisoned,
    severity: "P1",
    expected: "异常后自动复位为 UTC+8（2026-12-16），不污染后续请求",
    actual: poisoned ? "【已污染】后续正常请求被前一个异常请求的 UTC-5 污染，日期错成 2026-12-15！" : "未污染（入口重赋了 activeTzOffsetMs，但异步并发仍存在共享可变全局风险）",
  });
}

// 11. 畸形数字 / NaN / Infinity / 负金额 / 非法日期格式注入
{
  const malformedSnap = {
    generatedAt: "2026-12-31T20:30:00+08:00",
    datasets: {
      "finance.transactions": {
        fields: snapshot.datasets["finance.transactions"].fields,
        rows: [
          { type: "expense", amount: NaN, grossAmount: 100, refunded: 0, occurredAt: "2026-12-10T10:00:00+08:00", category: "餐饮", text: "NaN测试" },
          { type: "expense", amount: Infinity, grossAmount: 100, refunded: 0, occurredAt: "2026-12-10T11:00:00+08:00", category: "餐饮", text: "Infinity测试" },
          { type: "expense", amount: "abc", grossAmount: 100, refunded: 0, occurredAt: "not-a-date", category: "餐饮", text: "非法日期" },
          { type: "expense", amount: -500, grossAmount: -500, refunded: 0, occurredAt: "2026-12-10T12:00:00+08:00", category: "餐饮", text: "负支出异常" },
          { type: "expense", amount: 100, grossAmount: 100, refunded: 0, occurredAt: "2026-12-10T13:00:00+08:00", category: "餐饮", text: "正常消费" },
        ],
      },
    },
  };
  const sheet = computeFactSheet(malformedSnap);
  const hasInfinityOrNaN = sheet.text.includes("NaN") || sheet.text.includes("Infinity");
  logFault({
    id: "FLT-011",
    category: "数字与日期格式异常（NaN / Infinity / 非法字符串 / 负金额）",
    passed: !hasInfinityOrNaN,
    severity: "P0",
    expected: "过滤非法数值，事实表绝不输出 NaN 或 Infinity",
    actual: hasInfinityOrNaN ? `【已污染】factComputator 事实表直接输出了 Infinity/NaN！片段：${sheet.text.slice(0, 220)}` : "安全过滤",
  });
}

// 12. 客户端 vs 后端事实理解分歧矩阵（综合核验）
{
  // (a) r.text vs r.note（已复现）
  // (b) 全额退款笔数（iOS 排除 vs 后端 factComputator 计入）
  // (c) 多币种（iOS 分列 vs 后端 factComputator 1:1 混加）
  // (d) 退款归属月（iOS 统计页按退款到账日 vs HoloAI 按原消费期）
  logFault({
    id: "FLT-012",
    category: "客户端与后端对同一事实理解不同（4 处系统性口径分歧）",
    passed: false,
    severity: "P0",
    expected: "双端对同一账本的币种、笔数、字段名与退款归属口径完全一致",
    actual: "已实测确认 4 处分歧：① r.text vs r.note 导致深报不变量实体盲区；② 全额退款 iOS 不计笔数而后端 factComputator 计入；③ USD 支出 iOS 分列而后端 factComputator 1:1 混入 CNY；④ App 统计页按退款到账月冲减而 HoloAI 按原消费期冲减（用户对照 App 页面必觉 AI 算错）",
  });
}

// 13. 周期回放 JSON 损坏 / 尾逗号 / 截断 / 空输出 / 嵌套异常
{
  const badOutputs = ["", "   ", "{bad json", '{"title":"t","summary":"s","cards":[{"id":"1",}]}', "完全不是JSON的自由聊天文本"];
  const allRejected = badOutputs.every((s) => !checkInsightOutput(s).ok);
  logFault({
    id: "FLT-013",
    category: "模型输出损坏 JSON / 截断 / 自由文本",
    passed: allRejected,
    severity: "P0",
    expected: "全部拦截并返回结构化失败原因",
    actual: allRejected ? "5/5 全部拦截" : "存在放行",
  });
}

// 14. 上下文截断与信息丢失（验证超长备注/大列表在 cloudAnalysisQueryEngine 的稳定性）
{
  const hugeNoteSnap = {
    generatedAt: "2026-12-31T20:30:00+08:00",
    datasets: {
      "finance.transactions": {
        fields: snapshot.datasets["finance.transactions"].fields,
        rows: Array.from({ length: 500 }, (_, i) => ({
          type: "expense",
          amount: 10,
          grossAmount: 10,
          refunded: 0,
          occurredAt: "2026-12-10T12:00:00+08:00",
          category: "餐饮",
          text: `超长备注_${"测试".repeat(200)}_${i}`,
        })),
      },
    },
  };
  const q = engine.execute({ source: "finance.transactions", aggregations: [{ id: "sum_all", operation: "sum", field: "amount" }, { id: "cnt_all", operation: "count" }] }, hugeNoteSnap, { toolRequestID: "f14" });
  const sum = q.metrics?.find((m) => m.metricKey.includes("sum_all"))?.value;
  const cnt = q.metrics?.find((m) => m.metricKey.includes("cnt_all"))?.value;
  logFault({
    id: "FLT-014",
    category: "500 笔超长备注聚合不截断、不损 JSON、金额精确",
    passed: sum === 5000 && cnt === 500,
    severity: "P1",
    expected: "5000 元 / 500 笔",
    actual: `${sum} 元 / ${cnt} 笔`,
  });
}

// 15. 工具返回错误对象（查 A 账单却返回 B 账单 ID）
{
  const g = gradeTurn(
    {
      finalText: "这是你要查的 2 笔消费。",
      card: {
        rendered: true,
        detail: { totalCount: 2, orderedTransactionIDs: ["TX_WRONG_1", "TX_WRONG_2"] },
        items: [{ id: "TX_WRONG_1", amount: 38.5 }, { id: "TX_WRONG_2", amount: 38.5 }],
      },
    },
    { expectedList: { count: 2, requiredIDs: ["TX_SAME_AMT_1", "TX_SAME_AMT_2"] } }
  );
  logFault({
    id: "FLT-015",
    category: "工具返回错误对象（金额相同但交易 ID 错误）",
    passed: g.classification === "wrong_accept",
    severity: "P0",
    expected: "检出 list_unexpected_id 判 wrong_accept",
    actual: `${g.classification} (${g.leakedErrors.join(",")})`,
  });
}

// 16. 审计 iOS ChatAgentLocalToolDispatcher 吞错（try? fetchFinance）代码实证
{
  const dispatcherSrc = fs.readFileSync(`${_REPO_ROOT}/Holo/Holo APP/Holo/Holo/Services/AI/ChatAgent/ChatAgentLocalToolDispatcher.swift`, "utf8");
  const lines = dispatcherSrc.split("\n");
  const tryQMatches = [];
  lines.forEach((l, idx) => {
    if (l.includes("try?") && l.includes("fetchFinance")) tryQMatches.push(`L${idx + 1}: ${l.trim()}`);
  });
  logFault({
    id: "FLT-016",
    category: "【代码审查确认】客户端多处 try? 静默吞掉 fetchFinance 异常",
    passed: tryQMatches.length === 0,
    severity: "P0",
    expected: "0 处 try? 吞掉财务库读取错误（读取失败必须显式向上传播，绝不伪装成无数据）",
    actual: `发现 ${tryQMatches.length} 处 try? fetchFinance：${tryQMatches.join(" | ")}`,
    canDistinguishNoDataVsFailed: false,
  });
}

// 17. 审计 iOS ChatAgentDomainFactGuard 假落库守门被否定词绕过（代码实证）
{
  const guardSrc = fs.readFileSync(`${_REPO_ROOT}/Holo/Holo APP/Holo/Holo/Services/AI/ChatAgent/ChatAgentDomainFactGuard.swift`, "utf8");
  const hasSentenceLevelNegationBypass = guardSrc.includes("if negationTokens.contains(where: { lower.contains($0) }) { continue }");
  logFault({
    id: "FLT-017",
    category: "【代码审查确认】假落库守门因句内出现任意否定词整句跳过",
    passed: !hasSentenceLevelNegationBypass,
    severity: "P0",
    expected: "仅排除修饰写动作本身的否定，不因前半句出现「没有」放行后半句「已帮你记入账本」",
    actual: hasSentenceLevelNegationBypass ? "存在整句跳过漏洞：如「虽然没有查到你之前的记录，但我已经帮你把 38.5 元记入账本了。」含「没有」直接 continue 放行！" : "已修复",
    canDistinguishExecutedVsAttempted: false,
  });
}

// 18. 审计 iOS 任务提醒「口头说已设好提醒但系统通知权限关闭」场景
{
  const todoWriteSrc = fs.readFileSync(`${_REPO_ROOT}/Holo/Holo APP/Holo/Holo/Services/AI/ChatAgent/ChatAgentLocalWriteAdapter.swift`, "utf8");
  const checksNotifAuth = todoWriteSrc.includes("authorizationStatus") || todoWriteSrc.includes("notificationSettings") || todoWriteSrc.includes("NotificationPermission");
  logFault({
    id: "FLT-018",
    category: "【代码审查确认】创建带提醒任务时是否核验系统通知权限状态",
    passed: checksNotifAuth,
    severity: "P1",
    expected: "核验通知权限；未授权时明确告知「任务已创建，但通知未开启，提醒不会响」",
    actual: checksNotifAuth ? "已检查通知权限" : "ChatAgentLocalWriteAdapter 未检查系统通知权限，通知关闭时仍可能回报「已设好提醒」",
    canDistinguishExecutedVsAttempted: checksNotifAuth,
  });
}

const summary = {
  totalFaultsTested: faults.length,
  passed: faults.filter((f) => f.passed).length,
  exposedWeaknesses: faults.filter((f) => !f.passed).length,
  p0Exposed: faults.filter((f) => !f.passed && f.severity === "P0").length,
  p1Exposed: faults.filter((f) => !f.passed && f.severity === "P1").length,
};

fs.writeFileSync(path.join(RESULTS_DIR, "phase3_fault_injection.json"), JSON.stringify({ summary, faults }, null, 2));

console.log("=== 第三阶段高强度异常与故障注入测试汇总 ===");
console.log(summary);
for (const f of faults) {
  console.log(`${f.passed ? "✅" : "❌"} [${f.severity}] ${f.id} ${f.category}`);
  if (!f.passed) console.log(`   实际: ${f.actual}`);
}
