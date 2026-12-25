/**
 * 业务指标只读快照（2026-12-19 后端优化 C1）。
 *
 * 用法（仓库根执行）：
 *   node HoloBackend/scripts/business-metrics.js [--hours 24] [--db /path/to/holo-backend.db]
 *
 * - 以只读方式打开数据库并开启 query_only，不写任何数据；
 * - 只输出聚合结果与告警，不输出任务号、设备号或任何用户内容；
 * - 进程内计数（队列丢弃、写入失败等）只在运行中的服务里可见，经管理端接口读取；本脚本对应字段为 null。
 */
import Database from "better-sqlite3";
import { pathToFileURL } from "node:url";

const args = process.argv.slice(2);
const readArg = (name, fallback) => {
  const index = args.indexOf(`--${name}`);
  return index >= 0 && args[index + 1] != null ? args[index + 1] : fallback;
};
const hours = Math.min(720, Math.max(1, Number(readArg("hours", "24")) || 24));
const dbPath = readArg("db", process.env.HOLO_DB_PATH ?? "/data/holo-backend.db");

const db = new Database(dbPath, { readonly: true, fileMustExist: true });
db.pragma("query_only = ON");
const { computeBusinessMetrics } = await import(pathToFileURL(new URL("../src/observability/businessEvents.js", import.meta.url).pathname).href);
const nowMs = Date.now();
const report = computeBusinessMetrics(db, { nowMs, sinceMs: nowMs - hours * 3600 * 1000 });
db.close();
process.stdout.write(`${JSON.stringify(report, null, 2)}\n`);
