#!/usr/bin/env bash
# HoloBackend 统一发布脚本 —— 三宿主（ZCode / Codex / Claude Code）唯一真源
#
# 2026-10-20 由跨平台配置审计合并自三个并存版本：
#   - Codex 个人版（ECS git pull、无锁无备份、普通 commit 可能夹带已暂存文件）
#   - Claude/ZCode 共用版（ECS git fetch 依赖 GitHub、脏树逐文件诊断、同样的夹带风险）
#   - 父目录项目版（rsync + flock + cp 热拷贝备份 + verify:prod）
# 并修复审计发现：A01 提交范围夹带（改 pathspec 提交＋事后断言）、A02 WAL 库热拷贝备份（改在线备份 API）。
#
# 用法（东林明确要求发版之后）：
#   HOLO_DEPLOY_CONFIRM=yes bash docs/_common/agent-skills/holo-backend-deploy/scripts/deploy-backend.sh
# 可选环境变量：
#   HOLO_DEPLOY_SYNC=push|rsync       同步方式。默认 push：本地直推 ECS 仓库的 deploy-target 引用，不依赖 ECS 连 GitHub
#   HOLO_DEPLOY_AUTO_COMMIT=0         不自动提交后端改动（默认 1：只按 pathspec 提交 HoloBackend/）
#   HOLO_DEPLOY_COMMIT_MESSAGE=...    自动提交信息（默认 chore(backend): deploy HoloBackend updates）
#   HOLO_DEPLOY_SKIP_TESTS=1          跳过本地测试（仅限测试自身 flaky 且已人工确认）
#   HOLO_DEPLOY_FORCE_ALIGN=1         ECS 工作区存在真正分歧改动时仍强制对齐（需人工核对后才可用）
# 发布是否成功以「正在运行的 commit 与后端源码摘要等于目标」为准（HoloBackend/deploy/verify-release.sh），
# 健康检查只是其中一项。管理端与迁移核验在服务器侧必做（凭证取自服务器本地配置）；
# 本机收尾核验只比对公网版本，提供 HOLO_ADMIN_TOKEN 环境变量时会额外再核一次管理端。
set -euo pipefail

HOLO_REPO="${HOLO_REPO:-/Users/tangyuxuan/Desktop/Claude/HOLO}"
REMOTE_HOST="${HOLO_REMOTE_HOST:-root@123.56.104.9}"
REMOTE_REPO="${HOLO_REMOTE_REPO:-/root/Holo}"
BACKEND_DIR="${HOLO_BACKEND_DIR:-HoloBackend}"
SERVICE_NAME="${HOLO_BACKEND_SERVICE:-holo-backend}"
PUBLIC_BASE_URL="${HOLO_PUBLIC_BASE_URL:-https://api.holoapp.cn}"
SYNC_MODE="${HOLO_DEPLOY_SYNC:-push}"
AUTO_COMMIT="${HOLO_DEPLOY_AUTO_COMMIT:-1}"
DEPLOY_REF="refs/heads/deploy-target"

SCRIPT_DIR="$(cd "$(dirname "$0")" && pwd)"

log()  { printf '\n[%s] %s\n' "$(date '+%H:%M:%S')" "$*"; }
fail() { printf '\n❌ %s\n' "$*" >&2; exit 1; }
require_cmd() { command -v "$1" >/dev/null 2>&1 || fail "缺少命令：$1"; }

# 0. 授权闸门：生产发版必须由东林明确要求
[ "${HOLO_DEPLOY_CONFIRM:-}" = "yes" ] || fail "未确认发布授权。生产发版必须由东林明确要求；确认后以 HOLO_DEPLOY_CONFIRM=yes 重跑。"

require_cmd git; require_cmd npm; require_cmd ssh; require_cmd curl
case "$SYNC_MODE" in
  push) ;;
  rsync) require_cmd rsync ;;
  *) fail "HOLO_DEPLOY_SYNC 只能是 push 或 rsync" ;;
esac

# -e 兼容 git worktree（.git 为文件）与常规仓库（.git 为目录）——1.1.9 理解引擎线在独立 worktree 发版。
[ -e "$HOLO_REPO/.git" ] || fail "找不到 HOLO git 仓库：$HOLO_REPO"
[ -d "$HOLO_REPO/$BACKEND_DIR" ] || fail "找不到后端目录：$HOLO_REPO/$BACKEND_DIR"
cd "$HOLO_REPO"

BRANCH="$(git branch --show-current)"
[ -n "$BRANCH" ] || fail "当前不在普通分支上，无法自动部署"

log "准备部署 HoloBackend"
printf '本地仓库: %s\n当前分支: %s\n远端服务器: %s\n远端仓库: %s\n同步方式: %s\n' \
  "$HOLO_REPO" "$BRANCH" "$REMOTE_HOST" "$REMOTE_REPO" "$SYNC_MODE"

# 1. 本地测试
if [ "${HOLO_DEPLOY_SKIP_TESTS:-0}" = "1" ]; then
  log "⚠️ 已按要求跳过本地测试（HOLO_DEPLOY_SKIP_TESTS=1）"
else
  log "运行后端测试"
  npm test --prefix "$BACKEND_DIR"
fi

# 2. 提交范围守卫（A01）：只按 pathspec 提交 HoloBackend/，暂存区里的其他文件原样留在暂存区
BACKEND_STATUS="$(git status --porcelain -- "$BACKEND_DIR")"
if [ -n "$BACKEND_STATUS" ]; then
  if [ "$AUTO_COMMIT" = "1" ]; then
    log "发现 HoloBackend 本地变更，按路径范围提交（不夹带其他文件）"
    printf '%s\n' "$BACKEND_STATUS"
    STAGED_OUTSIDE="$(git diff --cached --name-only | grep -v "^$BACKEND_DIR/" || true)"
    if [ -n "$STAGED_OUTSIDE" ]; then
      log "ℹ️ 暂存区已有后端之外的文件，本次提交不会带入它们（保持原样）："
      printf '%s\n' "$STAGED_OUTSIDE" | sed 's/^/   /'
    fi
    git add -- "$BACKEND_DIR"
    if git diff --cached --quiet -- "$BACKEND_DIR"; then
      log "后端变更已被忽略或无需提交"
    else
      COMMIT_SUBJECT="${HOLO_DEPLOY_COMMIT_MESSAGE:-chore(backend): deploy HoloBackend updates}"
      git commit -m "$COMMIT_SUBJECT" -- "$BACKEND_DIR"
      if git show --name-only --format= HEAD | grep -v "^$BACKEND_DIR/" | grep -q .; then
        fail "提交范围守卫失败：HEAD 含后端之外的文件，请人工检查 git show --stat HEAD"
      fi
      log "已提交后端范围：$(git rev-parse --short HEAD)"
    fi
  else
    fail "HoloBackend 有未提交变更且 HOLO_DEPLOY_AUTO_COMMIT=0；请先手动按范围提交后端"
  fi
else
  log "HoloBackend 没有本地未提交变更"
fi
HEAD_SHA="$(git rev-parse HEAD)"
log "发布基线 commit: $HEAD_SHA"

# 推 origin：GitHub 不通不阻断（ECS 同步不依赖它）
log "推送当前分支到 origin（失败不阻断）"
if git rev-parse --abbrev-ref --symbolic-full-name '@{u}' >/dev/null 2>&1; then
  git push || log "⚠️ 推送 origin 失败（GitHub 不通？）——不阻断发版，稍后手动 git push"
else
  git push -u origin "$BRANCH" || log "⚠️ 推送 origin 失败——不阻断发版，稍后手动 git push -u origin $BRANCH"
fi

# 3. 代码同步到 ECS
if [ "$SYNC_MODE" = "push" ]; then
  log "直推 HEAD 到 ECS 仓库引用 ${DEPLOY_REF}（非检出分支，不受 ECS 工作区脏状态影响，不依赖 GitHub）"
  git push --force "ssh://${REMOTE_HOST}${REMOTE_REPO}" "HEAD:${DEPLOY_REF}"
else
  log "rsync 同步后端代码（先 dry-run 预览前 80 行）"
  RSYNC_ARGS=(-az --delete --exclude node_modules --exclude .env --exclude deploy/.env.production --exclude deploy/data --exclude 'deploy/*.bak*')
  rsync "${RSYNC_ARGS[@]}" --dry-run --itemize-changes "$HOLO_REPO/$BACKEND_DIR/" "$REMOTE_HOST:$REMOTE_REPO/$BACKEND_DIR/" | sed -n '1,80p'
  rsync "${RSYNC_ARGS[@]}" "$HOLO_REPO/$BACKEND_DIR/" "$REMOTE_HOST:$REMOTE_REPO/$BACKEND_DIR/"
fi

# 4. ECS 端：互斥锁 → 数据保护快照 → 对齐代码 → 一致性备份 → deploy.sh → 数据保护断言 → 本机健康轮询
log "连接 ECS 执行部署（flock 互斥）"
# 远端步骤在同目录 remote-deploy.sh：经标准输入送到服务器，本地文件即被执行的版本。
ssh "$REMOTE_HOST" \
  "HOLO_BRANCH='$BRANCH' REMOTE_REPO='$REMOTE_REPO' SERVICE_NAME='$SERVICE_NAME' SYNC_MODE='$SYNC_MODE' DEPLOY_REF='$DEPLOY_REF' EXPECT_SHA='$HEAD_SHA' HOLO_DEPLOY_FORCE_ALIGN='${HOLO_DEPLOY_FORCE_ALIGN:-0}' HOLO_PUBLIC_BASE_URL='$PUBLIC_BASE_URL' flock -n /tmp/holo-backend-deploy.lock bash -s" \
  < "$SCRIPT_DIR/remote-deploy.sh"

# 5. 公网验收：从本机再证明一次「线上跑的就是本地这份代码」
# 目标源码摘要用与服务器同一份算法（backend-source-digest.sh）在本地计算；提交号相同但摘要
# 不同，说明服务器上实际发布的不是本地工作区的内容（rsync 模式或服务器残留改动）。
log "验证公网入口与运行版本"
EXPECTED_DIGEST="$(bash "$HOLO_REPO/$BACKEND_DIR/deploy/backend-source-digest.sh" "$HOLO_REPO" "$BACKEND_DIR")"
if ! EXPECT_RELEASE_COMMIT="$HEAD_SHA" EXPECT_RELEASE_SOURCE_DIGEST="$EXPECTED_DIGEST" \
     PUBLIC_BASE_URL="$PUBLIC_BASE_URL" LOCAL_BASE_URL="$PUBLIC_BASE_URL" \
     VERIFY_STARTUP_TIMEOUT_SECONDS=20 VERIFY_PUBLIC_TIMEOUT_SECONDS=20 \
     VERIFY_ADMIN_CHECK="${VERIFY_ADMIN_CHECK:-auto}" \
     HOLO_ADMIN_TOKEN="${HOLO_ADMIN_TOKEN:-}" bash "$HOLO_REPO/$BACKEND_DIR/deploy/verify-release.sh"; then
  fail "公网核验未通过：线上运行的版本与本地不一致，或入口/管理端未就绪（见上方原因）"
fi

log "部署成功"
printf '✅ HoloBackend 已部署到 %s，分支 %s，commit %s，源码摘要 %s\n' "$PUBLIC_BASE_URL" "$BRANCH" "${HEAD_SHA:0:12}" "${EXPECTED_DIGEST:0:12}"
printf '下一步（分层验收）：SKIP_INTENT_CASES=1 npm run verify:prod --prefix %s\n' "$BACKEND_DIR"
