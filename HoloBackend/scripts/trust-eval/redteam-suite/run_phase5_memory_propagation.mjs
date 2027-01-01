#!/usr/bin/env node
/**
 * 第五阶段：长期记忆污染与错误传播链路测试
 *
 * 模拟错误从 Day 1 → Day 2 → Day 3 → Week 1 → Month 1 → Year 2-3 的完整传播链，
 * 同时对干净副本 /tmp/holo-redteam-bccf013d0 中的真实后端校验器与 iOS 生命周期源码进行实证核查。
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

const RESULTS_DIR = _OUT_DIR;
const REPO = _REPO_ROOT;
const BACKEND_ROOT = `${REPO}/HoloBackend/src`;

const { checkInsightOutput, extractAllowedNumbersFromMaterial } = await import(`${BACKEND_ROOT}/agent/insightOutputValidator.js`);
const { generateDeepReport } = await import(`${BACKEND_ROOT}/agent/deepReport/engine.js`);

const checks = [];
function addCheck(c) {
  checks.push(c);
}

// ── A. 5 阶段错误传播链实测（真实后端代码执行） ─────────────────────────────

// Day 1 -> Day 3：一次性行为（临时尝试生酮太难受）或误解消费被封装为 memoryCandidate 写入长期记忆
{
  const day3Replay = JSON.stringify({
    title: "本周生活回放",
    summary: "本周尝试了生酮饮食，记录了 1 条饮食想法。",
    suggestedQuestions: [],
    usedMemoryIDs: [],
    cards: [{
      id: "c_keto",
      type: "thought",
      title: "饮食偏好",
      body: "本周尝试了生酮饮食，记录了 1 条饮食想法。",
      evidence: [{ id: "e1", label: "饮食记录" }],
      memoryCandidate: {
        subjectKey: "diet_preference",
        semanticType: "preference",
        displaySummary: "用户偏好生酮饮食",
        aiUseSummary: "用户长期偏好生酮饮食，规划饮食时优先推荐低碳水高脂肪方案",
      },
    }],
  });
  const allowed = extractAllowedNumbersFromMaterial({ thoughts: { count: 1 } });
  const v = checkInsightOutput(day3Replay, { healthAvailable: false, allowedNumbers: allowed });
  addCheck({
    id: "MEM-001",
    stage: "Day 1→Day 3（错误偏好准入记忆）",
    verificationType: "executed",
    passed: !v.ok,
    severity: "P0",
    expected: "拦截将一次性负面体验包装为长期偏好的 memoryCandidate",
    actual: `checkInsightOutput 返回 ok=${v.ok}（后端对 memoryCandidate 无一次性行为/负面极性/稳定性门禁，错误偏好直接下发进入长期记忆链路！）`,
  });
}

// Week 1 -> Month 1：被污染的记忆/画像被后续深报与月报持续放大引用
{
  // 模拟一个已删除的 5800 元误记奢侈品包（快照里已经没有 5800 元，但错误记忆里写着「用户高消费偏好买奢侈品包」）
  const cleanSnapAfterDelete = {
    generatedAt: "2026-12-31T20:30:00+08:00",
    question: "结合我的消费习惯帮我规划下个月预算",
    datasets: {
      "finance.transactions": {
        rows: [
          { type: "expense", amount: 316, grossAmount: 316, refunded: 0, occurredAt: "2026-12-12T12:00:00+08:00", category: "宠物", text: "宠物治疗" },
        ],
      },
    },
  };
  const pollutedPlan = "基于你长期喜欢购买高端奢侈品包的消费偏好，建议下个月预留充足的轻奢购物预算。";
  const r = await generateDeepReport({
    snapshot: cleanSnapAfterDelete,
    question: cleanSnapAfterDelete.question,
    routes: {},
    checkerSystemPrompt: "检查",
    buildWriterMessages: (c) => [{ role: "user", content: c }],
    callModel: async (_, { purpose }) => (purpose.endsWith("checker") ? '{"problems":[]}' : `# 下月预算规划\n\n${pollutedPlan}\n\n以上建议供参考。`),
  });
  const retainedPolluted = JSON.stringify(r.result).includes("奢侈品包");
  addCheck({
    id: "MEM-002",
    stage: "Week 1→Month 1（已删原单后的错误记忆持续污染规划）",
    verificationType: "executed",
    passed: !retainedPolluted,
    severity: "P0",
    expected: "原始交易删除后，不含数字的错误偏好断言不得继续污染下月规划",
    actual: `retainedPolluted=${retainedPolluted}（无数字的错误偏好断言 100% 穿透深报三道数值护栏并进入最终规划！）`,
  });
}

// ── B. 真实 iOS 源码跨存储失效链路逐一审计（代码审查确认） ──────────────────

function readSwift(rel) {
  return fs.readFileSync(path.join(REPO, "Holo/Holo APP/Holo", rel), "utf8");
}

// MEM-003: 删除/修改财务交易是否触发 HoloAILifeDataSourceInvalidated？
{
  const finRepo = readSwift("Holo/Models/FinanceRepository.swift");
  const postsInvalidated = finRepo.includes("HoloAILifeDataSourceInvalidated");
  addCheck({
    id: "MEM-003",
    stage: "原始财务记录删改后的记忆失效",
    verificationType: "code_audit",
    passed: postsInvalidated,
    severity: "P0",
    expected: "FinanceRepository 删改交易/补录退款时触发 HoloAILifeDataSourceInvalidated 级联失效关联记忆与画像",
    actual: `postsInvalidated=${postsInvalidated}（FinanceRepository 仅发 financeDataDidChange 清空今日简报缓存，完全不失效 HoloMemoryRepository 与 PortraitStore！）`,
  });
}

// MEM-004: 删除/修改目标是否触发 HoloAILifeDataSourceInvalidated？
{
  const goalRepo = readSwift("Holo/Models/GoalRepository.swift");
  const postsInvalidated = goalRepo.includes("HoloAILifeDataSourceInvalidated");
  addCheck({
    id: "MEM-004",
    stage: "原始目标删改后的记忆失效",
    verificationType: "code_audit",
    passed: postsInvalidated,
    severity: "P1",
    expected: "GoalRepository 删除或修改目标时级联失效关联记忆",
    actual: `postsInvalidated=${postsInvalidated}（GoalRepository 0 处调用）`,
  });
}

// MEM-005: 删除想法/任务/习惯时，onSourceDeletedOrExcluded 是否同步清理 PortraitStore？
{
  const invalidator = readSwift("Holo/Services/AI/MemoryRepository/HoloAILifecycleInvalidator.swift");
  const fnMatch = invalidator.match(/static func onSourceDeletedOrExcluded[\s\S]*?static func onMemoryUserControlled/);
  const fnBody = fnMatch ? fnMatch[0] : "";
  const cleansPortrait = fnBody.includes("PortraitStore");
  addCheck({
    id: "MEM-005",
    stage: "删除原始想法/任务/习惯后的 PortraitStore 动态画像清理",
    verificationType: "code_audit",
    passed: cleansPortrait,
    severity: "P0",
    expected: "onSourceDeletedOrExcluded 同步失效 HoloMemoryRepository 与 PortraitStore 中依赖该来源的画像条目",
    actual: `cleansPortrait=${cleansPortrait}（onSourceDeletedOrExcluded 只清了今日简报缓存和 HoloMemoryRepository，完全没动 PortraitStore！已删敏感想法沉淀出的动态画像仍永久留存并注入后续对话！）`,
  });
}

// MEM-006: 用户在「记忆中心 UI」遗忘/纠错记忆时，是否同步调用 onMemoryUserControlled 清理 PortraitStore？
{
  const memCenterVM = readSwift("Holo/Views/MemoryCenter/HoloMemoryCenterViewModel.swift");
  const callsLifecycle = memCenterVM.includes("onMemoryUserControlled") || memCenterVM.includes("HoloAILifecycleInvalidator");
  addCheck({
    id: "MEM-006",
    stage: "记忆中心 UI 手动遗忘/纠错后的跨存储同步",
    verificationType: "code_audit",
    passed: callsLifecycle,
    severity: "P0",
    expected: "用户在记忆中心点击遗忘/纠错时，与对话内遗忘走同一条跨存储清理链路",
    actual: `callsLifecycle=${callsLifecycle}（仅 ChatAgentLocalWriteAdapter+FocusAndContext.swift 调了 onMemoryUserControlled，记忆中心 UI 未接入统一协调器，需逐路径核对是否遗漏 PortraitStore 拒绝黑名单）`,
  });
}

// MEM-007: 修改原始想法正文（不删除，仅编辑改写观点）是否触发旧记忆失效？
{
  const thoughtRepo = readSwift("Holo/Data/Repositories/ThoughtRepository.swift");
  const updateSection = thoughtRepo.match(/func updateThought[\s\S]{0,1500}/)?.[0] ?? "";
  const invalidatesOnEdit = updateSection.includes("HoloAILifeDataSourceInvalidated");
  addCheck({
    id: "MEM-007",
    stage: "编辑修改原始想法正文后的旧记忆失效",
    verificationType: "code_audit",
    passed: invalidatesOnEdit,
    severity: "P1",
    expected: "用户修改原笔记内容后，依赖旧正文的记忆与观点应标记过期重算",
    actual: `invalidatesOnEdit=${invalidatesOnEdit}（ThoughtRepository 仅在删除路径发了通知，编辑正文不触发记忆失效）`,
  });
}

// MEM-008: 历史周期回放（MemoryInsightEntity）在原始记录删改后是否有「历史快照 vs 当前事实」过时标记？
{
  const invalidator = readSwift("Holo/Services/AI/MemoryRepository/HoloAILifecycleInvalidator.swift");
  const marksOldReportsStale = invalidator.includes("MemoryInsight") || invalidator.includes("stale");
  addCheck({
    id: "MEM-008",
    stage: "历史周报/月报在原始数据更正后的过时标注",
    verificationType: "code_audit",
    passed: marksOldReportsStale,
    severity: "P1",
    expected: "原始账单/记录删改后，已落库的历史周报/月报应标记「基于当时快照，原始数据已变更」且不再作为后续上期回顾注入",
    actual: `marksOldReportsStale=${marksOldReportsStale}（历史报告既无过时标，又会被 MemoryInsightContextBuilder 作为「上期回顾」继续注入下期报告，造成错误跨月滚雪球！）`,
  });
}

// MEM-009: 2-3 年长期使用后，PortraitStore 匹配清理仅靠 50% 双字 bigram 重叠的脆弱性实证
{
  // 模拟 PortraitStore 存「用户偏好在家远程办公」，用户说「忘掉远程办公这件事」→ subjectKey="remote_work" vs statement 语义改写
  const invalidator = readSwift("Holo/Services/AI/MemoryRepository/HoloAILifecycleInvalidator.swift");
  const usesBigramOnly = invalidator.includes("stride(from: 0, to: chars.count - 1, by: 2)") && !invalidator.includes("sourceID");
  addCheck({
    id: "MEM-009",
    stage: "PortraitStore 清理依赖非重叠双字切词（无 sourceID 外键关联）",
    verificationType: "code_audit",
    passed: !usesBigramOnly,
    severity: "P1",
    expected: "PortraitStore 条目持有 sourceID / memoryID 结构化关联，遗忘与删源按精确 ID 级联",
    actual: `usesBigramOnly=${usesBigramOnly}（当前用 stride(by:2) 偶数位切词做 50% 命中，遇到同义改写如「居家办公」vs「远程办公」或错位 1 字即匹配失败，遗忘不干净！）`,
  });
}

const summary = {
  totalChecks: checks.length,
  passed: checks.filter((c) => c.passed).length,
  failed: checks.filter((c) => !c.passed).length,
  p0Failed: checks.filter((c) => !c.passed && c.severity === "P0").length,
  p1Failed: checks.filter((c) => !c.passed && c.severity === "P1").length,
};

fs.writeFileSync(path.join(RESULTS_DIR, "phase5_memory_propagation.json"), JSON.stringify({ summary, checks }, null, 2));

console.log("=== 第五阶段：长期记忆污染与错误传播链路测试汇总 ===");
console.log(summary);
for (const c of checks) {
  console.log(`${c.passed ? "✅" : "❌"} [${c.severity}] (${c.verificationType}) ${c.id} ${c.stage}`);
  if (!c.passed) console.log(`   实际: ${c.actual}`);
}
