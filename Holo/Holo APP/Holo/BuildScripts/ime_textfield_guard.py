#!/usr/bin/python3
# IME TextField Guard —— 中文拼音输入法防中断守门（2026-12-30 设立）
#
# 病（iOS + macOS 双端实锤）：
#   在 TextField 同级 HStack 内用 `if !text.isEmpty { Button ... }` 条件增删清空按钮，
#   敲下中文首字的第一个拼音字母时（例如「为什么」的 `w`），text 从空变非空瞬间插入按钮、
#   挤压 TextField 宽度并触发结构重排，系统输入法被迫中断组字，首字母被落定为英文 `w`，
#   后面的 `eishenme` 才进入正常中文选词。
#
# 规则：
#   R1 全库（Holo/ 与 HoloMac/）禁止在 TextField 紧邻区域用 `if !<boundVar>.isEmpty` 条件挂载清空按钮；
#      必须改用常驻占位组件 `HoloFieldClearButton`（或常驻 Button + opacity/allowsHitTesting/disabled）。
#   R2 目录读不到 → fail-closed。

import os
import re
import sys

SRCROOT = os.environ.get("SRCROOT", "") or os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
SCAN_ROOTS = [os.path.join(SRCROOT, "Holo"), os.path.join(SRCROOT, "HoloMac")]

TEXTFIELD_BINDING_RE = re.compile(r"TextField\s*\([^)]*?\btext:\s*\$([a-zA-Z0-9_.]+)", re.S)
IF_NON_EMPTY_RE = re.compile(r"^\s*if\s+!([a-zA-Z0-9_.]+)\.isEmpty\b")
CLEAR_ASSIGN_RE = re.compile(r'=\s*""')


def scan_file(path):
    violations = []
    try:
        with open(path, encoding="utf-8") as fp:
            lines = fp.read().splitlines()
    except OSError:
        return None

    for i, line in enumerate(lines):
        code = line.split("//", 1)[0]
        m = IF_NON_EMPTY_RE.search(code)
        if not m:
            continue
        cond_var = m.group(1)
        before = "\n".join(lines[max(0, i - 35):i])
        bound_vars = set(TEXTFIELD_BINDING_RE.findall(before))
        if cond_var not in bound_vars:
            continue
        after = "\n".join(lines[i:min(len(lines), i + 14)])
        has_clear_button = (
            "Button" in after
            and ("xmark.circle" in after or CLEAR_ASSIGN_RE.search(after))
        )
        if has_clear_button:
            violations.append((i + 1, line.strip()))
    return violations


def main():
    total_files = 0
    all_violations = []
    for scan_root in SCAN_ROOTS:
        if not os.path.isdir(scan_root):
            print(f"error: IME TextField Guard: 目录不存在 {scan_root}", file=sys.stderr)
            return 1
        for root, _dirs, files in os.walk(scan_root):
            for fn in sorted(files):
                if not fn.endswith(".swift"):
                    continue
                total_files += 1
                path = os.path.join(root, fn)
                res = scan_file(path)
                if res is None:
                    print(f"error: IME TextField Guard: 无法读取 {path}", file=sys.stderr)
                    return 1
                if res:
                    rel = os.path.relpath(path, SRCROOT)
                    for lineno, snippet in res:
                        all_violations.append((rel, lineno, snippet))

    if all_violations:
        for rel, lineno, snippet in all_violations:
            print(
                f"{rel}:{lineno}: error: TextField 旁禁止用 `{snippet}` 条件插拔清空按钮（会打断中文拼音首字组字）。"
                "请改用常驻占位组件 HoloFieldClearButton。",
                file=sys.stderr,
            )
        return 1

    print(f"IME TextField Guard: OK ({total_files} Swift files scanned, 0 violations)")
    return 0


if __name__ == "__main__":
    sys.exit(main())
