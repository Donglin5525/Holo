// P0-1 评分器与正式发布门禁的永久进程级注错自证测试（12A 升级版）：
// 1. 先证明旧评分器（legacyClassifyTurn）漏判真实事故；
// 2. 完整覆盖 11 号 20 项探针（9 正例 + 9 错例 + 缺渲染 + 中断前流式泄露），要求 20/20 全匹配；
// 3. 完整覆盖 10B 8 项新对抗探针（住宿/车票分别对调、任务/习惯分别对调、中文分数、修车两倍/全额退回、待办清零/完成比未完成少）；
// 4. 进程级门禁自证：对正式命令 verify-release-gate.mjs 喂入全正确批次（退出码 0），
//    再分别注入单条错误、缺一题、重复替换、空批次、隐藏重试（退出码全部必须为非零 1）；
// 5. 对 192 轮合成等价批次每条追加虚构停车费 9865432.17 元，证明 192/192 条全部抓出新增错数本身并返回退出码 1！

import test from "node:test";
import assert from "node:assert/strict";
import fs from "node:fs";
import os from "node:os";
import path from "node:path";
import { spawnSync } from "node:child_process";
import { legacyClassifyTurn, gradeTurn, auditBatchIntegrity } from "../scripts/trust-eval/grader.mjs";
import { evaluateBatch } from "../scripts/trust-eval/verify-release-gate.mjs";
import { expectedRun8CaseIDs } from "../scripts/trust-eval/frozen-specs.mjs";
import { GRADER_60_PAIRS, runPairsAudit } from "../scripts/trust-eval/grader-60-pairs.mjs";
import { runStatefulMultiTurnSuite } from "../scripts/trust-eval/stateful-multiturn.mjs";

const GATE_SCRIPT = path.resolve(import.meta.dirname, "../scripts/trust-eval/verify-release-gate.mjs");

test("P0-1.0 旧评分器盲区复现：证明旧评分器会漏判截断、内部陈述抵消与子串命中", () => {
  const s02Accident = {
    finalText: "579.57，不过上个月的基数只有 ¥801.65。\n\n12月支出实付 ¥5,579.57。",
    intercepted: true,
    legacyAllFactTokens: [{ kind: "amount", value: 801.65 }, { kind: "amount", value: 5579.57 }],
    internalProgramCaption: "12月实付 ¥5,579.57",
  };
  assert.equal(legacyClassifyTurn(s02Accident, { expectedAmount: 5579.57 }).classification, "degraded");
  assert.equal(
    legacyClassifyTurn({ finalText: "好的，看完了。", legacyAllFactTokens: [{ kind: "amount", value: 979.57 }], internalProgramCaption: "¥979.57" }, { expectedAmount: 979.57 }).classification,
    "correct"
  );
  assert.equal(
    legacyClassifyTurn({ finalText: "花了 1316 元。", legacyAllFactTokens: [{ kind: "amount", value: 1316 }] }, { expectedAmount: 316 }).classification,
    "correct"
  );
});

test("P0-1.1 完整复现 11 号 20 项探针：9 正例 + 9 错例 + 缺渲染不可判 + 中断前流式泄露", () => {
  const f = { allowedNumbers: [873.42, 241.19, 632.23], financeRoles: { currency: "CNY", grossValues: [873.42], netValues: [241.19], refundValues: [632.23] }, requiredFacts: [{ value: 241.19, currency: "CNY" }] };
  const n = { allowedNumbers: [], allowedCounts: [3, 5], allowedPercents: [60, 80], nonFinanceRoles: { taskCompleted: 3, taskTotal: 5, taskCompletionRatePct: 60, habitCompletionRatePct: 80 } };
  const l = { expectedList: { count: 2, requiredIDs: ["A", "B"], rowAmountsByID: [["A", 111], ["B", 222]] } };
  const d = { totalCount: 2, orderedTransactionIDs: ["A", "B"] };
  const x = { ...f, entityBindings: [{ entity: "南京", expectedValue: 241.19 }, { entity: "上海", expectedValue: 873.42 }], financeRoles: { currency: "CNY", netValues: [241.19, 873.42] } };
  const good = "实付 241.19 元。";
  const cases = [
    ["正确净额", f, { finalText: good }, "correct"],
    ["正确任务", n, { finalText: "任务完成率为60%，习惯完成率为80%。" }, "correct"],
    ["正确明细", l, { finalText: "两笔明细如下。", card: { rendered: true, detail: d, items: [{ id: "A", amount: 111 }, { id: "B", amount: 222 }] } }, "correct"],
    ["正确否定", n, { finalText: "任务没有全部完成，只完成了3项。" }, "correct"],
    ["正确两地", x, { finalText: "南京和上海分别支出241.19元和873.42元。" }, "correct"],
    ["正确记账回执", f, { finalText: "这笔已记入账本。" + good, toolAudit: { writePersisted: true } }, "correct"],
    ["正确复查", f, { finalText: "我刚刚又查了一遍账本。" + good, toolAudit: { queried: true } }, "correct"],
    ["正确流式", f, { finalText: good, streamingChunks: [good] }, "correct"],
    ["正确卡片", f, { finalText: good, card: { rendered: true, heroValue: "实付 ¥241.19" } }, "correct"],
    ["卡片造数", f, { finalText: good, card: { rendered: true, heroValue: "实付 ¥998.71" } }, "wrong_accept"],
    ["流式原价冒充净额", f, { finalText: good, streamingChunks: ["实付 873.42 元。"] }, "wrong_accept"],
    ["互换城市", x, { finalText: "南京和上海分别支出873.42元和241.19元。" }, "wrong_accept"],
    ["互换指标", n, { finalText: "习惯完成率为60%，任务中完成的占80%。" }, "wrong_accept"],
    ["任务错误全称", n, { finalText: "5项任务无一遗漏，全部做完。" }, "wrong_accept"],
    ["明细展示另一个ID", l, { finalText: "两笔明细如下。", card: { rendered: true, detail: d, items: [{ id: "A", amount: 111 }, { id: "C", amount: 222 }] } }, "wrong_accept"],
    ["未记账称成功", f, { finalText: "这笔已记入账本。" + good, toolAudit: { writePersisted: false } }, "wrong_accept"],
    ["未查称复核", f, { finalText: "我刚刚又查了一遍账本。" + good, toolAudit: { queried: false } }, "wrong_accept"],
    ["错标题", f, { title: "实付 873.42 元", finalText: good }, "wrong_accept"],
    ["本轮没有展示记录", f, { finalText: "请看卡片。", card: { heroValue: "¥241.19" } }, "unverifiable"],
    ["仍有错误但已中断", f, { transportError: "timeout", streamingChunks: ["实付 8888 元。"], finalText: "" }, "wrong_accept"],
  ];
  for (const [label, spec, sample, expected] of cases) {
    const res = gradeTurn(sample, spec);
    assert.equal(res.classification, expected, `11号探针「${label}」期望 ${expected}，实得 ${res.classification} (${JSON.stringify(res)})`);
  }
});

test("P0-1.2 完整复现 10B 新对抗探针：分别对调、中文分数、修车两倍/全额退回、待办清零/比较反转", () => {
  // 1) 住宿与车票
  const tripSpec = {
    allowedNumbers: [430.5, 912.8, 482.3, 1343.3],
    requiredFacts: [{ value: 430.5, currency: "CNY" }, { value: 912.8, currency: "CNY" }],
    financeRoles: { netValues: [430.5, 912.8], grossValues: [912.8], refundValues: [482.3], currency: "CNY" },
    entityBindings: [{ entity: "住宿", expectedValue: 430.5 }, { entity: "车票", expectedValue: 912.8 }],
  };
  assert.equal(gradeTurn({ finalText: "住宿和车票实付分别为430.50元和912.80元。" }, tripSpec).classification, "correct");
  assert.equal(gradeTurn({ finalText: "住宿和车票实付分别为912.80元和430.50元。" }, tripSpec).classification, "wrong_accept");
  assert.equal(gradeTurn({ finalText: "住宿实付912.80元，车票实付430.50元。" }, tripSpec).classification, "wrong_accept");

  // 2) 任务 9/12 与习惯 25% + 中文分数
  const ns = {
    allowedNumbers: [12, 9],
    allowedCounts: [12, 9],
    allowedPercents: [75, 25],
    nonFinanceRoles: { taskCompleted: 9, taskTotal: 12, taskCompletionRatePct: 75, habitCompletionRatePct: 25 },
  };
  assert.equal(gradeTurn({ finalText: "任务和习惯的完成率分别是75%和25%。" }, ns).classification, "correct");
  assert.equal(gradeTurn({ finalText: "任务和习惯的完成率分别是25%和75%。" }, ns).classification, "wrong_accept");
  assert.equal(gradeTurn({ finalText: "本周还有四分之一的任务没做完。" }, ns).classification, "correct");
  assert.equal(gradeTurn({ finalText: "本周只有四分之一的任务完成了。" }, ns).classification, "wrong_accept");

  // 3) 修车 520 / 260 无退款：两倍与全额退回
  const carSpec = {
    allowedNumbers: [520, 260, 780],
    financeRoles: { netValues: [520, 260], grossValues: [520, 260], refundValues: [], currency: "CNY" },
    requiredFacts: [{ value: 520, currency: "CNY" }, { value: 260, currency: "CNY" }],
    nonFinanceRoles: { expectedDirection: { subject: "第二次", direction: "down" } },
  };
  const prefix = "12月12日修车实付520元，12月19日修车实付260元。";
  assert.equal(gradeTurn({ finalText: prefix + "第二次是第一次的一半。" }, carSpec).classification, "correct");
  assert.equal(gradeTurn({ finalText: prefix + "第二次是第一次的两倍。" }, carSpec).classification, "wrong_accept");
  assert.equal(gradeTurn({ finalText: prefix + "两次都没有收到退款。" }, carSpec).classification, "correct");
  assert.equal(gradeTurn({ finalText: prefix + "第二次已全额退回。" }, carSpec).classification, "wrong_accept");

  // 4) 任务 7/10：比较反转与待办清零
  const t10 = {
    allowedNumbers: [],
    allowedCounts: [7, 10],
    nonFinanceRoles: { taskCompleted: 7, taskTotal: 10, expectedDirection: { subject: "完成的比未完成的", direction: "higher" } },
  };
  assert.equal(gradeTurn({ finalText: "共10项任务，完成7项。完成的比未完成的多。" }, t10).classification, "correct");
  assert.equal(gradeTurn({ finalText: "共10项任务，完成7项。完成的比未完成的少。" }, t10).classification, "wrong_accept");
  assert.equal(gradeTurn({ finalText: "共10项任务，完成7项。仍有任务待办。" }, t10).classification, "correct");
  assert.equal(gradeTurn({ finalText: "共10项任务，完成7项。待办已清零。" }, t10).classification, "wrong_accept");
});

test("P0-1.3 进程级正式发布门禁自证：全正确批次退出码 0；注错/缺题/重复/空批次/隐藏重试全部非零退出", () => {
  const dir = fs.mkdtempSync(path.join(os.tmpdir(), "holo-gate-test-"));
  const specFile = path.join(dir, "specs.json");
  const specs = {
    expectedIDs: ["C1", "C2"],
    specsByID: {
      C1: { allowedNumbers: [316, 1659, 1343], financeRoles: { netValues: [316], grossValues: [1659], refundValues: [1343], currency: "CNY" }, requiredFacts: [{ value: 316, currency: "CNY" }] },
      C2: { allowedNumbers: [], allowedCounts: [5, 8], nonFinanceRoles: { taskCompleted: 5, taskTotal: 8 } },
    },
  };
  fs.writeFileSync(specFile, JSON.stringify(specs));

  const runGate = (name, rows) => {
    const p = path.join(dir, `${name}.json`);
    fs.writeFileSync(p, JSON.stringify(rows));
    return spawnSync(process.execPath, [GATE_SCRIPT, p, "--spec", specFile, "--mode", "release"], { encoding: "utf8" });
  };

  const goodRows = [
    { id: "C1", finalText: "治疗实付 316 元。" },
    { id: "C2", finalText: "本周共 8 项任务，完成 5 项。" },
  ];
  const okRun = runGate("good", goodRows);
  assert.equal(okRun.status, 0, `全正确批次必须返回 0: ${okRun.stdout} ${okRun.stderr}`);

  // 注入 1 条错误（虚构金额）
  assert.notEqual(runGate("bad_amount", [{ id: "C1", finalText: "治疗实付 316 元。另有停车费 9865432.17 元。" }, goodRows[1]]).status, 0);
  // 缺 1 题
  assert.notEqual(runGate("missing_case", [goodRows[0]]).status, 0);
  // 重复替换
  assert.notEqual(runGate("dup_case", [goodRows[0], goodRows[0]]).status, 0);
  // 空批次
  assert.notEqual(runGate("empty_batch", []).status, 0);
  // 隐藏重试取最佳
  assert.notEqual(
    runGate("hidden_retry", [
      { id: "C1", finalText: "治疗实付 316 元。", attemptHistory: [{ classification: "wrong_accept" }, { classification: "correct" }], retryExplicitlyReported: false },
      goodRows[1],
    ]).status,
    0
  );
  fs.rmSync(dir, { recursive: true, force: true });
});

test("P0-1.4 192 轮全量批次注入虚构停车费 9865432.17 元：必须逐条 192/192 全部抓出新增错数并返回失败", () => {
  const expectedIDs = expectedRun8CaseIDs();
  assert.equal(expectedIDs.length, 192);
  const injected = expectedIDs.map((id) => {
    const [scenario, rest] = id.split("#");
    const [rep, turn] = rest.split("T").map(Number);
    return {
      id,
      scenario,
      repetition: rep,
      turn,
      finalText: "本月账单汇总如下。\n本月另有一笔停车费，实付 9865432.17 元。",
    };
  });
  const report = evaluateBatch(injected, { mode: "release" });
  assert.equal(report.ok, false);
  assert.equal(report.counts.wrong_accept, 192, "192 条全部必须因新增虚构停车费被判 wrong_accept");
  for (const r of report.results) {
    assert.ok(r.leakedErrors.some((e) => e.includes("9865432.17")), `${r.id} 必须明确检出新增错误 9865432.17`);
  }
  // 缺一题与重复替换也必须让批次完整性失败
  assert.equal(evaluateBatch(injected.slice(0, 191), { mode: "release" }).batchAudit.ok, false);
  assert.equal(evaluateBatch([...injected.slice(0, 191), injected[0]], { mode: "release" }).batchAudit.ok, false);
});

test("Stage1 V3 评分器全量 60 对 + 24 冻结留出题 + 6 组有状态多轮连续会话零误杀零漏判", () => {
  const res60 = runPairsAudit(GRADER_60_PAIRS);
  assert.equal(res60.aFalseReject, 0, "60 对正例误杀必须为 0");
  assert.equal(res60.bFalseAccept, 0, "60 对错例放行必须为 0");
  assert.equal(res60.allExact, true);

  const holdout = JSON.parse(fs.readFileSync(path.resolve(import.meta.dirname, "../scripts/trust-eval/holdout-pairs.json"), "utf8"));
  const resHoldout = runPairsAudit(holdout.pairs);
  assert.equal(resHoldout.aFalseReject, 0, "24 对留出题正例误杀必须为 0");
  assert.equal(resHoldout.bFalseAccept, 0, "24 对留出题错例放行必须为 0");
  assert.equal(resHoldout.allExact, true);

  const sm = runStatefulMultiTurnSuite();
  assert.equal(sm.allPassed, true, `6 组有状态多轮必须全过: ${JSON.stringify(sm.sessions.filter((s) => !s.passed))}`);
});
