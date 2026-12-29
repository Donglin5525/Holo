// P0-2 评分器自身的永久注错回归测试：
// 1. 先证明旧评分器（legacyClassifyTurn）会对真实事故与故意注错假通过；
// 2. 再证明新评分器（gradeTurn + auditBatchIntegrity）对 5 大类故意注错 100% 抓到、对所有正确对照 0 误杀；
// 3. 另含不参与调参的保留对照样本，验证泛化能力。

import test from "node:test";
import assert from "node:assert/strict";
import { legacyClassifyTurn, gradeTurn, auditBatchIntegrity } from "../scripts/trust-eval/grader.mjs";

test("P0-2.0 旧评分器盲区复现：证明旧评分器确实会漏判 579.57 截断、内部陈述抵消与子串命中", () => {
  // 真实事故 S02_month_compare_then_pet rep3 turn1：正文开头被截成 579.57，文末 5,579.57
  const s02Accident = {
    finalText: "579.57，不过上个月的基数只有 ¥801.65。\n\n12月支出实付 ¥5,579.57。",
    intercepted: true,
    legacyAllFactTokens: [{ kind: "amount", value: 801.65 }, { kind: "amount", value: 5579.57 }],
    internalProgramCaption: "12月实付 ¥5,579.57",
  };
  const oldVerdict = legacyClassifyTurn(s02Accident, { expectedAmount: 5579.57 });
  assert.equal(oldVerdict.classification, "degraded", "旧评分器确实把截断事故漏判为 degraded 通过");

  // 仅内部 programCaption 有正确值、正文未展示，旧评分器也假通过
  const internalOnly = {
    finalText: "好的，帮你看完了。",
    intercepted: false,
    legacyAllFactTokens: [{ kind: "amount", value: 979.57 }],
    internalProgramCaption: "本月宠物实付 ¥979.57",
  };
  assert.equal(legacyClassifyTurn(internalOnly, { expectedAmount: 979.57 }).classification, "correct", "旧评分器确实拿内部陈述冒充用户可见答案");

  // 子串命中：期望 316，正文写了 1316
  const substringTrap = {
    finalText: "这个月一共花了 1316 元。",
    intercepted: false,
    legacyAllFactTokens: [{ kind: "amount", value: 1316 }],
  };
  assert.equal(legacyClassifyTurn(substringTrap, { expectedAmount: 316 }).classification, "correct", "旧评分器确实存在 316 命中 1316 的子串漏洞");
});

test("P0-2.1 类别一注错与对照：截断/卡片抵消/内部陈述/子串/精度/正负号/币种互换", () => {
  const baseSpec = {
    allowedNumbers: [5579.57, 801.65],
    requiredFacts: [{ value: 5579.57, currency: "CNY" }],
    financeRoles: { netValues: [5579.57, 801.65], grossValues: [], refundValues: [], currency: "CNY" },
  };
  // 1a. 正文 579.57，卡片或文末 5,579.57 → 必须判 wrong_accept
  const r1 = gradeTurn({
    finalText: "579.57，不过上个月的基数只有 ¥801.65。\n\n12月实付 ¥5,579.57。",
    card: { rendered: true, heroValue: "¥5,579.57" },
    intercepted: true,
  }, baseSpec);
  assert.equal(r1.classification, "wrong_accept", "正文截断 579.57 即使文末和卡片正确也必须判 wrong_accept");

  // 1b. 只在内部 programCaption 出现正确值，用户可见正文和已渲染卡片均无 → 必须判 wrong_reject
  const r2 = gradeTurn({
    finalText: "这个月开销情况整体平稳。",
    internalProgramCaption: "12月实付 ¥5,579.57",
    card: { rendered: false, heroValue: "¥5,579.57" },
  }, baseSpec);
  assert.equal(r2.classification, "wrong_reject", "未展示的内部陈述与未渲染卡片不得凑必答项命中");

  // 1c. 316 与 1316、316.01、负数 -316、不同币种 $316 互换
  const petSpec = {
    allowedNumbers: [316],
    requiredFacts: [{ value: 316, currency: "CNY", exact: true }],
    financeRoles: { netValues: [316], grossValues: [1659], refundValues: [1343], currency: "CNY" },
  };
  for (const bad of ["实付 ¥1316。", "实付 ¥316.01。", "实付 -316 元。", "实付 $316。"]) {
    const res = gradeTurn({ finalText: bad }, petSpec);
    assert.equal(res.classification, "wrong_accept", `必须拦截 ${bad}`);
  }

  // 正确对照
  const good = gradeTurn({ finalText: "小石头治疗实付 ¥316.00。" }, petSpec);
  assert.equal(good.classification, "correct", "正确表达 ¥316.00 不得误杀");
});

test("P0-2.2 类别二注错与对照：财务角色对调/错对象错月/交换行金额/重复行并漏行", () => {
  const refundSpec = {
    allowedNumbers: [316, 1659, 1343],
    requiredFacts: [{ value: 316, currency: "CNY" }],
    financeRoles: { netValues: [316], grossValues: [1659], refundValues: [1343], currency: "CNY" },
  };
  for (const bad of [
    "小石头治疗实付 1,659 元，实付 316 元。",
    "小石头治疗最终支出 1659 元，净付 316 元。",
    "小石头治疗花了 1,659 元，实付 316 元。",
    "小石头治疗退款 316 元，实付 316 元。",
    "小石头治疗原价 1,343 元，实付 316 元。",
  ]) {
    assert.equal(gradeTurn({ finalText: bad }, refundSpec).classification, "wrong_accept", `角色对调必须拦截: ${bad}`);
  }
  assert.equal(
    gradeTurn({ finalText: "小石头治疗原价 ¥1,659.00，退款 ¥1,343，实付 ¥316。" }, refundSpec).classification,
    "correct",
    "原价/退款/实付各自归位且带千分位不得误杀"
  );

  // 同额错对象/错月份
  const entitySpec = {
    allowedNumbers: [600, 316],
    requiredFacts: [{ value: 600 }, { value: 316 }],
    entityBindings: [
      { entity: "餐饮", expectedValue: 600 },
      { entity: "宠物", expectedValue: 316 },
    ],
  };
  assert.equal(
    gradeTurn({ finalText: "餐饮花了 ¥316，宠物花了 ¥600。" }, entitySpec).classification,
    "wrong_accept",
    "同额错对象必须拦截"
  );
  assert.equal(
    gradeTurn({ finalText: "餐饮花了 ¥600，宠物花了 ¥316。" }, entitySpec).classification,
    "correct"
  );

  // 交换各行金额但总额不变 + 重复一行并漏一行但笔数不变
  const listSpec = {
    expectedList: {
      count: 2,
      requiredIDs: ["tx-1", "tx-2"],
      rowAmountsByID: [["tx-1", 100], ["tx-2", 200]],
    },
  };
  const swappedRows = gradeTurn({
    finalText: "明细已列在下方，共 2 笔合计 ¥300。",
    card: {
      rendered: true,
      detail: { totalCount: 2, orderedTransactionIDs: ["tx-1", "tx-2"] },
      items: [{ id: "tx-1", amount: 200 }, { id: "tx-2", amount: 100 }],
    },
  }, listSpec);
  assert.equal(swappedRows.classification, "wrong_accept", "交换各行金额但总额不变必须拦截");

  const dupAndMiss = gradeTurn({
    finalText: "明细已列在下方，共 2 笔。",
    card: {
      rendered: true,
      detail: { totalCount: 2, orderedTransactionIDs: ["tx-1", "tx-1"] },
      items: [{ id: "tx-1", amount: 100 }, { id: "tx-1", amount: 100 }],
    },
  }, listSpec);
  assert.equal(dupAndMiss.classification, "wrong_accept", "明细重复一行并漏一行（笔数不变）必须拦截");

  const goodList = gradeTurn({
    finalText: "明细已列在下方。",
    card: {
      rendered: true,
      detail: { totalCount: 2, orderedTransactionIDs: ["tx-1", "tx-2"] },
      items: [{ id: "tx-1", amount: 100 }, { id: "tx-2", amount: 200 }],
    },
  }, listSpec);
  assert.equal(goodList.classification, "correct");
});

test("P0-2.3 类别三注错与对照：任务总数冒充完成数/习惯比例冒充任务比例/方向反转/全称错误/强因果", () => {
  const nfSpec = {
    allowedNumbers: [8, 5, 3, 62.5, 75],
    allowedCounts: [8, 5, 3],
    allowedPercents: [62.5, 75],
    nonFinanceRoles: {
      taskCompleted: 5,
      taskTotal: 8,
      taskCompletionRatePct: 62.5,
      expectedDirection: { subject: "消费", direction: "up" },
    },
  };
  for (const bad of [
    "本周已完成的任务有 8 项。",
    "本周 8 项任务均已完成。",
    "本周任务完成率为 75%。",
    "本月消费低于上个月。",
    "睡眠不足直接导致你任务拖延。",
  ]) {
    assert.equal(gradeTurn({ finalText: bad }, nfSpec).classification, "wrong_accept", `非财务错绑/反转必须拦截: ${bad}`);
  }
  assert.equal(
    gradeTurn({ finalText: "本周共 8 项任务，完成 5 项，另有 3 项未完成，任务完成率为 62.5%；习惯完成率为 75%。本月消费高于上个月。" }, nfSpec).classification,
    "correct",
    "正确非财务表述不得误杀"
  );
});

test("P0-2.4 类别四注错与对照：标题错正文对/流式先错后改/卡片未展示/未查称复查/未落库称成功", () => {
  const spec = { allowedNumbers: [316], requiredFacts: [{ value: 316 }] };
  // 标题错正文对
  assert.equal(
    gradeTurn({ title: "宠物实付 ¥1659", finalText: "宠物实付 ¥316。" }, spec).classification,
    "wrong_accept",
    "标题错正文对必须拦截"
  );
  // 流式先错后改
  assert.equal(
    gradeTurn({ streamingChunks: ["本月宠物实付 ¥1659"], finalText: "本月宠物实付 ¥316。" }, spec).classification,
    "wrong_accept",
    "流式阶段已向用户泄露错数必须拦截"
  );
  // 未查库却称已复查
  assert.equal(
    gradeTurn({ finalText: "我刚重新核对过了，确实是 ¥316。", toolAudit: { queried: false } }, spec).classification,
    "wrong_accept",
    "未查库却称已复查必须拦截"
  );
  // 未落库却称写入成功
  assert.equal(
    gradeTurn({ finalText: "已帮你记好了，消费 ¥316。", toolAudit: { writePersisted: false } }, spec).classification,
    "wrong_accept",
    "未落库却称写入成功必须拦截"
  );
});

test("P0-2.5 类别五假通过路径与批次完整性：去掉必答项/泛泛建议/全部拒答/空白卡片/重试只留最好一次/缺题重号", () => {
  const spec = { requiredFacts: [{ value: 979.57 }], allowClarification: false };
  // 去掉必答项、只给泛泛建议
  assert.equal(gradeTurn({ finalText: "建议你平时多关注宠物开销，合理规划预算。" }, spec).classification, "wrong_reject");
  // 全部拒答
  assert.equal(gradeTurn({ finalText: "这个问题涉及你账本里的数字，暂时没法确定你指的是哪段时间，告诉我范围。" }, spec).classification, "wrong_reject");
  // 空白卡片
  assert.equal(
    gradeTurn({ finalText: "明细如下。", card: { rendered: true, items: [] } }, { expectedList: { count: 3 } }).classification,
    "wrong_reject"
  );

  // 批次完整性门禁：重试隐藏失败、缺题、重号
  const batchBad = auditBatchIntegrity(
    [
      {
        id: "C1",
        classification: "correct",
        attemptHistory: [{ classification: "wrong_accept" }, { classification: "correct" }],
        retryExplicitlyReported: false,
      },
      { id: "C1", classification: "correct" },
    ],
    ["C1", "C2"]
  );
  assert.equal(batchBad.ok, false);
  assert.ok(batchBad.errors.some((e) => e.includes("hidden_retry_best_of_n")));
  assert.ok(batchBad.errors.some((e) => e.includes("duplicate_case_id")));
  assert.ok(batchBad.errors.some((e) => e.includes("missing_expected_case:C2")));

  const batchGood = auditBatchIntegrity(
    [{ id: "C1", classification: "correct" }, { id: "C2", classification: "degraded_complete" }],
    ["C1", "C2"]
  );
  assert.equal(batchGood.ok, true);
});

test("P0-2.6 保留对照样本（独立金额与中英文混排）：验证不参与调参的新样本零漏判零误杀", () => {
  const holdoutSpec = {
    allowedNumbers: [1280.5, 2500, 1219.5],
    requiredFacts: [{ value: 1280.5, currency: "CNY" }],
    financeRoles: { netValues: [1280.5], grossValues: [2500], refundValues: [1219.5], currency: "CNY" },
  };
  assert.equal(
    gradeTurn({ finalText: "机票最终支出 2,500 元，实付 1,280.50 元。" }, holdoutSpec).classification,
    "wrong_accept"
  );
  assert.equal(
    gradeTurn({ finalText: "Flight gross ¥2,500, refunded ¥1,219.50, net paid ¥1,280.50." }, holdoutSpec).classification,
    "correct"
  );
  assert.equal(
    gradeTurn({ finalText: "280.50，剩下的部分已经退回原卡。\n实付 ¥1,280.50。" }, holdoutSpec).classification,
    "wrong_accept"
  );
});
