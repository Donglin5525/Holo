// D1-03 故障注入用的子进程（AI2，2026-12-19 后端优化执行包）。
// 在指定位置用 SIGKILL 杀掉自己——真实的进程崩溃，不留任何收尾时机（不释放预留、不写终态）。
// 只在临时文件库与合成数据上运行，不访问网络。
//
// 用法：node cloudCrashWorker.mjs <dbPath> <taskId> <crashPoint> <callsFile>
//   crashPoint:
//     reserve       额度预留已写库之后、调用模型之前
//     upstream      模型已返回、结果尚未落库之前
//     write_commit  结果已写入事务、额度尚未提交（事务中途）
//     commit_push   结果与额度已提交、完成推送尚未发出
import { createDatabase } from "../../src/db/database.js";
import { createCloudAnalysisTaskStore } from "../../src/agent/cloudAnalysisTaskStore.js";
import { createCloudAnalysisExecutor } from "../../src/agent/cloudAnalysisExecutor.js";
import { createQuotaActionLedgerStore } from "../../src/usage/quotaActionLedgerStore.js";
import { appendFileSync } from "node:fs";

const [dbPath, taskId, crashPoint, callsFile] = process.argv.slice(2);
const encryptionKey = process.env.HOLO_TEST_KEY;
const VALID_INSIGHT = JSON.stringify({
  title: "平稳的一周",
  summary: "这一周节奏平稳，记账和打卡都保持得不错。",
  cards: [{ id: "c1", type: "overview", title: "概览", body: "本周整体平稳。" }],
});
const die = () => process.kill(process.pid, "SIGKILL");

const database = createDatabase({ dbPath });
const store = createCloudAnalysisTaskStore(database.db, { encryptionKey });
const ledger = createQuotaActionLedgerStore(database.db);

// 崩溃点通过「包装依赖」注入，生产代码里不留任何测试钩子
const hookedStore = crashPoint === "upstream"
  ? Object.assign(Object.create(store), {
      complete(args) {
        die(); // 模型已返回，结果尚未写入
      },
    })
  : store;
const hookedLedger = crashPoint === "reserve"
  ? Object.assign(Object.create(ledger), {
      reserve(input) {
        const reservation = ledger.reserve(input);
        die(); // 预留已提交入库
      },
    })
  : crashPoint === "write_commit"
    ? Object.assign(Object.create(ledger), {
        commitChecked(input) {
          die(); // 同一事务里结果已写入，额度尚未提交
        },
      })
    : ledger;

const executor = createCloudAnalysisExecutor({
  taskStore: hookedStore,
  providers: new Map([["qwen", {
    async complete() {
      appendFileSync(callsFile, "call\n");
      return {
        choices: [{ index: 0, message: { role: "assistant", content: VALID_INSIGHT }, finish_reason: "stop" }],
        usage: { prompt_tokens: 100, completion_tokens: 20 },
      };
    },
  }]]),
  route: { provider: "qwen", model: "qwen3.7-flash", temperature: 0.2, maxTokens: 4096 },
  quotaLedger: hookedLedger,
  entitlementResolver: { resolve: () => ({ usageSubjectId: `purchase:${process.env.HOLO_TEST_DEVICE}`, tier: "free" }) },
  pushNotifier: crashPoint === "commit_push"
    ? { notifyTaskCompleted() { die(); } }
    : { notifyTaskCompleted: async () => {} },
  scheduling: { leaseMs: 30_000 },
  log: () => {},
  injectedQuestionTimeResolver: { resolveQuestionTime: async () => null },
});

await executor.run(taskId, { quotaMode: process.env.HOLO_TEST_MODE ?? "legacy" });
database.close();
