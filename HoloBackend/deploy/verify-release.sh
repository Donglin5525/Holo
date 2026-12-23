#!/usr/bin/env bash
# 发版核验（2026-12-22 P1-04）：证明「正在跑的就是目标版本，并且已经就绪」。
#
# 健康检查只回答「有进程在应答」。容器重建的窗口里，旧进程可能还在应答、新进程可能正在
# 启动或已在崩溃循环——单次 curl 通过并不能说明发布成功。本脚本把发布身份（commit 与
# 后端源码摘要）、公网入口、管理端鉴权、迁移完成状态逐项与目标比对，任何一项不满足都
# 以非零退出码结束并说明原因。
#
# 只对「启动期」错误做有限重试：连不上、超时、5xx、响应还不是完整 JSON、身份仍是旧值
# （新进程替换旧进程的瞬间）。鉴权失败（401/403）与「窗口结束后身份仍不一致」不重试。
#
# 用法（由 deploy.sh 与统一发版技能调用；本地可用假命令测试）：
#   EXPECT_RELEASE_COMMIT=<commit> EXPECT_RELEASE_SOURCE_DIGEST=<digest> \
#   HOLO_ADMIN_TOKEN=<token> bash deploy/verify-release.sh
# 可覆盖：LOCAL_BASE_URL PUBLIC_BASE_URL ADMIN_TOKEN_HEADER VERIFY_STARTUP_TIMEOUT_SECONDS
#         VERIFY_PUBLIC_TIMEOUT_SECONDS VERIFY_POLL_INTERVAL_SECONDS VERIFY_ADMIN_CHECK CURL SLEEP PYTHON
# 退出码：0 成功｜2 参数缺失｜3 本机未在时限内就绪｜4 release/status 缺失或不可读
#         5 运行版本与目标不一致｜6 公网入口未通过｜7 管理端鉴权失败｜8 迁移或管理端核验未通过
set -uo pipefail

EXPECT_COMMIT="${EXPECT_RELEASE_COMMIT:-}"
EXPECT_DIGEST="${EXPECT_RELEASE_SOURCE_DIGEST:-}"
LOCAL_BASE_URL="${LOCAL_BASE_URL:-http://127.0.0.1:8787}"
PUBLIC_BASE_URL="${PUBLIC_BASE_URL:-https://api.holoapp.cn}"
ADMIN_TOKEN="${HOLO_ADMIN_TOKEN:-}"
# required：没有凭证即失败（服务器侧用）；auto：有凭证就核、没有就明确跳过（本机侧用，服务器侧已核过）
ADMIN_CHECK="${VERIFY_ADMIN_CHECK:-required}"
ADMIN_TOKEN_HEADER="${ADMIN_TOKEN_HEADER:-x-holo-admin-token}"
STARTUP_TIMEOUT_SECONDS="${VERIFY_STARTUP_TIMEOUT_SECONDS:-90}"
PUBLIC_TIMEOUT_SECONDS="${VERIFY_PUBLIC_TIMEOUT_SECONDS:-30}"
POLL_INTERVAL_SECONDS="${VERIFY_POLL_INTERVAL_SECONDS:-2}"
CURL="${CURL:-curl}"
SLEEP="${SLEEP:-sleep}"
PYTHON="${PYTHON:-python3}"

fail() { printf '❌ [verify-release] %s\n' "$*" >&2; exit "$EXIT_CODE"; }

readonly EXIT_MISSING_TARGET=2 EXIT_NOT_READY=3 EXIT_STATUS_MISSING=4 EXIT_VERSION_MISMATCH=5
readonly EXIT_PUBLIC_FAILED=6 EXIT_ADMIN_AUTH=7 EXIT_ADMIN_CHECK=8

[ -n "$EXPECT_COMMIT" ] || { EXIT_CODE=$EXIT_MISSING_TARGET; fail "未提供目标发布 commit（EXPECT_RELEASE_COMMIT）；没有目标就无法证明版本正确"; }
[ -n "$EXPECT_DIGEST" ] || { EXIT_CODE=$EXIT_MISSING_TARGET; fail "未提供目标后端源码摘要（EXPECT_RELEASE_SOURCE_DIGEST）"; }

# 取 URL：成功时 REPLY_BODY 为正文、REPLY_CODE 为 HTTP 状态码；连不上/超时返回非零。
fetch() {
  local url="$1"
  shift
  local raw
  REPLY_BODY=""; REPLY_CODE="000"
  if ! raw="$("$CURL" -sS --max-time 10 -w '\n%{http_code}' "$@" "$url" 2>/dev/null)"; then
    return 1
  fi
  REPLY_CODE="${raw##*$'\n'}"
  REPLY_BODY="${raw%$'\n'*}"
  [ -n "$REPLY_BODY" ] || REPLY_BODY="$raw"
  case "$REPLY_CODE" in
    [0-9][0-9][0-9]) ;;
    *) REPLY_CODE="000"; return 1 ;;
  esac
  return 0
}

# 从 JSON 正文取一个字段：失败返回非零。表达式里用 d 代表解析后的对象。
json_field() {
  printf '%s' "$REPLY_BODY" | "$PYTHON" -c 'import json,sys
d = json.load(sys.stdin)
print(str(eval(sys.argv[1], {"d": d}) or ""))' "$1" 2>/dev/null
}

is_startup_error() {
  # 000 = 连不上/超时/非 HTTP 响应；5xx = 进程起来了但还没准备好
  [ "$REPLY_CODE" = "000" ] || [ "${REPLY_CODE%%[0-9][0-9]}" = "5" ]
}

# 本机：等到「健康且发布身份等于目标」为止。
# 返回 0 成功；$EXIT_NOT_READY 未在时限内健康；$EXIT_VERSION_MISMATCH 身份始终不一致。
wait_for_target_version() {
  local base_url="$1" timeout_seconds="$2" label="$3" seen_commit="-" seen_digest="-" last_code="-"
  local waited=0 ok="" commit="" digest=""
  while :; do
    if fetch "$base_url/v1/health" && [ "$REPLY_CODE" = "200" ] && [ "$(json_field 'd.get("ok")')" = "True" ]; then
      if fetch "$base_url/v1/release/status" && [ "$REPLY_CODE" = "200" ]; then
        commit="$(json_field 'd["release"]["commit"]')"
        digest="$(json_field 'd["release"]["sourceDigest"]')"
        seen_commit="$commit"; seen_digest="$digest"
        if [ "$commit" = "$EXPECT_COMMIT" ] && [ "$digest" = "$EXPECT_DIGEST" ]; then
          REPLY_SEEN_COMMIT="$seen_commit"; REPLY_SEEN_DIGEST="$seen_digest"
          return 0
        fi
        # 应答的是别的版本：可能是旧进程还没被替换，等到时限再定性
        ok="version"
      else
        ok="status"
      fi
    else
      ok="conn"; last_code="$REPLY_CODE"
    fi
    if [ "$waited" -ge "$timeout_seconds" ]; then
      REPLY_SEEN_COMMIT="$seen_commit"; REPLY_SEEN_DIGEST="$seen_digest"
      case "$ok" in
        version) return "$EXIT_VERSION_MISMATCH" ;;
        status) return "$EXIT_STATUS_MISSING" ;;
        *) return "$EXIT_NOT_READY" ;;
      esac
    fi
    "$SLEEP" "$POLL_INTERVAL_SECONDS"
    waited=$((waited + POLL_INTERVAL_SECONDS))
  done
}

# 公网与管理端：只做有限次重试的同类等待。
retry_until() {
  local timeout_seconds="$1"
  shift
  local waited=0
  while :; do
    if "$@"; then return 0; fi
    is_startup_error || return 1
    [ "$waited" -ge "$timeout_seconds" ] && return 1
    "$SLEEP" "$POLL_INTERVAL_SECONDS"
    waited=$((waited + POLL_INTERVAL_SECONDS))
  done
}

public_health_ok() {
  fetch "$PUBLIC_BASE_URL/v1/health" && [ "$REPLY_CODE" = "200" ] && [ "$(json_field 'd.get("ok")')" = "True" ]
}

admin_status_fetched() { fetch "$PUBLIC_BASE_URL/v1/admin/release/status" -H "$ADMIN_TOKEN_HEADER: $ADMIN_TOKEN"; }

printf '[verify-release] 目标版本 %s（源码摘要 %s）\n' "${EXPECT_COMMIT:0:12}" "${EXPECT_DIGEST:0:12}"

# 1) 本机：目标版本就绪
wait_for_target_version "$LOCAL_BASE_URL" "$STARTUP_TIMEOUT_SECONDS" "本机"
case $? in
  0) printf '[verify-release] 本机：目标版本已就绪\n' ;;
  "$EXIT_NOT_READY") EXIT_CODE=$EXIT_NOT_READY; fail "本机服务未在 ${STARTUP_TIMEOUT_SECONDS}s 内健康（最后状态码 ${REPLY_CODE}）；可能是启动失败或迁移失败，查看容器日志" ;;
  "$EXIT_STATUS_MISSING") EXIT_CODE=$EXIT_STATUS_MISSING; fail "本机 /v1/release/status 缺失或不可读，无法证明运行版本" ;;
  *) EXIT_CODE=$EXIT_VERSION_MISMATCH; fail "本机运行版本与目标不一致：实际 ${REPLY_SEEN_COMMIT:0:12}/${REPLY_SEEN_DIGEST:0:12}，目标 ${EXPECT_COMMIT:0:12}/${EXPECT_DIGEST:0:12}；服务健康但跑的不是这次发布的代码" ;;
esac

# 2) 公网入口
if retry_until "$PUBLIC_TIMEOUT_SECONDS" public_health_ok; then
  printf '[verify-release] 公网健康检查通过\n'
else
  EXIT_CODE=$EXIT_PUBLIC_FAILED; fail "公网健康检查未通过（状态码 ${REPLY_CODE}）；本机正常但入口未生效，检查反向代理"
fi

if wait_for_target_version "$PUBLIC_BASE_URL" "$PUBLIC_TIMEOUT_SECONDS" "公网"; then
  printf '[verify-release] 公网：入口指向目标版本\n'
else
  EXIT_CODE=$EXIT_VERSION_MISMATCH; fail "公网入口返回的版本与目标不一致或不可读：实际 ${REPLY_SEEN_COMMIT:0:12}，目标 ${EXPECT_COMMIT:0:12}"
fi

# 3) 管理端：鉴权、发布身份、迁移完成
if [ -z "$ADMIN_TOKEN" ] && [ "$ADMIN_CHECK" = "auto" ]; then
  printf '[verify-release] ℹ️ 本机未提供管理员凭证，管理端与迁移核验已由服务器侧完成，此处跳过\n'
  printf '[verify-release] ✅ 公网入口运行的版本与目标一致\n'
  exit 0
fi
[ -n "$ADMIN_TOKEN" ] || { EXIT_CODE=$EXIT_ADMIN_AUTH; fail "HOLO_ADMIN_TOKEN 未配置，无法做管理端验收"; }
if ! retry_until "$PUBLIC_TIMEOUT_SECONDS" admin_status_fetched; then
  case "$REPLY_CODE" in
    401|403) EXIT_CODE=$EXIT_ADMIN_AUTH; fail "管理端鉴权失败（${REPLY_CODE}）：管理员凭证与线上不一致" ;;
    *) EXIT_CODE=$EXIT_ADMIN_CHECK; fail "管理端发布状态不可读（状态码 ${REPLY_CODE}）" ;;
  esac
fi
[ "$REPLY_CODE" = "200" ] || { EXIT_CODE=$EXIT_ADMIN_AUTH; fail "管理端鉴权失败（${REPLY_CODE}）：管理员凭证与线上不一致"; }
ADMIN_COMMIT="$(json_field 'd["release"]["commit"]')"
ADMIN_MIGRATIONS_OK="$(json_field 'd["database"]["migrations"]["ok"]')"
ADMIN_MIGRATIONS_APPLIED="$(json_field 'd["database"]["migrations"]["applied"]')"
ADMIN_MIGRATIONS_EXPECTED="$(json_field 'd["database"]["migrations"]["expected"]')"
[ "$ADMIN_COMMIT" = "$EXPECT_COMMIT" ] || { EXIT_CODE=$EXIT_VERSION_MISMATCH; fail "管理端报告的发布 commit 与目标不一致"; }
[ "$ADMIN_MIGRATIONS_OK" = "True" ] || { EXIT_CODE=$EXIT_ADMIN_CHECK; fail "数据库迁移未全部完成或无法核对（applied=${ADMIN_MIGRATIONS_APPLIED} expected=${ADMIN_MIGRATIONS_EXPECTED}）；服务虽在应答，但不得视为发布成功"; }

printf '[verify-release] 管理端：鉴权通过、发布身份一致、迁移 %s/%s 完成\n' "$ADMIN_MIGRATIONS_APPLIED" "$ADMIN_MIGRATIONS_EXPECTED"
printf '[verify-release] ✅ 运行版本与目标一致，入口、鉴权、迁移全部核验通过\n'
exit 0
