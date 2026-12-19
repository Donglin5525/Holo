/**
 * 云端任务调度器（D1，2026-12-19 后端优化执行包）
 *
 * 把「谁来执行、同时执行几个、崩了怎么接」从各调用方收拢到一个地方：
 * - 有界并发：最多同时跑 maxConcurrent 个云任务，每台设备最多 maxPerDevice 个
 *   （初值 2 / 1，均为待线上校准的配置值）；前台流式对话不进这个队列。
 * - 设备公平：候选按「有效等待年龄」排序——某台设备刚被服务过，它后续任务的等待年龄
 *   从这次服务时刻起算。前 50 条被同一台设备占满时，别的设备仍能拿到名额。
 * - 原子领取：唯一的领取点是 store.claim（queued → running 的条件更新）。上传触发、
 *   启动扫描、重试到期同时唤起同一任务时只有一个赢家。
 * - 租约：领取即写租约，执行期间定时续租；进程崩溃后租约到期，任务才会被重新排队。
 *   租约仍有效的 running 一律不动——禁止无条件重置所有 running。
 * - 持续领取：每次任务结束、每次唤起都会再泵一轮队列，覆盖启动扫描没列到的第 51 条以后。
 *   空闲时按最近的到期时间定时唤醒，不做毫秒空轮询。
 * - 关停：停止领取 → 等在途任务结束 → 超时则中止并交还队列（下次启动立即可领）。
 *
 * 调度器不做业务：每个任务怎么跑由 execute 决定。事件经 emit 抛给调用方（C1 接入点），
 * 字段只有受控枚举与计数，不含用户内容。
 */
import { describeError } from "../errors.js";

const DEFAULT_LEASE_MS = 120_000;
const DEFAULT_MAX_ATTEMPTS = 3;

function positiveInt(value, fallback) {
  return Number.isSafeInteger(value) && value > 0 ? value : fallback;
}

export function createCloudTaskScheduler({
  store,
  execute,
  clock = { now: () => Date.now() },
  limits = {},
  emit = () => {},
  log = () => {},
  // 定时器可与时钟一起注入：未注入时用真实定时器。定时器不阻止进程退出——关停时靠
  // drain 收尾，而不是被这些定时器拖住。
  timers = {
    set: (fn, ms) => {
      const timer = setTimeout(fn, ms);
      timer.unref?.();
      return timer;
    },
    clear: (handle) => clearTimeout(handle),
    every: (fn, ms) => {
      const timer = setInterval(fn, ms);
      timer.unref?.();
      return timer;
    },
    stopEvery: (handle) => clearInterval(handle),
  },
} = {}) {
  const maxConcurrent = positiveInt(limits.maxConcurrent, 2);
  const maxPerDevice = positiveInt(limits.maxPerDevice, 1);
  const leaseMs = positiveInt(limits.leaseMs, DEFAULT_LEASE_MS);
  const maxAttempts = positiveInt(limits.maxAttempts, DEFAULT_MAX_ATTEMPTS);
  const retryDelayMs = Number.isSafeInteger(limits.retryDelayMs) && limits.retryDelayMs >= 0 ? limits.retryDelayMs : 0;
  // 未迁移（没有租约列）时退回兼容模式：只有原子领取，没有续租与代次
  const leaseEnabled = typeof store.hasScheduling === "function" && store.hasScheduling();

  const running = new Map(); // taskId → { device, generation, controller, leaseTimer, promise }
  const waiting = new Map(); // taskId → { quotaMode, seq, resolve, promise }
  const deviceLastServed = new Map();
  let submitSeq = 0;
  let stopping = false; // 关停中：不再领取新任务
  let stopped = false;
  let wakeTimer = null;

  /** 唤起调度：同一拍内的多次唤起合并成一次泵送 */
  function wake() {
    queueMicrotask(() => pump());
  }

  /** 泵一轮：有空位就领取并启动，直到没有可领取的任务或满员 */
  function pump() {
    if (stopping) return;
    try {
      for (;;) {
        if (running.size >= maxConcurrent) break;
        const claimed = claimOne();
        if (!claimed) break;
        launch(claimed);
      }
      armWakeTimer();
    } catch (error) {
      // 存储不可用（典型：进程关停时数据库先一步关闭）：停止调度并留事件与日志，
      // 不让后台泵送变成未捕获异常。正常关停应先 drain 再关库（见 D2）。
      stopping = true;
      log(`调度停止 ${describeError(error)}`);
    }
  }

  /** 候选排序依据：有效等待年龄 = 距「创建时间」与「该设备上次被服务时间」中较晚者 */
  function effectiveStart(row) {
    return Math.max(row.created_at_ms ?? 0, deviceLastServed.get(row.device_id) ?? 0);
  }

  function deviceLoad(deviceId) {
    let count = 0;
    for (const entry of running.values()) {
      if (entry.device === deviceId) count += 1;
    }
    return count;
  }

  /**
   * 领取下一个任务：先处理被显式唤起的（上传触发，用户在等），再处理队列里其余的
   * （启动恢复、第 51 条以后）。领取是条件更新，失败说明被别处领走或已不可领，换下一个。
   */
  function claimOne() {
    const now = clock.now();
    for (const [taskId, waiter] of [...waiting.entries()].sort((a, b) => a[1].seq - b[1].seq)) {
      const row = store.get(taskId);
      if (!row) {
        settleWaiting(taskId, "missing");
        continue;
      }
      if (row.status !== "queued") {
        settleWaiting(taskId, row.status);
        continue;
      }
      if (row.expires_at_ms <= now) {
        settleWaiting(taskId, "expired"); // 刚到期：不领取、不调模型，行交给过期清理
        continue;
      }
      if (deviceLoad(row.device_id) >= maxPerDevice) continue; // 该设备名额已满，先让别的任务
      if (!store.claim(taskId, { now, leaseMs })) {
        settleWaiting(taskId, store.get(taskId)?.status ?? "missing");
        continue;
      }
      return { taskId, row: store.get(taskId), waiter };
    }

    const candidates = store.listRunnable({ now, limit: 64 }).filter((row) => !waiting.has(row.id) && deviceLoad(row.device_id) < maxPerDevice);
    candidates.sort((a, b) => effectiveStart(a) - effectiveStart(b) || (a.created_at_ms ?? 0) - (b.created_at_ms ?? 0));
    for (const candidate of candidates) {
      if (store.claim(candidate.id, { now, leaseMs })) {
        return { taskId: candidate.id, row: store.get(candidate.id), waiter: null };
      }
    }
    return null;
  }

  function settleWaiting(taskId, status) {
    const waiter = waiting.get(taskId);
    if (!waiter) return;
    waiting.delete(taskId);
    waiter.resolve(status);
  }

  function launch({ taskId, row, waiter }) {
    const controller = new AbortController();
    const entry = { device: row.device_id, generation: row.claim_generation ?? null, controller, leaseTimer: null, promise: null };
    running.set(taskId, entry);
    deviceLastServed.set(row.device_id, clock.now());
    if (waiter) waiting.delete(taskId);
    // 业务事件（C1 契约）：领取成功即 running
    emit({ kind: "cloud_task", name: "running", taskId, deviceId: row.device_id, taskType: row.task_type ?? null, attempt: row.attempt_count ?? 1 });

    const finish = (status) => {
      if (entry.leaseTimer) timers.stopEvery(entry.leaseTimer);
      running.delete(taskId);
      // 被中止（关停超时）且仍持有当前代次：交还队列，下次启动立即可领
      if (status === "aborted" && store.releaseToQueue(taskId, { generation: entry.generation, now: clock.now(), delayMs: 0 })) {
        emit({ kind: "cloud_task", name: "queued", taskId, taskType: row.task_type ?? null, reason: "shutdown_aborted" });
      }
      settleWaiting(taskId, status);
      if (waiter) waiter.resolve(status);
      wake(); // 任务结束即再泵一轮：覆盖启动扫描没列到的后续任务
    };

    // 续租：仍持有当前代次且租约未过期才续得上；续不上说明这次执行已作废，立即中止
    if (leaseEnabled) {
      entry.leaseTimer = timers.every(() => {
        if (!store.renewLease(taskId, { generation: entry.generation, now: clock.now(), leaseMs })) {
          log(`租约已失效，中止本次执行 taskId=${taskId}`);
          controller.abort();
        }
      }, Math.max(Math.floor(leaseMs / 3), 1000));
    }

    const options = { taskId, row, generation: entry.generation, signal: controller.signal };
    entry.promise = Promise.resolve()
      .then(() => execute(options))
      .then(finish, (error) => {
        log(`任务执行异常 taskId=${taskId} ${error?.name ?? "Error"}`);
        finish("failed");
      });
  }

  /** 空闲时按最近的到期时间（重试到期 / 租约到期）定时唤醒 */
  function armWakeTimer() {
    if (wakeTimer) {
      timers.clear(wakeTimer);
      wakeTimer = null;
    }
    if (stopping || running.size >= maxConcurrent || typeof store.nextWakeTime !== "function") return;
    const at = store.nextWakeTime({ now: clock.now() });
    if (!Number.isFinite(at)) return;
    wakeTimer = timers.set(() => {
      wakeTimer = null;
      if (!stopping) {
        recover();
        wake();
      }
    }, Math.max(at - clock.now(), 5));
  }

  /**
   * 重启恢复：只重排租约已过期且快照还在的任务；尝试次数用尽的落终态。
   * 租约仍有效的 running 不动，等到期后由定时唤醒再处理。
   */
  function recover() {
    const { requeued, exhausted, expired = [] } = store.recoverExpired({ now: clock.now(), maxAttempts, retryDelayMs });
    for (const id of expired) {
      emit({ kind: "cloud_task", name: "expired", taskId: id, taskType: store.get(id)?.task_type ?? null });
    }
    for (const id of exhausted) {
      store.fail({ id, reason: "任务多次未能完成，已停止自动重试", now: clock.now() });
      emit({ kind: "cloud_task", name: "failed", taskId: id, taskType: store.get(id)?.task_type ?? null, reason: "attempts_exhausted" });
    }
    for (const id of requeued) {
      emit({ kind: "cloud_task", name: "queued", taskId: id, taskType: store.get(id)?.task_type ?? null, reason: "lease_expired" });
    }
    return { requeued, exhausted };
  }

  function resume() {
    const result = recover();
    wake();
    return result;
  }

  function submit(taskId, { quotaMode = null } = {}) {
    // 直接调用 run 的兼容路径也必须先写入，不能等拿到并发名额。
    if (quotaMode) store.setQuotaMode(taskId, quotaMode);
    // 关停期间不再排队：立即如实返回任务当前状态，不让唤起方一直等下去
    if (stopped || stopping) return Promise.resolve(store.get(taskId)?.status ?? "stopped");
    if (running.has(taskId)) return Promise.resolve("running");
    if (waiting.has(taskId)) return waiting.get(taskId).promise;
    let resolve;
    let promise;
    promise = new Promise((done) => { resolve = done; });
    waiting.set(taskId, { seq: (submitSeq += 1), resolve, promise });
    wake();
    return promise;
  }

  /**
   * 关停：停止领取 → 等在途任务结束 → 超时则中止并交还队列。
   * 等不到名额的唤起如实返回当前状态（任务仍在排队，交给下次启动恢复）。
   */
  async function drain({ timeoutMs = 25_000 } = {}) {
    if (stopped) return { timedOut: false, aborted: 0, remaining: 0 };
    stopping = true;
    if (wakeTimer) {
      timers.clear(wakeTimer);
      wakeTimer = null;
    }
    for (const taskId of [...waiting.keys()]) settleWaiting(taskId, store.get(taskId)?.status ?? "missing");

    let timedOut = false;
    const abortedBefore = new Set();
    const onAbort = () => {
      for (const [taskId, entry] of running.entries()) {
        abortedBefore.add(taskId);
        entry.controller.abort();
      }
    };
    const timeout = timers.set(() => {
      timedOut = true;
      onAbort();
    }, timeoutMs);
    try {
      await Promise.allSettled([...running.values()].map((entry) => entry.promise));
    } finally {
      timers.clear(timeout);
    }
    stopped = true;
    return { timedOut, aborted: abortedBefore.size, remaining: running.size };
  }

  /** 测试与诊断用：等所有在途与待领任务落定（先让已排队的泵送跑起来，再逐轮等待） */
  async function quiesce() {
    for (let guard = 0; guard < 10_000; guard += 1) {
      await new Promise((resolve) => setImmediate(resolve));
      const inflight = [...running.values()].map((entry) => entry.promise)
        .concat([...waiting.values()].map((waiter) => waiter.promise));
      if (inflight.length === 0) return;
      await Promise.allSettled(inflight);
    }
  }

  function stats() {
    return { running: running.size, waiting: waiting.size, stopping, maxConcurrent, maxPerDevice, leaseEnabled };
  }

  return { submit, wake, resume, recover, drain, quiesce, stats };
}
