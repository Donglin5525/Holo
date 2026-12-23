import assert from "node:assert/strict";
import { test } from "node:test";
import { spawnSync } from "node:child_process";
import { chmodSync, cpSync, mkdirSync, mkdtempSync, readFileSync, rmSync, writeFileSync } from "node:fs";
import { tmpdir } from "node:os";
import { dirname, join } from "node:path";
import { fileURLToPath } from "node:url";

// 2026-12-22 P1-04：发版成功必须同时证明「运行版本 == 目标版本」与「已就绪」。
// 全部用假 curl / 假 docker / 临时仓库在本机模拟，不连接任何服务器。

const BACKEND = join(dirname(fileURLToPath(import.meta.url)), "..");
const REPO = join(BACKEND, "..");
const VERIFY = join(BACKEND, "deploy/verify-release.sh");
const DIGEST_SH = join(BACKEND, "deploy/backend-source-digest.sh");
const REMOTE_SH = join(REPO, "docs/_common/agent-skills/holo-backend-deploy/scripts/remote-deploy.sh");

const TARGET_COMMIT = "c64e5850491d7049a12a7d96c4efe8adebeadbd0";
const TARGET_DIGEST = "12d96ec39a6e866d9cf90b45d9b374559a0cf0449e7285c6e65017aecc459faf";
const OLD_COMMIT = "813f597317b496f55e01bb03423b8ded33a3da0f";
const OLD_DIGEST = "aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa";

const releaseStatus = (commit, digest) => JSON.stringify({ ok: true, service: "holo-ai-gateway", release: { commit, sourceDigest: digest, buildTime: "2026-12-22T10:00:00Z" } });
const adminStatus = ({ commit, digest, migrationsOk = true, applied = 41, expected = 41 }) => JSON.stringify({
  ok: true,
  service: "holo-ai-gateway",
  release: { commit, sourceDigest: digest },
  database: { configured: true, migrations: { ok: migrationsOk, applied, expected, missing: migrationsOk ? [] : [41], checksumMismatch: [], unknown: [] } },
});

/**
 * 假 curl：每次调用计数，把 URL 与第几次交给计划脚本里的 respond() 决定应答。
 * 计划脚本可设置 BODY / CODE，或 CONN_FAIL=1 模拟连不上（curl 退出码 7）。
 */
const MOCK_CURL = `#!/usr/bin/env bash
url=""
has_write_out=0
expect_fmt=0
for arg in "$@"; do
  if [ "$expect_fmt" = "1" ]; then
    [ "$arg" = "\\n%{http_code}" ] && has_write_out=1
    expect_fmt=0
  elif [ "$arg" = "-w" ]; then
    expect_fmt=1
  fi
  url="$arg"
done
n=$(( $(cat "$MOCK_COUNTER" 2>/dev/null || echo 0) + 1 ))
echo "$n" > "$MOCK_COUNTER"
BODY=""; CODE="200"; CONN_FAIL=0
respond() { :; }
source "$MOCK_PLAN"
respond "$url" "$n"
if [ "$CONN_FAIL" = "1" ]; then exit 7; fi
if [ "$has_write_out" = "1" ]; then
  printf '%s\\n%s' "$BODY" "$CODE"
else
  printf '%s' "$BODY"
fi
`;

/// 写一个可执行的假命令
function writeExecutable(path, content) {
  writeFileSync(path, content);
  chmodSync(path, 0o755);
}

function harness(planBody) {
  const dir = mkdtempSync(join(tmpdir(), "holo-deploy-verify-"));
  const bin = join(dir, "bin");
  mkdirSync(bin);
  writeExecutable(join(bin, "curl"), MOCK_CURL);
  writeExecutable(join(bin, "sleep"), '#!/usr/bin/env bash\nexec /bin/sleep 0.02\n');
  const plan = join(dir, "plan.sh");
  writeFileSync(plan, planBody);
  const counter = join(dir, "counter");
  const env = {
    PATH: `${bin}:${process.env.PATH}`,
    MOCK_PLAN: plan,
    MOCK_COUNTER: counter,
    EXPECT_RELEASE_COMMIT: TARGET_COMMIT,
    EXPECT_RELEASE_SOURCE_DIGEST: TARGET_DIGEST,
    LOCAL_BASE_URL: "http://local.test",
    PUBLIC_BASE_URL: "http://public.test",
    HOLO_ADMIN_TOKEN: "admin-token",
    VERIFY_STARTUP_TIMEOUT_SECONDS: "6",
    VERIFY_PUBLIC_TIMEOUT_SECONDS: "6",
    VERIFY_POLL_INTERVAL_SECONDS: "2",
  };
  return {
    dir,
    env,
    calls: () => (readFileSync(counter, "utf8").trim()),
    run(script, extraEnv = {}) {
      const result = spawnSync("bash", [script], { env: { ...env, ...extraEnv }, encoding: "utf8" });
      return { code: result.status, stdout: result.stdout, stderr: result.stderr, output: result.stdout + result.stderr };
    },
    cleanup() { rmSync(dir, { recursive: true, force: true }); },
  };
}

const standardPlan = `
respond() {
  case "$1" in
    */v1/health) BODY='{"ok":true}' ;;
    */v1/release/status) BODY='${releaseStatus(TARGET_COMMIT, TARGET_DIGEST)}' ;;
    */v1/admin/release/status) BODY='${adminStatus({ commit: TARGET_COMMIT, digest: TARGET_DIGEST })}' ;;
  esac
}
`;

// —— verify-release.sh：核验器本身 ——

test("核验器：完整成功——本机与公网都是目标版本、管理端鉴权通过、迁移完成", () => {
  const h = harness(standardPlan);
  try {
    const result = h.run(VERIFY);
    assert.equal(result.code, 0, result.output);
    assert.match(result.output, /运行版本与目标一致/);
    assert.match(result.output, /迁移 41\/41 完成/);
  } finally { h.cleanup(); }
});

test("核验器：服务一直健康但是旧版本——判失败，不能因为健康就放行", () => {
  const h = harness(`
respond() {
  case "$1" in
    */v1/health) BODY='{"ok":true}' ;;
    */v1/release/status) BODY='${releaseStatus(OLD_COMMIT, OLD_DIGEST)}' ;;
    */v1/admin/release/status) BODY='${adminStatus({ commit: OLD_COMMIT, digest: OLD_DIGEST })}' ;;
  esac
}`);
  try {
    const result = h.run(VERIFY);
    assert.equal(result.code, 5);
    assert.match(result.stderr, /运行版本与目标不一致/);
    assert.match(result.stderr, new RegExp(OLD_COMMIT.slice(0, 12)));
  } finally { h.cleanup(); }
});

test("核验器：新版本慢启动——启动期的连接失败有限重试，最终就绪即成功", () => {
  // 前两次探测（4 次调用）全部连不上，之后健康且为目标版本
  const h = harness(`
respond() {
  if [ "$2" -le 2 ]; then CONN_FAIL=1; return; fi
  case "$1" in
    */v1/health) BODY='{"ok":true}' ;;
    */v1/release/status) BODY='${releaseStatus(TARGET_COMMIT, TARGET_DIGEST)}' ;;
    */v1/admin/release/status) BODY='${adminStatus({ commit: TARGET_COMMIT, digest: TARGET_DIGEST })}' ;;
  esac
}`);
  try {
    const result = h.run(VERIFY);
    assert.equal(result.code, 0, result.output);
    assert.ok(Number(h.calls()) > 6, "确实经历了多次重试");
  } finally { h.cleanup(); }
});

test("核验器：启动窗口内先应答旧版本、随后切到新版本——以最终版本为准", () => {
  const h = harness(`
respond() {
  case "$1" in
    */v1/health) BODY='{"ok":true}' ;;
    */v1/release/status)
      if [ "$2" -le 4 ]; then BODY='${releaseStatus(OLD_COMMIT, OLD_DIGEST)}'; else BODY='${releaseStatus(TARGET_COMMIT, TARGET_DIGEST)}'; fi ;;
    */v1/admin/release/status) BODY='${adminStatus({ commit: TARGET_COMMIT, digest: TARGET_DIGEST })}' ;;
  esac
}`);
  try {
    const result = h.run(VERIFY);
    assert.equal(result.code, 0, result.output);
  } finally { h.cleanup(); }
});

test("核验器：release/status 缺失（404）——判「无法证明版本」，不是成功", () => {
  const h = harness(`
respond() {
  case "$1" in
    */v1/health) BODY='{"ok":true}' ;;
    */v1/release/status) CODE=404; BODY='{"error":"not found"}' ;;
  esac
}`);
  try {
    const result = h.run(VERIFY);
    assert.equal(result.code, 4);
    assert.match(result.stderr, /release\/status 缺失或不可读/);
  } finally { h.cleanup(); }
});

test("核验器：迁移失败导致进程始终起不来——限时等待后失败并指向迁移", () => {
  const h = harness(`respond() { CONN_FAIL=1; }`);
  try {
    const result = h.run(VERIFY);
    assert.equal(result.code, 3);
    assert.match(result.stderr, /未在 6s 内健康/);
    assert.match(result.stderr, /迁移失败/);
  } finally { h.cleanup(); }
});

test("核验器：管理端鉴权失败（401）——不重试，直接判失败", () => {
  const h = harness(`
respond() {
  case "$1" in
    */v1/health) BODY='{"ok":true}' ;;
    */v1/release/status) BODY='${releaseStatus(TARGET_COMMIT, TARGET_DIGEST)}' ;;
    */v1/admin/release/status) CODE=401; BODY='{"error":{"code":"UNAUTHORIZED"}}' ;;
  esac
}`);
  try {
    const result = h.run(VERIFY);
    assert.equal(result.code, 7);
    assert.match(result.stderr, /管理端鉴权失败/);
  } finally { h.cleanup(); }
});

test("核验器：服务正常、版本一致，但迁移未全部完成——判失败", () => {
  const h = harness(`
respond() {
  case "$1" in
    */v1/health) BODY='{"ok":true}' ;;
    */v1/release/status) BODY='${releaseStatus(TARGET_COMMIT, TARGET_DIGEST)}' ;;
    */v1/admin/release/status) BODY='${adminStatus({ commit: TARGET_COMMIT, digest: TARGET_DIGEST, migrationsOk: false, applied: 40, expected: 41 })}' ;;
  esac
}`);
  try {
    const result = h.run(VERIFY);
    assert.equal(result.code, 8);
    assert.match(result.stderr, /数据库迁移未全部完成/);
    assert.match(result.stderr, /applied=40 expected=41/);
  } finally { h.cleanup(); }
});

test("核验器：本机已是新版本但公网入口未生效——判失败", () => {
  const h = harness(`
respond() {
  case "$1" in
  http://local.test/v1/release/status) BODY='${releaseStatus(TARGET_COMMIT, TARGET_DIGEST)}' ;;
  http://local.test/*) BODY='{"ok":true}' ;;
  http://public.test/*) CONN_FAIL=1 ;;
  esac
}`);
  try {
    const result = h.run(VERIFY);
    assert.equal(result.code, 6);
    assert.match(result.stderr, /公网健康检查未通过/);
  } finally { h.cleanup(); }
});

test("核验器：没有目标版本就无法核验；auto 模式下本机没有管理员凭证时明确跳过管理端", () => {
  const missing = harness(standardPlan);
  try {
    const result = missing.run(VERIFY, { EXPECT_RELEASE_COMMIT: "" });
    assert.equal(result.code, 2);
    assert.match(result.stderr, /未提供目标发布 commit/);
  } finally { missing.cleanup(); }

  const auto = harness(standardPlan);
  try {
    const result = auto.run(VERIFY, { HOLO_ADMIN_TOKEN: "", VERIFY_ADMIN_CHECK: "auto" });
    assert.equal(result.code, 0, result.output);
    assert.match(result.output, /此处跳过/);
  } finally { auto.cleanup(); }

  const required = harness(standardPlan);
  try {
    const result = required.run(VERIFY, { HOLO_ADMIN_TOKEN: "", VERIFY_ADMIN_CHECK: "required" });
    assert.equal(result.code, 7);
    assert.match(result.stderr, /HOLO_ADMIN_TOKEN 未配置/);
  } finally { required.cleanup(); }
});

// —— 源码摘要 ——

test("源码摘要：同一份代码两次计算结果一致；改动任一后端文件后摘要变化；排除依赖与数据目录", () => {
  const dir = mkdtempSync(join(tmpdir(), "holo-digest-"));
  try {
    const repo = join(dir, "repo");
    mkdirSync(join(repo, "HoloBackend/deploy"), { recursive: true });
    mkdirSync(join(repo, "HoloBackend/node_modules/x"), { recursive: true });
    mkdirSync(join(repo, "HoloBackend/deploy/data"), { recursive: true });
    writeFileSync(join(repo, "HoloBackend/deploy/a.js"), "module.exports = 1;\n");
    writeFileSync(join(repo, "HoloBackend/node_modules/x/index.js"), "junk\n");
    writeFileSync(join(repo, "HoloBackend/deploy/data/holo-backend.db"), "sqlite\n");
    writeFileSync(join(repo, "HoloBackend/deploy/.env.production"), "SECRET=1\n");
    spawnSync("git", ["-C", repo, "init", "-q"]);
    spawnSync("git", ["-C", repo, "add", "-A"]);
    const run = () => spawnSync("bash", [DIGEST_SH, repo], { encoding: "utf8" });
    const first = run();
    assert.equal(first.status, 0, first.stderr);
    const digest = first.stdout.trim();
    assert.match(digest, /^[0-9a-f]{64}$/);
    assert.equal(run().stdout.trim(), digest, "同样的文件得到同样的摘要");

    writeFileSync(join(repo, "HoloBackend/node_modules/x/index.js"), "changed junk\n");
    writeFileSync(join(repo, "HoloBackend/deploy/data/holo-backend.db"), "changed sqlite\n");
    writeFileSync(join(repo, "HoloBackend/deploy/.env.production"), "SECRET=2\n");
    assert.equal(run().stdout.trim(), digest, "依赖、数据库与密钥文件不参与摘要");

    writeFileSync(join(repo, "HoloBackend/deploy/a.js"), "module.exports = 2;\n");
    assert.notEqual(run().stdout.trim(), digest, "源码变化必须改变摘要");
  } finally { rmSync(dir, { recursive: true, force: true }); }
});

// —— deploy.sh / remote-deploy.sh：完整流程（假 docker、假 curl、临时仓库、临时库）——

const MOCK_DOCKER = `#!/usr/bin/env bash
case "$*" in
  "compose build holo-backend") [ "\${MOCK_DOCKER_BUILD_FAIL:-0}" = "1" ] && { echo "mock docker: build failed" >&2; exit 1; }; echo "mock docker: built"; exit 0 ;;
  "compose up -d --force-recreate holo-backend") echo "mock docker: recreated"; exit 0 ;;
  *) echo "mock docker: $*"; exit 0 ;;
esac
`;

/// 「服务端」应答的发布身份由 MOCK_RUNNING_COMMIT / MOCK_RUNNING_DIGEST 决定，
/// 与 deploy.sh 自己算出的目标身份相互独立——核验器要比对的是两个来源。
const dynamicPlan = `
respond() {
  case "$1" in
    */v1/health) BODY='{"ok":true}' ;;
    */v1/release/status) BODY="{\\"ok\\":true,\\"release\\":{\\"commit\\":\\"$MOCK_RUNNING_COMMIT\\",\\"sourceDigest\\":\\"$MOCK_RUNNING_DIGEST\\"}}" ;;
    */v1/admin/release/status) BODY="{\\"ok\\":true,\\"release\\":{\\"commit\\":\\"$MOCK_RUNNING_COMMIT\\",\\"sourceDigest\\":\\"$MOCK_RUNNING_DIGEST\\"},\\"database\\":{\\"migrations\\":{\\"ok\\":true,\\"applied\\":41,\\"expected\\":41}}}" ;;
  esac
}
`;

/// 临时仓库 + 临时生产库 + 假命令；返回各脚本所需的环境。
function remoteHarness({ planBody, buildFail = false } = {}) {
  const dir = mkdtempSync(join(tmpdir(), "holo-remote-deploy-"));
  const repo = join(dir, "Holo");
  const deployDir = join(repo, "HoloBackend/deploy");
  mkdirSync(deployDir, { recursive: true });
  mkdirSync(join(repo, "HoloBackend/src"), { recursive: true });
  for (const name of ["deploy.sh", "verify-release.sh", "backend-source-digest.sh"]) {
    cpSync(join(BACKEND, "deploy", name), join(deployDir, name));
  }
  cpSync(join(BACKEND, "deploy/env.production.example"), join(deployDir, "env.production.example"));
  writeFileSync(join(repo, "HoloBackend/src/app.js"), "// synthetic backend\n");
  writeFileSync(join(deployDir, ".env.production"), [
    "NODE_ENV=production",
    "HOLO_ADMIN_TOKEN=admin-token",
    "HOLO_AGENT_STEP_IDEMPOTENCY_ENCRYPTION_KEY=AAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAA=",
    "",
  ].join("\n"));
  const git = (...args) => spawnSync("git", ["-C", repo, ...args], { encoding: "utf8" });
  git("init", "-q");
  git("config", "user.email", "synthetic@example.invalid");
  git("config", "user.name", "synthetic");
  git("add", "-A");
  git("commit", "-qm", "synthetic baseline");
  git("update-ref", "refs/heads/deploy-target", "HEAD");
  git("branch", "-M", "main");
  const head = git("rev-parse", "HEAD").stdout.trim();

  const dataDir = join(deployDir, "data");
  mkdirSync(dataDir);
  // 一个真实但合成的小库：备份步骤用系统 sqlite3 做在线备份并校验完整性
  const seed = spawnSync("sqlite3", [join(dataDir, "holo-backend.db"), "CREATE TABLE synthetic(id INTEGER PRIMARY KEY, note TEXT); INSERT INTO synthetic(note) VALUES ('SYNTHETIC_ROW_MUST_SURVIVE');"], { encoding: "utf8" });
  assert.equal(seed.status, 0, seed.stderr);

  const bin = join(dir, "bin");
  mkdirSync(bin);
  writeExecutable(join(bin, "curl"), MOCK_CURL);
  writeExecutable(join(bin, "sleep"), '#!/usr/bin/env bash\nexec /bin/sleep 0.05\n');
  writeExecutable(join(bin, "docker"), MOCK_DOCKER);
  const plan = join(dir, "plan.sh");
  writeFileSync(plan, planBody ?? dynamicPlan);
  const identityFile = join(dir, "release-identity");
  // 期望摘要：测试独立用同一算法算一次，不取 deploy.sh 的输出
  const expectedDigest = spawnSync("bash", [DIGEST_SH, repo], { encoding: "utf8" }).stdout.trim();
  const env = {
    PATH: `${bin}:${process.env.PATH}`,
    HOME: process.env.HOME,
    MOCK_PLAN: plan,
    MOCK_COUNTER: join(dir, "counter"),
    MOCK_DOCKER_BUILD_FAIL: buildFail ? "1" : "0",
    HOLO_RELEASE_IDENTITY_FILE: identityFile,
    HOLO_BRANCH: "main",
    REMOTE_REPO: repo,
    SERVICE_NAME: "holo-backend",
    SYNC_MODE: "push",
    DEPLOY_REF: "refs/heads/deploy-target",
    EXPECT_SHA: head,
    HOLO_DEPLOY_FORCE_ALIGN: "0",
    HOLO_PUBLIC_BASE_URL: "http://public.test",
    PUBLIC_BASE_URL: "http://public.test",
    MOCK_RUNNING_COMMIT: head,
    MOCK_RUNNING_DIGEST: expectedDigest,
    HOLO_DEPLOY_POLL_SECONDS: "0.05",
    VERIFY_STARTUP_TIMEOUT_SECONDS: "6",
    VERIFY_PUBLIC_TIMEOUT_SECONDS: "6",
    VERIFY_POLL_INTERVAL_SECONDS: "2",
    HOLO_ADMIN_TOKEN: "admin-token",
  };
  return {
    dir, repo, deployDir, dataDir, identityFile, env, head, expectedDigest,
    run(script, extraEnv = {}) {
      const result = spawnSync("bash", [script], { env: { ...env, ...extraEnv }, encoding: "utf8", cwd: deployDir });
      return { code: result.status, output: result.stdout + result.stderr };
    },
    productionRows() {
      return spawnSync("sqlite3", [join(dataDir, "holo-backend.db"), "SELECT note FROM synthetic;"], { encoding: "utf8" }).stdout.trim();
    },
    cleanup() { rmSync(dir, { recursive: true, force: true }); },
  };
}

test("deploy.sh：构建失败以非零退出，且不会走到版本核验（不会被健康检查掩盖）", () => {
  const h = remoteHarness({ buildFail: true });
  try {
    const result = h.run(join(h.deployDir, "deploy.sh"));
    assert.notEqual(result.code, 0);
    assert.match(result.output, /build failed/);
    assert.doesNotMatch(result.output, /verify-release/);
  } finally { h.cleanup(); }
});

test("deploy.sh：完整成功流程——记录发布身份，核验通过后退出码 0", () => {
  const h = remoteHarness();
  try {
    const result = h.run(join(h.deployDir, "deploy.sh"));
    assert.equal(result.code, 0, result.output);
    assert.match(result.output, /运行版本与目标一致/);
    const [commit, digest] = readFileSync(h.identityFile, "utf8").trim().split(" ");
    assert.equal(commit, h.head, "发布 commit 是仓库 HEAD");
    assert.equal(digest, h.expectedDigest, "发布摘要与本地同一算法算出的期望值一致");
    assert.equal(h.productionRows(), "SYNTHETIC_ROW_MUST_SURVIVE");
  } finally { h.cleanup(); }
});

test("deploy.sh：服务健康但仍是旧版本——退出码 5，明确写出实际版本与目标版本", () => {
  const h = remoteHarness();
  try {
    const result = h.run(join(h.deployDir, "deploy.sh"), { MOCK_RUNNING_COMMIT: OLD_COMMIT, MOCK_RUNNING_DIGEST: OLD_DIGEST });
    assert.equal(result.code, 5, result.output);
    assert.match(result.output, /本机运行版本与目标不一致/);
    assert.match(result.output, new RegExp(OLD_COMMIT.slice(0, 12)));
    assert.match(result.output, new RegExp(h.head.slice(0, 12)));
    assert.match(result.output, /最近容器日志/);
  } finally { h.cleanup(); }
});

test("远端流程：备份失败即阻止发布——deploy.sh 未被调用、生产库原样保留", () => {
  const h = remoteHarness();
  try {
    writeExecutable(join(h.dir, "bin/sqlite3"), "#!/usr/bin/env bash\necho 'mock sqlite3: backup failed' >&2\nexit 1\n");
    const result = h.run(REMOTE_SH);
    assert.notEqual(result.code, 0);
    assert.match(result.output, /失败，拒绝发布/);
    assert.doesNotMatch(result.output, /verify-release/);
    assert.equal(h.productionRows(), "SYNTHETIC_ROW_MUST_SURVIVE");
    assert.equal(spawnSync("ls", [h.identityFile]).status !== 0, true, "没有产生发布身份文件");
  } finally { h.cleanup(); }
});

test("远端流程：deploy.sh 非零退出一律算失败——不再因为「服务健康」放行", () => {
  // 本机健康检查始终通过，但运行的是旧版本：deploy.sh 的核验以退出码 5 结束，远端流程必须失败
  const h = remoteHarness();
  try {
    const result = h.run(REMOTE_SH, { MOCK_RUNNING_COMMIT: OLD_COMMIT, MOCK_RUNNING_DIGEST: OLD_DIGEST });
    assert.notEqual(result.code, 0);
    assert.match(result.output, /本机运行版本与目标不一致/);
    assert.match(result.output, /deploy\.sh 退出码 5：发布未通过核验/);
    assert.doesNotMatch(result.output, /ECS 部署完成/);
    assert.equal(h.productionRows(), "SYNTHETIC_ROW_MUST_SURVIVE");
  } finally { h.cleanup(); }
});

test("远端流程：完整成功——备份、部署、库保护断言、公网与管理端核验全部通过", () => {
  const h = remoteHarness();
  try {
    const result = h.run(REMOTE_SH);
    assert.equal(result.code, 0, result.output);
    assert.match(result.output, /SQLite 一致性备份完成/);
    assert.match(result.output, /公网入口与管理端核验/);
    assert.match(result.output, /ECS 部署完成/);
    assert.equal(h.productionRows(), "SYNTHETIC_ROW_MUST_SURVIVE");
    const backups = spawnSync("ls", [join(h.dataDir, "backups")], { encoding: "utf8" }).stdout.trim().split("\n");
    assert.equal(backups.length, 1, "留下了一份一致性备份");
  } finally { h.cleanup(); }
});

test("发版脚本契约：统一发版技能以远端脚本文件为真源、本地收尾比对源码摘要、不再含「健康即放行」逻辑", () => {
  const script = readFileSync(join(REPO, "docs/_common/agent-skills/holo-backend-deploy/scripts/deploy-backend.sh"), "utf8");
  assert.match(script, /< "\$SCRIPT_DIR\/remote-deploy\.sh"/);
  assert.match(script, /backend-source-digest\.sh/);
  assert.match(script, /EXPECT_RELEASE_SOURCE_DIGEST="\$EXPECTED_DIGEST"/);
  assert.doesNotMatch(script, /deploy\.sh 退出码 \$DEPLOY_RC 但服务已健康/);
  assert.doesNotMatch(script, /release\/status 读取失败，请手动核对/);
  const remote = readFileSync(REMOTE_SH, "utf8");
  assert.match(remote, /deploy\.sh 退出码 \$DEPLOY_RC：发布未通过核验/);
  assert.match(remote, /IDENTITY_COMMIT" = "\$EXPECT_SHA"/);
  assert.doesNotMatch(remote, /(^|\n)\s*git clean/);
  assert.doesNotMatch(remote, /git reset --hard[^\n]*\n[^\n]*git clean/);
});
