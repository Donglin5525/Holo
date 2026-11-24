#!/usr/bin/env python3
"""量「往上飞走」的光点（只读像素，不看图）。输入：XCUITest 探针 test11 的连拍 + notes.txt。
每帧找「饱和的光点像素」（相对点击前底图有变化、且红通道明显低于光晕），跟踪它的最高点；
再查屏幕顶边 8 点内有没有饱和像素（有 = 光点被切）；最后看它是不是渐淡（变淡 = 变化像素变少、变浅）。"""
import re, sys, os
from PIL import Image
import numpy as np

SHOTS = "/tmp/holo-aesthetic-shots/xct"
SERIES = [  # (连拍前缀, 点击前底图, 灯所在行, 应当是什么)
    ("u3_upward", "u2_scrolled", "A1 lamp", "往上飞走"),
    ("u12_upward_short", "u11_bottom", "A2 lamp", "往上飞走"),
    ("u6_landing", "u5_back_top", "C lamp", "飞向小灯"),
    ("u9_sliver", "u8_sliver_before", "D lamp", "往上飞走"),
]

def rect(s):
    m = re.search(r"\((-?[\d.]+), (-?[\d.]+), ([\d.]+)×([\d.]+)\)", s)
    return None if not m else tuple(float(v) for v in m.groups())

raw = open(os.path.join(SHOTS, "notes.txt"), encoding="utf-8").read()
notes = raw[raw.rfind("==== test11 begin ===="):]
lines = notes.splitlines()
def find(prefix):
    return next((l for l in lines if l.startswith(prefix)), "")

screen = rect(find("screen "))
scroll = rect(find("screen ").split("scroll ")[1]) if find("screen ") else None
if not screen or not scroll:
    sys.exit("notes 里找不到 screen / scroll")

def frames_of(prefix):
    return sorted(f for f in os.listdir(SHOTS) if re.fullmatch(prefix + r"_\d\d\.png", f))

first = Image.open(os.path.join(SHOTS, frames_of(SERIES[0][0])[0]))
scale = first.size[0] / screen[2]
top_edge = scroll[1]
print(f"屏幕 {screen[2]:.0f}×{screen[3]:.0f} 点，截图倍率 {scale:.2f}；滚动区顶边在屏幕 {top_edge:.0f} 点（光点应在这里下方 18 点淡尽）")
for key in ("0 at top", "A1 part-scrolled", "A1 after", "A2 bottom", "A2 after", "B back top", "C after", "D sliver", "D after"):
    line = find(key)
    if line:
        print("  记录｜" + line[:140])

times = {}
for l in lines:
    m = re.match(r"burst (\S+) #(\d+) at ([\d.]+)s", l)
    if m:
        times.setdefault(m.group(1), {})[int(m.group(2))] = float(m.group(3))

verdicts = []
for prefix, base_name, lamp_key, expect in SERIES:
    lamp_line = find(lamp_key)
    lamp = rect(lamp_line) if lamp_line else None
    files = frames_of(prefix)
    state = find("A1 part-scrolled" if prefix == "u3_upward" else "A2 bottom" if prefix == "u12_upward_short" else "D sliver" if prefix == "u9_sliver" else "")
    tally = rect(state) if state else None
    print(f"\n【{prefix}｜应={expect}】帧数 {len(files)}｜灯 {lamp_line[lamp_line.find('('):][:26] if lamp_line else '未记录'}｜小灯排 {state[state.find('('):][:26] if state else '—'}")
    if not lamp or not files or not os.path.exists(os.path.join(SHOTS, base_name + ".png")):
        verdicts.append((prefix, "无法判定", "缺灯位置 / 缺帧 / 缺底图")); continue
    base = np.asarray(Image.open(os.path.join(SHOTS, base_name + ".png")).convert("RGB")).astype(np.int16)
    lamp_cy = lamp[1] + lamp[3] / 2
    # 找光点的范围：从滚动区顶边（落地那组要避开页头本身的变化）到灯顶上方 4 点
    y_from = top_edge + (0 if expect == "往上飞走" else (find("B back top") and rect(find("B back top").split("tally ")[1])[3] + rect(find("B back top").split("tally ")[1])[1] - top_edge + 6))
    y0, y1 = int(y_from * scale), int((lamp[1] - 4) * scale)
    edge0, edge1 = int(top_edge * scale), int((top_edge + 8) * scale)
    rows = []
    for f in files:
        img = np.asarray(Image.open(os.path.join(SHOTS, f)).convert("RGB")).astype(np.int16)
        changed = np.abs(img - base).max(axis=2) > 40
        saturated = changed & (img[:, :, 0] < 170)        # 光点的外环；灯的光晕红通道 ≥ 185，不会进来
        idx = int(f[-6:-4])
        at = times.get(prefix, {}).get(idx, -1)
        edge_hits = int(saturated[edge0:edge1, :].sum())
        band = saturated[y0:y1, :]
        ys, xs = np.nonzero(band)
        if len(ys) < 6:
            rows.append((idx, at, 0, None, None, None, None, edge_hits)); continue
        top = y0 + int(ys.min())
        win = changed[max(0, top - 9):top + 48, :]
        wy, _ = np.nonzero(win)
        sel = img[max(0, top - 9):top + 48, :, :][win]
        rows.append((idx, at, len(ys), top / scale, (y0 + ys.mean()) / scale, (xs.mean() + 0) / scale,
                     float(sel[:, 0].mean()) if len(sel) else None, edge_hits))
    for r in rows:
        if r[2]:
            print(f"  #{r[0]:02d} t={r[1]:.2f}s 光点最高到 y={r[3]:.0f}（顶边下方 {r[3] - top_edge:.0f} 点，灯中心上方 {lamp_cy - r[4]:.0f} 点）x={r[5]:.0f}｜饱和像素 {r[2]:4d}｜变化像素平均红={r[6]:.0f}（越大越淡）｜顶边 8 点内饱和像素 {r[7]}")
        else:
            print(f"  #{r[0]:02d} t={r[1]:.2f}s 无光点｜顶边 8 点内饱和像素 {r[7]}")
    seen = [r for r in rows if r[2]]
    if len(seen) < 3:
        verdicts.append((prefix, "不通过", f"只看到 {len(seen)} 帧有光点")); continue
    tops = [r[3] for r in seen]
    rising = sum(1 for a, b in zip(tops, tops[1:]) if b < a - 1)
    edge_hits = sum(r[7] for r in rows)
    highest = min(tops) - top_edge
    fade = seen[-1][6] - seen[0][6]
    if expect == "往上飞走":
        ok = rising >= 2 and edge_hits == 0 and highest >= 7 and fade > 25
        why = f"最高点上升 {rising}/{len(seen) - 1} 段；离顶边最近 {highest:.0f} 点（≥7 才算没被切）；顶边 8 点内饱和像素 {edge_hits}；首尾平均红差 {fade:+.0f}（>25 = 渐淡）"
    else:
        ok = rising >= 2 and edge_hits == 0
        why = f"最高点上升 {rising}/{len(seen) - 1} 段；最高到顶边下方 {highest:.0f} 点；顶边 8 点内饱和像素 {edge_hits}"
    verdicts.append((prefix, "通过" if ok else "不通过", why))

print("\n结论：")
for prefix, verdict, why in verdicts:
    print(f"  {prefix}: {verdict} — {why}")
