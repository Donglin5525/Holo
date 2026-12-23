// 2026-12-23 分层迁移防误迁契约测试（Qwen 3.7 Flash → 15 个前台/高感知入口升至 Qwen 3.8 Flash）
// 1) 生产形态下（qwen/qwen3.7-flash），15 条前台高感知路由自动切至 qwen3.8-flash；
// 2) 31 条高频后台/解析/旧发现路由必须死守 qwen3.7-flash（一条都不能误迁）；
// 3) 独立通道（识图 deepseek-flash、向量 text-embedding-v3、agent_loop/深度报告）不受影响；
// 4) HOLO_EXPERIENCE_MODEL=qwen3.7-flash 支持零代码一键回滚；
// 5) 单路由显式 env 优先级高于 HOLO_EXPERIENCE_MODEL；
// 6) deepseek / mock 主通道下零跨厂商错配。

import assert from "node:assert/strict";
import { test } from "node:test";
import { EXPERIENCE_UPGRADE_PURPOSES, resolveExperienceModel } from "../src/config.js";

const EXPECTED_UPGRADED_15 = [
  "chat",
  "chat_agent",
  "analysis",
  "insight",
  "weekly_plan_generation",
  "health_insight_generation",
  "portrait_synthesis",
  "today_daily_brief",
  "personal_context_planning",
  "goal_workshop",
  "today_relief_plan",
  "matter_execution_plan",
  "task_starter",
  "thought_insight_v1",
  "discovery_insight_v2",
];

const EXPECTED_PINNED_37_FLASH_31 = [
  // 记忆与个人情境后台批量处理（7）
  "personal_context_extraction",
  "personal_context_verification",
  "personal_context_request",
  "understanding_proposal",
  "memory_observer",
  "memory_domain_extraction",
  "memory_cross_domain_fusion",
  // 想法后台整理、语义图谱与语音整理（13）
  "thought_organization",
  "thought_organize_a",
  "thought_organize_r",
  "thought_organize_b",
  "thought_task_extraction",
  "thought_tag_convergence",
  "thought_semantic_relate_v1",
  "thought_category_brief_v1",
  "thought_followup_v1",
  "thought_topic_name_v1",
  "thought_topic_summary_v1",
  "category_pattern_induction",
  "thought_voice_summary",
  // 单步结构化解析器（7）
  "intent",
  "flexible_query_planner",
  "finance_action_parser",
  "task_action_parser",
  "bill_column_mapping",
  "bill_categorization",
  "matter_reconciliation",
  // 后台历史回放摘要 & 旧版发现（4）
  "replayDigest",
  "discovery_candidate_v1",
  "discovery_verify_v1",
  "discovery_topic_v1",
];

let seq = 0;
async function loadRoutesWithEnv(overrides) {
  const saved = { ...process.env };
  for (const key of Object.keys(process.env)) {
    if (key.startsWith("HOLO_")) delete process.env[key];
  }
  Object.assign(process.env, overrides);
  try {
    const mod = await import(`../src/config.js?tiering=${++seq}`);
    return mod.loadConfig().routes;
  } finally {
    for (const key of Object.keys(process.env)) {
      if (!(key in saved)) delete process.env[key];
    }
    Object.assign(process.env, saved);
  }
}

test("EXPERIENCE_UPGRADE_PURPOSES 精确包含 15 条前台/高感知路由", () => {
  assert.equal(EXPERIENCE_UPGRADE_PURPOSES.size, 15);
  assert.deepEqual([...EXPERIENCE_UPGRADE_PURPOSES].sort(), [...EXPECTED_UPGRADED_15].sort());
});

test("resolveExperienceModel 纯函数边界行为正确", () => {
  assert.equal(resolveExperienceModel({}, undefined, "qwen", "qwen3.7-flash"), "qwen3.8-flash");
  assert.equal(resolveExperienceModel({ HOLO_EXPERIENCE_MODEL: "qwen3.7-flash" }, undefined, "qwen", "qwen3.7-flash"), "qwen3.7-flash");
  assert.equal(resolveExperienceModel({}, "qwen3.7-flash", "qwen", "qwen3.7-flash"), "qwen3.7-flash");
  assert.equal(resolveExperienceModel({}, undefined, "deepseek", "deepseek-flash"), "deepseek-flash");
  assert.equal(resolveExperienceModel({}, undefined, "deepseek", "qwen3.7-flash"), "qwen3.7-flash");
  assert.equal(resolveExperienceModel({}, undefined, "mock", "holo-mock"), "holo-mock");
  assert.equal(resolveExperienceModel({}, undefined, "qwen", "qwen3.6-plus"), "qwen3.6-plus");
});

test("生产形态（qwen/qwen3.7-flash）：15 条升 3.8-flash，31 条死守 3.7-flash，独立通道不动", async () => {
  const routes = await loadRoutesWithEnv({
    HOLO_CHAT_PROVIDER: "qwen",
    HOLO_CHAT_MODEL: "qwen3.7-flash",
    HOLO_PERSONAL_CONTEXT_MODEL: "qwen3.7-flash",
    HOLO_UNDERSTANDING_MODEL: "qwen3.7-flash",
  });

  for (const name of EXPECTED_UPGRADED_15) {
    assert.equal(routes[name]?.provider, "qwen", `${name} provider 应保持 qwen`);
    assert.equal(routes[name]?.model, "qwen3.8-flash", `${name} 应升至 qwen3.8-flash`);
  }

  for (const name of EXPECTED_PINNED_37_FLASH_31) {
    assert.equal(routes[name]?.model, "qwen3.7-flash", `${name} 属于后台/解析路由，禁止误迁至 3.8-flash`);
  }

  // 独立通道保持不变
  for (const v of ["vision_extraction", "vision_capture", "vision_line_items"]) {
    assert.equal(routes[v]?.model, "deepseek-flash", `${v} 应保持 deepseek-flash`);
  }
  for (const emb of ["thought_embedding", "personal_context_embedding"]) {
    assert.equal(routes[emb]?.model, "text-embedding-v3", `${emb} 应保持 text-embedding-v3`);
  }
  for (const heavy of ["agent_loop", "deep_report_writer", "deep_report_checker"]) {
    assert.equal(routes[heavy]?.model, "qwen3.7-flash", `${heavy} 不应随前台体验分层误升至 3.8-flash`);
  }
});

test("HOLO_EXPERIENCE_MODEL=qwen3.7-flash 可一键回滚全部 15 条路由", async () => {
  const routes = await loadRoutesWithEnv({
    HOLO_CHAT_PROVIDER: "qwen",
    HOLO_CHAT_MODEL: "qwen3.7-flash",
    HOLO_UNDERSTANDING_MODEL: "qwen3.7-flash",
    HOLO_EXPERIENCE_MODEL: "qwen3.7-flash",
  });
  for (const name of EXPECTED_UPGRADED_15) {
    assert.equal(routes[name]?.model, "qwen3.7-flash", `${name} 回滚后应回到 qwen3.7-flash`);
  }
});

test("单路由显式环境变量优先级高于 HOLO_EXPERIENCE_MODEL", async () => {
  const routes = await loadRoutesWithEnv({
    HOLO_CHAT_PROVIDER: "qwen",
    HOLO_CHAT_MODEL: "qwen3.7-flash",
    HOLO_CHAT_AGENT_MODEL: "qwen3.7-flash",
    HOLO_DISCOVERY_INSIGHT_MODEL: "qwen3.7-flash",
  });
  assert.equal(routes.chat_agent.model, "qwen3.7-flash");
  assert.equal(routes.discovery_insight_v2.model, "qwen3.7-flash");
  for (const name of EXPECTED_UPGRADED_15.filter((x) => x !== "chat_agent" && x !== "discovery_insight_v2")) {
    assert.equal(routes[name].model, "qwen3.8-flash", `${name} 不受其他单路由覆盖影响`);
  }
});

test("deepseek 与 mock 主通道下零路由出现 qwen3.8-flash（防跨厂商错配）", async () => {
  for (const [provider, model] of [["deepseek", "deepseek-flash"], ["mock", "holo-mock"]]) {
    const routes = await loadRoutesWithEnv({ HOLO_CHAT_PROVIDER: provider, HOLO_CHAT_MODEL: model });
    const leaked = Object.entries(routes)
      .filter(([, r]) => r.model === "qwen3.8-flash")
      .map(([k]) => k);
    assert.deepEqual(leaked, [], `${provider}/${model} 下不应出现 qwen3.8-flash`);
  }
});
