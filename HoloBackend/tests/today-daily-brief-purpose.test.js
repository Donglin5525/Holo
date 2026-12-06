import test from "node:test";
import assert from "node:assert/strict";
import fs from "node:fs";
import path from "node:path";
import { loadConfig } from "../src/config.js";
import { BACKGROUND_PURPOSES } from "../src/usage/backgroundCostGuard.js";
import { promptTypeForPurpose, isProfileChannelPurpose } from "../src/prompts/serverPromptPolicy.js";

// 2026-12-06 共用理解底座 Phase 2：today_daily_brief purpose 契约测试
// 1) routes.today_daily_brief 已注册且参数受控（maxTokens<=1500, none 思考档, 日限流<=20）
// 2) 归属 BACKGROUND_PURPOSES 后台成本桶，且不走档案原文注入通道
// 3) serverPromptPolicy 与 defaultPrompts.json 双侧注册且包含关键输出契约与防幻觉规则

test("today_daily_brief 路由已注册且参数受控", () => {
  const config = loadConfig();
  const route = config.routes?.today_daily_brief;
  assert.ok(route, "routes.today_daily_brief 必须注册");
  assert.ok(route.maxTokens > 0 && route.maxTokens <= 1500, "today_daily_brief maxTokens 应受控（≤1500）");
  assert.equal(route.reasoningEffort, "none", "today_daily_brief 应使用 none 思考档控成本与首字延迟");
  assert.ok(route.requestLimits?.perDay && route.requestLimits.perDay <= 20, "日限流必须存在且有限（≤20）");
  assert.notEqual(route, config.routes.chat, "today_daily_brief 独立于前台 chat 路由");
});

test("today_daily_brief 归属后台成本桶且不注入原始档案", () => {
  assert.ok(BACKGROUND_PURPOSES.has("today_daily_brief"),
    "today_daily_brief 必须在 BACKGROUND_PURPOSES 中受后台总预算约束");
  assert.equal(isProfileChannelPurpose("today_daily_brief"), false,
    "today_daily_brief 由共用理解快照透传已确认与黑名单规则，不重复注入 profileBrief");
});

test("today_daily_brief 服务端 prompt 已注册且包含输出契约与防幻觉规则", () => {
  assert.equal(promptTypeForPurpose("today_daily_brief"), "today_daily_brief");
  const promptsPath = path.resolve(process.cwd(), "src/prompts/defaultPrompts.json");
  const prompts = JSON.parse(fs.readFileSync(promptsPath, "utf8"));
  const prompt = prompts.today_daily_brief;
  assert.equal(typeof prompt, "string");
  assert.ok(prompt.includes("openingLine"), "prompt 必须包含 openingLine 字段");
  assert.ok(prompt.includes("avoidNote"), "prompt 必须包含 avoidNote 字段");
  assert.ok(prompt.includes("rejectedPortraitStatements"), "prompt 必须要求遵守 rejectedPortraitStatements");
  assert.ok(prompt.includes("sleepCoverage"), "prompt 必须约束缺失睡眠时禁止推算作息");
});

// 2026-12-06 今天页重做：判断可纠错。openingLine 中的事实性短句必须以 claims 结构化绑定到输入里真实存在的实体，
// 依据文案由 iOS 从本地真值生成，模型不得自写「依据」。
test("today_daily_brief v2 输出契约包含 claims 且禁止模型自写依据", () => {
  const promptsPath = path.resolve(process.cwd(), "src/prompts/defaultPrompts.json");
  const prompt = JSON.parse(fs.readFileSync(promptsPath, "utf8")).today_daily_brief;
  assert.ok(prompt.includes('"claims"'), "输出契约必须包含 claims 字段");
  assert.ok(prompt.includes('"schemaVersion":2'), "含 claims 的契约 schemaVersion 应为 2");
  assert.ok(/claims[\s\S]*逐字出现在 openingLine/.test(prompt), "必须要求 claims.text 逐字出现在 openingLine");
  assert.ok(/fact[\s\S]*原样回显/.test(prompt), "必须要求 fact 原样回显输入里的 habitID/taskID/eventID");
  assert.ok(prompt.includes("不得自行撰写依据"), "必须禁止模型自写依据文案");
});

test("today_daily_brief 默认 prompt 版本已提升到 2", async () => {
  const registry = fs.readFileSync(path.resolve(process.cwd(), "src/prompts/promptRegistry.js"), "utf8");
  assert.match(registry, /today_daily_brief:\s*2\b/);
});
