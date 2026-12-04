#!/usr/bin/python3
# Aesthetic Guard —— 反 AI 味审美底座闸门（2026-11-24 设立）
#
# 目的：防止后续 Agent 在新页面/组件中回退到「圆体数字 + sparkles + 满屏旧白卡 + 裸阴影」模板。
# 机制：与 banned_api_guard.py 同口径——存量冻结在 aesthetic_guard_baseline.json，只减不增；
#       任何新增违例在 Xcode 构建期与 git pre-commit 期直接报错，并给出标准底座替代件。
#
# 规则（全部基于基线冻结，新代码零容忍）：
#   R1 roundedFont  ：禁新增 `design: .rounded`
#                     → 主角数字用 `Font.holoHeroNumber(size:)`，常规数字用默认无衬线 + `.monospacedDigit()`
#   R2 sparklesIcon ：禁新增 `"*sparkles*"`（豁免用户自选图标目录 CategoryIconCatalog / UnifiedIconCatalog）
#                     → AI 统一用 `HoloAIBadge` 或 `"smallcircle.filled.circle"` + `Color.holoAI`
#   R3 legacyCard   ：禁新增 `.holoCard()` / `.holoNestedCard()`（豁免 DesignSystem.swift 定义）
#                     → 默认无卡用 `HoloCardlessRow` + `HoloHairlineDivider`；仅独立实体用 `.holoSurface(.independent)`
#   R4 rawShadow    ：Views/ 与 Components/ 禁新增裸 `.shadow(`
#                     → 默认无阴影；仅真正悬浮容器用 `.holoSurface(.floating)`
#   R5 rawSystemGray：Views/ 与 Components/ 禁新增裸系统灰/系统背景色（深色模式发灰）
#                     → 改用 Color.holoToolBackground / holoToolSurface / holoInset
#   R6 unstyledFormList：Form / List 必须去系统灰底并设 listRowBackground
#   R7 toggleInkTint：Toggle 自身修饰链禁用会随深浅色翻转的文字/墨色当 tint（2026-12-04 东林实报设立）
#                     → 系统开关滑块恒为纯白，深色下轨道与滑块撞成一片；暖墨观感用 .toggleStyle(.holoPaper)
#   R8 floatingConfirmDialog：全仓禁用系统 `.confirmationDialog(`（2026-12-04 东林实报设立，零存量）
#                     → iOS 26 上系统确认菜单会变成半空浮窗且与输入框失焦竞态；统一改用
#                       .holoBottomConfirm / .holoBottomActionSheet / .unsavedChangesAlert
#                     HoloMac/ 豁免：这条治的是 iOS 26 的浮空菜单；macOS 上 .confirmationDialog 是
#                       系统原生的警示表单，正是桌面端的确认惯例
#
# 扫描范围（2026-12-05 起）：Holo/ 与 HoloMac/。此前只扫 Holo/，Mac 专属代码是盲区——东林 12-05
# 实报 Mac 版「设计不合理、不简洁」，盘点发现 Mac 目录里长满了 iPhone 版早已禁掉的 sparkles 图标、
# 逐行小圆角按钮、说明书式分区图标。存量冻结进基线，新增即红。
#
# 用法：
#   构建/CI：python3 aesthetic_guard.py
#   存量消化后收缩基线：python3 aesthetic_guard.py --update-baseline
# 真源：docs/standards/设计规范.md（2026-11-24 反 AI 味减法红线） & Holo/Components/HoloEditorialPrimitives.swift

import json
import os
import re
import sys

SCRIPT_DIR = os.path.dirname(os.path.abspath(__file__))
SRCROOT = os.environ.get("SRCROOT") or os.path.dirname(SCRIPT_DIR)
SCAN_ROOTS = [os.path.join(SRCROOT, "Holo"), os.path.join(SRCROOT, "HoloMac")]
BASELINE_PATH = os.path.join(SCRIPT_DIR, "aesthetic_guard_baseline.json")

MIN_EXPECTED_FILES = 300

SPARKLES_EXEMPT_FILES = {
    "CategoryIconCatalog.swift",
    "UnifiedIconCatalog.swift",
}
LEGACY_CARD_EXEMPT_FILES = {
    "DesignSystem.swift",
}

RULES = {
    "roundedFont": {
        "pattern": re.compile(r"design\s*:\s*\.rounded\b"),
        "advice": "主角数字改用 Font.holoHeroNumber(size:)，常规数字改用默认无衬线 + .monospacedDigit()",
    },
    "sparklesIcon": {
        "pattern": re.compile(r'"[^"\n]*sparkles[^"\n]*"'),
        "advice": "AI 标识改用 HoloAIBadge 或 smallcircle.filled.circle + Color.holoAI（禁止 sparkles）",
    },
    "legacyCard": {
        "pattern": re.compile(r"\.holo(?:Nested)?Card\s*\("),
        "advice": "默认无卡改用 HoloCardlessRow + HoloHairlineDivider；仅独立实体用 .holoSurface(.independent)",
    },
    "rawShadow": {
        "pattern": re.compile(r"\.shadow\s*\("),
        "advice": "默认无阴影；仅真正悬浮容器使用 .holoSurface(.floating)",
    },
    "rawSystemGray": {
        "pattern": re.compile(
            r"Color\s*\(\s*\.(?:(?:secondary|tertiary)?[Ss]ystem(?:Grouped)?Background|systemGray[456])\s*\)"
        ),
        "advice": "禁止裸用系统灰/系统背景色（深色模式下会发灰），改用 Color.holoToolBackground / Color.holoToolSurface / Color.holoToolInset",
    },
    "unstyledFormList": {
        "pattern": None,
        "advice": "Form / List 必须挂 .holoFormSurface()（或 .holoSheetShell()/.scrollContentBackground(.hidden)）并设置 .listRowBackground(Color.holoToolSurface)（或 Color.clear），防止深色模式露出系统灰行",
    },
    "toggleInkTint": {
        "pattern": None,
        "advice": "Toggle 禁用会随深浅色翻转的文字/墨色当 tint（系统开关滑块恒为纯白，深色下轨道与滑块撞成一片）——暖墨观感用 .toggleStyle(.holoPaper)，彩色开关用 .holoPrimary / Color.holoToolAction",
    },
    "floatingConfirmDialog": {
        "pattern": re.compile(r"\.confirmationDialog\s*\("),
        "advice": "iOS 26 上系统 .confirmationDialog 会变成半空浮窗且与输入框失焦竞态——二元确认改用 .holoBottomConfirm(...)，多选项操作改用 .holoBottomActionSheet(...)，抽屉未保存退出改用 .unsavedChangesAlert(...)（列表行/卡片内传 presentation: .sheet）",
    },
}

FORM_LIST_RE = re.compile(r"^\s*(?:Form|List)\s*(?:\(|\{)")
TOGGLE_START_RE = re.compile(r"(?<![A-Za-z0-9_.])Toggle\s*\(")
INK_TINT_RE = re.compile(
    r"\.tint\s*\([^\n]*\b(?:holoToolText|holoInkDeep|holoAlmanacInk|holoTextPrimary)\b(?!Secondary)"
    r"|\.tint\s*\(\s*\.primary\s*\)"
)


def bracket_delta(line):
    """一行里括号/花括号的净增量（忽略字符串字面量内的字符）。"""
    delta = 0
    in_str = False
    escaped = False
    for ch in line:
        if escaped:
            escaped = False
        elif ch == "\\":
            escaped = True
        elif ch == '"':
            in_str = not in_str
        elif not in_str:
            if ch in "({[":
                delta += 1
            elif ch in ")}]":
                delta -= 1
    return delta


def toggle_chain_window(code_lines, idx):
    """返回 Toggle 自身表达式 + 紧随其后的 . 修饰链的行窗口 [idx, end)。"""
    n = len(code_lines)
    depth = 0
    end = idx
    while end < min(n, idx + 60):
        depth += bracket_delta(code_lines[end])
        end += 1
        if depth <= 0:
            break
    while end < n and code_lines[end].lstrip().startswith("."):
        modifier_depth = 0
        while end < n:
            modifier_depth += bracket_delta(code_lines[end])
            end += 1
            if modifier_depth <= 0:
                break
    return end


def count_ink_tinted_toggles(code_lines):
    """检查 Toggle 自身修饰链里用会随深浅色翻转的文字/墨色当 tint 的数量。"""
    cnt = 0
    for idx, ln in enumerate(code_lines):
        if TOGGLE_START_RE.search(ln):
            window = "\n".join(code_lines[idx : toggle_chain_window(code_lines, idx)])
            if INK_TINT_RE.search(window):
                cnt += 1
    return cnt


def count_unstyled_form_lists(code_lines):
    """检查非 #Preview 代码中未去灰的 Form / List 数量。"""
    cnt = 0
    in_preview = False
    n = len(code_lines)
    for idx, ln in enumerate(code_lines):
        if ln.lstrip().startswith("#Preview"):
            in_preview = True
        if in_preview:
            continue
        if FORM_LIST_RE.match(ln):
            window = "\n".join(code_lines[idx : min(n, idx + 180)])
            has_scb = (
                ".scrollContentBackground(.hidden)" in window
                or ".holoSheetShell()" in window
                or ".holoFormSurface()" in window
            )
            has_lrb = ".listRowBackground(" in window
            # macOS 原生边栏（.sidebar 样式）自带系统材质与选中高亮，
            # 不存在「系统灰底」问题，也不需要逐行设底色
            native_mac_sidebar = ".listStyle(.sidebar)" in window
            if (not has_scb or not has_lrb) and not native_mac_sidebar:
                cnt += 1
    return cnt


def strip_line_comment(line):
    """简单去掉 // 行尾注释（保留字符串字面量内的 //）。"""
    in_str = False
    escaped = False
    i = 0
    while i < len(line):
        ch = line[i]
        if escaped:
            escaped = False
        elif ch == "\\":
            escaped = True
        elif ch == '"':
            in_str = not in_str
        elif not in_str and ch == "/" and i + 1 < len(line) and line[i + 1] == "/":
            return line[:i]
        i += 1
    return line


def collect_findings():
    findings = {k: {} for k in RULES}
    total = 0
    swift_files = []
    for scan_root in SCAN_ROOTS:
        for root, _dirs, files in os.walk(scan_root):
            for fn in sorted(files):
                if fn.endswith(".swift"):
                    swift_files.append(os.path.join(root, fn))
    for path in swift_files:
        fn = os.path.basename(path)
        rel = os.path.relpath(path, SRCROOT)
        total += 1
        try:
            with open(path, encoding="utf-8") as fp:
                lines = fp.read().split("\n")
        except OSError:
            return None

        code_lines = [strip_line_comment(ln) for ln in lines]
        # HoloMac/ 整个目录都是界面代码：裸阴影 / 裸系统灰 / 未去灰的列表同样在这里冻结
        in_ui_dir = (rel.startswith("Holo/Views/") or rel.startswith("Holo/Components/")
                     or rel.startswith("HoloMac/"))

        for rule_name, cfg in RULES.items():
            if rule_name == "sparklesIcon" and fn in SPARKLES_EXEMPT_FILES:
                continue
            if rule_name == "legacyCard" and fn in LEGACY_CARD_EXEMPT_FILES:
                continue
            if rule_name == "floatingConfirmDialog" and rel.startswith("HoloMac/"):
                continue
            if rule_name in ("rawShadow", "rawSystemGray", "unstyledFormList") and not in_ui_dir:
                continue
            if rule_name == "unstyledFormList":
                cnt = count_unstyled_form_lists(code_lines)
            elif rule_name == "toggleInkTint":
                cnt = count_ink_tinted_toggles(code_lines)
            else:
                pat = cfg["pattern"]
                cnt = sum(len(pat.findall(ln)) for ln in code_lines)
            if cnt:
                findings[rule_name][rel] = cnt

    if total < MIN_EXPECTED_FILES:
        return None
    return findings


def main():
    update_baseline = "--update-baseline" in sys.argv
    findings = collect_findings()
    if findings is None:
        print(
            "error: Aesthetic Guard 扫描异常（文件数过少或读取失败）——闸门失效按失败处理（fail-closed）",
            file=sys.stderr,
        )
        sys.exit(1)

    if update_baseline:
        with open(BASELINE_PATH, "w", encoding="utf-8") as fp:
            json.dump(findings, fp, ensure_ascii=False, indent=2, sort_keys=True)
            fp.write("\n")
        summary = ", ".join(
            f"{k}:{sum(v.values())}" for k, v in sorted(findings.items())
        )
        print(f"Aesthetic Guard: 基线已更新（{summary}）")
        return

    if not os.path.exists(BASELINE_PATH):
        print(
            "error: Aesthetic Guard 基线文件缺失，请先运行 --update-baseline 建立（fail-closed）",
            file=sys.stderr,
        )
        sys.exit(1)

    try:
        with open(BASELINE_PATH, encoding="utf-8") as fp:
            baseline = json.load(fp)
    except (OSError, ValueError):
        print("error: Aesthetic Guard 基线文件损坏（fail-closed）", file=sys.stderr)
        sys.exit(1)

    errors = []
    for rule_name, file_counts in findings.items():
        rule_base = baseline.get(rule_name, {})
        advice = RULES[rule_name]["advice"]
        for rel, count in sorted(file_counts.items()):
            allowed = rule_base.get(rel, 0)
            if count > allowed:
                errors.append(
                    f"error: {rel} 命中审美闸门 [{rule_name}] {count} 处（基线豁免 {allowed} 处）——新增违例。"
                    f"{advice}（真源：docs/standards/设计规范.md 2026-11-24 反 AI 味减法红线）"
                )

    if errors:
        for e in errors:
            print(e, file=sys.stderr)
        sys.exit(1)

    summary = ", ".join(
        f"{k}:{sum(v.values())}" for k, v in sorted(findings.items())
    )
    print(f"Aesthetic Guard: 0 新增违例（存量基线内：{summary}）")


if __name__ == "__main__":
    main()
