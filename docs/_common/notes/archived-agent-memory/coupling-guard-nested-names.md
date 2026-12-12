---
name: coupling-guard-nested-names
description: BuildScripts/coupling_guard.py 按类型名匹配，Views/ 下新增常见短名嵌套类型（Kind/Mode/Phase）会被误判为跨层耦合
metadata:
  type: project
---

coupling_guard.py 是按「类型名」做文本匹配的，在 Views/Finance 里新增 `enum Kind` 这类嵌套短名，会让 Models/Data/Utils 里所有用到 `Kind` 的文件被算成「依赖 Views/Finance」，基线从 0 跳到 12。

**Why:** 2026-11-30 账本风格统一时，`FinanceMonthReadout.Kind` 触发了 Models→Views/Finance 的新增耦合报错，改名为 `ReadoutKind` 后消失。

**How to apply:** 在 Views/ 下新建嵌套类型时，用带前缀的独特名字（`ReadoutKind` 而不是 `Kind`/`Mode`/`Style`/`Phase`）。改完 UI 后可以不跑 xcodebuild，直接跑 `python3 BuildScripts/{aesthetic_guard,banned_api_guard,coupling_guard}.py` 做低成本自检，再加上 `xcrun swiftc -parse <file>` 查语法。
