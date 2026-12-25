#!/usr/bin/env node
/**
 * Holo 1.2.3 原生 Tool Calling 自由对话（chat_agent）100 句黄金评测脚本
 *
 * 用法：
 *   node scripts/chat-agent-eval/run-eval.mjs --dry-run
 *   node scripts/chat-agent-eval/run-eval.mjs --mode chat_agent --provider qwen --model qwen3.7-flash
 *   node scripts/chat-agent-eval/run-eval.mjs --mode chat_agent --provider deepseek --model deepseek-flash
 *   node scripts/chat-agent-eval/run-eval.mjs --mode legacy_intent --provider qwen --model qwen3.7-flash
 *   node scripts/chat-agent-eval/run-eval.mjs --mode chat_agent --base-url http://127.0.0.1:3000
 *
 * 红线护栏：
 *   严禁使用任何 DeepSeek pro/贵档模型（如 deepseek-v4-pro），脚本内置硬拦截。
 */

import { readFileSync, writeFileSync, mkdirSync, existsSync } from "node:fs";
import { dirname, join, resolve } from "node:path";
import { fileURLToPath } from "node:url";

import { CHAT_AGENT_TOOLS } from "../../src/prompts/chatAgentTools.js";

const __dirname = dirname(fileURLToPath(import.meta.url));
const CORPUS_PATH = resolve(__dirname, "golden-100.json");
const PROMPTS_DIR = resolve(__dirname, "../../src/prompts");
const defaultPrompts = JSON.parse(readFileSync(join(PROMPTS_DIR, "defaultPrompts.json"), "utf8"));
const intentsRegistry = JSON.parse(readFileSync(join(PROMPTS_DIR, "intents.json"), "utf8"));

function renderDateVars(content) {
  const now = new Date();
  const shanghai = new Date(now.getTime() + 8 * 3600 * 1000);
  const todayDate = shanghai.toISOString().slice(0, 10);
  const currentTime = shanghai.toISOString().slice(11, 16);
  return content
    .replaceAll("{{todayDate}}", todayDate)
    .replaceAll("{{currentTime}}", currentTime)
    .replaceAll("{{todayISODate}}", todayDate);
}

function buildEvalMessages(mode, userText) {
  const preamble = defaultPrompts._persona_preamble ?? "";
  if (mode === "chat_agent") {
    const sys = renderDateVars(`${preamble}\n\n${defaultPrompts.chat_agent}`);
    const profileHeader = defaultPrompts._profile_channel_header ?? "";
    const profileRules = defaultPrompts._profile_channel_rules ?? "";
    return [
      { role: "system", content: sys },
      { role: "system", content: `${profileHeader}\n叫我林同学，平时在意餐饮预算和作息规律。\n\n${profileRules}` },
      { role: "user", content: userText },
    ];
  }
  const intentSection = `意图字段：\n${intentsRegistry.intents.map((e) => `- ${e.ids.join(" / ")}：${e.summary}`).join("\n")}`;
  const intentExamples = `例：\n${intentsRegistry.intents.flatMap((e) => e.examples.map((ex) => `- ${ex}`)).join("\n")}`;
  let intentPrompt = (defaultPrompts.intent_recognition ?? "")
    .replaceAll("{{HOLO_INTENT_SECTION}}", intentSection)
    .replaceAll("{{HOLO_INTENT_EXAMPLES}}", intentExamples);
  intentPrompt += defaultPrompts._intent_personal_state_v24_contract ?? "";
  intentPrompt += defaultPrompts._intent_weight_record_v36_contract ?? "";
  intentPrompt += "\n\n[HOLO_INTENT_TIME_V29]\n当前时间：{{todayDate}} {{currentTime}}。相对时间（今天/明天/今晚/现在等）一律以此为准。";
  return [
    { role: "system", content: renderDateVars(`${preamble}\n\n${intentPrompt}`) },
    { role: "user", content: userText },
  ];
}

function parseArgs(argv) {
  const args = {
    mode: "chat_agent",
    provider: "qwen",
    model: "",
    effort: "low",
    baseUrl: "",
    apiKey: "",
    limit: 0,
    concurrency: 4,
    dryRun: false,
    tag: "",
  };
  for (let i = 0; i < argv.length; i++) {
    const a = argv[i];
    if (a === "--mode") args.mode = argv[++i];
    else if (a === "--provider") args.provider = argv[++i];
    else if (a === "--model") args.model = argv[++i];
    else if (a === "--effort") args.effort = argv[++i];
    else if (a === "--base-url") args.baseUrl = argv[++i];
    else if (a === "--api-key") args.apiKey = argv[++i];
    else if (a === "--limit") args.limit = Number(argv[++i]);
    else if (a === "--concurrency") args.concurrency = Math.max(1, Number(argv[++i]));
    else if (a === "--dry-run") args.dryRun = true;
    else if (a === "--tag") args.tag = argv[++i];
  }
  return args;
}

function loadEnvFile() {
  const candidates = [
    resolve(__dirname, "../../.env"),
    resolve(__dirname, "../../deploy/.env"),
  ];
  const merged = {};
  for (const p of candidates) {
    if (!existsSync(p)) continue;
    for (const line of readFileSync(p, "utf8").split("\n")) {
      const trimmed = line.trim();
      if (!trimmed || trimmed.startsWith("#") || !trimmed.includes("=")) continue;
      const idx = trimmed.indexOf("=");
      merged[trimmed.slice(0, idx).trim()] = trimmed.slice(idx + 1).trim();
    }
  }
  return { ...merged, ...process.env };
}

function assertModelRedline(provider, model) {
  const lower = `${provider}:${model}`.toLowerCase();
  if (lower.includes("deepseek") && (lower.includes("pro") || lower.includes("reasoner"))) {
    console.error(`[REDLINE BLOCKED] 禁止使用 DeepSeek 贵档/pro 模型：${model}（DeepSeek 系仅限 deepseek-flash）`);
    process.exit(2);
  }
}

function scoreChatAgentSample(sample, toolCalls, textContent) {
  const calledNames = toolCalls.map((tc) => tc.name);
  const parsedArgs = toolCalls.map((tc) => {
    try {
      return { name: tc.name, args: JSON.parse(tc.arguments || "{}"), validJson: true };
    } catch {
      return { name: tc.name, args: {}, validJson: false };
    }
  });

  const reasons = [];
  if (parsedArgs.some((p) => !p.validJson)) {
    reasons.push("invalid_tool_json");
  }

  if (sample.expectNoTools) {
    if (calledNames.length > 0) {
      reasons.push(`unexpected_tools:${calledNames.join(",")}`);
    }
    if (!textContent || textContent.trim().length < 2) {
      reasons.push("empty_chat_reply");
    }
    return { pass: reasons.length === 0, reasons };
  }

  if (Array.isArray(sample.forbidTools)) {
    const hitForbidden = calledNames.filter((n) => sample.forbidTools.includes(n));
    if (hitForbidden.length > 0) {
      reasons.push(`forbidden_tools:${hitForbidden.join(",")}`);
    }
  }

  if (sample.minTools && calledNames.length < sample.minTools) {
    reasons.push(`too_few_tools:${calledNames.length}<${sample.minTools}`);
  }

  if (Array.isArray(sample.expectTools) && sample.expectTools.length > 0) {
    if (sample.category === "multi_module_compound") {
      // 复合句要求所有指定必选工具都被命中
      const missing = sample.expectTools.filter((t) => !calledNames.includes(t));
      if (missing.length > 0) {
        reasons.push(`missing_compound_tools:${missing.join(",")}`);
      }
    } else {
      // 单域场景至少命中一个期望工具
      const matched = sample.expectTools.some((t) => calledNames.includes(t));
      if (!matched) {
        reasons.push(`expected_any_of:${sample.expectTools.join("|")},got:${calledNames.join(",") || "none"}`);
      }
    }
  }

  if (Array.isArray(sample.expectActions) && sample.expectActions.length > 0) {
    const actions = parsedArgs.map((p) => p.args?.action).filter(Boolean);
    if (!sample.expectActions.some((a) => actions.includes(a))) {
      reasons.push(`expected_action:${sample.expectActions.join("|")},got:${actions.join(",") || "none"}`);
    }
  }

  if (Array.isArray(sample.forbidActions) && sample.forbidActions.length > 0) {
    const actions = parsedArgs.map((p) => p.args?.action).filter(Boolean);
    const bad = actions.filter((a) => sample.forbidActions.includes(a));
    if (bad.length > 0) {
      reasons.push(`forbidden_action:${bad.join(",")}`);
    }
  }

  if (Array.isArray(sample.expectDomains) && sample.expectDomains.length > 0) {
    const domains = parsedArgs
      .filter((p) => p.name === "query_life_data")
      .map((p) => p.args?.domain)
      .filter(Boolean);
    if (!sample.expectDomains.some((d) => domains.includes(d))) {
      reasons.push(`expected_domain:${sample.expectDomains.join("|")},got:${domains.join(",") || "none"}`);
    }
  }

  if (typeof sample.expectExplicitDeep === "boolean") {
    const deepCall = parsedArgs.find((p) => p.name === "launch_deep_analysis");
    if (!deepCall || deepCall.args?.explicit_request !== sample.expectExplicitDeep) {
      reasons.push(`expected_explicit_request:${sample.expectExplicitDeep},got:${deepCall?.args?.explicit_request}`);
    }
  }

  if (sample.forbidExplicitDeepTrue) {
    const deepCall = parsedArgs.find((p) => p.name === "launch_deep_analysis");
    if (deepCall && deepCall.args?.explicit_request === true) {
      reasons.push("unexpected_explicit_deep_true");
    }
  }

  return { pass: reasons.length === 0, reasons };
}

function scoreLegacyIntentSample(sample, parsedIntent) {
  const mode = parsedIntent?.mode ?? "";
  const items = Array.isArray(parsedIntent?.items) ? parsedIntent.items : [];
  const intents = items.map((i) => i.intent).filter(Boolean);
  const reasons = [];

  if (sample.expectNoTools) {
    const isQueryOrChat = mode === "query" || intents.includes("query");
    if (!isQueryOrChat) reasons.push(`legacy_not_chat:mode=${mode},intents=${intents.join(",")}`);
    return { pass: reasons.length === 0, reasons };
  }

  if (sample.category === "multi_module_compound") {
    // 老架构硬拒「查询+操作」混句，且多意图很难一次覆盖开放聊天
    const hasQuery = intents.some((i) => i.startsWith("query") || i === "flexible_data_query");
    const hasAction = intents.some((i) => !i.startsWith("query") && i !== "flexible_data_query" && i !== "unknown");
    if (hasQuery && hasAction) {
      reasons.push("legacy_mixed_query_action_rejected_by_client");
    } else if (items.length < (sample.minTools ?? 2)) {
      reasons.push(`legacy_incomplete_compound:items=${items.length}`);
    }
    return { pass: reasons.length === 0, reasons };
  }

  if (intents.length === 0 || intents.every((i) => i === "unknown")) {
    reasons.push("legacy_unknown");
  }
  return { pass: reasons.length === 0, reasons };
}

async function callUpstreamDirect({ baseUrl, apiKey, model, effort, messages, tools, responseFormat }) {
  const body = {
    model,
    messages,
    temperature: tools ? 0.2 : 0,
    max_tokens: 1024,
    ...(effort ? { reasoning_effort: effort } : {}),
    ...(tools ? { tools, tool_choice: "auto", parallel_tool_calls: true } : {}),
    ...(responseFormat ? { response_format: responseFormat } : {}),
  };
  const startedAt = Date.now();
  const res = await fetch(`${baseUrl.replace(/\/$/, "")}/chat/completions`, {
    method: "POST",
    headers: {
      Authorization: `Bearer ${apiKey}`,
      "Content-Type": "application/json",
    },
    body: JSON.stringify(body),
  });
  const latencyMs = Date.now() - startedAt;
  if (!res.ok) {
    throw new Error(`HTTP ${res.status}: ${(await res.text()).slice(0, 200)}`);
  }
  const json = await res.json();
  return { json, latencyMs };
}

async function main() {
  const args = parseArgs(process.argv.slice(2));
  const corpus = JSON.parse(readFileSync(CORPUS_PATH, "utf8"));
  const samples = args.limit > 0 ? corpus.samples.slice(0, args.limit) : corpus.samples;

  // 统计分布
  const dist = {};
  for (const s of corpus.samples) {
    dist[s.category] = (dist[s.category] ?? 0) + 1;
  }

  if (args.dryRun) {
    console.log(`[DRY-RUN] 语料版本: ${corpus.version}, 总句数: ${corpus.samples.length}`);
    console.log("[DRY-RUN] 维度分布:", dist);
    console.log("[DRY-RUN] 挂载工具:", CHAT_AGENT_TOOLS.map((t) => t.function.name).join(", "));
    const injected = buildEvalMessages("chat_agent", "测试");
    const sysLen = injected[0].content.length;
    console.log(`[DRY-RUN] chat_agent 系统提示词总字数(含人格前置): ${sysLen} 字`);
    const legacyInjected = buildEvalMessages("legacy_intent", "测试");
    console.log(`[DRY-RUN] 老 intent_recognition 系统提示词总字数(含人格前置): ${legacyInjected[0].content.length} 字`);
    console.log(`[DRY-RUN] 提示词瘦身幅度: ${(((legacyInjected[0].content.length - sysLen) / legacyInjected[0].content.length) * 100).toFixed(1)}%`);
    if (corpus.samples.length !== 100) {
      console.error(`Expected 100 samples, got ${corpus.samples.length}`);
      process.exit(1);
    }
    return;
  }

  const env = loadEnvFile();
  const provider = args.provider;
  const model =
    args.model ||
    (provider === "deepseek"
      ? env.HOLO_CLOUD_DEEP_ANALYSIS_MODEL || "deepseek-flash"
      : env.HOLO_CHAT_MODEL || "qwen3.7-flash");
  assertModelRedline(provider, model);

  const apiKey =
    args.apiKey ||
    (provider === "deepseek" ? env.DEEPSEEK_API_KEY : env.QWEN_API_KEY || env.DASHSCOPE_API_KEY);
  const baseUrl =
    args.baseUrl ||
    (provider === "deepseek"
      ? env.DEEPSEEK_BASE_URL || "https://api.deepseek.com"
      : env.QWEN_BASE_URL || "https://dashscope.aliyuncs.com/compatible-mode/v1");

  if (!apiKey) {
    console.error(`缺少 ${provider.toUpperCase()} API Key，请通过环境变量或 --api-key 传入`);
    process.exit(1);
  }

  console.log(`开始评测: mode=${args.mode}, provider=${provider}, model=${model}, effort=${args.effort}, n=${samples.length}`);

  const results = new Array(samples.length);
  let cursor = 0;

  async function worker() {
    while (cursor < samples.length) {
      const idx = cursor++;
      const sample = samples[idx];
      try {
        if (args.mode === "chat_agent") {
          const messages = buildEvalMessages("chat_agent", sample.text);
          const { json, latencyMs } = await callUpstreamDirect({
            baseUrl,
            apiKey,
            model,
            effort: args.effort,
            messages,
            tools: CHAT_AGENT_TOOLS,
          });
          const msg = json.choices?.[0]?.message ?? {};
          const toolCalls = (msg.tool_calls ?? []).map((tc) => ({
            name: tc.function?.name ?? "",
            arguments: tc.function?.arguments ?? "{}",
          }));
          const scored = scoreChatAgentSample(sample, toolCalls, msg.content ?? "");
          results[idx] = {
            ...sample,
            pass: scored.pass,
            reasons: scored.reasons,
            toolCalls,
            latencyMs,
            promptTokens: json.usage?.prompt_tokens ?? 0,
            completionTokens: json.usage?.completion_tokens ?? 0,
          };
          process.stdout.write(
            `[${idx + 1}/${samples.length}] ${scored.pass ? "✓" : "✗"} ${sample.id} (${latencyMs}ms) -> ${toolCalls.map((t) => t.name).join("+") || "chat"}${scored.pass ? "" : ` [${scored.reasons.join("; ")}]`}\n`,
          );
        } else {
          const messages = buildEvalMessages("legacy_intent", sample.text);
          const { json, latencyMs } = await callUpstreamDirect({
            baseUrl,
            apiKey,
            model,
            effort: "none",
            messages,
            responseFormat: { type: "json_object" },
          });
          const parsed = JSON.parse(json.choices?.[0]?.message?.content ?? "{}");
          const scored = scoreLegacyIntentSample(sample, parsed);
          results[idx] = {
            ...sample,
            pass: scored.pass,
            reasons: scored.reasons,
            legacyMode: parsed.mode,
            legacyIntents: (parsed.items ?? []).map((i) => i.intent),
            latencyMs,
            promptTokens: json.usage?.prompt_tokens ?? 0,
            completionTokens: json.usage?.completion_tokens ?? 0,
          };
          process.stdout.write(
            `[${idx + 1}/${samples.length}] ${scored.pass ? "✓" : "✗"} ${sample.id} (${latencyMs}ms) -> ${parsed.mode}:${(parsed.items ?? []).map((i) => i.intent).join("+")}\n`,
          );
        }
      } catch (err) {
        results[idx] = { ...sample, pass: false, reasons: [`error:${err.message}`], latencyMs: 0, promptTokens: 0, completionTokens: 0 };
        process.stdout.write(`[${idx + 1}/${samples.length}] ✗ ${sample.id} ERROR: ${err.message}\n`);
      }
    }
  }

  await Promise.all(Array.from({ length: args.concurrency }, () => worker()));

  // 汇总统计
  const total = results.length;
  const passed = results.filter((r) => r.pass).length;
  const avgLatency = Math.round(results.reduce((s, r) => s + r.latencyMs, 0) / total);
  const avgPromptTokens = Math.round(results.reduce((s, r) => s + r.promptTokens, 0) / total);
  const avgCompletionTokens = Math.round(results.reduce((s, r) => s + r.completionTokens, 0) / total);

  const byCat = {};
  for (const r of results) {
    const entry = (byCat[r.category] ??= { pass: 0, total: 0 });
    entry.total += 1;
    if (r.pass) entry.pass += 1;
  }

  const lines = [
    `# Holo 100 句黄金评测报告 (${args.mode} / ${model})`,
    "",
    `- 评测时间：${new Date().toISOString()}`,
    `- 模式：${args.mode} | 模型：${model} | effort：${args.effort}`,
    `- **总体通过率：${((passed / total) * 100).toFixed(1)}%（${passed}/${total}）**`,
    `- 平均耗时：${avgLatency} ms | 平均输入 Token：${avgPromptTokens} | 平均输出 Token：${avgCompletionTokens}`,
    "",
    "## 分维度成绩",
    "| 维度 | 通过 / 总数 | 通过率 |",
    "| --- | --- | --- |",
    ...Object.entries(byCat).map(
      ([cat, s]) => `| ${cat} | ${s.pass} / ${s.total} | ${((s.pass / s.total) * 100).toFixed(1)}% |`,
    ),
    "",
    "## 未通过明细",
    ...results
      .filter((r) => !r.pass)
      .map((r) => `- **${r.id}**（${r.category}）「${r.text}」→ 原因：\`${r.reasons.join(", ")}\``),
  ];

  const reportDir = resolve(__dirname, "reports");
  mkdirSync(reportDir, { recursive: true });
  const stamp = new Date().toISOString().replace(/[:T]/g, "-").slice(0, 16);
  const reportPath = join(reportDir, `eval-${stamp}-${args.mode}-${model}${args.tag ? `-${args.tag}` : ""}.md`);
  writeFileSync(reportPath, lines.join("\n"), "utf8");
  console.log(`\n评测完成：${passed}/${total} (${((passed / total) * 100).toFixed(1)}%)，报告已写入：${reportPath}`);
}

main().catch((err) => {
  console.error(err);
  process.exit(1);
});
