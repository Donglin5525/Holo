// AI2 · D1 云端任务调度与额度一致性（2026-12-19 后端优化执行包 D1.2）
//
// D1-01 123 个任务：同设备 60 个先入队，启动扫描与上传同时唤醒
// D1-02 同一任务并发领取 20 次；租约过期被接管后旧执行者迟到
// D1-03 五个位置真实进程崩溃（子进程 SIGKILL）后重启：结果与台账一致，不重复扣额度
// D1-04 额度模式跨重启、跨日、跨月、超过重放宽限期
// D1-05 排队取消、运行中取消、刚到期、已完成未领取、重复 ACK、推送拒绝
// D1-06 后台限并发对前台请求延迟的影响（连接争用模型，非真实压测）
//
// 全部使用临时文件数据库（重启恢复不能用内存库证明）、合成数据与测试密钥；
// D1 迁移列由本文件手工加列模拟，迁移本体由 AI1 写入 migrations.js。
import assert from "node:assert/strict";
import { test } from "node:test";
import { randomBytes } from "node:crypto";
import { existsSync, mkdtempSync, readFileSync, rmSync } from "node:fs";
import { tmpdir } from "node:os";
import { join } from "node:path";
import { spawnSync } from "node:child_process";
import { fileURLToPath } from "node:url";

import { createDatabase } from "../src/db/database.js";
import { createCloudAnalysisTaskStore } from "../src/agent/cloudAnalysisTaskStore.js";
import { createCloudAnalysisExecutor } from "../src/agent/cloudAnalysisExecutor.js";
import { createQuotaActionLedgerStore } from "../src/usage/quotaActionLedgerStore.js";
import { completion, makeClock, makeLogRecorder, VALID_DIGEST, VALID_INSIGHT } from "./fixtures/cloudTaskTestKit.js";

const WORKER = fileURLToPath(new URL("./fixtures/cloudCrashWorker.mjs", import.meta.url));
const KEY = randomBytes(32).toString("base64");
const REPLAY_ROUTE = { provider: "qwen", model: "qwen3.7-flash", temperature: 0.3, maxTokens: 4096 };
const BASE_ROUTE = { provider: "deepseek", model: "deepseek-flash", temperature: 0.2, maxTokens: 4096 };
const LEASE_MS = 30_000;

/** 模拟 AI1 的 D1 迁移（编号由 AI1 分配）：只增列、只加索引；可空或带默认值，旧代码照常可读 */
const D1_MIGRATION_SQL = `
  ALTER TABLE agent_cloud_analysis_tasks ADD COLUMN quota_mode TEXT;
  ALTER TABLE agent_cloud_analysis_tasks ADD COLUMN claim_generation INTEGER NOT NULL DEFAULT 0;
  ALTER TABLE agent_cloud_analysis_tasks ADD COLUMN lease_until_ms INTEGER;
  ALTER TABLE agent_cloud_analysis_tasks ADD COLUMN attempt_count INTEGER NOT NULL DEFAULT 0;
  ALTER TABLE agent_cloud_analysis_tasks ADD COLUMN next_run_at_ms INTEGER;
  CREATE INDEX IF NOT EXISTS idx_cloud_analysis_runnable
    ON agent_cloud_analysis_tasks(status, next_run_at_ms, created_at_ms);
`;

const sleep = (ms) => new Promise((resolve) => setTimeout(resolve, ms));

async function withTempDir(run) {
  const dir = mkdtempSync(join(tmpdir(), "holo-d1-"));
  try {
    return await run(dir);
  } finally {
    rmSync(dir, { recursive: true, force: true }); // 本测试自己创建的临时目录
  }
}

function openDb(dir, name, { migrated = true } = {}) {
  const database = createDatabase({ dbPath: join(dir, `${name}.db`) });
  // 同一个库可能被打开多次（播种、子进程崩溃后重启）：迁移只补一次
  const columns = new Set(database.db.prepare("PRAGMA table_info(agent_cloud_analysis_tasks)").all().map((column) => column.name));
  if (migrated && !columns.has("quota_mode")) database.db.exec(D1_MIGRATION_SQL);
  return database;
}

/** 组装带真实额度台账的执行器：台账与任务表同在一个连接上，结果与额度可在同一事务里提交 */
function makeExecutor(database, { vendors, clock = makeClock(), extras = {} } = {}) {
  const log = makeLogRecorder();
  const events = [];
  const pushes = [];
  const store = createCloudAnalysisTaskStore(database.db, { encryptionKey: KEY });
  const ledger = createQuotaActionLedgerStore(database.db, { now: () => new Date(clock.now()) });
  const executor = createCloudAnalysisExecutor({
    taskStore: store,
    // 基础路由的供应商必须已注册（执行器创建时校验）；本文件的回放任务都走洞察路由
    providers: new Map([["deepseek", { complete: async () => { throw new Error("基础路由不应被调用"); } }], ...Object.entries(vendors)]),
    route: BASE_ROUTE,
    insightRoute: REPLAY_ROUTE,
    clock,
    log: log.push,
    quotaLedger: ledger,
    entitlementResolver: { resolve: (deviceId) => ({ usageSubjectId: `purchase:${deviceId}`, tier: "free" }) },
    pushNotifier: { notifyTaskCompleted: async (deviceId, payload) => pushes.push(payload) },
    businessEvents: { record: (event) => events.push(event) },
    injectedQuestionTimeResolver: { resolveQuestionTime: async () => null },
    ...extras,
  });
  const ledgerRows = (taskId) => database.db
    .prepare("SELECT status, quota_type, period_key, action_id, cost FROM quota_action_ledger WHERE action_id LIKE ? ORDER BY rowid")
    .all(`%${taskId}`);
  const taskRow = (taskId) => database.db.prepare("SELECT * FROM agent_cloud_analysis_tasks WHERE id = ?").get(taskId);
  return { executor, store, ledger, ledgerRows, taskRow, pushes, events, clock, log, database };
}

function seedReplay(store, deviceId) {
  const task = store.create({ deviceId, question: "本月", taskType: "period_replay" });
  store.attachSnapshot({ id: task.id, snapshot: JSON.stringify({ periodType: "weekly" }) });
  return task;
}

function seedDigest(store, deviceId, now = Date.now()) {
  const task = store.create({ deviceId, question: "replay_digest", taskType: "replay_digest", now });
  store.attachSnapshot({ id: task.id, now, snapshot: JSON.stringify({ tag: task.id, oldDigest: "合成旧摘要" }) });
  return task;
}

const goodVendor = (content = VALID_INSIGHT) => {
  const calls = [];
  return { calls, async complete(request) { calls.push(request); return completion(content); } };
};

/** 收到请求后挂起，直到测试显式放行：用来制造「执行者迟迟不结束」 */
function hangingVendor() {
  const calls = [];
  let release;
  const gate = new Promise((resolve) => { release = resolve; });
  return { calls, release, async complete(request) { calls.push(request); await gate; return completion(VALID_INSIGHT); } };
}

const until = async (condition) => {
  for (let i = 0; i < 500; i += 1) {
    if (condition()) return;
    await new Promise((resolve) => setImmediate(resolve));
  }
  throw new Error("等待条件超时");
};

/** 任务结果信封里的模型输出（结果本身是 JSON 字符串，内容在 output 字段） */
const outputOf = (store, taskId) => JSON.parse(store.getDecrypted(taskId, ["result"]).result).output;

// ============================================================================

test("D1-01 123 个任务：同设备 60 个先入队，启动扫描与上传同时唤醒 → 全部处理、峰值不超上限、无饿死、无重复", async () => withTempDir(async (dir) => {
  const database = openDb(dir, "backlog");
  let inFlight = 0;
  let peak = 0;
  const starts = [];
  const callsByTask = new Map();
  const vendor = {
    async complete(request) {
      const { tag } = JSON.parse(request.messages.at(-1).content);
      inFlight += 1;
      peak = Math.max(peak, inFlight);
      starts.push(tag);
      callsByTask.set(tag, (callsByTask.get(tag) ?? 0) + 1);
      await new Promise((resolve) => setImmediate(resolve));
      inFlight -= 1;
      return completion(VALID_DIGEST);
    },
  };
  const { executor, store } = makeExecutor(database, { vendors: { qwen: vendor } });

  const deviceA = Array.from({ length: 60 }, () => seedDigest(store, "device-A"));
  const others = ["device-B", "device-C", "device-D"].flatMap((device) => Array.from({ length: 21 }, () => seedDigest(store, device)));

  // 启动扫描只列前 50 条（全是 device-A）；同时一次「上传」唤起最后一个任务
  for (const id of store.listQueued(50)) executor.run(id);
  executor.run(others.at(-1).id);
  await executor.quiesce();

  // 第 51 条以后全部被处理：123 个任务全部完成
  assert.deepEqual(
    database.db.prepare("SELECT status, COUNT(*) AS n FROM agent_cloud_analysis_tasks GROUP BY status").all(),
    [{ status: "completed", n: 123 }],
  );
  // 峰值并发不超过配置（2）
  assert.equal(executor.stats().maxConcurrent, 2);
  assert.ok(peak <= 2, `峰值并发 ${peak}`);
  // 无重复：每个任务恰好调用模型一次
  assert.equal(callsByTask.size, 123);
  assert.ok([...callsByTask.values()].every((count) => count === 1));
  // 无饿死：其他设备不必等 device-A 的 60 个排完——第 2 个开跑的就是别的设备
  const aIds = new Set(deviceA.map((task) => task.id));
  assert.equal(aIds.has(starts[0]), true, "最老的任务先跑");
  assert.equal(aIds.has(starts[1]), false, "第二个名额给别的设备");
  // device-D 的第一个任务远在 device-A 排完之前就已开跑
  const dFirst = starts.findIndex((tag) => others.slice(42).some((task) => task.id === tag));
  assert.ok(dFirst > 0 && dFirst < 12, `device-D 首个任务在第 ${dFirst + 1} 个开跑`);
}));

test("D1-02 同一任务并发领取 20 次只有一个赢家；租约过期被接管后，旧执行者迟到改不了结果、额度与通知", async () => withTempDir(async (dir) => {
  const database = openDb(dir, "lease");
  const hanging = hangingVendor();
  const first = makeExecutor(database, { vendors: { qwen: hanging }, extras: { scheduling: { leaseMs: LEASE_MS } } });

  // (a) 并发领取：20 次条件更新只有一次成功
  const contested = seedReplay(first.store, "device-contested");
  let wins = 0;
  for (let i = 0; i < 20; i += 1) {
    if (first.store.claim(contested.id, { now: first.clock.now(), leaseMs: LEASE_MS })) wins += 1;
  }
  assert.equal(wins, 1);
  assert.equal(first.taskRow(contested.id).claim_generation, 1);
  assert.equal(first.taskRow(contested.id).attempt_count, 1);
  first.store.cancel(contested.id); // 这个任务只用于上面的领取竞争，后面的场景不再涉及

  // (b) 第一代执行者拿到请求后卡住（模拟进程失去响应）
  const task = seedReplay(first.store, "device-lease");
  const firstRun = first.executor.run(task.id);
  await until(() => hanging.calls.length === 1);
  assert.equal(first.taskRow(task.id).claim_generation, 1);
  assert.equal(first.taskRow(task.id).lease_until_ms, first.clock.now() + LEASE_MS);

  // 租约仍有效时启动恢复：不得重排
  first.store.requeueOrphanRunning(first.clock.now() + 1_000);
  assert.equal(first.taskRow(task.id).status, "running", "租约未到期的 running 不动");

  // (c) 另一个实例在租约过期后接管（代次 +1）
  const second = makeExecutor(database, {
    vendors: { qwen: goodVendor(VALID_INSIGHT.replace("平稳的一周", "第二代的结果")) },
    clock: makeClock(first.clock.now() + LEASE_MS + 1_000),
    extras: { scheduling: { leaseMs: LEASE_MS } },
  });
  second.executor.resume();
  await second.executor.quiesce();
  assert.equal(second.taskRow(task.id).status, "completed");
  assert.equal(second.taskRow(task.id).claim_generation, 2, "接管后领取代次递增");
  assert.equal(second.taskRow(task.id).attempt_count, 2);
  assert.equal(outputOf(second.store, task.id).includes("第二代的结果"), true);
  assert.equal(second.pushes.length, 1);

  // (d) 第一代迟到：请求这时才返回，但已失去资格，写不进任何东西
  hanging.release();
  await firstRun;
  await first.executor.quiesce();
  assert.equal(first.pushes.length, 0, "旧执行者不得发完成通知");
  assert.equal(outputOf(second.store, task.id).includes("第二代的结果"), true, "结果不被旧执行者改写");
  assert.deepEqual(second.ledgerRows(task.id).map((row) => row.status), ["committed"], "额度只扣一次");
  assert.equal(second.taskRow(task.id).attempt_count, 2, "旧执行者不得再触发重排");
}));

test("D1-03 五个位置真实进程崩溃后重启：结果与台账一致，不重复扣用户额度；已提交的任务不重跑模型", async () => {
  const scenarios = [
    { point: "after_upload", upstreamCalls: 1, pushes: 1 }, // 上传后崩溃：重启后首次执行
    { point: "reserve", upstreamCalls: 1, pushes: 1 }, // 预留后崩溃：重启后沿用同一笔预留
    { point: "upstream", upstreamCalls: 2, pushes: 1 }, // 模型返回后崩溃：那一次上游请求可能已计费（单列）
    { point: "write_commit", upstreamCalls: 2, pushes: 1 }, // 结果写入与额度提交之间：事务未提交，整体回滚
    { point: "commit_push", upstreamCalls: 1, pushes: 0 }, // 提交后、推送前：不重跑模型，靠轮询补取
  ];
  for (const scenario of scenarios) {
    await withTempDir(async (dir) => {
      const callsFile = join(dir, "upstream-calls.txt");
      const dbPath = join(dir, "crash.db");
      const seeding = openDb(dir, "crash");
      const seedStore = createCloudAnalysisTaskStore(seeding.db, { encryptionKey: KEY });
      const task = seedReplay(seedStore, "device-crash");
      seeding.close();

      if (scenario.point !== "after_upload") {
        const child = spawnSync(process.execPath, [WORKER, dbPath, task.id, scenario.point, callsFile], {
          env: { ...process.env, HOLO_TEST_KEY: KEY, HOLO_TEST_DEVICE: "device-crash" },
          encoding: "utf8",
        });
        assert.equal(child.signal, "SIGKILL", `${scenario.point}: 子进程应以 SIGKILL 结束（stderr: ${child.stderr.slice(0, 200)}）`);
      }

      // 重启：新进程在租约过期后恢复
      const database = openDb(dir, "crash");
      const parentVendor = goodVendor();
      const { executor, ledgerRows, taskRow, store, pushes } = makeExecutor(database, {
        vendors: { qwen: parentVendor },
        clock: makeClock(Date.now() + LEASE_MS + 60_000),
        extras: { scheduling: { leaseMs: LEASE_MS } },
      });
      if (scenario.point === "reserve") {
        assert.equal(ledgerRows(task.id)[0]?.status, "reserved");
        assert.ok(taskRow(task.id).quota_identity_ciphertext);
      }
      executor.resume();
      await executor.quiesce();

      const label = scenario.point;
      assert.equal(taskRow(task.id).status, "completed", label);
      assert.equal(outputOf(store, task.id), VALID_INSIGHT, label);
      const rows = ledgerRows(task.id);
      assert.deepEqual(rows.map((row) => row.status), ["committed"], `${label}: 额度恰好一笔，无残留预留`);
      assert.equal(rows[0].cost, 1);
      // 上游请求次数 = 崩溃前子进程发出的（记在文件里）+ 重启后恢复发出的
      const upstreamCalls = (existsSync(callsFile) ? readFileSync(callsFile, "utf8").split("\n").filter(Boolean).length : 0)
        + parentVendor.calls.length;
      assert.equal(upstreamCalls, scenario.upstreamCalls, `${label}: 上游请求次数`);
      assert.equal(pushes.length, scenario.pushes, `${label}: 完成推送次数`);
      database.close();
    });
  }
});

test("D1-04 额度模式：上传用 credits、进程默认 legacy → 重启恢复仍按 credits 扣；反向同理", async () => withTempDir(async (dir) => {
  const database = openDb(dir, "mode");
  const hanging = hangingVendor();
  const first = makeExecutor(database, { vendors: { qwen: hanging }, extras: { scheduling: { leaseMs: LEASE_MS } } });
  const task = seedReplay(first.store, "device-credits");
  const firstRun = first.executor.run(task.id, { quotaMode: "credits" }); // 上传路径按请求头解析出 credits
  await until(() => hanging.calls.length === 1);
  assert.equal(first.taskRow(task.id).quota_mode, "credits", "额度模式随任务持久化");

  // 重启的新进程默认是 legacy：恢复执行仍必须按 credits 扣
  const second = makeExecutor(database, {
    vendors: { qwen: goodVendor() },
    clock: makeClock(first.clock.now() + LEASE_MS + 1_000),
    extras: { scheduling: { leaseMs: LEASE_MS } },
  });
  hanging.release();
  await firstRun.catch(() => {});
  second.executor.resume();
  await second.executor.quiesce();
  assert.equal(second.taskRow(task.id).status, "completed");
  const rows = second.ledgerRows(task.id);
  assert.equal(rows.length, 1);
  assert.equal(rows[0].quota_type, "credits", "落在统一积分池");
  assert.equal(rows[0].action_id, `memoryInsight:cloud-period-replay-${task.id}`);
  assert.equal(rows[0].cost, 2);
  assert.equal(outputOf(second.store, task.id), VALID_INSIGHT);

  // 反向：进程默认 credits，任务上传时是 legacy
  const third = makeExecutor(database, { vendors: { qwen: goodVendor() }, extras: { defaultQuotaMode: "credits" } });
  const legacyTask = seedReplay(third.store, "device-legacy");
  assert.equal(await third.executor.run(legacyTask.id, { quotaMode: "legacy" }), "completed");
  const legacyRows = third.ledgerRows(legacyTask.id);
  assert.equal(legacyRows[0].quota_type, "memoryInsight", "落在回放次数池");
  assert.equal(legacyRows[0].action_id, `cloud-period-replay-${legacyTask.id}`);
  assert.equal(legacyRows[0].cost, 1);
}));

test("D1-04 历史行没有额度模式：先看台账证据；已有扣费记录的受控暂停，不猜后扣第二次", async () => withTempDir(async (dir) => {
  const database = openDb(dir, "history");
  const { executor, ledgerRows, store } = makeExecutor(database, { vendors: { qwen: goodVendor() } });
  const task = seedReplay(store, "device-history");

  // 两天前这个任务的动作已经提交过（超过 10 分钟重放宽限期）
  const stale = makeClock(Date.now() - 2 * 86_400_000);
  const oldLedger = createQuotaActionLedgerStore(database.db, { now: () => new Date(stale.now()) });
  oldLedger.commit(oldLedger.reserve({
    subjectId: "purchase:device-history", tier: "free", quotaType: "memoryInsight",
    actionId: `cloud-period-replay-${task.id}`, mode: "legacy",
  }));
  assert.equal(ledgerRows(task.id).length, 1);

  assert.equal(await executor.run(task.id), "failed");
  assert.ok(store.getDecrypted(task.id, ["failureReason"]).failureReason.includes("QUOTA_STATE_REVIEW"));
  assert.equal(ledgerRows(task.id).length, 1, "不得产生第二笔");
  assert.equal(ledgerRows(task.id)[0].status, "committed");

  // 对照：没有任何台账证据的历史行按当前规则取池（从未扣过费，安全）
  const fresh = seedReplay(store, "device-fresh");
  assert.equal(await executor.run(fresh.id), "completed");
  assert.deepEqual(ledgerRows(fresh.id).map((row) => row.status), ["committed"]);
}));

test("D1-04 跨月：预留在一月、提交在二月 → 仍落在原来那一笔上，不另起一笔", async () => withTempDir(async (dir) => {
  const database = openDb(dir, "cross-month");
  const clock = makeClock(Date.UTC(2026, 0, 31, 16, 0, 0)); // 北京时间 2 月 1 日 00:00 的前一小时
  const ledger = createQuotaActionLedgerStore(database.db, { now: () => new Date(clock.now()) });
  const input = { subjectId: "purchase:x", tier: "free", quotaType: "deepAnalysis", actionId: "cross-month", mode: "legacy" };

  const reservation = ledger.reserve(input);
  const januaryPeriod = reservation.periodKey;
  clock.advance(2 * 3600_000); // 跨过月初
  assert.equal(ledger.commitChecked(reservation).committed, true);
  const row = database.db.prepare("SELECT period_key, status FROM quota_action_ledger").get();
  assert.equal(row.period_key, januaryPeriod, "提交落在预留时的周期");
  assert.equal(row.status, "committed");

  // 预留在执行途中被当作过期清理：补结算按原身份落一笔，仍只有一笔
  clock.advance(86_400_000); // 次日：日额度重新可用
  const lost = ledger.reserve({ ...input, actionId: "lost-reservation" });
  database.db.prepare("DELETE FROM quota_action_ledger WHERE action_id = 'lost-reservation'").run();
  assert.equal(ledger.commitChecked(lost).committed, false, "丢了预留的提交不能被算成成功");
  assert.deepEqual(ledger.settleMissing({ ...input, actionId: "lost-reservation" }), { settled: true });
  assert.equal(database.db.prepare("SELECT COUNT(*) AS n FROM quota_action_ledger WHERE status = 'committed'").get().n, 2);
  // 同一天日额度已用完：补结算如实返回未结算，不悄悄换池
  assert.deepEqual(ledger.settleMissing({ ...input, actionId: "third-today" }), { settled: false, reason: "quota_exceeded" });

  // 预留续期：长任务的预留不该在途中被清掉
  clock.advance(86_400_000); // 又一天
  const kept = ledger.reserve({ ...input, actionId: "kept" });
  assert.equal(kept.allowed, true);
  assert.equal(ledger.touch(kept), true);
  database.close();
}));

test("D1-05 排队取消、运行中取消、刚到期、已完成未领取、重复 ACK、推送拒绝", async () => withTempDir(async (dir) => {
  const database = openDb(dir, "cancel");

  // 排队中取消：不再领取、零外发
  const idle = makeExecutor(database, { vendors: { qwen: goodVendor() } });
  const queued = seedReplay(idle.store, "device-q");
  idle.store.cancel(queued.id);
  assert.equal(await idle.executor.run(queued.id), "missing");

  // 运行中取消：不提交额度、不推送
  let harness;
  const cancelling = goodVendor();
  cancelling.complete = async () => {
    harness.store.cancel(harness.taskId);
    return completion(VALID_INSIGHT);
  };
  harness = makeExecutor(database, { vendors: { qwen: cancelling } });
  const running = seedReplay(harness.store, "device-r");
  harness.taskId = running.id;
  assert.equal(await harness.executor.run(running.id), "cancelled");
  assert.equal(harness.pushes.length, 0);
  assert.equal(harness.ledgerRows(running.id).length, 0, "取消后不残留预留");

  // 刚到期：不领取、不调模型
  const expiring = makeExecutor(database, { vendors: { qwen: goodVendor() } });
  const edge = expiring.store.create({ deviceId: "device-e", question: "本月", taskType: "period_replay", now: expiring.clock.now() - 1_000, ttlMs: 1_000 });
  expiring.store.attachSnapshot({ id: edge.id, snapshot: JSON.stringify({ periodType: "weekly" }) });
  assert.equal(await expiring.executor.run(edge.id), "expired");
  assert.equal(expiring.store.get(edge.id).status, "queued", "过期行交给过期清理，不进 running");
  assert.equal(expiring.store.listRunnable({ now: expiring.clock.now(), limit: 10 }).length, 0);

  // 已完成未领取：重启不重跑；结果可取；ACK 后不可读；重复 ACK 幂等
  const done = makeExecutor(database, { vendors: { qwen: goodVendor() } });
  const finished = seedReplay(done.store, "device-done");
  assert.equal(await done.executor.run(finished.id), "completed");
  const restarted = makeExecutor(database, { vendors: { qwen: goodVendor() }, clock: makeClock(done.clock.now() + 60_000) });
  restarted.executor.resume();
  await restarted.executor.quiesce();
  assert.equal(restarted.taskRow(finished.id).status, "completed");
  assert.equal(restarted.store.hasResult(finished.id), true);
  restarted.store.consumeResult(finished.id);
  restarted.store.consumeResult(finished.id);
  assert.equal(restarted.store.hasResult(finished.id), false);

  // 推送被拒绝：已提交的结果不受影响，重启后也不重跑模型
  const rejecting = goodVendor();
  const fragile = makeExecutor(database, {
    vendors: { qwen: rejecting },
    extras: { pushNotifier: { notifyTaskCompleted: async () => { throw new Error("APNS rejected"); } } },
  });
  const pushed = seedReplay(fragile.store, "device-p");
  assert.equal(await fragile.executor.run(pushed.id), "completed");
  assert.equal(fragile.store.hasResult(pushed.id), true);
  assert.deepEqual(fragile.ledgerRows(pushed.id).map((row) => row.status), ["committed"]);
  const afterRestart = makeExecutor(database, { vendors: { qwen: goodVendor() }, clock: makeClock(fragile.clock.now() + 60_000) });
  afterRestart.executor.resume();
  await afterRestart.executor.quiesce();
  assert.equal(rejecting.calls.length, 1, "推送失败不得触发模型重新生成");
}));

test("D1-06（连接争用模型）：后台突发期间，前台请求不再被成批后台请求堵在后面", async () => withTempDir(async (dir) => {
  // 共享「上游连接池」：同时最多 6 个在途请求，多出的按先来后到排队——真实网关的典型争用形态。
  // 这是机制模型，不是真实压测：只反映连接排队，不含 CPU 与内存争用。
  // 观察的量：后台突发开始后，第一个前台请求要等多久才拿到上游连接。
  const makePool = (size) => {
    let active = 0;
    const queue = [];
    return {
      active: () => active,
      acquire() {
        if (active < size) { active += 1; return Promise.resolve(); }
        return new Promise((resolve) => queue.push(resolve));
      },
      release() {
        const next = queue.shift();
        if (next) next(); else active -= 1;
      },
    };
  };
  const SERVICE_MS = 20;
  const BACKGROUND_MS = 150;
  const probeForeground = async (pool) => {
    const startedAt = performance.now();
    await pool.acquire();
    try {
      await sleep(SERVICE_MS);
    } finally {
      pool.release();
    }
    return performance.now() - startedAt;
  };
  /** 每轮：先放一批后台任务占住上游，再发一个前台请求，记它的等待时长 */
  const burstProbe = async (maxConcurrent, tasksPerBurst, rounds) => {
    const latencies = [];
    for (let round = 0; round < rounds; round += 1) {
      const database = openDb(dir, `load-${maxConcurrent}-${round}`, { migrated: false });
      const pool = makePool(6);
      const vendor = {
        async complete() {
          await pool.acquire();
          try {
            await sleep(BACKGROUND_MS);
            return completion(VALID_DIGEST);
          } finally {
            pool.release();
          }
        },
      };
      const { executor, store } = makeExecutor(database, { vendors: { qwen: vendor }, extras: { scheduling: { maxConcurrent } } });
      for (let i = 0; i < tasksPerBurst; i += 1) executor.run(seedDigest(store, `device-${round}-${i}`).id);
      // 等后台把它能占的连接都占住（限并发时最多占 maxConcurrent 个）
      if (tasksPerBurst > 0) await until(() => pool.active() >= Math.min(6, maxConcurrent, tasksPerBurst));
      latencies.push(await probeForeground(pool));
      await executor.quiesce();
      database.close();
    }
    return {
      max: Math.max(...latencies),
      min: Math.min(...latencies),
      all: latencies.map((value) => Math.round(value)),
    };
  };

  // 两种配置都让后台持续忙碌约 0.9 秒：不限并发 36 个任务 ÷ 6 连接 × 150ms；限并发 2 则同时只占 2 个连接
  const baseline = await burstProbe(2, 0, 5);
  const capped = await burstProbe(2, 36, 5);
  const uncapped = await burstProbe(64, 36, 5);
  console.log(`[D1-06] 后台突发期间第一个前台请求的等待（毫秒） 无后台=${baseline.all}；` +
    `限并发 2=${capped.all}；不限并发=${uncapped.all}`);
  assert.ok(uncapped.min > capped.max * 2, "不限并发时每一轮前台请求都明显被堵；限并发后不堵");
  assert.ok(capped.max <= baseline.max * 1.10 + 10, `限并发后前台等待不应比没有后台时更差（${capped.max.toFixed(1)} vs ${baseline.max.toFixed(1)}）`);
}));

test("C1 事件契约：执行器产生的业务事件全部通过记录器校验，序列与 AI1 约定一致", async () => {
  const { createBusinessEventRecorder, createBusinessEventStore } = await import("../src/observability/businessEvents.js");
  await withTempDir(async (dir) => {
    const scenarios = [
      {
        label: "成功",
        vendors: { qwen: goodVendor() },
        expected: ["running", "upstream_attempt", "validated", "completed"],
      },
      {
        label: "上游确定性拒绝",
        vendors: {
          qwen: {
            complete: async () => {
              throw Object.assign(new Error("Upstream returned 400"), {
                code: "MODEL_UNAVAILABLE", status: 503, failureClass: "deterministic", retryable: false, upstreamStatus: 400,
              });
            },
          },
        },
        expected: ["running", "upstream_attempt", "failed"],
      },
    ];
    for (const scenario of scenarios) {
      const database = openDb(dir, `events-${scenario.label}`);
      const recorder = createBusinessEventRecorder(createBusinessEventStore(database.db));
      const { executor, store } = makeExecutor(database, { vendors: scenario.vendors, extras: { businessEvents: recorder } });
      const task = seedReplay(store, `device-${scenario.label}`);
      await executor.run(task.id, { quotaMode: "legacy" });
      await executor.quiesce();
      recorder.flush();
      assert.equal(recorder.stats().invalid, 0, `${scenario.label}：不应有被判非法的事件`);
      const rows = database.db.prepare("SELECT name, reason, billing_status, attempt FROM business_events ORDER BY rowid").all();
      assert.deepEqual(rows.map((row) => row.name), scenario.expected, scenario.label);
      if (scenario.label === "成功") {
        assert.equal(rows.at(-1).billing_status, "committed", "完成事件带计费状态");
        assert.equal(rows.at(-1).attempt, 1, "尝试序号 = 真实上游请求数");
      } else {
        assert.equal(rows.at(-1).reason, "MODEL_UNAVAILABLE", "失败事件带受控错误码");
        assert.equal(rows.at(-1).billing_status, "released", "失败事件带「预留已释放」");
      }
      database.close();
    }
  });
});

/** 可手动触发的定时器：配合注入时钟，由测试决定「续租时刻」何时到来 */
function makeTimers() {
  const intervals = new Map();
  let seq = 0;
  return {
    intervals,
    set: () => { seq += 1; return seq; }, // 一次性唤醒定时器在本用例里不依赖（泵送由唤起的微任务驱动）
    clear: () => {},
    every: (fn, ms) => { seq += 1; intervals.set(seq, { fn, ms }); return seq; },
    stopEvery: (id) => intervals.delete(id),
    fire: () => { for (const { fn } of [...intervals.values()]) fn(); },
  };
}

test("D1-02 续租：在途任务按时续租；被接管后续租失败，旧执行者立即中止且不写任何东西", async () => withTempDir(async (dir) => {
  const database = openDb(dir, "renew");
  const hanging = hangingVendor();
  const clock = makeClock(Date.now());
  const timers = makeTimers();
  clock.timers = timers;
  const first = makeExecutor(database, { vendors: { qwen: hanging }, clock, extras: { scheduling: { leaseMs: LEASE_MS } } });
  const task = seedReplay(first.store, "device-renew");
  const firstRun = first.executor.run(task.id, { quotaMode: "legacy" });
  await until(() => hanging.calls.length === 1);
  assert.equal(first.taskRow(task.id).lease_until_ms, clock.now() + LEASE_MS, "领取即写租约");
  assert.equal(timers.intervals.size, 1, "在途任务注册了一个续租定时器");

  // 续租成功：租约被往后推
  clock.advance(10_000);
  timers.fire();
  assert.equal(first.taskRow(task.id).lease_until_ms, clock.now() + LEASE_MS);

  // 另一个实例在租约过期后接管并完成
  const second = makeExecutor(database, {
    vendors: { qwen: goodVendor(VALID_INSIGHT.replace("平稳的一周", "接管后的结果")) },
    clock: makeClock(clock.now() + LEASE_MS + 1_000),
    extras: { scheduling: { leaseMs: LEASE_MS } },
  });
  second.executor.resume();
  await second.executor.quiesce();
  assert.equal(second.taskRow(task.id).claim_generation, 2);
  assert.equal(second.pushes.length, 1);

  // 旧执行者的续租时刻到来：续不上 → 立即中止；不发通知、不改结果、不重排
  clock.advance(10_000);
  timers.fire();
  assert.equal(await firstRun, "aborted");
  await first.executor.quiesce();
  assert.equal(hanging.calls[0].clientSignal?.aborted, true, "中止信号传到了在途的上游请求");
  assert.equal(first.pushes.length, 0, "旧执行者不得发完成通知");
  assert.equal(outputOf(second.store, task.id).includes("接管后的结果"), true, "结果不被旧执行者改写");
  assert.equal(second.taskRow(task.id).attempt_count, 2, "旧执行者被中止不得把任务再排回队列");
  assert.deepEqual(second.ledgerRows(task.id).map((row) => row.status), ["committed"]);
  // 重排事件只应来自「租约过期被接管」这一次；旧执行者被中止不得再把任务排回去
  assert.deepEqual(second.events.filter((event) => event.name === "queued").map((event) => event.reason), ["lease_expired"]);
  database.close();
}));

test("旧库带在途任务升级：迁移前留下的在途与排队任务照常恢复执行，已完成的不重跑也不补扣", async () => withTempDir(async (dir) => {
  const database = openDb(dir, "upgrade");
  const { executor, store, ledgerRows, taskRow, events } = makeExecutor(database, { vendors: { qwen: goodVendor() } });

  // 迁移前旧程序留下的行：旧式领取只改状态，没有租约、代次、尝试次数，额度模式未知（全为默认值）
  const legacyRunning = seedReplay(store, "device-up-running");
  assert.equal(store.transition(legacyRunning.id, "running"), true);
  const legacyQueued = seedReplay(store, "device-up-queued");
  const legacyDone = seedReplay(store, "device-up-done");
  store.transition(legacyDone.id, "running");
  store.complete({ id: legacyDone.id, result: JSON.stringify({ kind: "period_replay", output: "旧结果", engine: "cloud-m2a-replay" }) });
  for (const id of [legacyRunning.id, legacyQueued.id, legacyDone.id]) {
    const row = taskRow(id);
    assert.deepEqual(
      [row.claim_generation, row.attempt_count, row.lease_until_ms, row.quota_mode],
      [0, 0, null, null],
      "旧库里的行在新列上全是默认值",
    );
  }

  executor.resume();
  await executor.quiesce();

  assert.deepEqual([legacyRunning, legacyQueued, legacyDone].map((t) => taskRow(t.id).status), ["completed", "completed", "completed"]);
  assert.equal(outputOf(store, legacyDone.id), "旧结果", "已完成的旧结果不被重写");
  assert.equal(taskRow(legacyDone.id).attempt_count, 0, "已完成的不重新领取");
  assert.equal(taskRow(legacyRunning.id).attempt_count, 1);
  for (const task of [legacyRunning, legacyQueued]) {
    assert.deepEqual(ledgerRows(task.id).map((row) => [row.status, row.quota_type]), [["committed", "memoryInsight"]]);
  }
  assert.equal(ledgerRows(legacyDone.id).length, 0, "旧程序完成但未扣费的任务，升级后不会被补扣");
  assert.equal(events.filter((event) => event.name === "queued").length, 1, "只有那条在途的旧任务被重排");
  database.close();
}));

test("上传快照时固定积分模式，领取前重启不回落默认池", async () => withTempDir(async (dir) => {
  const database = openDb(dir, "waiting");
  const { store } = makeExecutor(database, { vendors: { qwen: goodVendor() } });
  for (const mode of ["credits", "legacy"]) {
    const { id } = store.create({ deviceId: mode, taskType: "period_replay", question: "回放" });
    store.attachSnapshot({ id, snapshot: '{"periodType":"weekly"}', quotaMode: mode });
    const opposite = mode === "credits" ? "legacy" : "credits";
    assert.equal(store.get(id).quota_mode, mode);
    assert.equal(store.setQuotaMode(id, opposite), false);
    const recovered = makeExecutor(database, { vendors: { qwen: goodVendor() }, extras: { defaultQuotaMode: opposite } });
    recovered.executor.resume();
    await recovered.executor.quiesce();
    assert.deepEqual(recovered.ledgerRows(id).map(r => r.quota_type), [mode === "credits" ? "credits" : "memoryInsight"]);
  }
}));

test("预留跨月被清理，补结算保留原周期和费用，终态销毁身份", async () => withTempDir(async (dir) => {
  const database = openDb(dir, "lost-period");
  const clock = makeClock(Date.parse("2026-12-31T23:59:00+08:00"));
  const vendor = hangingVendor();
  const { executor, store, ledger, ledgerRows } = makeExecutor(database, { vendors: { qwen: vendor }, clock });
  const { id } = store.create({ deviceId: "old-period", taskType: "period_replay", question: "回放", now: clock.now() });
  store.attachSnapshot({ id, snapshot: '{"periodType":"weekly"}', quotaMode: "credits" });
  const run = executor.run(id);
  await until(() => vendor.calls.length === 1);
  assert.equal(store.quotaIdentity(store.get(id)).periodKey, "month:2026-12");
  clock.advance(19 * 60_000);
  ledger.reserve({ subjectId: "other", quotaType: "chat", actionId: "other", mode: "credits" });
  assert.equal(ledgerRows(id).length, 0);
  vendor.release();
  assert.equal(await run, "completed");
  assert.deepEqual(ledgerRows(id).map(r => [r.period_key, r.cost]), [["month:2026-12", 2]]);
  assert.equal(store.get(id).quota_identity_ciphertext, null);
}));

test("结算异常或额度不足，回滚结果、释放预留、不发成功推送", async () => withTempDir(async (dir) => {
  for (const fault of ["exception", "denied"]) {
    const db = openDb(dir, fault);
    const { ledger, store, executor, pushes, ledgerRows } = makeExecutor(db, { vendors: { qwen: goodVendor() } });
    ledger.commitChecked = () => {
      if (fault === "exception") throw new Error("模拟提交失败");
      return { committed: false };
    };
    ledger.settleMissing = () => ({ settled: false });
    const { id } = seedReplay(store, fault);
    assert.equal(await executor.run(id), "failed");
    assert.equal(store.hasResult(id), false);
    assert.deepEqual(ledgerRows(id), []);
    assert.equal(pushes.length, 0);
  }
}));

test("过期任务原子终结，旧版无快照行只恢复一次，不再重复空转", async () => withTempDir(async (dir) => {
  const db = openDb(dir, "no-spin");
  const { store, clock, executor, events } = makeExecutor(db, { vendors: { qwen: goodVendor() } });
  const { id } = seedReplay(store, "expires");
  store.claim(id, { now: clock.now(), leaseMs: 1 });
  assert.equal(store.abandon(id, { generation: 0, now: clock.now() }), false);
  db.db.prepare("UPDATE agent_cloud_analysis_tasks SET snapshot_ciphertext = NULL WHERE id = ?").run(id);
  clock.advance(2);
  executor.resume();
  executor.resume();
  await executor.quiesce();
  assert.equal(store.get(id).status, "expired");
  assert.equal(store.get(id).lease_until_ms, null);
  assert.equal(store.nextWakeTime({ now: clock.now() }), null);
  assert.equal(events.filter(e => e.name === "expired").length, 1);
}));

test("执行中或租约恢复前换号，不扣新账号、不保留旧预留、不推送", async () => withTempDir(async (dir) => {
  for (const restart of [false, true]) {
    const database = openDb(dir, "switch-" + restart);
    let owner = "purchase:old";
    const extras = { scheduling: { leaseMs: LEASE_MS },
      entitlementResolver: { resolve: () => ({ usageSubjectId: owner, tier: "plus" }) } };
    const vendor = hangingVendor();
    const first = makeExecutor(database, { vendors: { qwen: vendor }, extras });
    const { id } = seedReplay(first.store, "switch");
    const run = first.executor.run(id, { quotaMode: "credits" });
    await until(() => vendor.calls.length === 1);
    owner = "purchase:new";
    if (restart) {
      const next = goodVendor();
      const second = makeExecutor(database, { vendors: { qwen: next }, extras,
        clock: makeClock(first.clock.now() + LEASE_MS + 1) });
      second.executor.resume();
      await second.executor.quiesce();
      assert.equal(next.calls.length, 0);
      assert.equal(second.pushes.length, 0);
    }
    vendor.release();
    await run;
    assert.equal(first.store.get(id).status, "failed");
    assert.deepEqual(first.ledgerRows(id), []);
    assert.equal(first.pushes.length, 0);
  }
}));

test("并发名额占满时，直接提交的任务也立即持久化模式", async () => withTempDir(async (dir) => {
  const database = openDb(dir, "blocked");
  const vendor = hangingVendor();
  const { executor, store } = makeExecutor(database, { vendors: { qwen: vendor }, extras: { scheduling: { maxConcurrent: 1 } } });
  const first = executor.run(seedReplay(store, "first").id);
  await until(() => vendor.calls.length === 1);
  const { id } = seedReplay(store, "second");
  const second = executor.run(id, { quotaMode: "credits" });
  assert.equal(store.get(id).status, "queued");
  assert.equal(store.get(id).quota_mode, "credits");
  vendor.release();
  assert.deepEqual(await Promise.all([first, second]), ["completed", "completed"]);
}));

test("执行中跨过 TTL 立即销毁输入和租约，恢复不再唤醒", async () => withTempDir(async (dir) => {
  const database = openDb(dir, "ttl-running");
  const vendor = hangingVendor();
  const { executor, clock, store, events, pushes, ledgerRows } = makeExecutor(database, { vendors: { qwen: vendor } });
  // 2026-12-22：回放对到期前不够一次最短调用的任务零外发；TTL 给到能发出请求，执行中再拨过到期线
  const { id } = store.create({ deviceId: "ttl", question: "回放", taskType: "period_replay", now: clock.now(), ttlMs: 30_000 });
  store.attachSnapshot({ id, snapshot: '{"periodType":"weekly"}', quotaMode: "credits" });
  const run = executor.run(id);
  await until(() => vendor.calls.length === 1);
  clock.advance(30_001);
  vendor.release();
  assert.equal(await run, "expired");
  executor.resume();
  await executor.quiesce();
  const row = store.get(id);
  assert.equal(row.status, "expired");
  for (const field of ["lease_until_ms", "snapshot_ciphertext", "question_ciphertext", "quota_identity_ciphertext"]) {
    assert.equal(row[field], null);
  }
  assert.equal(store.nextWakeTime({ now: clock.now() }), null);
  assert.equal(events.filter(e => e.name === "expired").length, 1);
  assert.deepEqual(ledgerRows(id), []);
  assert.deepEqual(pushes, []);
}));

for (const count of [65, 200]) {
  test(`P2 长队恢复：${count} 条同设备任务不挡住其他设备，新上传不插队`, async () => withTempDir(async (dir) => {
    const db = openDb(dir, "fair");
    const vendor = hangingVendor();
    const { executor, store } = makeExecutor(db, { vendors: { qwen: vendor } });
    const first = seedReplay(store, "A");
    for (let i = 1; i < count; i++) seedReplay(store, "A");
    const b = seedReplay(store, "B");
    const c = seedReplay(store, "C");
    executor.resume();
    if (count === 200) executor.run(seedReplay(store, "new").id);
    try {
      await new Promise((resolve) => setImmediate(resolve));
      assert.equal(store.get(first.id).status, "running");
      assert.equal(store.get(b.id).status, "running");
      assert.equal(store.get(c.id).status, "queued");
      assert.equal(executor.stats().running, 2);
    } finally {
      vendor.release();
      await executor.shutdown({ timeoutMs: 1000 });
      db.db.close();
    }
  }));
}

test("P2 持续上传不饿死已恢复的旧任务，同一设备维持先入先出", async () => withTempDir(async (dir) => {
  const db = openDb(dir, "continuous");
  const starts = [];
  const clock = makeClock();
  const vendor = {
    async complete(request) {
      starts.push(JSON.parse(request.messages.at(-1).content).tag);
      if (starts.length <= 12) {
        clock.advance(100);
        executor.run(seedDigest(store, "fresh-" + starts.length, clock.now()).id);
      }
      return completion(VALID_DIGEST);
    },
  };
  const { executor, store } = makeExecutor(db, { vendors: { qwen: vendor }, clock, extras: { scheduling: { maxConcurrent: 1 } } });
  const first = seedDigest(store, "A", clock.now());
  const second = seedDigest(store, "A", clock.now());
  const other = seedDigest(store, "B", clock.now());
  clock.advance(100);
  executor.resume();
  await executor.quiesce();
  assert.deepEqual(starts.slice(0, 3), [first.id, other.id, second.id]);
  assert.equal(new Set(starts).size, 15);
  assert.equal(starts.length, 15);
  db.db.close();
}));
