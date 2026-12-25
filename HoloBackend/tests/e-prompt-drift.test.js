// E · Prompt 双端同步与版本漂移防线（2026-12-21 后端深度排查与执行包 阶段 6）
//
// iOS PromptManager.swift 内联的后备模板必须与后端 defaultPrompts.json 逐字一致、版本号一致。
// 此前没有任何机器检查：本轮就实测到「后端模板改了、iOS 后备没跟」只能靠人肉发现。
// 本文件从 iOS 源码文件里直接抽取模板正文与版本号，与后端真源比对，任一端单独改动都会红。
import assert from "node:assert/strict";
import { test } from "node:test";
import { readFileSync } from "node:fs";
import { fileURLToPath } from "node:url";

import defaultPrompts from "../src/prompts/defaultPrompts.json" with { type: "json" };

const PROMPT_MANAGER_SWIFT = fileURLToPath(new URL(
  "../../Holo/Holo APP/Holo/Holo/Services/AI/PromptManager.swift",
  import.meta.url,
));
const swift = readFileSync(PROMPT_MANAGER_SWIFT, "utf8");

/** 从 Swift 源码抽取 `.<type>: """…"""` 的多行字符串正文（每行去掉 8 个前导空格） */
function swiftTemplate(type) {
  const key = `        .${type}: """`;
  const start = swift.indexOf(key);
  if (start < 0) return null;
  const bodyStart = start + key.length;
  const end = swift.indexOf("\n        \"\"\",", bodyStart);
  if (end < 0) return null;
  return swift.slice(bodyStart, end).split("\n").map((line) => line.replace(/^        /, "")).join("\n").replace(/^\n/, "");
}

/** 从 Swift 的 promptVersions 字典抽取某类型的最低版本号 */
function swiftVersion(type) {
  const match = new RegExp(`\\.${type}: (\\d+),`).exec(swift);
  return match ? Number(match[1]) : null;
}

/** 后端 PROMPT_VERSIONS（与 promptRegistry.js 同源；这里只读不导入，避免触发注册表初始化） */
function backendVersion(type) {
  const registry = readFileSync(new URL("../src/prompts/promptRegistry.js", import.meta.url), "utf8");
  const match = new RegExp(`\\n  ${type}: (\\d+),`).exec(registry);
  return match ? Number(match[1]) : null;
}

/**
 * 必须逐字对齐的 Prompt（iOS 后备模板 ↔ 后端默认模板）。
 * 新增「双端同文」的 Prompt 时在这里登记；漏登记比多登记更危险。
 */
const MUST_ALIGN = [
  ["thoughtSemanticRelate", "thought_semantic_relate_v1"],
  ["thoughtSemanticRelateV2", "thought_semantic_relate_v2"],
  ["thoughtSemanticRelateV3", "thought_semantic_relate_v3"],
  ["thoughtCategoryBrief", "thought_category_brief_v1"],
  ["thoughtTopicName", "thought_topic_name_v1"],
  ["thoughtVoiceSummary", "thought_voice_summary"],
  // 2026-12-22 独立复审 P1-2：回放提示词双端统一为 v12（健康汇总 = overview + moduleHint=health）
  ["memoryInsightGeneration", "memory_insight_generation"],
];

/**
 * 已知且有意不对齐的 Prompt（每条必须有理由与退出条件；没有理由的不对齐一律视为漂移）。
 * - discovery_insight_v2：既有差异（iOS 后备 11112 字 vs 后端 2576 字），不在本轮范围。
 *   退出条件：另行核对双端口径后统一或登记为「后备语义对齐而非逐字」。
 * （memory_insight_generation 已于 2026-12-22 统一为 v12 并移出本表。）
 */
const KNOWN_DIVERGENT = new Set(["discovery_insight_v2"]);

for (const [swiftType, jsonType] of MUST_ALIGN) {
  test(`Prompt 双端逐字一致：${jsonType}`, () => {
    const ios = swiftTemplate(swiftType);
    assert.ok(ios != null, `iOS PromptManager 里找不到 .${swiftType} 的内联模板`);
    assert.equal(ios, defaultPrompts[jsonType], `iOS 后备模板与后端 defaultPrompts.${jsonType} 不一致——改任一端必须同步另一端`);
  });

  test(`Prompt 版本双端一致：${jsonType}`, () => {
    assert.equal(swiftVersion(swiftType), backendVersion(jsonType), `iOS promptVersions.${swiftType} 与后端 PROMPT_VERSIONS.${jsonType} 不一致`);
  });
}

test("本轮升级的两个关联模板：后端与 iOS 都是 v2→5、v3→3，且含紧凑输出要求与防漏项要求", () => {
  assert.equal(backendVersion("thought_semantic_relate_v2"), 5);
  assert.equal(swiftVersion("thoughtSemanticRelateV2"), 5);
  assert.equal(backendVersion("thought_semantic_relate_v3"), 3);
  assert.equal(swiftVersion("thoughtSemanticRelateV3"), 3);
  for (const type of ["thought_semantic_relate_v2", "thought_semantic_relate_v3"]) {
    assert.match(defaultPrompts[type], /输出必须紧凑/);
    assert.match(defaultPrompts[type], /只写 candidateRef 与 relation/);
    assert.match(defaultPrompts[type], /一个都不能漏/);
  }
  // 未动的 Prompt 版本不变
  assert.equal(backendVersion("thought_semantic_relate_v1"), 2);
  assert.equal(swiftVersion("thoughtSemanticRelate"), 2);
  assert.equal(backendVersion("memory_insight_generation"), 13);
  assert.equal(swiftVersion("memoryInsightGeneration"), 13);
});

test("有意的已知不对齐必须在登记表里（未登记的不对齐 = 漂移）", () => {
  const swiftTypesInTemplates = [...swift.matchAll(/^        \.(\w+): """$/gm)].map((match) => match[1]);
  const jsonTypes = Object.keys(defaultPrompts).filter((key) => !key.startsWith("_"));
  const swiftToJson = {
    thoughtSemanticRelate: "thought_semantic_relate_v1", thoughtSemanticRelateV2: "thought_semantic_relate_v2",
    thoughtSemanticRelateV3: "thought_semantic_relate_v3", thoughtCategoryBrief: "thought_category_brief_v1",
    thoughtTopicName: "thought_topic_name_v1", memoryInsightGeneration: "memory_insight_generation",
    thoughtVoiceSummary: "thought_voice_summary",
    discoveryInsightV2: "discovery_insight_v2",
  };
  assert.ok(swiftTypesInTemplates.includes("thoughtSemanticRelateV2"), "应能从 iOS 源码抽到模板列表");
  for (const swiftType of swiftTypesInTemplates) {
    const jsonType = swiftToJson[swiftType];
    if (!jsonType || !jsonTypes.includes(jsonType)) continue; // 只在 iOS 存在、或命名不同的模板不在本防线内
    if (MUST_ALIGN.some(([type]) => type === swiftType)) continue;
    const identical = swiftTemplate(swiftType) === defaultPrompts[jsonType];
    assert.ok(identical || KNOWN_DIVERGENT.has(jsonType),
      `${jsonType} 双端内容不一致且未登记为有意不对齐——请同步双端或在 KNOWN_DIVERGENT 写明理由与退出条件`);
  }
  // 登记表里每一条都必须真的不一致（防止「已修好却还挂账」或登记了根本对齐的模板）
  for (const jsonType of KNOWN_DIVERGENT) {
    const swiftType = Object.entries(swiftToJson).find(([, type]) => type === jsonType)?.[0];
    if (!swiftType || swiftTemplate(swiftType) == null) continue;
    assert.notEqual(swiftTemplate(swiftType), defaultPrompts[jsonType], `${jsonType} 已逐字一致，应从 KNOWN_DIVERGENT 移除`);
  }
});

test("回放提示词 v12：不再要求 health 卡型，统一为 overview + moduleHint=health（旧版流式回放解析器只认 8 类）", async () => {
  const text = defaultPrompts.memory_insight_generation;
  assert.doesNotMatch(text, /milestone \/ health|type 填 health|"health \/ cross_domain/, "不得再把 health 当卡型");
  assert.match(text, /moduleHint 填 "health"/);
  assert.match(text, /type 只能取以下值：habit \/ finance \/ task \/ thought \/ milestone \/ cross_domain \/ overview \/ anomaly/);
  assert.match(text, /健康不可用/, "无健康数据不生成健康卡");
  // 真正进入模型请求的那份也一致（云任务与直连共用同一注入出口）
  const { injectServerPrompt } = await import("../src/prompts/serverPromptPolicy.js");
  const system = injectServerPrompt("insight", [{ role: "user", content: "{}" }]).messages.find((m) => m.role === "system").content;
  assert.match(system, /moduleHint 填 "health"/);
  assert.doesNotMatch(system, /milestone \/ health/);
});

test("后端最终拼接的系统提示词包含紧凑输出要求（模板真正进入模型请求，而不是只改了文件）", async () => {
  const { injectServerPrompt } = await import("../src/prompts/serverPromptPolicy.js");
  for (const purpose of ["thought_semantic_relate_v2", "thought_semantic_relate_v3"]) {
    const injected = injectServerPrompt(purpose, [{ role: "user", content: "{}" }]);
    const system = injected.messages.find((message) => message.role === "system")?.content ?? "";
    assert.match(system, /输出必须紧凑/, `${purpose} 的实际注入内容应含紧凑输出要求`);
    assert.match(system, /只写 candidateRef 与 relation/);
  }
});
