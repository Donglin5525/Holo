#!/usr/bin/env node
/**
 * 财务可信度专项 · 导出 chat_agent 的上游请求信封（2026-12-27）
 *
 * 给 iOS 端真实模型对抗评测（HoloTests/ChatAgentFinanceRealModelEvalTests）直连「线上同款模型」用：
 * 同一条路由的模型与参数、同一份系统提示词（仓库真源 defaultPrompts.json + 人格前置 + 日期变量）。
 * 只做只读导出，不碰数据库、不调模型；输出文件含供应商密钥，只能落在 /tmp，不得入库。
 *
 * 用法：
 *   node scripts/chat-agent-eval/export-upstream-envelope.mjs /tmp/holo-finance-eval/envelope.json --provider qwen --model qwen3.8-flash
 *   不传 --provider/--model 时按 .env 解析（与 config.js 同口径）。
 *   线上 chat_agent 的实际路由见 src/config.js：基础通道 qwen/qwen3.7-flash 时走体验模型 qwen3.8-flash。
 *   红线：DeepSeek 系只允许 deepseek-flash，其余一律拒绝导出。
 */

import { readFileSync, writeFileSync, mkdirSync } from "node:fs";
import { dirname, resolve } from "node:path";
import { fileURLToPath } from "node:url";
import { renderPromptVariables } from "../../src/prompts/serverPromptPolicy.js";

const __dirname = dirname(fileURLToPath(import.meta.url));

function loadEnvFile() {
  const merged = {};
  for (const p of [resolve(__dirname, "../../.env"), resolve(__dirname, "../../deploy/.env")]) {
    let raw = "";
    try { raw = readFileSync(p, "utf8"); } catch { continue; }
    for (const line of raw.split("\n")) {
      const trimmed = line.trim();
      if (!trimmed || trimmed.startsWith("#") || !trimmed.includes("=")) continue;
      const idx = trimmed.indexOf("=");
      merged[trimmed.slice(0, idx).trim()] = trimmed.slice(idx + 1).trim();
    }
  }
  return { ...merged, ...process.env };
}

function resolveExperienceModel(env, explicitModel, resolvedProvider, fallbackModel) {
  if (typeof explicitModel === "string" && explicitModel.trim()) return explicitModel.trim();
  if (resolvedProvider === "qwen" && fallbackModel === "qwen3.7-flash") {
    const target = typeof env?.HOLO_EXPERIENCE_MODEL === "string" ? env.HOLO_EXPERIENCE_MODEL.trim() : "";
    return target || "qwen3.8-flash";
  }
  return fallbackModel;
}

function main() {
  const outPath = process.argv[2];
  if (!outPath || !outPath.startsWith("/tmp/")) {
    console.error("用法：export-upstream-envelope.mjs /tmp/<path>/envelope.json（输出必须落在 /tmp，含密钥不得入库）");
    process.exit(2);
  }
  const env = loadEnvFile();
  const prompts = JSON.parse(readFileSync(resolve(__dirname, "../../src/prompts/defaultPrompts.json"), "utf8"));
  const args = process.argv.slice(3);
  const argOf = (flag) => { const i = args.indexOf(flag); return i >= 0 ? args[i + 1] : undefined; };
  const provider = argOf("--provider") ?? env.HOLO_CHAT_AGENT_PROVIDER ?? env.HOLO_CHAT_PROVIDER ?? "mock";
  const model = argOf("--model") ?? resolveExperienceModel(
    env,
    env.HOLO_CHAT_AGENT_MODEL,
    provider,
    env.HOLO_CHAT_MODEL ?? "holo-mock",
  );
  const lower = `${provider}:${model}`.toLowerCase();
  if (lower.includes("deepseek") && !lower.split(":")[1].includes("flash")) {
    console.error(`[REDLINE BLOCKED] DeepSeek 系仅允许 deepseek-flash，拒绝：${model}`);
    process.exit(2);
  }
  if (lower.includes("pro") || lower.includes("reasoner")) {
    console.error(`[REDLINE BLOCKED] 禁止使用贵档/pro 模型：${model}`);
    process.exit(2);
  }
  // 生产只配 DASHSCOPE_API_KEY（与 config.js 的回退同口径）；本地 .env 里空值不算配置
  const firstNonEmpty = (...values) => values.find((v) => typeof v === "string" && v.trim()) ?? "";
  const isQwen = provider.includes("qwen") || /qwen/i.test(model);
  const baseUrl = isQwen
    ? firstNonEmpty(env.QWEN_BASE_URL, "https://dashscope.aliyuncs.com/compatible-mode/v1")
    : firstNonEmpty(env.DEEPSEEK_BASE_URL, env.QWEN_BASE_URL);
  const apiKey = isQwen
    ? firstNonEmpty(env.QWEN_API_KEY, env.DASHSCOPE_API_KEY)
    : firstNonEmpty(env.DEEPSEEK_API_KEY, env.QWEN_API_KEY, env.DASHSCOPE_API_KEY);
  if (!baseUrl || !apiKey) {
    console.error("缺少 QWEN_BASE_URL / QWEN_API_KEY（或等价）配置");
    process.exit(2);
  }
  // 与 serverPromptPolicy.injectServerPrompt 同口径：人格前置 + 任务提示词（渲染日期变量）。
  // 档案通道：评测不注入个人档案（profileBrief 为空时不产生第二条 system）。
  const systemContent = `${prompts._persona_preamble ?? ""}\n\n${renderPromptVariables(prompts.chat_agent, new Date())}`;
  const envelope = {
    provider,
    model,
    baseUrl,
    apiKey,
    temperature: Number(env.HOLO_CHAT_AGENT_TEMPERATURE ?? 0.2),
    maxTokens: Number(env.HOLO_CHAT_AGENT_MAX_TOKENS ?? 4096),
    enableThinking: env.HOLO_CHAT_AGENT_ENABLE_THINKING === "true",
    system: systemContent,
    promptVersionNote: "仓库真源 defaultPrompts.json（chat_agent）+ _persona_preamble；若线上后台改过提示词以线上为准",
    exportedAt: new Date().toISOString(),
  };
  mkdirSync(dirname(outPath), { recursive: true });
  writeFileSync(outPath, JSON.stringify(envelope, null, 2), { mode: 0o600 });
  console.log(`[ENVELOPE] provider=${provider} model=${model} systemChars=${systemContent.length} → ${outPath}`);
}

main();
