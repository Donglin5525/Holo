#!/usr/bin/env python3
"""Holo 想法模块十年档（30,000 条）精确性能测量脚本。

仅操作专用合成测试模拟器（默认 HoloTenYears26: 5BD153EF-DA9A-4F20-A3B7-EEB3645CB233），
全程无头运行，不接触真实个人数据，不修改数据库内容。
"""

import argparse
import json
import os
import pathlib
import sqlite3
import statistics
import subprocess
import sys
import time

DEFAULT_UDID = "5BD153EF-DA9A-4F20-A3B7-EEB3645CB233"
APP_BUNDLE = "com.holo.Holo"


def run_cmd(cmd, timeout=30, check=True):
    res = subprocess.run(cmd, capture_output=True, text=True, timeout=timeout)
    if check and res.returncode != 0:
        raise RuntimeError(f"Command failed ({res.returncode}): {' '.join(cmd)}\n{res.stderr}")
    return res.stdout.strip()


def ensure_booted(udid):
    out = run_cmd(["xcrun", "simctl", "list", "devices", udid])
    if "(Booted)" not in out:
        run_cmd(["xcrun", "simctl", "boot", udid], timeout=60)
        run_cmd(["xcrun", "simctl", "bootstatus", udid, "-b"], timeout=120)
    # 确保 idb companion 连接就绪
    run_cmd(["idb", "connect", udid], timeout=20, check=False)


def verify_db(udid):
    groups = run_cmd(["xcrun", "simctl", "get_app_container", udid, APP_BUNDLE, "groups"])
    group_dir = pathlib.Path(groups.split()[-1])
    db = group_dir / "HoloDataModel.sqlite"
    if not db.exists():
        raise RuntimeError(f"Database not found at {db}")
    with sqlite3.connect(f"file:{db}?mode=ro", uri=True) as con:
        thoughts = con.execute("SELECT COUNT(*) FROM ZTHOUGHT WHERE ZDELETEDAT IS NULL AND ZISARCHIVED = 0").fetchone()[0]
        total_thoughts = con.execute("SELECT COUNT(*) FROM ZTHOUGHT").fetchone()[0]
        tags = con.execute("SELECT COUNT(*) FROM ZTHOUGHTTAG").fetchone()[0]
        assigns = con.execute("SELECT COUNT(*) FROM ZTHOUGHTTAGASSIGNMENT").fetchone()[0]
        qc = con.execute("PRAGMA quick_check").fetchone()[0]
    info = {
        "db_path": str(db),
        "size_mib": round(db.stat().st_size / 1024 / 1024, 2),
        "active_thoughts": thoughts,
        "total_thoughts": total_thoughts,
        "tags": tags,
        "assignments": assigns,
        "quick_check": qc,
    }
    if total_thoughts != 30000 or qc != "ok":
        raise RuntimeError(f"Unexpected DB state: {info}")
    return info


def get_pid(udid):
    out = run_cmd(["xcrun", "simctl", "spawn", udid, "launchctl", "list"], check=False)
    for line in out.splitlines():
        if APP_BUNDLE in line:
            parts = line.split()
            if parts and parts[0].isdigit():
                return int(parts[0])
    return None


def launch_app(udid):
    subprocess.run(["xcrun", "simctl", "terminate", udid, APP_BUNDLE], capture_output=True, timeout=20)
    time.sleep(0.5)
    out = run_cmd([
        "xcrun", "simctl", "launch", udid, APP_BUNDLE,
        "-AppleLanguages", "(zh-Hans)", "-AppleLocale", "zh_CN",
    ], timeout=30)
    # format: "com.holo.Holo: 12345"
    return int(out.split(":")[-1].strip())


def proc_stats(pid):
    out = run_cmd(["ps", "-p", str(pid), "-o", "rss=,pcpu="], check=False)
    parts = out.split()
    if len(parts) < 2:
        return None, None
    return round(int(parts[0]) / 1024.0, 1), float(parts[1])


def ui_describe(udid, timeout=12):
    out = run_cmd(["idb", "ui", "describe-all", "--udid", udid], timeout=timeout)
    return json.loads(out)


def ui_tap(udid, x, y, timeout=15):
    run_cmd(["idb", "ui", "tap", str(int(x)), str(int(y)), "--udid", udid], timeout=timeout)


def ui_text(udid, text, timeout=30):
    run_cmd(["idb", "ui", "text", text, "--udid", udid], timeout=timeout)


def screenshot(udid, path):
    subprocess.run(["xcrun", "simctl", "io", udid, "screenshot", str(path)], capture_output=True, timeout=20)


def extract_texts(nodes):
    texts = []
    for n in nodes:
        for k in ("AXLabel", "AXValue", "title"):
            v = n.get(k)
            if isinstance(v, str) and v:
                texts.append(v)
    return texts


def extract_card_values(nodes):
    """仅读取真实想法卡片（Button 且 AXLabel == '想法内容'）的正文，排除输入框与导航栏干扰。"""
    cards = []
    for n in nodes:
        if n.get("type") == "Button" and n.get("AXLabel") == "想法内容":
            val = n.get("AXValue") or ""
            if val:
                cards.append((n.get("frame", {}).get("y", 0), val))
    cards.sort(key=lambda x: x[0])
    return [v for _, v in cards]


def extract_search_field_value(nodes):
    for n in nodes:
        if n.get("type") == "TextField":
            return n.get("AXValue") or ""
    return ""


def is_home_foreground(nodes):
    home_words = ("首页外观", "今天暂无紧急事项", "前往我的", "打开设置", "记忆长廊")
    texts = extract_texts(nodes)
    return any(w in s for s in texts for w in home_words) and not any("全部想法" == s for s in texts)


def find_node(nodes, predicate):
    for n in nodes:
        if predicate(n):
            return n
    return None


def center_of(node):
    f = node.get("frame") or {}
    return f.get("x", 0) + f.get("width", 0) / 2.0, f.get("y", 0) + f.get("height", 0) / 2.0


def wait_for_home(udid, timeout=35):
    t0 = time.monotonic()
    home_words = ("首页外观", "今天暂无紧急事项", "前往我的", "打开设置", "记忆长廊")
    while time.monotonic() - t0 < timeout:
        try:
            nodes = ui_describe(udid, timeout=8)
            texts = extract_texts(nodes)
            if any(w in s for s in texts for w in home_words):
                return round(time.monotonic() - t0, 3), nodes
        except Exception:
            pass
        time.sleep(0.25)
    raise RuntimeError("Timeout waiting for home screen")


def wait_for_idle(pid, max_wait=12.0, cpu_threshold=15.0):
    t0 = time.monotonic()
    low_streak = 0
    while time.monotonic() - t0 < max_wait:
        rss, cpu = proc_stats(pid)
        if cpu is not None and cpu < cpu_threshold:
            low_streak += 1
            if low_streak >= 3:
                return rss, cpu
        else:
            low_streak = 0
        time.sleep(0.5)
    return proc_stats(pid)


def find_ideas_entry(nodes):
    for n in nodes:
        lbl = n.get("AXLabel") or ""
        if "想法" in lbl and n.get("type") in ("Button", "Other", None):
            f = n.get("frame") or {}
            if f.get("width", 0) > 10 and f.get("y", 0) > 100:
                return center_of(n)
    return (54, 421)


def find_search_field(nodes):
    for n in nodes:
        t = n.get("type") or ""
        lbl = (n.get("AXLabel") or "") + " " + (n.get("AXValue") or "")
        if t == "TextField" or "搜索想法" in lbl:
            return center_of(n)
    return (140, 245)


def find_clear_search_button(nodes):
    # 搜索框内的 xmark.circle.fill 清除按钮（约在搜索行右侧 y~245）
    candidates = []
    for n in nodes:
        lbl = n.get("AXLabel") or ""
        f = n.get("frame") or {}
        if ("清除" in lbl or "Close" in lbl or "xmark" in lbl or "删除" in lbl) and 180 <= f.get("y", 0) <= 300:
            candidates.append(n)
    if candidates:
        return center_of(candidates[0])
    # 回退到搜索框内靠右偏左一点（避开筛选按钮）
    return (318, 245)


def find_back_button(nodes):
    for n in nodes:
        lbl = n.get("AXLabel") or ""
        if "返回 Holo" in lbl or lbl == "返回":
            return center_of(n)
    return (31, 92)


def measure_enter_ideas(udid, pid, home_nodes, shot_path=None):
    x, y = find_ideas_entry(home_nodes)
    t0 = time.monotonic()
    ui_tap(udid, x, y)
    # 轮询直到出现「全部想法」且列表里有想法内容（「手记」或「想法内容」）
    first_shell = None
    first_content = None
    final_nodes = []
    while time.monotonic() - t0 < 20.0:
        try:
            nodes = ui_describe(udid, timeout=8)
            texts = extract_texts(nodes)
            if first_shell is None and any("全部想法" in s for s in texts):
                first_shell = round(time.monotonic() - t0, 3)
            if any("手记" in s for s in texts):
                first_content = round(time.monotonic() - t0, 3)
                final_nodes = nodes
                break
        except Exception:
            pass
        time.sleep(0.15)
    if shot_path:
        screenshot(udid, shot_path)
    rss, cpu = proc_stats(pid)
    return {
        "first_shell_s": first_shell,
        "first_content_s": first_content,
        "rss_mib": rss,
        "cpu_pct": cpu,
        "nodes": final_nodes,
    }


def measure_search(udid, pid, ideas_nodes, query, expect_substring, timeout=40.0, shot_path=None):
    sx, sy = find_search_field(ideas_nodes)
    ui_tap(udid, sx, sy)
    time.sleep(0.6)
    rss_before, cpu_before = proc_stats(pid)

    t0 = time.monotonic()
    ui_text(udid, query, timeout=30)
    input_cmd_s = round(time.monotonic() - t0, 3)

    first_echo_s = None
    first_result_s = None
    peak_cpu = cpu_before or 0.0
    matched_sample = []
    final_nodes = []

    while time.monotonic() - t0 < timeout:
        rss, cpu = proc_stats(pid)
        if cpu is not None and cpu > peak_cpu:
            peak_cpu = cpu
        try:
            nodes = ui_describe(udid, timeout=8)
            field_val = extract_search_field_value(nodes)
            card_vals = extract_card_values(nodes)
            if first_echo_s is None and field_val == query:
                first_echo_s = round(time.monotonic() - t0, 3)
            hits = [s for s in card_vals if expect_substring in s]
            if field_val == query and hits:
                first_result_s = round(time.monotonic() - t0, 3)
                matched_sample = hits[:5]
                final_nodes = nodes
                break
        except Exception:
            pass
        time.sleep(0.15)

    if first_result_s is None:
        raise TimeoutError(f"Search timed out for query={query!r} expect={expect_substring!r}")

    if shot_path:
        screenshot(udid, shot_path)
    rss_after, cpu_after = proc_stats(pid)
    return {
        "query": query,
        "expect": expect_substring,
        "input_cmd_s": input_cmd_s,
        "first_echo_s": first_echo_s,
        "first_result_s": first_result_s,
        "peak_cpu_pct": peak_cpu,
        "rss_before_mib": rss_before,
        "rss_after_mib": rss_after,
        "cpu_after_pct": cpu_after,
        "matched_sample": matched_sample,
        "nodes": final_nodes,
    }


def main():
    parser = argparse.ArgumentParser()
    parser.add_argument("--udid", default=DEFAULT_UDID)
    parser.add_argument("--label", required=True)
    parser.add_argument("--out-dir", required=True)
    parser.add_argument("--runs", type=int, default=5)
    parser.add_argument("--cycle-count", type=int, default=0)
    parser.add_argument("--test-high-freq", action="store_true")
    parser.add_argument("--test-clear-and-back", action="store_true")
    parser.add_argument("--shutdown", action="store_true")
    args = parser.parse_args()

    out_dir = pathlib.Path(args.out_dir)
    out_dir.mkdir(parents=True, exist_ok=True)

    ensure_booted(args.udid)
    db_info = verify_db(args.udid)
    print(f"[{args.label}] DB verified:", json.dumps(db_info, ensure_ascii=False), flush=True)

    results = {
        "label": args.label,
        "timestamp": time.strftime("%Y-%m-%d %H:%M:%S"),
        "udid": args.udid,
        "db": db_info,
        "runs": [],
    }

    for i in range(1, args.runs + 1):
        pid = launch_app(args.udid)
        boot_s, home_nodes = wait_for_home(args.udid)
        rss_idle, cpu_idle = wait_for_idle(pid, max_wait=10.0)
        enter = measure_enter_ideas(
            args.udid, pid, home_nodes,
            shot_path=out_dir / f"{args.label}_run{i}_enter.png" if i == 1 else None,
        )
        # 等进入页后短暂稳定（模拟用户看一眼列表再点搜索框）
        time.sleep(1.5)
        search_2999 = measure_search(
            args.udid, pid, enter["nodes"],
            query="2999", expect_substring="2999。",
            timeout=42.0,
            shot_path=out_dir / f"{args.label}_run{i}_search2999.png" if i == 1 else None,
        )
        run_rec = {
            "run": i,
            "boot_s": boot_s,
            "idle_rss_mib": rss_idle,
            "idle_cpu_pct": cpu_idle,
            "enter_shell_s": enter["first_shell_s"],
            "enter_content_s": enter["first_content_s"],
            "enter_rss_mib": enter["rss_mib"],
            "search_2999": {k: v for k, v in search_2999.items() if k != "nodes"},
        }

        if i == 1 and args.test_clear_and_back and search_2999["nodes"]:
            # 测试清空搜索恢复列表
            cx, cy = find_clear_search_button(search_2999["nodes"])
            t_clr = time.monotonic()
            ui_tap(args.udid, cx, cy)
            clear_s = None
            while time.monotonic() - t_clr < 15.0:
                try:
                    nodes = ui_describe(args.udid, timeout=8)
                    field_val = extract_search_field_value(nodes)
                    card_vals = extract_card_values(nodes)
                    if field_val in ("", "搜索想法或标签...", "搜索想法或标签…") and len(card_vals) >= 2 and "1-5。" in card_vals[0] and "1-4。" in card_vals[1]:
                        clear_s = round(time.monotonic() - t_clr, 3)
                        break
                except Exception:
                    pass
                time.sleep(0.15)
            if clear_s is None:
                raise TimeoutError("Timed out restoring list after clearing search")
            run_rec["clear_restore_s"] = clear_s
            screenshot(args.udid, out_dir / f"{args.label}_clear_restore.png")

            # 测试高频词「19」（严格匹配真实想法卡片中的 1-19。）
            if args.test_high_freq:
                hf = measure_search(
                    args.udid, pid, enter["nodes"],
                    query="19", expect_substring="1-19。",
                    timeout=35.0,
                    shot_path=out_dir / f"{args.label}_search_hf.png",
                )
                run_rec["search_high_freq"] = {k: v for k, v in hf.items() if k != "nodes"}

            # 单独验证「搜索进行中立即返回」：键入新词后不等结果，立刻点返回
            sx, sy = find_search_field(enter["nodes"])
            bx, by = find_back_button(enter["nodes"])
            ui_tap(args.udid, sx, sy)
            time.sleep(0.3)
            ui_text(args.udid, "299", timeout=15)
            t_bk = time.monotonic()
            ui_tap(args.udid, bx, by)
            back_s = None
            while time.monotonic() - t_bk < 10.0:
                try:
                    nodes = ui_describe(args.udid, timeout=8)
                    if is_home_foreground(nodes):
                        back_s = round(time.monotonic() - t_bk, 3)
                        break
                except Exception:
                    pass
                time.sleep(0.15)
            if back_s is None:
                raise TimeoutError("Timed out returning to home during active search")
            run_rec["back_from_search_s"] = back_s

        results["runs"].append(run_rec)
        print(f"[{args.label}] Run {i}:", json.dumps(run_rec, ensure_ascii=False), flush=True)

    # 连续进出测试
    if args.cycle_count > 0:
        pid = launch_app(args.udid)
        _, home_nodes = wait_for_home(args.udid)
        wait_for_idle(pid, max_wait=8.0)
        rss_start, _ = proc_stats(pid)
        cycle_samples = []
        for c in range(1, args.cycle_count + 1):
            ix, iy = find_ideas_entry(home_nodes)
            t_in = time.monotonic()
            ui_tap(args.udid, ix, iy)
            in_ok = False
            while time.monotonic() - t_in < 10.0:
                try:
                    nodes = ui_describe(args.udid, timeout=6)
                    if any("全部想法" in s for s in extract_texts(nodes)):
                        in_ok = True
                        break
                except Exception:
                    pass
                time.sleep(0.15)
            in_s = round(time.monotonic() - t_in, 3)
            bx, by = find_back_button(nodes if in_ok else [])
            t_out = time.monotonic()
            ui_tap(args.udid, bx, by)
            while time.monotonic() - t_out < 10.0:
                try:
                    h_nodes = ui_describe(args.udid, timeout=6)
                    if any(w in s for s in extract_texts(h_nodes) for w in ("首页外观", "记忆长廊", "打开设置")):
                        break
                except Exception:
                    pass
                time.sleep(0.15)
            out_s = round(time.monotonic() - t_out, 3)
            rss_now, cpu_now = proc_stats(pid)
            cycle_samples.append({"cycle": c, "in_s": in_s, "out_s": out_s, "rss_mib": rss_now, "cpu_pct": cpu_now})
            if c % 5 == 0 or c == 1 or c == args.cycle_count:
                print(f"[{args.label}] Cycle {c}/{args.cycle_count}: in={in_s}s out={out_s}s rss={rss_now}MiB", flush=True)
        time.sleep(3.0)
        rss_rested, _ = proc_stats(pid)
        results["cycles"] = {
            "count": args.cycle_count,
            "rss_start_mib": rss_start,
            "rss_end_mib": cycle_samples[-1]["rss_mib"] if cycle_samples else None,
            "rss_rested_mib": rss_rested,
            "samples": cycle_samples,
        }

    # 汇总统计
    def summarize(vals):
        clean = [v for v in vals if v is not None]
        if not clean:
            return None
        return {
            "n": len(clean),
            "min": min(clean),
            "median": round(statistics.median(clean), 3),
            "max": max(clean),
            "values": clean,
        }

    results["summary"] = {
        "enter_content_s": summarize([r["enter_content_s"] for r in results["runs"]]),
        "search_2999_input_cmd_s": summarize([r["search_2999"]["input_cmd_s"] for r in results["runs"]]),
        "search_2999_first_echo_s": summarize([r["search_2999"]["first_echo_s"] for r in results["runs"]]),
        "search_2999_first_result_s": summarize([r["search_2999"]["first_result_s"] for r in results["runs"]]),
    }

    summary_path = out_dir / f"{args.label}_results.json"
    summary_path.write_text(json.dumps(results, ensure_ascii=False, indent=2))
    print(f"[{args.label}] Summary saved to {summary_path}", flush=True)
    print(json.dumps(results["summary"], ensure_ascii=False, indent=2), flush=True)

    subprocess.run(["xcrun", "simctl", "terminate", args.udid, APP_BUNDLE], capture_output=True, timeout=20)
    if args.shutdown:
        subprocess.run(["xcrun", "simctl", "shutdown", args.udid], capture_output=True, timeout=30)


if __name__ == "__main__":
    main()
