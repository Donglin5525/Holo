#!/usr/bin/python3
"""Swipe Back Guard —— 多级页右滑返回永久守门（2026-12-18 设立，铁律）

病（2026-09-16 / 2026-10-09 / 2026-12-18 多轮复发）：
  外层容器或 NavigationStack 外部挂载 `.swipeBackToDismiss` 时，SwiftUI 会将其包进单子视图
  PlatformViewHost；手势层与内层导航栈成为兄弟层级，既看不到内层 push，iOS 17 上还会直接
  吞掉左缘触摸，导致三级页右滑时越级直接关回首页。此外，隐藏系统导航栏的推入页若漏挂返回手势，
  或接管型推入页继续推入更深页面却未门控 `isEnabled`，也会破坏逐层返回。

四条铁律：
  R1：严禁把 `.swipeBackToDismiss` / `.holoEdgeSwipeBack` 直接挂在 `NavigationStack { ... }` 外部
      （存量仅允许白名单内显式 `isEnabled:` 门控且在途中的文件）。
  R2：严禁把 `.swipeBackToDismiss` 挂在内部包含非模态 `NavigationStack`（或直接渲染自带
      `NavigationStack` 子视图）的外层容器（`ZStack`/`VStack` 等）上。
  R3：任何通过 `NavigationLink` / `.navigationDestination` 推入、且无条件隐藏系统导航栏的页面，
      定义文件必须显式挂载 `.swipeBackToDismiss` 或 `.holoEdgeSwipeBack`。
  R4：带 `ignoreNavigationStack`（非字面量 `false`）的接管型页面，若自身还通过
      `.navigationDestination(item:/isPresented:)` 继续推入子页，必须用 `isEnabled:` 显式绑定并
      覆盖全部子页状态，禁止无门控或恒为 `true`。

红线真源：docs/standards/quality-redlines.md §9
"""

import argparse
import os
import re
import sys

DEFAULT_SRCROOT = os.environ.get("SRCROOT") or os.path.dirname(os.path.dirname(os.path.abspath(__file__)))

MIN_EXPECTED_FILES = 50
MIN_EXPECTED_SWIPE_CALLS = 20

# R1 存量白名单：只允许确实有显式 `isEnabled:` 门控的在途文件；非白名单或无门控一律拦截
OUTSIDE_NAV_WHITELIST = {
    "Views/Health/HealthView.swift": "在途修改中且已显式用 isEnabled: selectedMetric == nil && !showBodyLoad && bodyLoadThoughtTag == nil 门控；后续合并时可顺手移入 NavigationStack 内",
}

# R2 / R3 / R4 保持零白名单（新增一律修，不加白名单）
OUTER_CONTAINER_WHITELIST = {}
HIDDEN_NAV_WHITELIST = {}

CONTAINER_NAMES = ("ZStack", "VStack", "HStack", "Group", "GeometryReader", "AnyView", "ScrollView")
MODAL_MODIFIERS = ("sheet", "fullScreenCover", "popover", "inspector", "confirmationDialog", "alert")
PUSH_CONTAINER_NAMES = ("NavigationLink",)
PUSH_MODIFIER_NAMES = ("navigationDestination",)
SWIPE_MODIFIERS = ("swipeBackToDismiss", "holoEdgeSwipeBack")

STRUCT_VIEW_RE = re.compile(r"\bstruct\s+([A-Z][A-Za-z0-9_]*)\s*(?:<[^>]+>)?\s*:\s*[^{]*\bView\b[^{]*\{")
PROP_DECL_RE = re.compile(r"(?:private\s+|fileprivate\s+|internal\s+|public\s+)?var\s+([a-z_][A-Za-z0-9_]*)\s*:\s*some\s+View\s*\{")
FUNC_VIEW_RE = re.compile(r"(?:private\s+|fileprivate\s+|internal\s+|public\s+)?func\s+([a-z_][A-Za-z0-9_]*)\s*\([^)]*\)\s*->\s*(?:some\s+View|AnyView)\s*\{")
VIEW_CALL_RE = re.compile(r"\b([A-Z][A-Za-z0-9_]*)\s*(?:\(|\{)")
HIDDEN_NAV_PATTERNS = (
    re.compile(r"\.navigationBarBackButtonHidden\s*\(\s*true\s*\)"),
    re.compile(r"\.navigationBarHidden\s*\(\s*true\s*\)"),
    re.compile(r"\.toolbar\s*\(\s*\.hidden\s*,\s*for\s*:\s*\.navigationBar\s*\)"),
)


def strip_comments_and_strings(src):
    """剥离注释与字符串字面量，同时保留换行符以保持行号完全一致。"""
    out = []
    i = 0
    n = len(src)
    while i < n:
        ch = src[i]
        if src[i : i + 2] == "//":
            while i < n and src[i] != "\n":
                out.append(" ")
                i += 1
        elif src[i : i + 2] == "/*":
            out.append("  ")
            i += 2
            depth = 1
            while i < n and depth > 0:
                if src[i : i + 2] == "/*":
                    depth += 1
                    out.append("  ")
                    i += 2
                elif src[i : i + 2] == "*/":
                    depth -= 1
                    out.append("  ")
                    i += 2
                else:
                    out.append("\n" if src[i] == "\n" else " ")
                    i += 1
        elif src[i : i + 3] == '"""':
            out.append("   ")
            i += 3
            while i < n and src[i : i + 3] != '"""':
                if src[i] == "\\" and i + 1 < n:
                    out.append("\n" if src[i + 1] == "\n" else "  ")
                    i += 2
                else:
                    out.append("\n" if src[i] == "\n" else " ")
                    i += 1
            if i < n:
                out.append("   ")
                i += 3
        elif ch == '"':
            out.append(" ")
            i += 1
            while i < n and src[i] != '"':
                if src[i] == "\\" and i + 1 < n:
                    out.append("\n" if src[i + 1] == "\n" else "  ")
                    i += 2
                else:
                    out.append("\n" if src[i] == "\n" else " ")
                    i += 1
            if i < n:
                out.append(" ")
                i += 1
        else:
            out.append(ch)
            i += 1
    return "".join(out)


def strip_platform_branches_and_previews(code):
    """剥离仅 macOS / !UIKit 分支及 #Preview 块（保留换行符），避免非 iOS 路径和括号失衡干扰。"""
    lines = code.splitlines(keepends=True)
    # 栈元素: [active_keep_bool, seen_else_bool, kind]
    # kind: 'mac_only' (drop if, keep else) | 'ios_only' (keep if, drop else) | 'other' (keep all)
    stack = []
    out_lines = []
    for line in lines:
        stripped = line.strip()
        if stripped.startswith("#if "):
            cond = stripped[4:].strip()
            if cond in ("os(macOS)", "!canImport(UIKit)"):
                stack.append([False, False, "mac_only"])
            elif cond in ("os(iOS)", "!os(macOS)", "canImport(UIKit)"):
                stack.append([True, False, "ios_only"])
            else:
                stack.append([True, False, "other"])
            out_lines.append("\n" if line.endswith("\n") else "")
            continue
        if stripped == "#else" and stack:
            top = stack[-1]
            top[1] = True
            if top[2] == "mac_only":
                top[0] = True
            elif top[2] == "ios_only":
                top[0] = False
            out_lines.append("\n" if line.endswith("\n") else "")
            continue
        if stripped.startswith("#elseif ") and stack:
            top = stack[-1]
            cond = stripped[8:].strip()
            if top[2] == "mac_only" and cond in ("os(iOS)", "canImport(UIKit)"):
                top[0] = True
            elif top[2] == "ios_only":
                top[0] = False
            out_lines.append("\n" if line.endswith("\n") else "")
            continue
        if stripped == "#endif" and stack:
            stack.pop()
            out_lines.append("\n" if line.endswith("\n") else "")
            continue

        keep = all(item[0] for item in stack)
        if keep:
            out_lines.append(line)
        else:
            out_lines.append("\n" if line.endswith("\n") else "")

    cleaned = "".join(out_lines)
    # 剥离 #Preview { ... }
    chars = list(cleaned)
    for m in re.finditer(r"#Preview\b", cleaned):
        pos = m.end()
        while pos < len(chars) and chars[pos] in " \t\n\r":
            pos += 1
        if pos < len(chars) and chars[pos] == "{":
            end = walk_brace_block(cleaned, pos)
            if end != -1:
                for k in range(m.start(), end + 1):
                    if chars[k] != "\n":
                        chars[k] = " "
    return "".join(chars)


def walk_brace_block(s, open_idx):
    if open_idx >= len(s) or s[open_idx] != "{":
        return -1
    depth = 1
    i = open_idx + 1
    n = len(s)
    while i < n and depth > 0:
        if s[i] == "{":
            depth += 1
        elif s[i] == "}":
            depth -= 1
        i += 1
    return i - 1 if depth == 0 else -1


def walk_paren_block(s, open_idx):
    if open_idx >= len(s) or s[open_idx] != "(":
        return -1
    depth = 1
    i = open_idx + 1
    n = len(s)
    while i < n and depth > 0:
        if s[i] == "(":
            depth += 1
        elif s[i] == ")":
            depth -= 1
        i += 1
    return i - 1 if depth == 0 else -1


def skip_ws_and_directives(s, idx):
    n = len(s)
    while idx < n:
        while idx < n and s[idx] in " \t\n\r":
            idx += 1
        if idx < n and s[idx] == "#":
            nl = s.find("\n", idx)
            if nl == -1:
                return n
            idx = nl + 1
            continue
        break
    return idx


def walk_chained_modifiers(s, after_brace_idx):
    """从紧接在 `}` 后的位置开始，收集所有串联修饰符 `(ident, ident_idx, args_text, end_idx)`。"""
    mods = []
    cur = after_brace_idx
    n = len(s)
    while cur < n:
        cur = skip_ws_and_directives(s, cur)
        if cur >= n or s[cur] != ".":
            break
        cur += 1
        cur = skip_ws_and_directives(s, cur)
        ident_start = cur
        while cur < n and (s[cur].isalnum() or s[cur] == "_"):
            cur += 1
        ident = s[ident_start:cur]
        if not ident:
            break
        args_text = ""
        cur_ws = skip_ws_and_directives(s, cur)
        if cur_ws < n and s[cur_ws] == "(":
            p_end = walk_paren_block(s, cur_ws)
            if p_end == -1:
                break
            args_text = s[cur_ws + 1 : p_end]
            cur = p_end + 1
        else:
            cur = cur_ws
        # 吞掉所有尾闭包 `{ ... }`（含 label:/onDismiss: 等多尾闭包）
        while True:
            nxt = skip_ws_and_directives(s, cur)
            if nxt < n and s[nxt] == "{":
                b_end = walk_brace_block(s, nxt)
                if b_end == -1:
                    break
                if not args_text:
                    args_text = s[nxt : b_end + 1]
                cur = b_end + 1
                # 多尾闭包可能以 `label: { ... }` 出现，这里简单跳过空白后继续看下一个 identifier: {
                probe = skip_ws_and_directives(s, cur)
                if probe < n and s[probe].isalpha():
                    p2 = probe
                    while p2 < n and (s[p2].isalnum() or s[p2] == "_"):
                        p2 += 1
                    p2 = skip_ws_and_directives(s, p2)
                    if p2 < n and s[p2] == ":":
                        p3 = skip_ws_and_directives(s, p2 + 1)
                        if p3 < n and s[p3] == "{":
                            cur = p3
                            continue
            else:
                break
        mods.append((ident, ident_start, args_text, cur))
    return mods


def strip_modal_closures(block):
    """抹除 `.sheet` / `.fullScreenCover` / `.popover` / `.inspector` / `.confirmationDialog` 的闭包体。"""
    chars = list(block)
    pattern = re.compile(r"\.\s*(" + "|".join(MODAL_MODIFIERS) + r")\s*(?:\(|\{)")
    pos = 0
    while pos < len(block):
        m = pattern.search(block, pos)
        if not m:
            break
        cur = m.end() - 1
        if block[cur] == "(":
            p_end = walk_paren_block(block, cur)
            if p_end == -1:
                pos = m.end()
                continue
            cur = p_end + 1
        while True:
            nxt = skip_ws_and_directives(block, cur)
            if nxt < len(block) and block[nxt] == "{":
                b_end = walk_brace_block(block, nxt)
                if b_end == -1:
                    break
                for k in range(nxt, b_end + 1):
                    if chars[k] != "\n":
                        chars[k] = " "
                cur = b_end + 1
                probe = skip_ws_and_directives(block, cur)
                if probe < len(block) and block[probe].isalpha():
                    p2 = probe
                    while p2 < len(block) and (block[p2].isalnum() or block[p2] == "_"):
                        p2 += 1
                    p2 = skip_ws_and_directives(block, p2)
                    if p2 < len(block) and block[p2] == ":":
                        p3 = skip_ws_and_directives(block, p2 + 1)
                        if p3 < len(block) and block[p3] == "{":
                            cur = p3
                            continue
            else:
                break
        pos = cur
    return "".join(chars)


def strip_push_closures(block):
    """抹除 `NavigationLink { ... }` 与 `.navigationDestination(...) { ... }` 推入目的地闭包，避免把 push 目标误判为内联子视图。"""
    chars = list(block)
    for kw_pat in (re.compile(r"\bNavigationLink\b"), re.compile(r"\.\s*navigationDestination\b")):
        for _ks, open_b, close_b in find_block_expressions(block, kw_pat):
            for k in range(open_b, close_b + 1):
                if chars[k] != "\n":
                    chars[k] = " "
    return "".join(chars)


def extract_body_non_modal_text(struct_body, helpers):
    """提取 struct 内 `var body: some View`（含单跳同文件非模态辅助属性/方法）的有效代码。"""
    m = re.search(r"\bvar\s+body\s*:\s*some\s+View\s*\{", struct_body)
    if not m:
        return ""
    end_b = walk_brace_block(struct_body, m.end() - 1)
    if end_b == -1:
        return ""
    body_text = strip_modal_closures(struct_body[m.end() : end_b])
    expanded = expand_single_hop(body_text, helpers)
    return strip_modal_closures(expanded)


def line_of(s, idx):
    return s[:idx].count("\n") + 1


def find_block_expressions(s, keyword_pattern):
    """匹配 `<keyword> (...) { ... }` 或 `<keyword> { ... }`，返回 `(kw_start, open_brace, close_brace)`。"""
    out = []
    for m in keyword_pattern.finditer(s):
        pos = skip_ws_and_directives(s, m.end())
        if pos < len(s) and s[pos] == "(":
            p_end = walk_paren_block(s, pos)
            if p_end == -1:
                continue
            pos = skip_ws_and_directives(s, p_end + 1)
        if pos < len(s) and s[pos] == "{":
            b_end = walk_brace_block(s, pos)
            if b_end != -1:
                out.append((m.start(), pos, b_end))
    return out


def extract_view_structs(s):
    """返回 `(struct_name, struct_start, open_brace, close_brace)`。"""
    out = []
    for m in STRUCT_VIEW_RE.finditer(s):
        open_b = m.end() - 1
        close_b = walk_brace_block(s, open_b)
        if close_b != -1:
            out.append((m.group(1), m.start(), open_b, close_b))
    return out


def extract_same_file_helpers(s):
    """提取文件内 `var foo: some View { ... }` 与 `func foo(...) -> some View { ... }` 文本映射。"""
    helpers = {}
    for m in PROP_DECL_RE.finditer(s):
        end_b = walk_brace_block(s, m.end() - 1)
        if end_b != -1:
            helpers[m.group(1)] = s[m.end() : end_b]
    for m in FUNC_VIEW_RE.finditer(s):
        end_b = walk_brace_block(s, m.end() - 1)
        if end_b != -1:
            helpers[m.group(1)] = s[m.end() : end_b]
    return helpers


def parse_swipe_args(args_text):
    """解析 `.swipeBackToDismiss(...)` 顶层命名参数 `isEnabled` 与 `ignoreNavigationStack`。"""
    params = {}
    depth_p = 0
    depth_b = 0
    depth_s = 0
    parts = []
    start = 0
    for i, ch in enumerate(args_text):
        if ch == "(":
            depth_p += 1
        elif ch == ")":
            depth_p -= 1
        elif ch == "{":
            depth_b += 1
        elif ch == "}":
            depth_b -= 1
        elif ch == "[":
            depth_s += 1
        elif ch == "]":
            depth_s -= 1
        elif ch == "," and depth_p == 0 and depth_b == 0 and depth_s == 0:
            parts.append(args_text[start:i].strip())
            start = i + 1
    tail = args_text[start:].strip()
    if tail:
        parts.append(tail)
    for part in parts:
        if ":" in part:
            k, v = part.split(":", 1)
            params[k.strip()] = v.strip()
    return params


def collect_swift_files(srcroot):
    scan_dirs = [
        os.path.join(srcroot, "Holo", "Views"),
        os.path.join(srcroot, "Holo", "Components"),
    ]
    files = []
    for d in scan_dirs:
        if not os.path.isdir(d):
            continue
        for dp, _, fns in os.walk(d):
            for fn in sorted(fns):
                if fn.endswith(".swift"):
                    files.append(os.path.join(dp, fn))
    return sorted(files)


def expand_single_hop(block_text, helpers):
    """展开容器内引用的同文件 View 辅助属性/方法（单跳，避免递归）。"""
    extra = [block_text]
    for name, body in helpers.items():
        if re.search(r"\b" + re.escape(name) + r"\b", block_text):
            extra.append(body)
    return "\n".join(extra)


def check_repo(srcroot):
    files = collect_swift_files(srcroot)
    if len(files) < MIN_EXPECTED_FILES:
        print(
            f"error: Swipe Back Guard 失败闭环触发——仅扫到 {len(files)} 个文件（预期至少 {MIN_EXPECTED_FILES} 个），"
            f"请检查 SRCROOT={srcroot!r}",
            file=sys.stderr,
        )
        return 1

    holo_root = os.path.join(srcroot, "Holo")
    parsed_files = []
    swipe_call_count = 0
    views_owning_nav_stack = set()
    view_definitions = {}  # view_name -> list of (rel_path, cleaned_code, struct_slice)

    for path in files:
        try:
            raw = open(path, encoding="utf-8").read()
        except OSError as exc:
            print(f"error: 无法读取 {path}: {exc}", file=sys.stderr)
            return 1
        rel = os.path.relpath(path, holo_root)
        stripped = strip_platform_branches_and_previews(strip_comments_and_strings(raw))
        swipe_call_count += len(re.findall(r"\.(?:swipeBackToDismiss|holoEdgeSwipeBack)\b", stripped))
        helpers = extract_same_file_helpers(stripped)
        structs = extract_view_structs(stripped)
        for vname, s_start, open_b, close_b in structs:
            struct_body = stripped[open_b : close_b + 1]
            view_definitions.setdefault(vname, []).append((rel, stripped, struct_body))
            body_non_modal = extract_body_non_modal_text(struct_body, helpers)
            has_nav = bool(re.search(r"\bNavigationStack\b", body_non_modal))
            has_push = bool(re.search(r"\b(?:NavigationLink|navigationDestination)\b", body_non_modal))
            if has_nav and has_push:
                views_owning_nav_stack.add(vname)
        parsed_files.append((rel, stripped, helpers, structs))

    if swipe_call_count < MIN_EXPECTED_SWIPE_CALLS:
        print(
            f"error: Swipe Back Guard 失败闭环触发——仅扫到 {swipe_call_count} 处右滑手势调用"
            f"（预期至少 {MIN_EXPECTED_SWIPE_CALLS} 处）",
            file=sys.stderr,
        )
        return 1

    violations = []
    matched_r1_whitelist = set()

    # R1 & R2
    nav_re = re.compile(r"\bNavigationStack\b")
    container_re = re.compile(r"\b(" + "|".join(CONTAINER_NAMES) + r")\b")

    for rel, code, helpers, _structs in parsed_files:
        # R1：禁止将手势直接挂在 NavigationStack { ... } 外侧
        for kw_start, open_b, close_b in find_block_expressions(code, nav_re):
            nav_inner = strip_modal_closures(code[open_b : close_b + 1])
            nav_has_push = bool(re.search(r"\b(?:NavigationLink|navigationDestination)\b", nav_inner))
            mods = walk_chained_modifiers(code, close_b + 1)
            for ident, ident_idx, args_text, _end_idx in mods:
                if ident not in SWIPE_MODIFIERS:
                    continue
                # holoEdgeSwipeBack 用于无 push 的 fullScreenCover 导航栏容器（本身无 NavigationStack 让位逻辑）；
                # 若该 NavigationStack 内存在 NavigationLink/navigationDestination，则同样拦截。
                if ident == "holoEdgeSwipeBack" and not nav_has_push:
                    continue
                ln = line_of(code, ident_idx)
                if rel in OUTSIDE_NAV_WHITELIST and "isEnabled:" in args_text:
                    matched_r1_whitelist.add(rel)
                else:
                    violations.append(
                        f"error: [SwipeBackGuard R1] {rel}:{ln} 禁止将 `.{ident}` 挂在 NavigationStack 外部；"
                        "请改挂到 NavigationStack 内部根内容上（使响应链让位生效）"
                    )

        # R2：禁止外层容器挂 `.swipeBackToDismiss` 包裹含非模态 NavigationStack 的子树或子视图
        for _kw_start, open_b, close_b in find_block_expressions(code, container_re):
            mods = walk_chained_modifiers(code, close_b + 1)
            swipe_mod = next((m for m in mods if m[0] == "swipeBackToDismiss"), None)
            if not swipe_mod:
                continue
            if rel in OUTER_CONTAINER_WHITELIST:
                continue
            ln = line_of(code, swipe_mod[1])
            inner = code[open_b : close_b + 1]
            expanded = expand_single_hop(inner, helpers)
            non_modal = strip_modal_closures(expanded)
            if re.search(r"\bNavigationStack\b", non_modal):
                violations.append(
                    f"error: [SwipeBackGuard R2] {rel}:{ln} 外层容器挂了 `.swipeBackToDismiss`，"
                    "但其内部直接包含非模态 NavigationStack——必须将手势移入各 NavigationStack 内部根内容"
                )
                continue
            inline_only = strip_push_closures(non_modal)
            called_views = set(VIEW_CALL_RE.findall(inline_only))
            owning_children = sorted(called_views & views_owning_nav_stack)
            if owning_children:
                violations.append(
                    f"error: [SwipeBackGuard R2] {rel}:{ln} 外层容器挂了 `.swipeBackToDismiss`，"
                    f"但其内部子视图 {', '.join(owning_children)} 自带 NavigationStack——请将手势拆进各子视图的 NavigationStack 内部"
                )

    for wl_rel in sorted(OUTSIDE_NAV_WHITELIST):
        if wl_rel not in matched_r1_whitelist:
            violations.append(
                f"error: [SwipeBackGuard 白名单陈旧] {wl_rel} 已不再于 NavigationStack 外部挂载手势，请从 OUTSIDE_NAV_WHITELIST 移出"
            )

    # R3：收集所有推入目的地（NavigationLink / navigationDestination）
    push_targets = {}  # target_name -> list of (source_rel, line)
    nav_link_re = re.compile(r"\bNavigationLink\b")
    nav_dest_re = re.compile(r"\.\s*navigationDestination\b")
    known_view_names = set(view_definitions.keys())

    for rel, code, helpers, _structs in parsed_files:
        for pat in (nav_link_re, nav_dest_re):
            for _ks, open_b, close_b in find_block_expressions(code, pat):
                closure_body = code[open_b : close_b + 1]
                expanded = expand_single_hop(closure_body, helpers)
                for m in VIEW_CALL_RE.finditer(expanded):
                    tname = m.group(1)
                    if tname in known_view_names:
                        push_targets.setdefault(tname, []).append((rel, line_of(code, open_b)))

    for target_name in sorted(push_targets):
        if target_name in HIDDEN_NAV_WHITELIST:
            continue
        defs = view_definitions.get(target_name, [])
        for def_rel, full_code, struct_body in defs:
            non_modal = strip_modal_closures(struct_body)
            hides_bar = any(p.search(non_modal) for p in HIDDEN_NAV_PATTERNS)
            if hides_bar and not re.search(r"\.(?:swipeBackToDismiss|holoEdgeSwipeBack)\b", full_code):
                src_rel, src_ln = push_targets[target_name][0]
                violations.append(
                    f"error: [SwipeBackGuard R3] {def_rel}（由 {src_rel}:{src_ln} 推入）隐藏了系统导航栏，"
                    "但未挂载 `.swipeBackToDismiss` 或 `.holoEdgeSwipeBack`，推入后无法手势返回"
                )

    # R4：接管型推入页若自身又带 .navigationDestination(item:/isPresented:)，必须用 isEnabled 门控全部子页状态
    dest_binding_re = re.compile(r"\.\s*navigationDestination\s*\(\s*(?:item|isPresented)\s*:\s*([A-Za-z0-9_$.]+)")
    swipe_call_re = re.compile(r"\.\s*swipeBackToDismiss\s*\(")

    for rel, code, _helpers, structs in parsed_files:
        for vname, _s_start, open_b, close_b in structs:
            struct_body = code[open_b : close_b + 1]
            non_modal = strip_modal_closures(struct_body)
            dest_matches = dest_binding_re.findall(non_modal)
            if not dest_matches:
                continue
            for sm in swipe_call_re.finditer(non_modal):
                p_end = walk_paren_block(non_modal, sm.end() - 1)
                if p_end == -1:
                    continue
                args_text = non_modal[sm.end() : p_end]
                params = parse_swipe_args(args_text)
                ignore_val = params.get("ignoreNavigationStack", "false")
                if ignore_val == "false":
                    continue
                ln = line_of(code, open_b + sm.start())
                is_enabled_expr = params.get("isEnabled")
                if not is_enabled_expr or is_enabled_expr == "true":
                    violations.append(
                        f"error: [SwipeBackGuard R4] {rel}:{ln}（{vname}）设置了 ignoreNavigationStack 且自身推入子页，"
                        "必须通过 `isEnabled:` 显式门控，禁止在子页期间继续拦截左缘触摸"
                    )
                    continue
                # 确认每个 navigationDestination 的绑定状态都体现在 isEnabled（直接或通过同文件计算属性）
                gate_tokens = {is_enabled_expr}
                for prop_m in re.finditer(r"var\s+([a-z_][A-Za-z0-9_]*)\s*:\s*Bool\s*\{", code):
                    if re.search(r"\b" + re.escape(prop_m.group(1)) + r"\b", is_enabled_expr):
                        pb_end = walk_brace_block(code, prop_m.end() - 1)
                        if pb_end != -1:
                            gate_tokens.add(code[prop_m.end() : pb_end])
                # 同时展开非 Bool 桥接计算属性（如 `pushedRoute` 读取 `path.last`）
                combined_gate = "\n".join(gate_tokens)
                for binding_raw in dest_matches:
                    var_name = binding_raw.lstrip("$").split(".")[0]
                    if re.search(r"\b" + re.escape(var_name) + r"\b", combined_gate):
                        continue
                    # 尝试追踪同名 Binding 计算属性是否读写了 gate 中的状态（如 path）
                    bridge_m = re.search(
                        r"var\s+" + re.escape(var_name) + r"\s*:\s*Binding<[^>]+>\s*\{", code
                    )
                    bridged = False
                    if bridge_m:
                        bb_end = walk_brace_block(code, bridge_m.end() - 1)
                        if bb_end != -1:
                            bridge_body = code[bridge_m.end() : bb_end]
                            for g_ident in re.findall(r"\b([a-z_][A-Za-z0-9_]*)\b", combined_gate):
                                if g_ident not in ("true", "false", "nil", "isEmpty") and re.search(
                                    r"\b" + re.escape(g_ident) + r"\b", bridge_body
                                ):
                                    bridged = True
                                    break
                    if not bridged:
                        violations.append(
                            f"error: [SwipeBackGuard R4] {rel}:{ln}（{vname}）的 `isEnabled: {is_enabled_expr}` "
                            f"未覆盖推入状态 `{binding_raw}`"
                        )

    if violations:
        for v in violations:
            print(v, file=sys.stderr)
        print(f"Swipe Back Guard: 发现 {len(violations)} 处违例（见上方错误）", file=sys.stderr)
        return 1

    print(
        f"Swipe Back Guard: 扫描 {len(files)} 文件 / {swipe_call_count} 处右滑手势 / "
        f"{len(push_targets)} 处推入目标，0 违规（白名单挂账 {len(OUTSIDE_NAV_WHITELIST)} 处）"
    )
    return 0


def main():
    parser = argparse.ArgumentParser(description="Holo Swipe Back Guard")
    parser.add_argument("--root", default=DEFAULT_SRCROOT, help="Holo 工程根目录（默认 SRCROOT 或脚本上级）")
    args = parser.parse_args()
    sys.exit(check_repo(args.root))


if __name__ == "__main__":
    main()
