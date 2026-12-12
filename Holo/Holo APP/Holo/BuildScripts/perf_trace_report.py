#!/usr/bin/env python3
"""主线程卡点报告：把真机 Time Profiler 录制（.trace）翻译成「谁占着界面线程」。

2026-12-06 主线程治理立项时沉淀。背景：习惯页「不跟手」的证据来自一次手工
xctrace 录制 + 手工 atos 翻译，过程要十几步；本脚本把它固化成一条命令，
每次改完都能用同一口径复测、对比。

用法：
  # 1) 录制（App 已在前台运行；PID 用 devicectl 查）
  xcrun xctrace record --template 'Time Profiler' --device <UDID> \
      --attach <PID> --time-limit 120s --output run.trace
  # 2) 出报告（--dylib 指向「与手机上同一次构建」的 Holo.debug.dylib）
  python3 BuildScripts/perf_trace_report.py run.trace --dylib <路径>/Holo.debug.dylib

口径：
- 只看主线程、只算 Running 样本（1 样本 ≈ 1ms CPU）。
- 「连续占用」= 相邻样本间隔 ≤ 3ms 视为同一次占用；≥16ms 即 60Hz 下至少掉一帧。
- 归因 = 栈里从根往叶第一个「Holo 自己的、非 thunk/闭包包装」帧。
- 只适用 Debug 布局（Holo 主程序是小壳 + Holo.debug.dylib）；Release 需另给符号文件。
注意：xctrace export 偶发崩溃（退出码 139），脚本自动重试并容忍被截断的输出。
"""
import argparse
import bisect
import collections
import re
import subprocess
import sys
import xml.etree.ElementTree as ET

SKIP_PREFIX = ("static HoloApp.$main", "__debug_main", "thunk for", "partial apply", "closure #")
BURST_GAP_NS = 3_000_000
FRAME_NS = 16_000_000


def export_time_samples(trace: str) -> str:
    """导出 time-sample 表；xctrace 偶发段错误，重试到拿到完整行为止。"""
    xpath = '/trace-toc/run[1]/data/table[@schema="time-sample"]'
    for _ in range(4):
        proc = subprocess.run(["xcrun", "xctrace", "export", "--input", trace, "--xpath", xpath],
                              capture_output=True, text=True)
        if "</row>" in proc.stdout:
            return proc.stdout
    sys.exit("导出 time-sample 失败（trace 可能没录完整，或 App 在录制中退出）")


def parse_main_samples(xml_text: str):
    """返回 [(时间ns, 状态, 地址列表)]，仅主线程。处理 id/ref 复用。"""
    end = xml_text.rfind("</row>") + len("</row>")
    root = ET.fromstring(xml_text[:end] + "</node></trace-query-result>")
    ids = {}

    def resolve(el):
        if el is None:
            return None
        if "ref" in el.attrib:
            return ids[el.attrib["ref"]]
        for sub in el.iter():
            if "id" in sub.attrib:
                ids[sub.attrib["id"]] = sub
        return el

    samples = []
    for row in root.iter("row"):
        cells = {child.tag: resolve(child) for child in row}
        thread = cells.get("thread")
        if thread is None or not thread.attrib.get("fmt", "").startswith("Main Thread"):
            continue
        bt = cells.get("kperf-bt")
        if bt is None:
            continue
        ta = resolve(bt.find("text-addresses"))
        if ta is None or not ta.text:
            continue
        state = cells["thread-state"].attrib.get("fmt")
        samples.append((int(cells["sample-time"].text), state, [int(x) for x in ta.text.split()]))
    samples.sort(key=lambda s: s[0])
    return samples


def find_image_base(dylib: str, samples):
    """用「主线程根部帧应落在 HoloApp.$main」反推 debug.dylib 的加载基址（ASLR 每次不同）。"""
    nm = subprocess.run(["nm", "-arch", "arm64", "-n", dylib], capture_output=True, text=True).stdout
    syms = [(int(p[0], 16), p[2]) for p in (l.split() for l in nm.splitlines())
            if len(p) >= 3 and p[1] in "tT"]
    keys = [s[0] for s in syms]
    roots = collections.Counter(s[2][-4] for s in samples if len(s[2]) >= 4)
    if not roots:
        sys.exit("没有可用的主线程栈")
    anchor = roots.most_common(1)[0][0]
    for base in range(max(anchor - 0x30000000, 0x100000000), anchor, 0x4000):
        i = bisect.bisect_right(keys, anchor - base) - 1
        if i >= 0 and "$main" in syms[i][1] and anchor - base - syms[i][0] < 0x200:
            return base
    sys.exit(f"没能确定加载基址（锚点 {hex(anchor)}）；dylib 与手机上的构建不是同一次？")


def symbolicate(dylib: str, base: int, samples):
    top = base + 0x1A000000
    addrs = sorted({a for s in samples for a in s[2] if base <= a < top})
    proc = subprocess.run(["xcrun", "atos", "-arch", "arm64", "-o", dylib, "-l", hex(base)] +
                          [hex(a) for a in addrs], capture_output=True, text=True)
    names = proc.stdout.splitlines()
    return {a: re.sub(r" \(in [^)]*\).*", "", n) for a, n in zip(addrs, names)}


def attribute(stack, names):
    frames = [names[a] for a in reversed(stack) if a in names]
    frames = [f for f in frames if not f.startswith(SKIP_PREFIX)]
    return frames[0] if frames else "(系统/SwiftUI 框架)"


def swiftui_update_report(trace: str, top: int) -> None:
    """SwiftUI 模板录制才有：按视图统计 body 重算的次数与总耗时（回答「谁在被反复重算」）。"""
    xpath = '/trace-toc/run[1]/data/table[@schema="swiftui-updates"]'
    text = ""
    for _ in range(4):
        proc = subprocess.run(["xcrun", "xctrace", "export", "--input", trace, "--xpath", xpath],
                              capture_output=True, text=True)
        if "</row>" in proc.stdout:
            text = proc.stdout
            break
    if not text:
        return
    root = ET.fromstring(text[:text.rfind("</row>") + 6] + "</node></trace-query-result>")
    ids, total, count = {}, collections.Counter(), collections.Counter()
    for row in root.iter("row"):
        cells = {}
        for child in row:
            if "ref" in child.attrib:
                child = ids[child.attrib["ref"]]
            elif "id" in child.attrib:
                ids[child.attrib["id"]] = child
            cells[child.tag] = child
        duration = int(cells["duration"].text)
        desc = cells["string"].attrib.get("fmt", "") if "string" in cells else ""
        # row 里有多个 <string>；description 是第一个
        strings = [c for c in row if c.tag == "string"]
        first = strings[0]
        if "ref" in first.attrib:
            first = ids[first.attrib["ref"]]
        desc = re.sub(r"ViewBodyAccessor<|, MainThreadFlags>|DynamicBody<", "", first.attrib.get("fmt", ""))[:90]
        total[desc] += duration
        count[desc] += 1
    print("\n== SwiftUI 视图更新（按总耗时）")
    for name, ns in total.most_common(top):
        print(f"{ns / 1e6:8.0f}ms  ×{count[name]:5d}  {name}")


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("trace")
    ap.add_argument("--dylib", required=True)
    ap.add_argument("--top", type=int, default=20)
    args = ap.parse_args()

    samples = [s for s in parse_main_samples(export_time_samples(args.trace)) if s[1] == "Running"]
    span = (samples[-1][0] - samples[0][0]) / 1e9
    base = find_image_base(args.dylib, samples)
    names = symbolicate(args.dylib, base, samples)

    bursts, cur = [], []
    for s in samples:
        if cur and s[0] - cur[-1][0] > BURST_GAP_NS:
            bursts.append(cur)
            cur = []
        cur.append(s)
    if cur:
        bursts.append(cur)
    long_bursts = sorted((b for b in bursts if b[-1][0] - b[0][0] >= FRAME_NS),
                         key=lambda b: -(b[-1][0] - b[0][0]))

    by_root = collections.Counter(attribute(s[2], names) for s in samples)
    print(f"录制跨度 {span:.0f}s，主线程 CPU {len(samples)}ms（{len(samples) / span / 10:.1f}% 占用）")
    print(f"连续占用 ≥16ms 共 {len(long_bursts)} 次（掉帧级），其中 ≥50ms {sum(1 for b in long_bursts if b[-1][0]-b[0][0] >= 50_000_000)} 次，"
          f"≥100ms {sum(1 for b in long_bursts if b[-1][0]-b[0][0] >= 100_000_000)} 次")
    print("\n== 最长的连续占用")
    for b in long_bursts[:args.top]:
        who = collections.Counter(attribute(s[2], names) for s in b).most_common(2)
        print(f"{b[0][0] / 1e9:6.1f}s {(b[-1][0] - b[0][0]) / 1e6:5.0f}ms  " +
              " | ".join(f"{n[:70]}×{c}" for n, c in who))
    print("\n== 按归因累计 ms（主线程 CPU 总账）")
    for name, ms in by_root.most_common(args.top):
        print(f"{ms:6d}ms  {name[:100]}")
    swiftui_update_report(args.trace, args.top)


if __name__ == "__main__":
    main()
