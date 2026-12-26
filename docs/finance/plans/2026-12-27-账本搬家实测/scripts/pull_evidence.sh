#!/usr/bin/env bash
# 从专属模拟器拉回夜测证据（App Documents/LedgerNight/）到本目录 evidence/
# 用法：./pull_evidence.sh [UDID]
set -euo pipefail
UDID="${1:-6ACB6149-B291-45FA-8AB8-EE9E7E4E96E9}"
HERE="$(cd "$(dirname "$0")" && pwd)"
DEST="$HERE/../evidence"
mkdir -p "$DEST"
CONTAINER="$(xcrun simctl get_app_container "$UDID" com.holo.Holo data)"
SRC="$CONTAINER/Documents/LedgerNight"
if [[ ! -d "$SRC" ]]; then echo "没有找到证据目录：$SRC"; exit 1; fi
rsync -a --exclude 'scale_*.csv' --exclude 'kill_1200.csv' "$SRC/" "$DEST/"
# 大样本 CSV 只记录文件名与大小，不拷贝（原始大文件留在模拟器沙盒）
( ls -la "$SRC" | grep -E 'scale_|kill_1200' || true ) > "$DEST/_large_files.txt"
echo "证据已同步到 ${DEST}（$(ls "$DEST" | wc -l | tr -d ' ') 个文件）"
