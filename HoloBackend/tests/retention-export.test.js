import assert from "node:assert/strict";
import { test } from "node:test";
import { mkdtempSync, readFileSync } from "node:fs";
import { tmpdir } from "node:os";
import { join } from "node:path";
import { createDatabase } from "../src/db/database.js";
import { createProductEventStore } from "../src/product/productEventStore.js";
import { createCrashReportStore } from "../src/product/crashReportStore.js";
import { createWebAnalyticsStore } from "../src/web/webAnalytics.js";
import { exportRetention } from "../scripts/export-retention.js";

test("同批启动、闪退、估算来源可关联，跨批去标识，排除调试、指定设备及正文", () => {
  const db = createDatabase({ dbPath: ":memory:" }).db;
  const store = createProductEventStore(db);
  const web = createWebAnalyticsStore(db);
  const user = "private-device";
  const ip = "192.0.2.11";
  web.recordHit({ kind: "download", path: "/", ip, userAgent: "iPhone", campaign: "trial1", trafficSource: "blog" });
  web.attributeDevice(user, ip);
  const sample = { id: "private-event", name: "app_launch", buildChannel: "release",
    timestampMs: Date.parse("2026-12-12T16:01:02.000Z"), sessionId: "private-session",
    params: { launchId: "private-launch", stage: "attempt", text: "private-text" } };
  store.insertBatch(user, [sample, { ...sample, id: "debug-event", buildChannel: "debug" }]);
  store.insertBatch("reviewer", [{ ...sample, id: "review-event" }]);
  createCrashReportStore(db).insertBatch(user, [{ ...sample, id: "private-crash", kind: "crash",
    deviceModel: "iPhone16,2", summary: JSON.stringify({ appFrames: "private-frame", appBuild: "68", reportingLaunchId: "private-launch" }),
    payload: "private-payload" }]);
  const root = mkdtempSync(join(tmpdir(), "holo-retention-"));
  const out = join(root, "one");
  assert.deepEqual(exportRetention(db, out, ["reviewer"], [user]), {
    "retention_events.csv": 1, "crash_reports.csv": 1, "web_channels.csv": 1,
  });
  const read = (dir, file) => readFileSync(join(dir, file + ".csv"), "utf8").split("\r\n")[1];
  const events = read(out, "retention_events");
  const reports = read(out, "crash_reports");
  assert.equal(events.split(",")[0], reports.split(",")[0]);
  assert.match(events, /2026-12-13T00:01:02/);
  assert.match(events, /""stage"":""attempt""/);
  assert.match(events, /"web_estimated","iphone","blog","trial1","1"$/);
  assert.match(reports, /"iPhone16,2"/);
  const launch = events.match(/""launchId"":""([0-9a-f]{20})""/)[1];
  assert.ok(reports.includes(launch));
  assert.match(read(out, "web_channels"), /"0"$/);
  assert.doesNotMatch(events + reports + read(out, "web_channels"), /private-|192\.0\.2\.11/);
  const other = join(root, "two");
  exportRetention(db, other, ["reviewer"]);
  assert.notEqual(events.split(",")[0], read(other, "retention_events").split(",")[0]);
  db.close();
});
