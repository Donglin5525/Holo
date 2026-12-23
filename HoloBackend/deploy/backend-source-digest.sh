#!/usr/bin/env bash
# 后端源码摘要（2026-12-22 P1-04）：一份代码一个指纹，本地与服务器用同一算法各算一次再比对。
#
# 覆盖 HoloBackend 下 git 已跟踪与未跟踪（未被忽略）的全部文件，排除依赖、生产密钥与数据库目录。
# 发布允许工作区有未提交改动，所以 Git 提交号不足以证明「容器跑的是哪份代码」；本摘要是
# 发版核验的比对依据。
#
# 用法：bash backend-source-digest.sh <仓库根目录> [后端目录名，默认 HoloBackend]
set -euo pipefail

REPO_DIR="${1:?用法: backend-source-digest.sh <仓库根目录> [后端目录名]}"
BACKEND_DIR="${2:-HoloBackend}"
cd "$REPO_DIR"

sha256_of_stdin() {
  if command -v sha256sum >/dev/null 2>&1; then sha256sum | awk '{print $1}'
  else shasum -a 256 | awk '{print $1}'; fi
}

git ls-files --cached --others --exclude-standard -- "$BACKEND_DIR" 2>/dev/null \
  | LC_ALL=C sort \
  | while IFS= read -r relative_path; do
      case "$relative_path" in
        "$BACKEND_DIR"/node_modules/*|"$BACKEND_DIR"/deploy/.env.production*|"$BACKEND_DIR"/deploy/data/*) continue ;;
      esac
      [ -f "$relative_path" ] || continue
      if command -v sha256sum >/dev/null 2>&1; then
        file_hash="$(sha256sum "$relative_path" | awk '{print $1}')"
      else
        file_hash="$(shasum -a 256 "$relative_path" | awk '{print $1}')"
      fi
      printf '%s  %s\n' "$file_hash" "$relative_path"
    done | sha256_of_stdin
