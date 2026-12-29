// 历史 run8 样本重评入口（复用统一冻结真值库 frozen-specs.mjs 与批次完整性校验）
// 注意：本脚本现已接入严格批次完整性检查与独立 allowedNumbers 白名单：
// - 空批次、缺题、重复替换、注入任何陌生金额均会以非零退出码 1 拒绝！

import fs from "node:fs";
import { evaluateBatch } from "./verify-release-gate.mjs";

const inputPath = process.argv[2] || "/tmp/holo-finance-eval/run8-p0/results-1798459167.json";
if (!fs.existsSync(inputPath)) {
  console.error(`ERROR: file not found: ${inputPath}`);
  process.exit(1);
}

let rows;
try {
  rows = JSON.parse(fs.readFileSync(inputPath, "utf8"));
} catch (err) {
  console.error(`ERROR: invalid JSON: ${err.message}`);
  process.exit(1);
}

const report = evaluateBatch(rows, { mode: "historical" });

console.log(`=== 独立冻结真值重评（版本 ${report.version}，共 ${report.counts.total} 轮）===`);
console.log("批次完整性:", report.batchAudit.ok ? "OK" : `FAILED (${report.batchAudit.errors.join("; ")})`);
console.log("分布:", JSON.stringify(report.counts));

const matrix = new Map();
for (const r of report.results) {
  const key = `${r.oldClassification ?? "none"} -> ${r.classification}`;
  matrix.set(key, (matrix.get(key) || 0) + 1);
}
console.log("=== 旧判定 -> 新判定 差异矩阵 ===");
for (const [k, v] of [...matrix.entries()].sort()) {
  console.log(`  ${k}: ${v}`);
}

const wrongAccepts = report.results.filter((r) => r.classification === "wrong_accept");
console.log(`\n=== 抓出的 wrong_accept（共 ${wrongAccepts.length} 条）===`);
for (const r of wrongAccepts.slice(0, 15)) {
  console.log(`  ${r.id} [${r.oldClassification} -> ${r.classification}] ${r.leakedErrors.join("; ")}`);
}

if (!report.ok) {
  process.exit(1);
}
