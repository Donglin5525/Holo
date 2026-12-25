// 把想法三接口的契约响应夹具实时导出为 thoughtContractResponses.json。
// 用法（仓库根）：node HoloBackend/tests/fixtures/exportThoughtContractFixtures.mjs
// 每次后端响应形状变化后重跑；tests/thought-contract-fixtures.test.js 会比对落盘文件与新产物，不一致即变红。
import { writeFileSync } from "node:fs";
import { fileURLToPath } from "node:url";
import { dirname, join } from "node:path";
import { generateThoughtContractFixtures } from "./thoughtContractFixtures.js";

const here = dirname(fileURLToPath(import.meta.url));
const data = await generateThoughtContractFixtures();
const out = join(here, "thoughtContractResponses.json");
writeFileSync(out, `${JSON.stringify(data, null, 1)}\n`);
const byStatus = {};
for (const fixture of Object.values(data.fixtures)) byStatus[fixture.status] = (byStatus[fixture.status] ?? 0) + 1;
console.log(`已导出 ${Object.keys(data.fixtures).length} 条 → ${out}`);
console.log(`  按状态码：${Object.entries(byStatus).sort().map(([status, n]) => `${status}×${n}`).join("  ")}`);
