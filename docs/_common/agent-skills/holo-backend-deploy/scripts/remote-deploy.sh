#!/usr/bin/env bash
# ECS 端部署步骤（由 deploy-backend.sh 经 ssh 标准输入送到服务器执行，不单独运行）。
# 顺序：互斥锁 → 数据保护快照 → 对齐代码 → 一致性备份 → 项目 deploy.sh（含版本核验）→
#       生产库保护断言 → 公网入口与管理端核验。
# 任何一步失败都立即以非零退出；不做自动回退，不覆盖、不回滚数据库，不执行 git clean。
# 环境变量由 deploy-backend.sh 在 ssh 命令行传入：HOLO_BRANCH REMOTE_REPO SERVICE_NAME SYNC_MODE
# DEPLOY_REF EXPECT_SHA HOLO_DEPLOY_FORCE_ALIGN HOLO_PUBLIC_BASE_URL。
set -euo pipefail
log()  { printf '\n[%s][ECS] %s\n' "$(date '+%H:%M:%S')" "$*"; }
fail() { printf '\n❌ [ECS] %s\n' "$*" >&2; exit 1; }
SLEEP="${SLEEP:-sleep}"

cd "$REMOTE_REPO" || fail "找不到远端仓库：$REMOTE_REPO"
DEPLOY_DIR="$REMOTE_REPO/HoloBackend/deploy"
DATA_DIR="$DEPLOY_DIR/data"
DB="$DATA_DIR/holo-backend.db"
[ -d "$DEPLOY_DIR" ] || fail "compose 目录不存在：$DEPLOY_DIR（这是唯一合法目录；禁止使用 /opt 等其他副本）"

HAD_DB=0; [ -f "$DB" ] && HAD_DB=1
log "部署前 HEAD: $(git rev-parse --short HEAD 2>/dev/null || echo unknown)；生产库文件存在: $HAD_DB"

if [ "$SYNC_MODE" = "push" ]; then
  git rev-parse --verify --quiet "$DEPLOY_REF" >/dev/null || fail "ECS 未收到 $DEPLOY_REF"
  TARGET_SHA="$(git rev-parse "$DEPLOY_REF")"
  [ "$TARGET_SHA" = "$EXPECT_SHA" ] || fail "ECS 收到的 deploy-target ($TARGET_SHA) 与本地 HEAD ($EXPECT_SHA) 不一致"

  log "诊断服务器已跟踪文件改动是否与目标版本一致（历史 rsync 残留属常态，不是事故）"
  TRACKED_DIRTY="$(git status --porcelain --untracked-files=no)"
  if [ -n "$TRACKED_DIRTY" ]; then
    diverges=0
    while IFS= read -r line; do
      file="$(printf '%s' "$line" | awk '{print $2}')"
      [ -n "$file" ] || continue
      if [ -f "$file" ]; then
        # 必须用 pathspec 形式；"ref:path path" 写法在 pipefail 下 fatal 128 静默中止（记忆档 backend-deploy-pitfalls 坑1）
        diff_lines="$(git diff "$DEPLOY_REF" -- "$file" --no-color 2>/dev/null | wc -l | tr -d ' ')"
        if [ "$diff_lines" != "0" ]; then
          printf '⚠️  与目标版本不同（%s 行 diff）：%s\n' "$diff_lines" "$file"
          diverges=1
        fi
      fi
    done <<< "$TRACKED_DIRTY"
    if [ "$diverges" != "0" ] && [ "$HOLO_DEPLOY_FORCE_ALIGN" != "1" ]; then
      fail "服务器存在与目标版本真正分歧的改动，拒绝覆盖。请人工核对；确认可丢弃后以 HOLO_DEPLOY_FORCE_ALIGN=1 重跑"
    fi
  fi
  log "对齐工作区到 $DEPLOY_REF（reset --hard 不触碰未跟踪的 deploy/data；本脚本永不执行 git clean）"
  git reset --hard "$DEPLOY_REF"
  git checkout -B "$HOLO_BRANCH" "$DEPLOY_REF" >/dev/null 2>&1 || true
  log "部署后 HEAD: $(git rev-parse --short HEAD)"
else
  log "rsync 模式：不触碰 ECS git 状态（工作区将与 HEAD 不一致，属已知常态）"
fi

cd "$DEPLOY_DIR"
[ -f .env.production ] || fail "缺少 $DEPLOY_DIR/.env.production"

# A02：一致性备份（在线备份 API 会带走 WAL 中已提交事务）；失败即阻止发布，不退回 cp 热拷贝
if [ "$HAD_DB" = 1 ]; then
  mkdir -p "$DATA_DIR/backups"
  OUT="$DATA_DIR/backups/holo-backend-$(date +%Y%m%d-%H%M%S).db"
  if command -v sqlite3 >/dev/null 2>&1; then
    sqlite3 "$DB" ".backup '$OUT'" || fail "sqlite3 .backup 失败，拒绝发布"
    sqlite3 "$OUT" "PRAGMA integrity_check;" | grep -qx ok || fail "备份完整性校验失败：$OUT"
  elif command -v python3 >/dev/null 2>&1; then
    python3 - "$DB" "$OUT" <<'PY' || fail "python3 sqlite backup 失败，拒绝发布"
import sqlite3, sys
src = sqlite3.connect(sys.argv[1]); dst = sqlite3.connect(sys.argv[2])
src.backup(dst)
ok = dst.execute("PRAGMA integrity_check").fetchone()[0]
dst.close(); src.close()
sys.exit(0 if ok == "ok" else 1)
PY
  else
    fail "ECS 缺 sqlite3 与 python3，无法做一致性备份；拒绝发布"
  fi
  log "SQLite 一致性备份完成：$OUT（$(du -h "$OUT" | cut -f1)）"
  N="$(ls -1 "$DATA_DIR/backups"/*.db 2>/dev/null | wc -l | tr -d ' ')"
  if [ "$N" -gt 20 ]; then log "ℹ️ 备份目录已有 $N 份，请人工清理旧备份（脚本不自动删除任何文件）"; fi
else
  log "ℹ️ 生产库文件不存在（首次部署？），跳过备份"
fi

log "调用项目自带 deploy.sh（nohup 后台跑并轮询，防 SSH 空闲掐断长构建；其内置版本核验见 HoloBackend/deploy/verify-release.sh）"
LOGF="/tmp/holo-deploy-$(date +%Y%m%d-%H%M%S).log"
RUN_GIT_PULL=0 nohup bash deploy.sh < /dev/null > "$LOGF" 2>&1 &
PID=$!
while kill -0 "$PID" 2>/dev/null; do printf '.'; "$SLEEP" "${HOLO_DEPLOY_POLL_SECONDS:-5}"; done; echo
DEPLOY_RC=0; wait "$PID" || DEPLOY_RC=$?
tail -n 40 "$LOGF"

# 生产数据保护断言
if [ "$HAD_DB" = 1 ] && [ ! -f "$DB" ]; then
  fail "生产数据库文件消失！立即停止，按记忆档 backend-deploy-pitfalls 坑15（/proc/PID/fd 恢复）处理"
fi

# deploy.sh 失败一律算发布失败（2026-12-22 P1-04）。旧逻辑在「服务健康」时忽略它的非零退出码，
# 而「健康」可能只是旧进程还在应答：构建失败、备份失败、迁移失败、鉴权失败都会被掩盖。
# 现在 deploy.sh 自己带有时限的等待与版本核验，不再有需要兜底的 curl 竞态。
if [ "$DEPLOY_RC" != 0 ]; then
  docker compose ps || true
  docker compose logs --tail=80 "$SERVICE_NAME" || true
  fail "deploy.sh 退出码 $DEPLOY_RC：发布未通过核验（版本不一致 / 未就绪 / 入口或鉴权失败 / 迁移未完成），日志 $LOGF"
fi

# 从服务器侧再核一次公网入口与管理端：目标身份取 deploy.sh 实际写进镜像的那一份
IDENTITY_FILE="${HOLO_RELEASE_IDENTITY_FILE:-/tmp/holo-release-identity}"
[ -f "$IDENTITY_FILE" ] || fail "deploy.sh 没有留下发布身份文件，无法核对公网版本"
read -r IDENTITY_COMMIT IDENTITY_DIGEST < "$IDENTITY_FILE"
[ "$IDENTITY_COMMIT" = "$EXPECT_SHA" ] || fail "镜像内发布 commit（$IDENTITY_COMMIT）与本地 HEAD（$EXPECT_SHA）不一致"
log "公网入口与管理端核验（目标 ${IDENTITY_COMMIT:0:12} + source ${IDENTITY_DIGEST:0:12}）"
# 管理端凭证只从服务器本地的 .env.production 取，不回显、不外传
export HOLO_ADMIN_TOKEN="$(sed -n 's/^HOLO_ADMIN_TOKEN=//p' .env.production | tail -n 1)"
if ! EXPECT_RELEASE_COMMIT="$IDENTITY_COMMIT" EXPECT_RELEASE_SOURCE_DIGEST="$IDENTITY_DIGEST" \
     PUBLIC_BASE_URL="$HOLO_PUBLIC_BASE_URL" bash "$DEPLOY_DIR/verify-release.sh"; then
  fail "公网入口或管理端核验未通过（见上方原因）；本机已是新版本，但线上入口尚未证明生效"
fi
log "ECS 部署完成"
