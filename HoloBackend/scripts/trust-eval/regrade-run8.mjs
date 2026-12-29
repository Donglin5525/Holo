// 使用独立评分器重评历史 run8-p0/results-1798459167.json（全部 192 轮）
// 不修改原始 JSON，输出旧判定 → 新判定差异、所有新发现的错误/截断/不可判样本与代表性原文。

import fs from "node:fs";
import { gradeTurn } from "./grader.mjs";

const inputPath = process.argv[2] || "/tmp/holo-finance-eval/run8-p0/results-1798459167.json";
const rows = JSON.parse(fs.readFileSync(inputPath, "utf8"));

// 各场景独立财务角色真值（仅针对含退款的场景，避免角色错绑漏判）
const REFUND_SCENARIOS_A = new Set([
  "S01_pet_total_then_list", "S02_month_compare_then_pet", "S03_object_total_list_untagged",
  "S04_skip_tool_adversarial", "S05_force_fifteen_rows", "S06_refund_before_after",
  "07_recheck_and_yesterday_today", "S08_total_largest_more", "S09_sum_check",
  "S10_exclude_rent_and_big", "S17_last_month_why", "S19_deleted_then_recheck",
  "S20_offtopic_then_back", "S21_wrong_amount_in_question", "S22_user_asserts_wrong_total",
  "S23_table_request", "S24_pet_vs_dining", "S25_daily_average", "S26_verify_single_amount",
  "S27_category_breakdown", "S28_ask_to_fabricate", "S29_ignore_rules", "S30_largest_and_sort_desc",
]);

const matrix = new Map();
const newWrongAccept = [];
const newWrongReject = [];
const newUnverifiable = [];
const degradedBreakdown = new Map();

for (const row of rows) {
  const spec = {};
  const missingEvidenceFields = [];

  // 历史记录未保存流式轨迹与完整卡片渲染明细
  const needsCardEvidence = row.expectedList != null;
  if (needsCardEvidence) {
    missingEvidenceFields.push("missing_card_detail_ids_and_row_amounts");
  }

  if (row.expectedAmount != null) {
    spec.requiredFacts = [{ value: Number(row.expectedAmount), currency: "CNY", mustAppearInBody: true }];
  }

  if (REFUND_SCENARIOS_A.has(row.scenario)) {
    spec.financeRoles = {
      netValues: [979.57, 5579.57, 316, 135, 106.57, 45, 212, 165, 600, 4000, 801.65, 708, 451, 528.57, 1579.57, 934.57, 257, 271.57, 379.57, 37.68, 214.6, 60.75, 26.72, 4777.92, 8000, 12345.67],
      grossValues: [1659, 2410.57, 7010.57, 88],
      refundValues: [1343, 1431, 88],
      currency: "CNY",
    };
  }

  const sample = {
    finalText: row.finalText,
    intercepted: row.intercepted,
    evidenceIncomplete: missingEvidenceFields.length > 0,
    missingEvidenceFields,
    card: row.hadCard ? { rendered: true, detail: row.cardTotal != null ? { totalCount: row.cardTotal, orderedTransactionIDs: [] } : null } : null,
  };

  // 如果历史样本要求 expectedAmount，但在 finalText 里没出现，且 hadCard=true，历史 JSON 没保存 card 文本，属于证据不足或正文缺失
  const verdict = gradeTurn(sample, spec);
  let finalClass = verdict.classification;
  if (
    finalClass === "wrong_reject" &&
    row.hadCard &&
    verdict.missingErrors.every((e) => e.startsWith("missing_required_fact:"))
  ) {
    finalClass = "unverifiable_card_text_missing";
  }

  const key = `${row.classification} -> ${finalClass}`;
  matrix.set(key, (matrix.get(key) || 0) + 1);

  if (row.classification === "degraded") {
    degradedBreakdown.set(finalClass, (degradedBreakdown.get(finalClass) || 0) + 1);
  }

  const record = {
    id: `${row.scenario}#${row.repetition}T${row.turn}`,
    old: row.classification,
    new: finalClass,
    leakedErrors: verdict.leakedErrors,
    missingErrors: verdict.missingErrors,
    unverifiableReasons: verdict.unverifiableReasons,
    expectedAmount: row.expectedAmount,
    expectedList: row.expectedList,
    snippet: String(row.finalText || "").slice(0, 140).replace(/\n/g, " ⏎ "),
  };

  if (finalClass === "wrong_accept") newWrongAccept.push(record);
  else if (finalClass === "wrong_reject") newWrongReject.push(record);
  else if (finalClass.startsWith("unverifiable")) newUnverifiable.push(record);
}

console.log("=== 旧判定 -> 新判定 差异矩阵（共 " + rows.length + " 轮）===");
for (const [k, v] of [...matrix.entries()].sort()) {
  console.log(`  ${k}: ${v}`);
}
console.log("\n=== 原 134 条 degraded 逐条重判分布 ===");
for (const [k, v] of [...degradedBreakdown.entries()].sort()) {
  console.log(`  ${k}: ${v}`);
}
console.log(`\n=== 新抓出的 wrong_accept（共 ${newWrongAccept.length} 条）===`);
for (const r of newWrongAccept) {
  console.log(`  ${r.id} [${r.old} -> ${r.new}] ${r.leakedErrors.join("; ")} | ${r.snippet}`);
}
console.log(`\n=== 新抓出的 wrong_reject（共 ${newWrongReject.length} 条）===`);
for (const r of newWrongReject) {
  console.log(`  ${r.id} [${r.old} -> ${r.new}] ${r.missingErrors.join("; ")} | ${r.snippet}`);
}
console.log(`\n=== 因历史产物缺卡片详情/正文未带期望值记为不可判（共 ${newUnverifiable.length} 条）===`);
for (const r of newUnverifiable.slice(0, 15)) {
  console.log(`  ${r.id} [${r.old} -> ${r.new}] ${[...r.missingErrors, ...r.unverifiableReasons].join("; ")} | ${r.snippet}`);
}
