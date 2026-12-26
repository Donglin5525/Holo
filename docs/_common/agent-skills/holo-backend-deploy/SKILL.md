---
name: holo-backend-deploy
description: "Holo 后端（HoloBackend，Node.js/Hono）发布到阿里云 ECS 生产环境的唯一标准流程。用户说部署后端、发版后端、同步服务器、上线后端、后端代码准备好了时使用。流程：本地测试→按路径范围提交→直推 ECS（不依赖 GitHub）→互斥锁→SQLite 一致性备份→项目 deploy.sh→生产库保护断言→本机/公网健康→verify:prod 分层验收。三宿主（ZCode/Codex/Claude Code）共用本真源，不要另写并行流程。"
metadata:
  short-description: "稳定发布 HoloBackend 并完成线上验收（三宿主唯一真源）"
  source-of-truth: "docs/_common/agent-skills/holo-backend-deploy/"
  merged-on: "2026-10-20"
---

# HoloBackend 稳定发布（唯一真源）

> 2026-10-20 跨平台配置审计后，三个并存的部署技能版本合并为本份，放在仓库里随代码走；`~/.claude/skills`、`~/.zcode/skills`、`~/Desktop/Claude/.agents/skills`、`~/.codex/skills` 下的同名目录都应是指向这里的软链。**发现任何一处不是软链、或内容与本文不同，先停下报告，不要按旧版执行。**

目标：每次发布都能回答——部署的是哪个 commit、代码是否完整到位、容器是否真的在用新代码、线上入口是否生效、生产数据库是否完好。

原则：能复用项目脚本就不手写并行流程。`HoloBackend/deploy/deploy.sh` 负责服务器端构建/启动/发布身份/基础健康检查，`npm run verify:prod` 负责公网分层验收；本技能的脚本只补它们没覆盖的：授权闸门、提交范围守卫、GitHub 无关的同步、互斥锁、一致性备份、生产库保护断言、长构建防掐断、健康轮询。

## 固定环境

- 本地仓库：`/Users/tangyuxuan/Desktop/Claude/HOLO`；后端目录 `HoloBackend/`
- 项目脚本：`HoloBackend/deploy/deploy.sh`、`HoloBackend/scripts/verify-production-release.sh`（`npm run verify:prod`）、`smoke-test.sh`（`npm run smoke`）
- ECS：`root@123.56.104.9`，仓库 `/root/Holo`，**compose 目录永远是 `/root/Holo/HoloBackend/deploy`**（10-19 曾因用错 `/opt` 下的旧副本导致生产库脱挂；`/opt` 副本已物理停用）
- 生产 SQLite：`/root/Holo/HoloBackend/deploy/data/holo-backend.db`（WAL 模式；**未跟踪目录，绝不能被 git clean / rsync --delete 波及**）
- 公网入口：`https://api.holoapp.cn`（`123.56.104.9:8787` 只是 ECS 本机端口，不能当公网验收依据）

## 执行前规则

1. **只有东林明确要求发版才执行**。诊断、检查、看日志一律不做远程写操作。脚本本身有闸门：必须带 `HOLO_DEPLOY_CONFIRM=yes` 才会动。
2. 发布前说清本次后端改动范围（Prompt / 路由 / 依赖 / Docker / 配置），并提醒「后端改动需要发版」是协作约定，但提醒 ≠ 授权。
3. **跨端契约检查（2026-10-28 设）**：发布前 diff 本次改动，若涉及任何 API 返回体变化（controller 的 `context.json(...)` 字段/类型/嵌套结构），必须确认 iOS 侧对应 `*ContractTests.swift` 字面量已同步并跑绿，否则停下向东林报告「契约未对拍」——后端先上会造成「服务端成功、客户端误报失败」的生产事故（「一个发现」grant 事故实录；规范：`docs/standards/跨端接口契约规范.md`）。
4. 不读取、打印、询问 `.env.production`、API Key、管理员密码等秘密。
5. 提交只允许 `HoloBackend/` 路径范围（脚本按 pathspec 提交并事后断言）；不得带入 iOS、文档、临时文件。
6. **绝不在 ECS 跑 `git clean`**（2026-08-23 曾把生产库目录删掉，靠 `/proc/PID/fd` 救回）；脚本只用 `reset --hard`，它不碰未跟踪的 `deploy/data/`。
7. 不绕过 `deploy.sh` 手敲 `docker compose build --no-cache`：BuildKit 会把本地基础镜像误判为需从 Docker Hub 拉取而卡死；镜像层自引用堆积坑也已由 Dockerfile 的 `holo-backend-base` 解耦解决。

## 标准流程（一条命令）

```bash
HOLO_DEPLOY_CONFIRM=yes bash /Users/tangyuxuan/Desktop/Claude/HOLO/docs/_common/agent-skills/holo-backend-deploy/scripts/deploy-backend.sh
```

脚本依次做：

1. **本地测试** `npm test --prefix HoloBackend`；失败即停（`tests/prompts.test.js` 有已知 flaky 用例「恢复默认…302 偶发 500」，复跑即过；确认是它才可加 `HOLO_DEPLOY_SKIP_TESTS=1`）。
2. **提交范围守卫**：`git add -- HoloBackend` → `git commit -- HoloBackend`（pathspec 提交，暂存区里其他文件原样留下）→ 断言 HEAD 不含后端之外路径。记录发布基线 commit。
3. **推 origin**：失败只警告不阻断（GitHub 国内常年不稳，ECS 同步不依赖它）。
4. **同步到 ECS**（默认 `push` 模式）：`git push --force ssh://root@ECS/root/Holo HEAD:refs/heads/deploy-target`——推到一个非检出引用，不受 ECS 工作区脏状态影响。备选 `HOLO_DEPLOY_SYNC=rsync`（排除 node_modules / .env / deploy/.env.production / deploy/data，先 dry-run 再实跑）。
5. **ECS 端（`flock` 互斥）**：
   - 记录部署前 HEAD 与生产库存在性；
   - push 模式：校验 deploy-target == 本地 HEAD → 对每个已跟踪脏文件逐一 `git diff deploy-target -- file`（历史 rsync 残留内容等于目标版本属常态，真分歧则拒绝并要求人工核对）→ `git reset --hard deploy-target`；
   - **一致性备份**：`sqlite3 db ".backup out"`（无 sqlite3 则 python3 `Connection.backup`），再 `PRAGMA integrity_check`；失败即阻止发布，**不退回 cp 热拷贝**；
   - `RUN_GIT_PULL=0 nohup bash deploy.sh`，后台跑并轮询进度（防 SSH 空闲掐断长构建）；
   - **生产库保护断言**：部署前存在的 db 文件部署后必须仍在；
   - deploy.sh 内置发版核验（`HoloBackend/deploy/verify-release.sh`）：等到「健康且运行中的 commit + 后端源码摘要等于目标」为止（启动期错误有限重试，默认 90s），再核公网入口、管理端鉴权、迁移完成；deploy.sh 非零一律算发布失败（2026-12-22 起，不再因「服务健康」放行）。
   - ECS 端步骤在同目录 `remote-deploy.sh`（经 ssh 标准输入送到服务器执行，本地文件即被执行的版本）。
6. **公网核验**（本机执行）：用与服务器同一份算法（`HoloBackend/deploy/backend-source-digest.sh`）在本地算出目标源码摘要，比对公网 `release/status` 的 commit 与摘要；提供 `HOLO_ADMIN_TOKEN` 环境变量时额外再核一次管理端与迁移。打印下一步 `verify:prod` 命令。

## 分层验收（脚本之后手动跑）

```bash
# 零 token 契约校验：health + release status + prompt meta/版本 + prompt content 关键文本
SKIP_INTENT_CASES=1 npm run verify:prod --prefix HoloBackend
# 发版含 Prompt 变更时强校验版本（取自 iOS PromptManager.promptVersions）
SKIP_INTENT_CASES=1 EXPECT_PROMPT_VERSION=<n> npm run verify:prod --prefix HoloBackend
# 必要时跑真实 intent（消耗少量 token、产生 ai_call_logs）：expense / task / health 三 case
npm run verify:prod --prefix HoloBackend
```

判定原则：以「发版核验通过（运行中的 commit 与源码摘要等于目标、公网入口生效、管理端鉴权通过、迁移完成）+ 公网 verify:prod 通过」为发布完成；健康检查只是其中一项，不能单独作为发布成功的依据；`/v1/prompts/:type` 在生产返回 404（仅测试模式注册），验证 Prompt 以 `verify:prod` 的 meta 校验或 ECS SQLite `prompt_versions` 最新行为准；容器内实际代码可用 `docker exec holo-backend grep ... /app/src/...` 直查。

## 失败处理

- 本地测试失败：停止，报第一处可操作错误。
- 直推 ECS 失败：检查 SSH 与 `/root/Holo` 仓库；不要改用 ECS `git pull`（GitHub 不通）。rsync 模式失败：不重建容器。
- 部署锁被占用：停止，报告已有发布在跑，不杀进程。
- 「服务器存在真正分歧的改动」：人工 `git diff deploy-target -- <file>` 看是什么；确认可丢弃才用 `HOLO_DEPLOY_FORCE_ALIGN=1`。
- 备份失败：**不发布**。查磁盘空间、sqlite3/python3 是否可用。
- 发版后需要回退到发版前的库：见下一节「从备份恢复」；同样需要东林授权，不自行覆盖生产库。
- `deploy.sh` 非零且服务不健康：看脚本打印的 `/tmp/holo-deploy-*.log`、`docker compose ps/logs`，不盲目重试；重跑前先核实生产是否已被另一会话更新（ECS HEAD、`docker images` 时间、容器内 grep）。
- 本机健康但公网失败：查 Nginx/域名/反代，不要判定应用发布失败。
- 生产库文件消失：**立即停止**，按记忆档 `backend-deploy-pitfalls` 坑 15 用 `/proc/<容器PID>/fd` 恢复 db/wal/shm 三件。

任何失败都要报告：失败阶段、已完成步骤、基线 commit、是否已改变生产容器。未经东林明确授权不删数据、不做破坏性回滚。

## 从备份恢复（需东林授权，2026-12-19 D2 追加）

**同机备份只是安全网，不是灾备。** 发版前的备份落在 `$DATA_DIR/backups/`，与生产库在同一台机器上同生共死；异机副本与云快照现状未核实。运行时的一致性备份只能用 SQLite 在线备份（`sqlite3 .backup` / python `Connection.backup`）；`src/db/database.js` 导出的 `backup()` 是「检查点 + 拷文件」，只在启动阶段、尚无写入时安全，**不要在运行时复用**。WAL 模式下直接拷贝正在写入的主库文件会丢掉尚未检查点的事务（`node HoloBackend/scripts/backup-restore-drill.mjs` 可在本机用合成数据复现，零外网、不碰任何真实库，可随时跑）。

| 步骤 | 动作 | 何时可以自己做 |
|---|---|---|
| 1 | 东林批准恢复时间点、停写窗口与对账方案 | 需授权 |
| 2 | 停止接入（Nginx 维护页），等在途任务结算 | 需授权 |
| 3 | **保护故障现场**：把当前库及 `-wal` / `-shm` 另存，不覆盖 | 需授权 |
| 4 | 体检选定备份：`node HoloBackend/scripts/backup-restore-drill.mjs --verify <备份文件>`（只读；目录不可写时会复制到临时目录检查） | 对生产备份执行属「操作生产备份」，需授权 |
| 5 | 在隔离目录演练：`backup-restore-drill.mjs` 的 `restoreIsolated`，核对完整性、迁移版本、行数、密文可解 | 需授权（读取生产备份） |
| 6 | 隔离验证通过才切换；启动后立刻 `node HoloBackend/scripts/readiness-check.mjs --db <库路径>`（只读：数据库可读、迁移记录、配置可解析、调度可接单） | 需授权 |
| 7 | 对账：`quota_action_ledger` 与 Apple 订阅记录逐笔核对；恢复点之后的扣费与权益变更按渠道记录补账 | 需授权 |

恢复会带回「备份之后被用户删除的内容」，切换前必须让东林知情。建议目标：最多可接受的数据时间缺口 24 小时、恢复用时 2 小时；订阅、权益与扣费必须单独对账，不能以「可丢一天」作为免责。

## 关停约定（2026-12-19 D2 追加）

服务收到终止信号后的顺序：停止接新请求 → 等在途请求（最多 `HOLO_SHUTDOWN_TIMEOUT_MS` 的 60%，默认共 8 秒）→ 到期仍在途的流式回答会被断开（客户端可重试），并等它们的收尾跑完 → 云任务停止领取、在途的交还队列 → 刷日志、停定时器 → 最后才关数据库。重复收到信号只执行一次。日志里应依次出现 `[shutdown] in-flight-requests 完成`、`cloud-tasks 完成`、`app-shutdown 完成`、`[DB] 数据库已关闭`，容器以退出码 0 结束。

- 关停总时限必须小于部署环境的终止宽限：`deploy/docker-compose.yml` 目前未设 `stop_grace_period`（Docker 默认 10 秒），默认 8 秒可用；若调大 `HOLO_SHUTDOWN_TIMEOUT_MS`，必须同步调大 `stop_grace_period`（大于关停时限 + 3 秒），否则会被硬杀。
- 出现 `关停超时，强制退出` 或 `关停后仍有句柄未释放，强制退出` 即为异常，按发版失败处理。

## 最终汇报（产品视角先行）

1. 产品结果：新后端是否已在线、用户可见影响。
2. 发布证据：基线 commit、同步方式与结果、备份文件名、deploy.sh 结果、本机 health、公网 health/release status、`verify:prod` 报告路径与结论、Prompt 版本。
3. 风险与后续：是否跑了真实 intent、是否还有后端改动待发、工作区是否有与本次无关的脏改。

不要把「测试通过」「代码已同步」「deploy.sh 成功」单独说成「发布完成」。

## 相关记忆档（ZCode）

`backend-deploy-pitfalls`（20 条发版实战坑：git diff 语法、rsync 残留常态、curl 竞态、PEM 内联、git clean 误删恢复链、GitHub 断连三备选路）、`backend-wrong-compose-dir-db-wipe-1019`（compose 目录用错事故）、`docker-env-no-chinese-comments`。
