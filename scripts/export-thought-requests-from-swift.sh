#!/bin/sh
# 重跑想法后台请求的跨端对拍（B3，2026-12-19）：iOS 测试实际编码 → 拷入后端夹具 → 后端校验器验证。
# 用法：sh scripts/export-thought-requests-from-swift.sh
# 注意：输出不要接管道（tail 会吞掉真实退出码）。
set -e
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
FIXTURE="$ROOT/HoloBackend/tests/fixtures/thought-requests-from-swift.json"
cd "$ROOT/Holo/Holo APP/Holo"
python3 BuildScripts/holo_build.py test --only HoloTests/ThoughtRequestExportTests --workers 0 --expect 1
cp /tmp/holo-thought-requests-from-swift.json "$FIXTURE"
cd "$ROOT"
node --test HoloBackend/tests/thought-swift-requests-parity.test.js
