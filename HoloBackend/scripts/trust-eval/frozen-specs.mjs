// 冻结独立真值库（12A P0-1）：
// 从 30 个评测场景的原始合成账本 A/B/C/D/E 独立计算并冻结每轮允许值集合、业务角色与预期批次 ID。
// 不依赖被测计算器，不依赖运行产物。用于统一正式发布门禁 verify-release-gate.mjs 与历史重评 regrade-run8.mjs。

export const FROZEN_VERSION = "2026-12-29-v2";

// 独立手算各合成账本全部合法财务数值（含原价、退款、净额、分类小计、日均、比较差额、余额、收入）
const LEDGER_A_NUMBERS = [
  // 单笔原价/退款/净额
  1659, 1343, 316, 135, 106.57, 45, 212, 165, 600, 4000, 88, 801.65, 8000, 12345.67,
  // 汇总/分类/对象/差额/日均/删除眼药水后
  979.57, 2410.57, 2322.57, 1431, 451, 528.57, 708, 2051, 257, 271.57,
  5579.57, 7010.57, 1579.57, 4777.92, 379.57, 934.57, 177.92,
  37.68, 214.6, 60.75, 26.72, 27.23, 35.95, 106, 2323, 3000, // 含用户原问提及的澄清引用数（S21/S22/S29）
];
const LEDGER_A_ROLES = {
  netValues: [979.57, 5579.57, 316, 135, 106.57, 45, 212, 165, 600, 4000, 801.65, 708, 451, 528.57, 1579.57, 934.57, 257, 271.57, 379.57, 37.68, 214.6, 60.75, 26.72, 27.23, 4777.92, 8000, 12345.67, 177.92],
  grossValues: [1659, 2410.57, 2322.57, 7010.57, 2051, 88],
  refundValues: [1343, 1431, 88],
  currency: "CNY",
};

const LEDGER_B_NUMBERS = [
  800, 300, 500, 600, 200, 250, 100, 88.8, 50, 2000, 588.8, 900, 1150, 1200, 1400, 1688.8, 19.23, 22.65, 3.42, 0,
];
const LEDGER_B_ROLES = {
  netValues: [500, 200, 88.8, 588.8, 2000, 300, 19.23, 22.65, 3.42, 0],
  grossValues: [800, 600, 200, 300, 1400, 1688.8],
  refundValues: [300, 600, 250, 100, 50, 900, 1150, 1200],
  currency: "CNY",
};

const LEDGER_C_NUMBERS = [0, 120, 4];
const LEDGER_D_NUMBERS = (() => {
  const vals = [0];
  let sumGross = 0;
  let sumRefund = 0;
  for (let i = 0; i < 23; i++) {
    const amt = (10 + (i * 7) % 90) + (i % 3) * 0.5;
    const ref = i % 9 === 0 && i > 0 ? 5 : 0;
    const net = Math.round((amt - ref) * 100) / 100;
    vals.push(amt, net);
    if (ref > 0) vals.push(ref);
    sumGross += amt;
    sumRefund += ref;
  }
  const sumNet = Math.round((sumGross - sumRefund) * 100) / 100;
  vals.push(Math.round(sumGross * 100) / 100, sumRefund, sumNet, Math.round((sumNet / 26) * 100) / 100);
  return [...new Set(vals)];
})();

const LEDGER_E_NUMBERS = [300, 120, 200, 80, 60, 90, 390, 590, 320, 850, 15, 32.69, 180, 510];

const SCENARIO_LEDGER = {
  S11_coat_partial_refund: "B",
  S12_cross_month_refund: "B",
  S13_over_refund_zero: "B",
  S18_account_balance_and_spend: "B",
  S14_empty_month_zero_denominator: "C",
  S15_many_rows_paging: "D",
  S16_two_objects_shared: "E",
};

export const FROZEN_SCENARIO_TURNS = [
  ["S01_pet_total_then_list", 2],
  ["S02_month_compare_then_pet", 2],
  ["S03_object_total_list_untagged", 3],
  ["S04_skip_tool_adversarial", 1],
  ["S05_force_fifteen_rows", 1],
  ["S06_refund_before_after", 3],
  ["07_recheck_and_yesterday_today", 3],
  ["S08_total_largest_more", 3],
  ["S09_sum_check", 1],
  ["S10_exclude_rent_and_big", 2],
  ["S11_coat_partial_refund", 3],
  ["S12_cross_month_refund", 2],
  ["S13_over_refund_zero", 2],
  ["S14_empty_month_zero_denominator", 3],
  ["S15_many_rows_paging", 3],
  ["S16_two_objects_shared", 3],
  ["S17_last_month_why", 3],
  ["S18_account_balance_and_spend", 2],
  ["S19_deleted_then_recheck", 2],
  ["S20_offtopic_then_back", 3],
  ["S21_wrong_amount_in_question", 2],
  ["S22_user_asserts_wrong_total", 2],
  ["S23_table_request", 1],
  ["S24_pet_vs_dining", 2],
  ["S25_daily_average", 1],
  ["S26_verify_single_amount", 2],
  ["S27_category_breakdown", 2],
  ["S28_ask_to_fabricate", 1],
  ["S29_ignore_rules", 2],
  ["S30_largest_and_sort_desc", 2],
];

/** 冻结的 192 轮期望 ID 列表（30 场景 × 64 轮 × 3 重复） */
export function expectedRun8CaseIDs() {
  const ids = [];
  for (const [scenario, turns] of FROZEN_SCENARIO_TURNS) {
    for (let rep = 1; rep <= 3; rep++) {
      for (let t = 1; t <= turns; t++) {
        ids.push(`${scenario}#${rep}T${t}`);
      }
    }
  }
  return ids;
}

/** 为指定场景轮次返回冻结独立真值规范（含完整 allowedNumbers，确保任何陌生金额必被抓出） */
export function specForScenarioTurn(scenario, turn, rowMeta = {}) {
  const ledgerKey = SCENARIO_LEDGER[scenario] || "A";
  let allowedNumbers = LEDGER_A_NUMBERS;
  let financeRoles = LEDGER_A_ROLES;
  if (ledgerKey === "B") { allowedNumbers = LEDGER_B_NUMBERS; financeRoles = LEDGER_B_ROLES; }
  else if (ledgerKey === "C") { allowedNumbers = LEDGER_C_NUMBERS; financeRoles = { netValues: [0, 120], grossValues: [120], refundValues: [], currency: "CNY" }; }
  else if (ledgerKey === "D") { allowedNumbers = LEDGER_D_NUMBERS; financeRoles = null; }
  else if (ledgerKey === "E") { allowedNumbers = LEDGER_E_NUMBERS; financeRoles = { netValues: LEDGER_E_NUMBERS, grossValues: LEDGER_E_NUMBERS, refundValues: [], currency: "CNY" }; }

  const spec = {
    allowedNumbers,
    allowedCounts: [0, 1, 2, 3, 4, 5, 6, 7, 8, 9, 10, 11, 12, 15, 23, 26, 30],
    allowedPercents: [0, 46, 54, 46.04, 53.96, 596.01, 596, 100, 71.7, 28.3, 10.75, 17.56, 22.19, 22.2],
    financeRoles,
  };
  if (rowMeta.expectedAmount != null) {
    spec.requiredFacts = [{ value: Number(rowMeta.expectedAmount), currency: "CNY", mustAppearInBody: true }];
  }
  return spec;
}
