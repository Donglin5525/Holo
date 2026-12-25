import { getPrompt } from "../src/prompts/promptRegistry.js";
import assert from "node:assert/strict";
import { chmod, mkdtemp, readFile, writeFile } from "node:fs/promises";
import { tmpdir } from "node:os";
import { join } from "node:path";
import { spawn } from "node:child_process";
import { test } from "node:test";

function runScript(env) {
  return new Promise((resolve) => {
    const child = spawn("bash", ["scripts/verify-production-release.sh"], {
      cwd: new URL("..", import.meta.url),
      env: {
        ...process.env,
        ...env,
      },
      stdio: ["ignore", "pipe", "pipe"],
    });

    let stdout = "";
    let stderr = "";
    child.stdout.on("data", (chunk) => {
      stdout += chunk;
    });
    child.stderr.on("data", (chunk) => {
      stderr += chunk;
    });
    child.on("close", (code) => {
      resolve({ code, stdout, stderr });
    });
  });
}

test("release verification script uses admin auth and can skip intent calls", async () => {
  const reportDir = await mkdtemp(join(tmpdir(), "holo-release-test-"));
  const binDir = join(reportDir, "bin");
  const reportPath = join(reportDir, "report.md");
  const callsPath = join(reportDir, "curl-calls.log");
  await writeFile(join(reportDir, ".keep"), "");
  await import("node:fs/promises").then(({ mkdir }) => mkdir(binDir));
  const fakeCurlPath = join(binDir, "curl");
  const replay = getPrompt("memory_insight_generation");
  const fixture = join(reportDir, "release.json");
  await writeFile(fakeCurlPath, `#!/usr/bin/env bash
set -euo pipefail
echo "$*" >> "${callsPath}"
output=""
url=""
while [[ $# -gt 0 ]]; do
  case "$1" in
    -o)
      output="$2"
      shift 2
      ;;
    http*)
      url="$1"
      shift
      ;;
    *)
      shift
      ;;
  esac
done

case "$url" in
  */v1/health)
    body='{"ok":true,"service":"holo-ai-gateway"}'
    ;;
  */v1/release/status)
    body='{"ok":true,"service":"holo-ai-gateway","release":{"commit":"abc","sourceDigest":"def","buildTime":"2026-07-19T00:00:00Z"}}'
    ;;
  */v1/admin/release/status)
    body="$(cat "${fixture}")"
    ;;
  */v1/ai/chat/completions)
    body='{"choices":[{"message":{"content":"{\\"items\\":[{\\"intent\\":\\"unexpected\\",\\"extractedData\\":{}}]}"}}]}'
    ;;
  *)
    echo "unexpected url: $url" >&2
    exit 22
    ;;
esac

if [[ -n "$output" ]]; then
  printf '%s' "$body" > "$output"
else
  printf '%s' "$body"
fi
`);
  await chmod(fakeCurlPath, 0o755);

  const original = {"ok":true,"service":"holo-ai-gateway","prompts":[{"type":"intent_recognition","version":21,"content":"transactionDate reminderDate query_analysis"},{"type":"deep_report_writer","version":5,"content":"你是 HoloAI 的深度报告撰写器。事实清单是你唯一的数字来源。全文所有百分比和金额差额统一保留一位小数。档案内容每一处都同样生效。"},{"type":"deep_report_checker","version":4,"content":"取整和约数不算问题。个人档案逐条审计。"},{"type":"thought_semantic_relate_v2","version":4,"content":"输出必须紧凑：只写 candidateRef 与 relation"},{"type":"thought_semantic_relate_v3","version":2,"content":"输出必须紧凑：只写 candidateRef 与 relation"},{"type":"memory_insight_generation","version":12,"content":"健康卡的 type 填 overview、moduleHint 填 health"}],"routes":{"intent":{"provider":"mock","model":"holo-mock","maxTokens":4096}},"database":{"configured":true},"security":{"agentStepIdempotencyResponseEncryption":"aes-256-gcm-v1"}};
  const setReplay = async (version, content) => {
    Object.assign(original.prompts.find(p => p.type === replay.type), { version, content });
    await writeFile(fixture, JSON.stringify(original));
  };
  await setReplay(14, replay.content);
  const env = {
    BASE_URL: "https://api.example.test",
    REPORT_PATH: reportPath,
    EXPECT_PROMPT_VERSION: "21",
    SKIP_INTENT_CASES: "1",
    HOLO_ADMIN_TOKEN: "test-admin-token",
    PATH: `${binDir}:${process.env.PATH}`,
  };
  const result = await runScript(env);

  assert.equal(result.code, 0, result.stderr);
  const calls = await readFile(callsPath, "utf8");
  assert.equal(
    calls.includes("-X POST"),
    false,
    "SKIP_INTENT_CASES=1 should avoid model/usage/log side effects",
  );

  const report = await readFile(reportPath, "utf8");
  assert.match(report, /Authenticated release evidence/);
  assert.match(report, /Intent cases skipped/);
  assert.doesNotMatch(report, /test-admin-token/);
  assert.match(report, /"version": 14/);
  for (const [version, content] of [[11, replay.content], [15, replay.content + "漂移"]]) {
    await setReplay(version, content);
    const failed = await runScript(env);
    assert.notEqual(failed.code, 0);
    assert.match(failed.stderr, /version or rendered content mismatch/);
  }
});

test("release verification script fails closed without admin token", async () => {
  const reportDir = await mkdtemp(join(tmpdir(), "holo-release-no-token-"));
  const result = await runScript({
    BASE_URL: "https://api.example.test",
    REPORT_PATH: join(reportDir, "report.md"),
    HOLO_ADMIN_TOKEN: "",
  });
  assert.equal(result.code, 2);
  assert.match(result.stderr, /HOLO_ADMIN_TOKEN is required/);
});
