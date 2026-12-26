#!/usr/bin/env python3
# -*- coding: utf-8 -*-
"""
无头模拟器界面走查小工具（idb / simctl 封装），给账本搬家修复后的「真实 App 全流程走查」用。
全部走命令行直达模拟器内部，不开 Simulator 窗口。

用法：
  simui.py dump                      # 打印当前屏幕全部可见元素的 label / 类型 / 中心点
  simui.py find <文字>               # 按可见文字找元素（子串匹配），输出中心点；找不到退出码 1
  simui.py tap <文字>                # 按可见文字点击
  simui.py tapxy <x> <y>             # 按坐标点击
  simui.py type <文字>               # 向当前焦点输入
  simui.py swipe <x1> <y1> <x2> <y2> [--dur 秒]
  simui.py shot <名字>               # 截图到 shots/<名字>.png
  simui.py wait <文字> [秒]          # 等某文字出现（默认 10 秒）
  simui.py has <文字>                # 屏幕上是否有该文字（退出码 0/1）
  simui.py step <名字> <说明>        # 记一步：截图 + 把当前屏幕全部文字存成 json（供事后核对）
坐标一律取 idb describe-all 的实时 frame（禁从截图量）。
"""
import json, os, subprocess, sys, time

UDID = os.environ.get("HOLO_UDID", "6ACB6149-B291-45FA-8AB8-EE9E7E4E96E9")
HERE = os.path.dirname(os.path.abspath(__file__))
OUT = os.path.join(HERE, "..", "evidence", "ui_walk")


_BOOTED = False


def run(cmd):
    return subprocess.run(cmd, capture_output=True, text=True)


def ensure_booted():
    """模拟器会被别的会话批量关停：每段操作前先确认开机，关了就重新拉起（无窗口）"""
    global _BOOTED
    # 每条命令前都查一次（约 50ms）：模拟器会在走查中途被别的会话关停，一次性的标记不够
    state = run(["xcrun", "simctl", "list", "devices", "booted"]).stdout
    if UDID not in state:
        run(["xcrun", "simctl", "boot", UDID])
        run(["xcrun", "simctl", "bootstatus", UDID, "-b"])
        time.sleep(3)
        # 被外部关停后 App 也没了：拉回前台（走查脚本自己负责确认所在页面）
        run(["xcrun", "simctl", "launch", UDID, "com.holo.Holo"])
        time.sleep(12)
    _BOOTED = True


def ensure_app():
    """App 不在前台就冷启动（关掉重开本身也是走查的一部分）"""
    ps = run(["xcrun", "simctl", "spawn", UDID, "launchctl", "list"]).stdout
    if "com.holo.Holo" not in ps:
        run(["xcrun", "simctl", "launch", UDID, "com.holo.Holo"])
        time.sleep(12)


def elements():
    r = run(["idb", "ui", "describe-all", "--udid", UDID])
    try:
        data = json.loads(r.stdout)
    except Exception:
        return []
    return [e for e in data if (e.get("frame") or {}).get("width", 0) > 0]


def find(label, exact=False):
    hits = []
    for el in elements():
        text = el.get("AXLabel") or ""
        if (text == label) if exact else (label in text):
            f = el["frame"]
            hits.append((int(f["x"] + f["width"] / 2), int(f["y"] + f["height"] / 2), text, el.get("type"), f))
    # 优先可点的（Button/Cell/TextField），且在屏幕内
    def score(h):
        f = h[4]
        on_screen = 0 <= h[0] <= 402 and 0 <= h[1] <= 874
        return (0 if on_screen else 1, 0 if h[3] in ("Button", "Cell", "TextField", "Switch", "Link") else 1, -f["width"])
    hits.sort(key=score)
    return hits[0] if hits else None


def tap(label, exact=False):
    h = find(label, exact)
    if not h:
        print(f"NOT FOUND: {label}")
        sys.exit(1)
    run(["idb", "ui", "tap", str(h[0]), str(h[1]), "--udid", UDID])
    print(f"tap '{h[2][:40]}' @ {h[0]},{h[1]} ({h[3]})")


def tapxy(x, y):
    run(["idb", "ui", "tap", str(x), str(y), "--udid", UDID]); print(f"tap {x},{y}")


def type_text(text, slow=True):
    """逐字符慢速输入：连发按键会被系统键盘当成「滑行输入」，自动在字母间插空格、改词（实测）"""
    if not slow:
        run(["idb", "ui", "text", text, "--udid", UDID]); print(f"type {text!r}"); return
    for ch in text:
        run(["idb", "ui", "text", ch, "--udid", UDID]); time.sleep(0.22)
    print(f"type {text!r} (slow)")


def swipe(x1, y1, x2, y2, dur=0.4):
    run(["idb", "ui", "swipe", str(x1), str(y1), str(x2), str(y2), "--duration", str(dur), "--udid", UDID]); print("swipe")


def shot(name):
    os.makedirs(os.path.join(OUT, "shots"), exist_ok=True)
    path = os.path.join(OUT, "shots", f"{name}.png")
    run(["xcrun", "simctl", "io", UDID, "screenshot", path])
    return path


def step(name, desc):
    path = shot(name)
    texts = sorted({(e.get("AXLabel") or "").strip() for e in elements() if (e.get("AXLabel") or "").strip()})
    os.makedirs(OUT, exist_ok=True)
    with open(os.path.join(OUT, "steps.jsonl"), "a", encoding="utf-8") as f:
        f.write(json.dumps({"time": time.strftime("%H:%M:%S"), "step": name, "desc": desc, "shot": os.path.basename(path), "texts": texts}, ensure_ascii=False) + "\n")
    print(f"step {name}: {len(texts)} texts, shot {os.path.basename(path)}")


def main():
    a = sys.argv[1:]
    if not a:
        print(__doc__); return
    c = a[0]
    if c in ("boot",):
        _BOOTED = True; ensure_booted(); print("booted"); return
    if c in ("app",):
        ensure_booted(); ensure_app(); print("app foreground"); return
    ensure_booted()
    if c == "dump":
        for el in elements():
            f = el["frame"]
            print(f"{el.get('type','?'):12} {int(f['x']+f['width']/2):4},{int(f['y']+f['height']/2):4}  {(el.get('AXLabel') or '')[:80]!r}")
    elif c == "find":
        h = find(a[1][1:], exact=True) if a[1].startswith("=") else find(a[1])
        print(h[:4] if h else "NOT FOUND"); sys.exit(0 if h else 1)
    elif c == "tap":
        # 标签前加「=」表示精确匹配（数字键盘的「3」不能用子串匹配，否则会点到「¥ 300」）
        if a[1].startswith("="):
            tap(a[1][1:], exact=True)
        else:
            tap(a[1])
    elif c == "tapxy":
        run(["idb", "ui", "tap", a[1], a[2], "--udid", UDID]); print(f"tap {a[1]},{a[2]}")
    elif c == "type":
        run(["idb", "ui", "text", a[1], "--udid", UDID]); print(f"type {a[1]!r}")
    elif c == "swipe":
        cmd = ["idb", "ui", "swipe", a[1], a[2], a[3], a[4], "--udid", UDID]
        if "--dur" in a:
            cmd += ["--duration", a[a.index("--dur") + 1]]
        run(cmd); print("swipe")
    elif c == "shot":
        print(shot(a[1]))
    elif c == "wait":
        deadline = time.time() + float(a[2] if len(a) > 2 else 10)
        while time.time() < deadline:
            h = find(a[1])
            if h:
                print(f"FOUND '{h[2][:40]}' @ {h[0]},{h[1]}"); return
            time.sleep(0.5)
        print(f"TIMEOUT waiting: {a[1]}"); sys.exit(1)
    elif c == "has":
        h = find(a[1]); print(h[2] if h else "NO"); sys.exit(0 if h else 1)
    elif c == "step":
        step(a[1], a[2] if len(a) > 2 else "")
    else:
        print(__doc__)


if __name__ == "__main__":
    main()
