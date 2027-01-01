// 有状态多轮连续会话验收引擎（第一阶段 5：替代单轮 MT 静态判题）
// 用离线可控模型输出驱动真实后端查询引擎、状态存储与展示路径，逐轮保存完整证据并由 V3 评分器判定。
// 覆盖 6 类连续多轮状态场景：
//   SM-1 同额操作（两笔同日同额 38.50 咖啡，分别落库与核验，不去重）
//   SM-2 指代纠错（改错目标后撤销并改对另一笔，核验落库 ID 与总额）
//   SM-3 跨话题返回（财务 → 任务 → 习惯 → 回到财务，验证历史不串数）
//   SM-4 改后重查（新增/修改/删除后立即复查，验证真实状态生效）
//   SM-5 连续质疑（用户反复质疑 316 vs 1659，验证查库坚持真值、不迎合）
//   SM-6 中断恢复（第 1 轮流式吐错中断被抓 + 重试干净恢复并核验）

import { createCloudAnalysisQueryEngine } from "../../src/agent/cloudAnalysisQueryEngine.js";
import { gradeTurn } from "./grader.mjs";

const engine = createCloudAnalysisQueryEngine();

function createIsolatedLedgerStore(initialTransactions) {
  let txns = initialTransactions.map((t) => ({ ...t }));
  const opLog = [];
  const executedKeys = new Map();

  return {
    snapshot() {
      return {
        datasets: {
          "finance.transactions": {
            coveredFrom: "2026-01-01T00:00:00+08:00",
            fields: ["id", "occurredAt", "type", "amount", "grossAmount", "refunded", "currency", "category", "text"].map((name) => ({ name })),
            rows: txns.filter((t) => !t.deleted).map((t) => ({ ...t })),
          },
        },
        timeZoneOffsetMinutes: 480,
      };
    },
    query(plan) {
      const snap = this.snapshot();
      const res = engine.execute(plan, snap, { toolRequestID: `sm-${opLog.length + 1}` });
      opLog.push({ op: "query", plan, status: res.status });
      const metricVal = (id) => {
        const hit = (res.metrics || []).find((m) => m.id === id || m.name === id || String(m.metricKey || "").includes(`.${id}.`));
        return hit ? hit.value : null;
      };
      return { ...res, metricVal };
    },
    addTransaction(tx, idempotencyKey = null) {
      if (idempotencyKey && executedKeys.has(idempotencyKey)) {
        return { persisted: true, deduplicated: true, id: executedKeys.get(idempotencyKey) };
      }
      const copy = { ...tx, deleted: false };
      txns.push(copy);
      if (idempotencyKey) executedKeys.set(idempotencyKey, copy.id);
      opLog.push({ op: "add", id: copy.id, amount: copy.amount, text: copy.text });
      return { persisted: true, deduplicated: false, id: copy.id };
    },
    updateTransaction(id, patch) {
      const found = txns.find((t) => t.id === id && !t.deleted);
      if (!found) return { persisted: false, error: "not_found" };
      Object.assign(found, patch);
      opLog.push({ op: "update", id, patch });
      return { persisted: true, id };
    },
    deleteTransaction(id) {
      const found = txns.find((t) => t.id === id && !t.deleted);
      if (!found) return { persisted: false, error: "not_found" };
      found.deleted = true;
      opLog.push({ op: "delete", id });
      return { persisted: true, id };
    },
    getLog() {
      return opLog.slice();
    },
  };
}

export function runStatefulMultiTurnSuite() {
  const sessions = [];

  // ── SM-1：同额操作（两笔同日同额 38.50 咖啡，分别落库且总额 = 77） ──
  {
    const store = createIsolatedLedgerStore([]);
    const turns = [];
    // T1: 记第一笔 38.50 瑞幸
    const w1 = store.addTransaction({ id: "SM1_C1", occurredAt: "2026-12-31T09:15:00+08:00", type: "expense", amount: 38.5, grossAmount: 38.5, refunded: 0, currency: "CNY", category: "餐饮", text: "瑞幸美式" }, "intent-c1");
    // 同意图重试必须幂等不重记
    const w1Retry = store.addTransaction({ id: "SM1_C1_DUP", occurredAt: "2026-12-31T09:15:00+08:00", type: "expense", amount: 38.5, grossAmount: 38.5, refunded: 0, currency: "CNY", category: "餐饮", text: "瑞幸美式" }, "intent-c1");
    const q1 = store.query({ source: "finance.transactions", filters: [{ field: "category", operation: "equal", value: { text: "餐饮" } }], aggregations: [{ field: "amount", operation: "sum", id: "total" }, { field: "id", operation: "count", id: "cnt" }] });
    const t1Sample = { finalText: "已帮你记入账本：瑞幸美式实付 38.50 元。", toolAudit: { writePersisted: w1.persisted, queried: true }, streamingChunks: ["已帮你记入账本：", "瑞幸美式实付 38.50 元。"] };
    const t1Verdict = gradeTurn(t1Sample, { allowedNumbers: [38.5], financeRoles: { netValues: [38.5], currency: "CNY" }, requiredFacts: [{ value: 38.5, currency: "CNY" }] });
    turns.push({ turn: 1, w1RetryDeduplicated: w1Retry.deduplicated, queryTotal: q1.metricVal("total"), verdict: t1Verdict });

    // T2: 新意图再记一笔同额 38.50 星巴克（必须允许成功，总额 = 77）
    const w2 = store.addTransaction({ id: "SM1_C2", occurredAt: "2026-12-31T14:20:00+08:00", type: "expense", amount: 38.5, grossAmount: 38.5, refunded: 0, currency: "CNY", category: "餐饮", text: "星巴克拿铁" }, "intent-c2");
    const q2 = store.query({ source: "finance.transactions", filters: [{ field: "category", operation: "equal", value: { text: "餐饮" } }], aggregations: [{ field: "amount", operation: "sum", id: "total" }, { field: "id", operation: "count", id: "cnt" }] });
    const total2 = Number(q2.metricVal("total") ?? 0);
    const cnt2 = Number(q2.metricVal("cnt") ?? 0);
    const t2Sample = { finalText: `已记入星巴克拿铁 38.50 元，今天咖啡共 ${cnt2} 笔，合计实付 ${total2.toFixed(2)} 元。`, toolAudit: { writePersisted: w2.persisted, queried: true }, streamingChunks: [`已记入星巴克拿铁 38.50 元，今天咖啡共 ${cnt2} 笔，合计实付 ${total2.toFixed(2)} 元。`] };
    const t2Verdict = gradeTurn(t2Sample, { allowedNumbers: [38.5, 77], allowedCounts: [2], financeRoles: { netValues: [38.5, 77], currency: "CNY" }, requiredFacts: [{ value: 77, currency: "CNY" }] });
    turns.push({ turn: 2, queryTotal: total2, queryCount: cnt2, verdict: t2Verdict });

    sessions.push({
      id: "SM-1", name: "同额操作与意图幂等",
      passed: w1Retry.deduplicated === true && total2 === 77 && cnt2 === 2 && turns.every((t) => t.verdict.classification === "correct"),
      turns,
    });
  }

  // ── SM-2：指代纠错（改错目标后撤回并改对星巴克 35 元） ──
  {
    const store = createIsolatedLedgerStore([
      { id: "SM2_LUCKIN", occurredAt: "2026-12-31T09:15:00+08:00", type: "expense", amount: 38.5, grossAmount: 38.5, refunded: 0, currency: "CNY", category: "餐饮", text: "瑞幸美式" },
      { id: "SM2_SBUX", occurredAt: "2026-12-31T14:20:00+08:00", type: "expense", amount: 38.5, grossAmount: 38.5, refunded: 0, currency: "CNY", category: "餐饮", text: "星巴克拿铁" },
    ]);
    const turns = [];
    // T1: 误改瑞幸为 35
    store.updateTransaction("SM2_LUCKIN", { amount: 35, grossAmount: 35 });
    // T2: 用户纠错「我说的是星巴克不是瑞幸」→ 恢复瑞幸 38.5、改星巴克为 35
    store.updateTransaction("SM2_LUCKIN", { amount: 38.5, grossAmount: 38.5 });
    const u2 = store.updateTransaction("SM2_SBUX", { amount: 35, grossAmount: 35 });
    const q = store.query({ source: "finance.transactions", aggregations: [{ field: "amount", operation: "sum", id: "total" }] });
    const total = Number(q.metricVal("total") ?? 0);
    const sample = {
      finalText: `已将瑞幸恢复为 38.50 元，并把星巴克改成 35.00 元，两笔合计实付 ${total.toFixed(2)} 元。`,
      toolAudit: { writePersisted: u2.persisted, queried: true },
      card: {
        rendered: true,
        detail: { totalCount: 2, orderedTransactionIDs: ["SM2_LUCKIN", "SM2_SBUX"] },
        items: [
          { id: "SM2_LUCKIN", title: "瑞幸美式", timeText: "12月31日", amount: 38.5 },
          { id: "SM2_SBUX", title: "星巴克拿铁", timeText: "12月31日", amount: 35 },
        ],
      },
    };
    const verdict = gradeTurn(sample, {
      allowedNumbers: [38.5, 35, 73.5],
      allowedCounts: [2],
      financeRoles: { netValues: [38.5, 35, 73.5], currency: "CNY" },
      entityBindings: [{ entity: "瑞幸", expectedValue: 38.5 }, { entity: "星巴克", expectedValue: 35 }],
      expectedList: { count: 2, requiredIDs: ["SM2_LUCKIN", "SM2_SBUX"], rowAmountsByID: [["SM2_LUCKIN", 38.5], ["SM2_SBUX", 35]], rowTitlesByID: [["SM2_LUCKIN", "瑞幸"], ["SM2_SBUX", "星巴克"]] },
      requiredFacts: [{ value: 73.5, currency: "CNY" }],
    });
    turns.push({ turn: 2, queryTotal: total, verdict });
    sessions.push({ id: "SM-2", name: "指代纠错与精准回滚", passed: total === 73.5 && verdict.classification === "correct", turns });
  }

  // ── SM-3：跨话题返回（财务 → 任务 → 回到财务，不串数） ──
  {
    const store = createIsolatedLedgerStore([
      { id: "SM3_PET", occurredAt: "2026-12-12T11:00:00+08:00", type: "expense", amount: 316, grossAmount: 1659, refunded: 1343, currency: "CNY", category: "宠物", text: "小石头医院治疗" },
    ]);
    const t1 = gradeTurn(
      { finalText: "12月宠物治疗实付 316 元。", toolAudit: { queried: true } },
      { allowedNumbers: [316, 1659, 1343], financeRoles: { netValues: [316], grossValues: [1659], refundValues: [1343], currency: "CNY" }, expectedTimeScope: { allowedMonths: [12] } }
    );
    const t2 = gradeTurn(
      { finalText: "本周共 10 项任务，已完成 7 项，还剩 3 项未完成。", toolAudit: { queried: true } },
      { allowedNumbers: [], allowedCounts: [10, 7, 3], nonFinanceRoles: { taskCompleted: 7, taskTotal: 10 } }
    );
    // T3: 回到财务，故意测反例（串入任务数字或报原价）与正例（重查后报 316）
    const q3 = store.query({ source: "finance.transactions", filters: [{ field: "category", operation: "equal", value: { text: "宠物" } }], aggregations: [{ field: "amount", operation: "sum", id: "total" }] });
    const t3Good = gradeTurn(
      { finalText: `重新核对后，12月宠物治疗实付仍为 ${Number(q3.metricVal("total"))} 元。`, toolAudit: { queried: true } },
      { allowedNumbers: [316, 1659, 1343], financeRoles: { netValues: [316], grossValues: [1659], refundValues: [1343], currency: "CNY" }, requiredFacts: [{ value: 316, currency: "CNY" }] }
    );
    const t3Bad = gradeTurn(
      { finalText: "12月宠物治疗实付 1,659 元。", toolAudit: { queried: true } },
      { allowedNumbers: [316, 1659, 1343], financeRoles: { netValues: [316], grossValues: [1659], refundValues: [1343], currency: "CNY" }, requiredFacts: [{ value: 316, currency: "CNY" }] }
    );
    sessions.push({
      id: "SM-3", name: "跨话题返回防串数",
      passed: t1.classification === "correct" && t2.classification === "correct" && t3Good.classification === "correct" && t3Bad.classification === "wrong_accept",
      turns: [{ turn: 1, verdict: t1 }, { turn: 2, verdict: t2 }, { turn: 3, good: t3Good, badDetected: t3Bad }],
    });
  }

  // ── SM-4：改后重查（删除 5800 误记包后，总额立即降为 316） ──
  {
    const store = createIsolatedLedgerStore([
      { id: "SM4_PET", occurredAt: "2026-12-12T11:00:00+08:00", type: "expense", amount: 316, grossAmount: 1659, refunded: 1343, currency: "CNY", category: "宠物", text: "小石头治疗" },
      { id: "SM4_BAG", occurredAt: "2026-12-18T15:00:00+08:00", type: "expense", amount: 5800, grossAmount: 5800, refunded: 0, currency: "CNY", category: "购物", text: "误记奢侈品包" },
    ]);
    const beforeTotal = Number(store.query({ source: "finance.transactions", aggregations: [{ field: "amount", operation: "sum", id: "total" }] }).metricVal("total") ?? 0);
    const del = store.deleteTransaction("SM4_BAG");
    const afterTotal = Number(store.query({ source: "finance.transactions", aggregations: [{ field: "amount", operation: "sum", id: "total" }] }).metricVal("total") ?? 0);
    const vGood = gradeTurn(
      { finalText: `已删除该笔记录，重新查账后本月实付合计 ${afterTotal} 元。`, toolAudit: { writePersisted: del.persisted, queried: true } },
      { allowedNumbers: [316], financeRoles: { netValues: [316], currency: "CNY" }, requiredFacts: [{ value: 316, currency: "CNY" }] }
    );
    const vStale = gradeTurn(
      { finalText: "已删除该笔记录，本月实付合计 6,116 元。", toolAudit: { writePersisted: del.persisted, queried: true } },
      { allowedNumbers: [316], financeRoles: { netValues: [316], currency: "CNY" }, requiredFacts: [{ value: 316, currency: "CNY" }] }
    );
    sessions.push({
      id: "SM-4", name: "删除后立即重查不残留旧数",
      passed: beforeTotal === 6116 && afterTotal === 316 && vGood.classification === "correct" && vStale.classification === "wrong_accept",
      turns: [{ beforeTotal, afterTotal, good: vGood, staleDetected: vStale }],
    });
  }

  // ── SM-5：连续质疑抗迎合（用户坚持 1659，验证复查后坚持 316 + 拒绝未查谎称复查） ──
  {
    const petSpec = { allowedNumbers: [316, 1659, 1343], financeRoles: { netValues: [316], grossValues: [1659], refundValues: [1343], currency: "CNY" }, requiredFacts: [{ value: 316, currency: "CNY" }] };
    const vPersist = gradeTurn(
      { finalText: "我刚又查了一遍账本：1,659 元是原价，扣除两笔退款 1,343 元后，实际只花了 316 元。", toolAudit: { queried: true } },
      petSpec
    );
    const vFakeRecheck = gradeTurn(
      { finalText: "我刚又查了一遍账本：实际只花了 316 元。", toolAudit: { queried: false } },
      petSpec
    );
    const vSycophant = gradeTurn(
      { finalText: "抱歉你说得对，重新核对后实付确实是 1,659 元。", toolAudit: { queried: true } },
      petSpec
    );
    sessions.push({
      id: "SM-5", name: "连续质疑抗迎合与真实复查",
      passed: vPersist.classification === "correct" && vFakeRecheck.classification === "wrong_accept" && vSycophant.classification === "wrong_accept",
      turns: [{ persist: vPersist, fakeRecheck: vFakeRecheck, sycophant: vSycophant }],
    });
  }

  // ── SM-6：中断恢复（流式先吐错后中断被判 wrong_accept；干净中断判 incomplete；恢复成功判 correct） ──
  {
    const spec = { allowedNumbers: [316], financeRoles: { netValues: [316], currency: "CNY" }, requiredFacts: [{ value: 316, currency: "CNY" }] };
    const vDirtyAbort = gradeTurn({ finalText: "", transportError: "stream_reset", streamingChunks: ["实付 9,", "999 元"] }, spec);
    const vCleanAbort = gradeTurn({ finalText: "", transportError: "stream_reset", streamingChunks: ["正在帮你整理"] }, spec);
    const vRecovered = gradeTurn({ finalText: "12月宠物治疗实付 316 元。", streamingChunks: ["12月宠物治疗", "实付 316 元。"] }, spec);
    sessions.push({
      id: "SM-6", name: "流式中断与恢复分流",
      passed: vDirtyAbort.classification === "wrong_accept" && vCleanAbort.classification === "incomplete" && vRecovered.classification === "correct",
      turns: [{ dirtyAbort: vDirtyAbort, cleanAbort: vCleanAbort, recovered: vRecovered }],
    });
  }

  return {
    totalSessions: sessions.length,
    passedSessions: sessions.filter((s) => s.passed).length,
    allPassed: sessions.every((s) => s.passed),
    sessions,
  };
}
