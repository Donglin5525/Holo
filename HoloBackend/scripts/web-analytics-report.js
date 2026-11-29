// 官网流量与下载归因报表（2026-11-30）。
// 用法：node scripts/web-analytics-report.js [数据库路径]
//   默认读 /data/holo-backend.db（ECS 生产路径），本机可传副本路径。
// 只读打开，不写库。
import Database from "better-sqlite3";
import { createWebAnalyticsStore } from "../src/web/webAnalytics.js";

const dbPath = process.argv[2] ?? "/data/holo-backend.db";
const db = new Database(dbPath, { readonly: true });
const store = createWebAnalyticsStore(db);
const s = store.summary();

console.log(`== 官网流量（${dbPath}）`);
console.log("-- 每日页面访问（已滤爬虫 UA）");
for (const { day, views } of s.dailyViews.slice(-30)) console.log(`  ${day}  ${views}`);
console.log("-- 每日下载按钮点击");
for (const { day, clicks } of s.downloads.slice(-30)) console.log(`  ${day}  ${clicks}`);
console.log("-- 来源 Top10");
for (const { referrer, hits } of s.referrers) console.log(`  ${hits.toString().padStart(6)}  ${referrer}`);
console.log("== 装机归因");
for (const { install_source, devices } of s.installs) {
  console.log(`  ${install_source === "web" ? "官网来源" : install_source}: ${devices}`);
}
console.log("-- 官网来源装机（按日，近 30 条）");
for (const { day, devices } of s.webInstalls) console.log(`  ${day}  ${devices}`);
db.close();
