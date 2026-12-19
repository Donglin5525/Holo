#!/usr/bin/env node
// D2 就绪检查（2026-12-19 后端优化执行包 D2 第 2 条）——只读、仅本机使用的验收命令。
//
// 回答四个问题：数据库可读吗、迁移记录完整吗、配置能解析吗、云任务调度能接单吗。
// 普通健康检查（/v1/health）只回答「进程活着」；本命令在恢复演练切换前、或发版后核对时使用。
// 不调用任何模型、不写数据库、不输出任何密钥或用户内容。
//
// 用法：
//   HOLO_DB_PATH=/path/to/db node scripts/readiness-check.mjs
//   node scripts/readiness-check.mjs --db /path/to/db
// 退出码：0 = 全部就绪；1 = 有未就绪项。对生产库执行属只读操作，仍建议在授权下进行。
import Database from "better-sqlite3";
import { fileURLToPath } from "node:url";
import { loadConfig } from "../src/config.js";
import { createCloudAnalysisTaskStore } from "../src/agent/cloudAnalysisTaskStore.js";

function argument(name) {
  const index = process.argv.indexOf(name);
  return index >= 0 ? process.argv[index + 1] : undefined;
}

export function readinessCheck({ dbPath, config = loadConfig() } = {}) {
  const checks = [];
  const add = (name, ok, detail) => checks.push({ name, ok, detail });

  // 1) 配置可解析：路由的 provider / model 成对、供应商声明齐全
  const routes = Object.entries(config.routes ?? {});
  const brokenRoutes = routes.filter(([, route]) => !route
    || typeof route.provider !== "string" || !route.provider
    || typeof route.model !== "string" || !route.model).map(([name]) => name);
  add("config", brokenRoutes.length === 0, brokenRoutes.length ? `路由不完整：${brokenRoutes.join(",")}` : `${routes.length} 条路由可解析`);

  let db = null;
  try {
    db = new Database(dbPath, { readonly: true, fileMustExist: true });
    // 2) 数据库可读
    const integrity = db.pragma("integrity_check", { simple: true });
    add("database", integrity === "ok", `integrity_check=${integrity}`);

    // 3) 迁移记录完整：每条已应用迁移都带校验和；与代码期望的逐条核对需要 migrations.js
    //    提供只读校验接口（已向 AI1 提需求），此前只报告库内最新编号
    const versions = db.prepare("SELECT migration_id, checksum FROM schema_version ORDER BY migration_id").all();
    const gaps = versions.filter((row, index) => row.migration_id !== versions[0].migration_id + index || !row.checksum).map((row) => row.migration_id);
    add("migrations", versions.length > 0 && gaps.length === 0,
      versions.length === 0 ? "没有迁移记录" : `共 ${versions.length} 条，最新 #${versions.at(-1).migration_id}${gaps.length ? `，编号或校验和异常：${gaps.join(",")}` : ""}`);

    // 4) 调度可接单：任务表与额度台账可查询；配置了云任务密钥时密钥可用
    const runnable = db.prepare("SELECT COUNT(*) AS n FROM agent_cloud_analysis_tasks WHERE status = 'queued'").get().n;
    const running = db.prepare("SELECT COUNT(*) AS n FROM agent_cloud_analysis_tasks WHERE status = 'running'").get().n;
    db.prepare("SELECT COUNT(*) AS n FROM quota_action_ledger").get();
    let keyDetail = "未配置云任务密钥（云任务功能关闭）";
    if (config.cloudAnalysisEncryptionKey) {
      createCloudAnalysisTaskStore(db, { encryptionKey: config.cloudAnalysisEncryptionKey });
      keyDetail = "云任务密钥可用";
    }
    add("scheduler", true, `排队 ${runnable}、运行中 ${running}；${keyDetail}`);
  } catch (error) {
    add("database", false, `打开或查询失败：${error?.code ?? error?.name ?? "ERROR"}`);
  } finally {
    db?.close();
  }
  return { ok: checks.every((check) => check.ok), checks };
}

async function main() {
  const dbPath = argument("--db") ?? process.env.HOLO_DB_PATH;
  if (!dbPath) {
    console.error("用法：--db <数据库路径>（或设置 HOLO_DB_PATH）");
    process.exit(2);
  }
  const report = readinessCheck({ dbPath });
  for (const check of report.checks) console.log(`${check.ok ? "✔" : "✖"} ${check.name}: ${check.detail}`);
  process.exit(report.ok ? 0 : 1);
}

if (process.argv[1] === fileURLToPath(import.meta.url)) {
  main().catch((error) => {
    console.error("就绪检查执行失败：", error?.code ?? error?.name ?? "ERROR");
    process.exit(1);
  });
}
