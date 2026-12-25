// 只读导出正式渠道事件。每次导出使用独立随机密钥，同一批的事件和诊断可关联。
import { createHmac, randomBytes } from "node:crypto";
import { mkdirSync, writeFileSync } from "node:fs";
import { join, resolve } from "node:path";
import { pathToFileURL } from "node:url";
import Database from "better-sqlite3";
import { knownWebBot, webPlatform } from "../src/web/webAnalytics.js";

const bj = ms => new Date(ms + 8 * 3600000).toISOString().slice(0, 23);
const cell = value => {
  const text = String(value ?? "");
  // 外部活动短码等也不能在表格里作为公式执行。
  const safe = /^[\s]*[=+@-]/.test(text) ? "'" + text : text;
  return '"' + safe.replaceAll('"', '""') + '"';
};

export function exportRetention(db, directory, exclusions = [], existingDevices = []) {
  // 无埋点版本升级的存量设备保留活跃数据，只标记不计新增。
  const existing = new Set(existingDevices);
  const key = randomBytes(32);
  const alias = id => id ? createHmac("sha256", key).update(id).digest("hex").slice(0, 20) : "";
  const blocked = new Set([...exclusions, ...db.prepare("SELECT device_id FROM subscription_acceptance_overrides").pluck().all()]);
  const external = id => id && !id.startsWith("e2e-") && !blocked.has(id);
  const counts = {};
  function csv(file, columns, rows) {
    const lines = [columns.join(",")];
    for (const values of rows) lines.push(values.map(cell).join(","));
    writeFileSync(join(directory, file), lines.join("\r\n") + "\r\n", { flag: "wx", mode: 0o600 });
    counts[file] = lines.length - 1;
  }
  // 输出目录必须是新目录，防止不同随机密钥的两份文件被拼成一批。
  mkdirSync(directory, { mode: 0o700 });
  const fields = new Set(("launchId seq stage kind build previousVersion previousBuild model osVersion " +
    "journey version entry selection door prefill reason attempt operation step result source target action reminder dueMinute " +
    "event trigger status state duration type scope enabled dropped queue module reviewOperation").split(" "));
  const identifiers = new Set(["launchId", "reportingLaunchId", "journey", "selection", "operation", "reviewOperation", "reminder"]);
  function pick(json, keys) {
    return JSON.stringify(Object.fromEntries(Object.entries(JSON.parse(json || "{}")).filter(([k]) => keys.has(k))
      .map(([k, v]) => [k, identifiers.has(k) ? alias(String(v ?? "")) : v])));
  }
  const columns = db.pragma("table_info(web_hits)").map(row => row.name);
  const campaign = columns.includes("campaign") ? "w.campaign, w.traffic_source" : "NULL AS campaign, NULL AS traffic_source";
  const first = new Map();
  const events = db.prepare(`
    SELECT e.*, a.install_source, w.user_agent, ${campaign}
    FROM product_events e LEFT JOIN install_attribution a ON e.device_id = a.device_id
    LEFT JOIN web_hits w ON w.id = a.matched_hit_id
    WHERE e.build_channel = 'release'
    ORDER BY e.timestamp_ms, CAST(json_extract(e.params,'$.seq') AS INTEGER), e.id
  `);
  function* productRows() {
    for (const row of events.iterate()) {
      if (!external(row.device_id)) continue;
      const time = bj(row.timestamp_ms);
      if (!first.has(row.device_id)) first.set(row.device_id, time.slice(0, 10));
      yield [alias(row.device_id), first.get(row.device_id), row.app_version, time.slice(0, 10),
        time, bj(row.received_at_ms), row.name, 1, pick(row.params, fields), alias(row.id), alias(row.session_id),
        row.build_channel, row.install_source === "web" ? "web_estimated" : "unknown",
        row.user_agent ? webPlatform(row.user_agent) : "unknown", row.traffic_source, row.campaign, Number(existing.has(row.device_id))];
    }
  }
  csv("retention_events.csv", ["device","first_seen","version","day","time_bj","received_bj","event","count","params_json",
    "event_id","session_id","build_channel","source_estimate","click_platform","traffic_source","campaign","known_existing"], productRows());
  function* reports() {
    const keys = new Set(["appBuild","signal","exceptionType","reportingLaunchId","timeBasis"]);
    for (const row of db.prepare("SELECT * FROM crash_reports WHERE build_channel = 'release' ORDER BY timestamp_ms").iterate()) {
      if (!external(row.device_id)) continue;
      const summary = JSON.parse(row.summary || "{}");
      yield [alias(row.device_id), alias(row.id), row.app_version, row.build_channel, row.device_model, row.os_version,
        row.kind, bj(row.timestamp_ms), bj(row.received_at_ms), pick(row.summary, keys), alias(summary.appFrames || summary.topFrame)];
    }
  }
  csv("crash_reports.csv", ["device","report_id","app_version","build_channel","device_model","os_version","kind",
    "time_bj","received_bj","summary","stack_group"], reports());
  function* hits() {
    for (const row of db.prepare(`SELECT w.kind, w.ip, w.user_agent, w.created_at, ${campaign} FROM web_hits w ORDER BY w.id`).iterate()) {
      yield [row.kind, bj(Date.parse(row.created_at.replace(" ", "T") + "Z")), webPlatform(row.user_agent), row.traffic_source, row.campaign, Number(knownWebBot(row.ip, row.user_agent))];
    }
  }
  csv("web_channels.csv", ["kind","time_bj","platform","traffic_source","campaign","known_bot"], hits());
  return counts;
}

if (process.argv[1] && import.meta.url === pathToFileURL(resolve(process.argv[1])).href) {
  const [, , file, directory] = process.argv;
  if (!file || !directory) throw new Error("请指定数据库文件和新的输出目录");
  const db = new Database(file, { readonly: true, fileMustExist: true });
  try {
    const ids = value => (value ?? "").split(",").map(id => id.trim()).filter(Boolean);
    console.log(db.transaction(() => exportRetention(db, directory,
      ids(process.env.HOLO_ANALYTICS_EXCLUDE_IDS), ids(process.env.HOLO_ANALYTICS_EXISTING_IDS)))());
  } finally { db.close(); }
}
