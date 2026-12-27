#!/usr/bin/env python3
# -*- coding: utf-8 -*-
"""
账本搬家 · 真实 App 全流程无头走查（可复跑）

在专属模拟器上用真实界面走完：记一笔（带备注）→ 记退款 → 新建账户 → 转账 → 导出 CSV（分享面板「保存到文件」）
→ 卸载重装当空白设备 → 从「文件」导入 → 撤回 → 重导 → 核对账本/统计/账户 → 第三次导入（应显示 0 条）
→ 再卸载重装当空白设备 → 导入 JSON 完整备份 → 核对期初余额 / 账目 / 幂等（2026-12-27 第二批：JSON 往返）。
每一步截图 + 把当前屏幕全部可见文字存进 evidence/ui_walk/steps.jsonl，最后做断言写出 result.json。

前提：专属模拟器 UDID 环境变量 HOLO_UDID（默认 Holo-LedgerNight-1227）；修复后的 Holo.app 在
/tmp/holo_dd/<哈希>/Build/Products/Debug-iphonesimulator/Holo.app（holo_build.py 的固定产物目录）。
不开 Simulator 窗口；坐标全部取 idb describe-all 的实时 frame。
用法：python3 ui_walk.py [--app Holo.app 路径]
"""
import glob, json, os, shutil, subprocess, sys, time

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
import simui as ui  # noqa: E402

UDID = ui.UDID
APP = os.environ.get(
    "HOLO_APP",
    "/tmp/holo_dd/6d41cd36fba0/Build/Products/Debug-iphonesimulator/Holo.app",
)
OUT = ui.OUT
CHECKS = []


CURRENT_PID = None


def app_pid():
    """App 进程号（模拟器里 launchctl 的记录）；None = 没在跑"""
    r = subprocess.run(["xcrun", "simctl", "spawn", UDID, "launchctl", "list"], capture_output=True, text=True)
    for line in r.stdout.splitlines():
        if "com.holo.Holo" in line and line.split():
            pid = line.split()[0]
            return None if pid == "-" else pid
    return None


def step(name, desc):
    """记一步（截图 + 当前屏幕文字）。App 自己的页面一个字都读不到、或 App 进程换了（模拟器被别的会话
    批量关停后虽会被自动重新开机拉起，但页面位置已丢）——立刻停，不白跑后半程。
    系统分享面板 / 文件选择器的辅助功能树本来就是空的，这几步允许空"""
    ui.step(name, desc)
    if app_pid() != CURRENT_PID:
        raise SystemExit(f"模拟器 / App 在 {name} 处被外部重启（进程号变了），本轮走查作废，需整轮重跑")
    if not any(k in name for k in ("_picker", "_share", "_save_")) and not texts():
        raise SystemExit(f"模拟器在 {name} 处读不到任何文字，本轮走查作废，需整轮重跑")


def sim(*args):
    return subprocess.run(["xcrun", "simctl", *args], capture_output=True, text=True)


def check(name, ok, detail=""):
    CHECKS.append({"check": name, "pass": bool(ok), "detail": detail})
    print(("PASS " if ok else "FAIL ") + name + (f"  — {detail}" if detail else ""))


def texts():
    return [(e.get("AXLabel") or "").strip() for e in ui.elements()]


def has(fragment):
    # 系统键盘会自动大写首字母、把直引号换成弯引号，比对一律不区分大小写
    f = fragment.casefold()
    return any(f in t.casefold() for t in texts())


def tap_ci(fragment):
    """不区分大小写地点第一个含该文字的元素（账户名等用户输入可能被自动大写）"""
    for e in ui.elements():
        if fragment.casefold() in (e.get("AXLabel") or "").casefold():
            f = e["frame"]
            ui.tapxy(int(f["x"] + f["width"] / 2), int(f["y"] + f["height"] / 2))
            return True
    return False


def wait(fragment, seconds=15):
    deadline = time.time() + seconds
    while time.time() < deadline:
        if has(fragment):
            return True
        time.sleep(0.5)
    return False


def fresh_install():
    sim("terminate", UDID, "com.holo.Holo")
    sim("uninstall", UDID, "com.holo.Holo")
    r = sim("install", UDID, APP)
    assert r.returncode == 0, r.stderr
    sim("spawn", UDID, "defaults", "write", "com.holo.Holo", "holo_onboarding_lightweight_v1_completed", "-bool", "YES")
    sim("launch", UDID, "com.holo.Holo")
    time.sleep(14)
    global CURRENT_PID
    CURRENT_PID = app_pid()
    if has("知道了"):
        ui.tap("知道了"); time.sleep(1.5)


def enter_finance():
    ui.tap("财务"); time.sleep(3)


def dismiss_prompts():
    """首笔庆祝弹窗 / 每周回顾询问 / 版本更新说明：哪个在就点哪个的非primary按钮"""
    for _ in range(3):
        hit = False
        for label in ("以后再说", "先不用", "知道了", "关闭新手引导"):
            if has(label):
                ui.tap(label); time.sleep(2); hit = True
                break
        if not hit:
            return


def tap_text(fragment, exact=False, after=1.5):
    ui.tap(fragment, exact=exact); time.sleep(after)


def tap_prefix(prefix):
    """点第一个「标签以某段文字开头」的元素（选项行的标签 = 标题、副标题）"""
    for e in ui.elements():
        if (e.get("AXLabel") or "").strip().startswith(prefix):
            f = e["frame"]
            ui.tapxy(int(f["x"] + f["width"] / 2), int(f["y"] + f["height"] / 2))
            return True
    return False


def attach_receipt():
    """记一笔里从系统相册贴一张小票（相册第一张），给后面「包含小票图片」的 JSON 备份当样本。
    第一次会弹照片权限 → 允许完全访问。系统相册选择器的辅助功能树是空的，第一张图只能按截图量坐标点"""
    ui.tap("票根、添加", exact=True); time.sleep(1.5)
    ui.tap("从相册选择", exact=True); time.sleep(3)
    if has("允许完全访问"):
        ui.tap("允许完全访问", exact=True); time.sleep(4)
    time.sleep(1.5)
    ui.tapxy(50, 145); time.sleep(3)
    assert has("再贴"), "小票没贴上（相册选择后应出现「N 张 · 再贴」）"


def tap_field(fragment, after=2):
    """按可见文字点一个输入控件（备注栏这类 TextArea 的位置随上方内容变，不能写死坐标）"""
    for e in ui.elements():
        if fragment in (e.get("AXLabel") or ""):
            f = e["frame"]
            ui.tapxy(int(f["x"] + f["width"] / 2), int(f["y"] + f["height"] / 2))
            time.sleep(after)
            return True
    return False


def type_amount(digits):
    for d in digits:
        ui.tap(d, exact=True); time.sleep(0.3)
    time.sleep(0.4)


def app_container(kind="data"):
    return sim("get_app_container", UDID, "com.holo.Holo", kind).stdout.strip()


def files_dir():
    return f"/Users/tangyuxuan/Library/Developer/CoreSimulator/Devices/{UDID}/data/Containers/Shared/AppGroup/*/File Provider Storage"


def export_json_backup(since=None):
    """源设备上再导出一份 JSON 完整备份（勾「包含小票图片」）并经系统分享面板保存到「文件」。
    返回落盘的文件路径（有票根时是 .zip，没有票根时是 .json）；没找到本次新文件返回 None"""
    since = since or time.time()
    if not has("包含小票图片"):
        # 上一轮保存到「文件」后导出弹层已关：回到 设置 › 导出数据
        ui.tapxy(361, 785); time.sleep(2.5)
        ui.swipe(200, 700, 200, 350); time.sleep(1.5)
        ui.tap("导出数据"); time.sleep(2.5)
    # 选项行的辅助功能标签是「标题、副标题」拼在一起的（如「JSON、完整备份：…」），按开头匹配才不会点错行
    assert tap_prefix("JSON"), "没找到 JSON 选项行"
    time.sleep(0.6)
    ui.tap("全部", exact=True); time.sleep(0.5)
    assert tap_prefix("包含小票图片"), "没找到「包含小票图片」选项行"
    time.sleep(0.6)
    step("A16_export_json_options", "导出选项：JSON · 全部 · 包含小票图片")
    check("导出选项：JSON 说明写明可在新设备导入恢复", has("可在新设备导入恢复"))
    ui.tap("导出", exact=True); time.sleep(4)
    step("A17_export_json_share", "JSON · 导出 → 系统分享面板")
    ui.tapxy(155, 365); time.sleep(4)        # 保存到「文件」
    step("A18_save_json_to_files", "分享面板 → 保存到「文件」")
    ui.tapxy(347, 110); time.sleep(3)        # 保存
    saved = [f for f in glob.glob(files_dir() + "/HOLO_*") if f.endswith((".json", ".zip"))]
    saved = [f for f in saved if os.path.getmtime(f) > since - 1]
    return saved[0] if len(saved) == 1 else None


def main():
    os.makedirs(OUT, exist_ok=True)
    walk_start = time.time()
    for f in ("steps.jsonl",):
        p = os.path.join(OUT, f)
        if os.path.exists(p):
            os.remove(p)
    ui.ensure_booted()
    # 「文件 › 我的 iPhone」里上一次走查留下的同名 CSV 会让「保存到文件」弹替换确认、文件选择器拿到旧文件——先清掉
    files_glob = f"/Users/tangyuxuan/Library/Developer/CoreSimulator/Devices/{UDID}/data/Containers/Shared/AppGroup/*/File Provider Storage/HOLO_*"
    for stale in [f for f in glob.glob(files_glob) if f.endswith((".csv", ".json", ".zip"))]:
        os.remove(stale)

    # ---------------------------------------------------------------- 源设备
    fresh_install()
    enter_finance()
    step("A01_source_fresh", "源设备：全新安装，进入财务")
    check("源设备账本为空", has("本月支出 ¥0.00"))

    # A1 记一笔 1000：名称留空，备注写「uiwalk remark, with "quotes" and spaces」
    ui.tapxy(356, 710); time.sleep(2.5)   # 右下角「记一笔」悬浮按钮（按坐标，避免匹配到行）
    type_amount("1000")
    ui.tap("餐饮"); time.sleep(1.5)
    ui.tap("午餐"); time.sleep(1.5)
    attach_receipt()
    ui.swipe(200, 700, 200, 380); time.sleep(1.5)
    assert tap_field("补充备注"), "没找到备注栏"
    ui.type_text('uiwalk remark, with "quotes"'); time.sleep(1.2)
    step("A02_add_expense_filled", "记一笔：1000 · 餐饮/午餐 · 贴了一张小票 · 备注 uiwalk remark, with \"quotes\"")
    ui.tap("保存"); time.sleep(3)
    dismiss_prompts()
    step("A03_expense_saved", "保存后账本页")
    check("源设备：本月支出 ¥1,000.00", has("本月支出 ¥1,000.00"))
    check("源设备：备注显示在列表行", has("uiwalk"))

    # A2 记退款 300（收入 · 其他收入/退货 → 引导关联原支出）
    ui.tapxy(356, 710); time.sleep(2.5)
    ui.tapxy(93, 142); time.sleep(1)
    ui.tapxy(274, 337); time.sleep(1.5)
    ui.tapxy(201, 377); time.sleep(1.5)       # 退货 → 出现退款引导
    step("A04_refund_hint", "收入 300 选「退货」后：出现「看起来是退款，关联原支出可自动冲减」")
    check("退款引导条出现", has("看起来是退款"))
    ui.tap("金额"); time.sleep(1.2)
    type_amount("300")
    ui.tap("选择原支出"); time.sleep(2.5)
    step("A05_refund_picker", "点「选择原支出」：候选里有那笔 1000")
    check("退款候选列出原消费", has("餐饮/午餐") and has("¥1,000.00"))
    tap_ci("餐饮/午餐"); time.sleep(2.5)
    step("A06_refund_linked", "选中原支出：将关联原支出")
    check("已关联原支出", has("将关联原支出"))
    ui.tap("保存"); time.sleep(3)
    dismiss_prompts()
    step("A07_refund_saved", "保存退款后账本页")
    check("源设备：本月支出 ¥700.00（1000 − 300）", has("本月支出 ¥700.00"))
    check("源设备：行上显示「已退 ¥300.00」", has("已退 ¥300.00"))

    # A3 新建账户 uiwalk-card（储蓄卡，期初 1000）
    ui.tapxy(40, 785); time.sleep(3)
    ui.tap("添加账户"); time.sleep(2.5)
    ui.tapxy(201, 205); time.sleep(1.2)
    ui.type_text("uiwalk-card"); time.sleep(0.8)
    ui.tapxy(194, 325); time.sleep(0.8)
    ui.tapxy(211, 600); time.sleep(1.0)
    ui.type_text("1000"); time.sleep(0.8)
    step("A08_add_account_filled", "新建账户：uiwalk-card · 储蓄卡 · 期初 1000")
    ui.tapxy(353, 100); time.sleep(2.5)
    step("A09_account_created", "保存新账户")
    check("新账户 uiwalk-card ¥1,000.00", has("uiwalk-card"))

    # A4 转账 现金 → uiwalk-card 500，手续费 2
    ui.tap("账户转账"); time.sleep(2.5)
    ui.tap("¥500"); time.sleep(0.8)
    ui.tap("转入账户"); time.sleep(2)
    tap_ci("uiwalk-card"); time.sleep(1.5)
    ui.tapxy(329, 357); time.sleep(1)
    ui.tap("2", exact=True); time.sleep(0.5)
    ui.tapxy(223, 451); time.sleep(1)
    ui.type_text("uiwalktransfer"); time.sleep(0.8)
    step("A10_transfer_filled", "转账 500 · 现金 → uiwalk-card · 手续费 2")
    check("转账表单预览：仅手续费计入本月支出", has("仅手续费 ¥2.00"))
    ui.tap("保存"); time.sleep(3)
    step("A11_transfer_saved", "保存转账后账户页")
    check("源设备：现金 −¥1,202.00", has("-¥1,202.00"))

    # A5 源设备统计
    ui.tapxy(281, 785); time.sleep(3)
    step("A12_source_stats", "源设备：统计 12 月总览")
    check("源设备：统计 本月支出 ¥702.00 · 总收入 ¥0.00 · 3 笔", has("¥702.00") and has("¥0.00") and has("3 笔"))
    ui.tapxy(107, 133); time.sleep(2.5)
    step("A13_source_detail", "源设备：统计明细")
    src_rows = [t for t in texts() if any(k in t for k in ("手续费", "退款", "转入", "转出至", "已退"))]

    # A6 导出 CSV → 分享面板 → 保存到「文件」
    ui.tapxy(361, 785); time.sleep(2.5)
    ui.swipe(200, 700, 200, 350); time.sleep(1.5)
    ui.tap("导出数据"); time.sleep(2.5)
    ui.tapxy(201, 404); time.sleep(0.5)      # CSV
    ui.tapxy(85, 582); time.sleep(0.5)       # 全部
    ui.tapxy(201, 809); time.sleep(4)        # 导出
    step("A14_export_share", "CSV · 全部 · 导出 → 系统分享面板")
    ui.tapxy(155, 365); time.sleep(4)        # 保存到「文件」
    step("A15_save_to_files", "分享面板 → 保存到「文件」")
    ui.tapxy(347, 110); time.sleep(3)        # 保存
    saved = [f for f in glob.glob(f"/Users/tangyuxuan/Library/Developer/CoreSimulator/Devices/{UDID}/data/Containers/Shared/AppGroup/*/File Provider Storage/HOLO_*.csv")]
    check("「保存到文件」确实落进了「我的 iPhone」（本次新文件）", len(saved) == 1 and os.path.getmtime(saved[0]) > walk_start - 1, ", ".join(os.path.basename(f) for f in saved))
    exported = [f for f in os.listdir(os.path.join(app_container(), "tmp")) if f.startswith("HOLO_") and f.endswith(".csv")]
    check("导出文件已生成", bool(exported), ", ".join(exported))
    os.makedirs(os.path.join(OUT, "export"), exist_ok=True)
    for f in exported:
        shutil.copy(os.path.join(app_container(), "tmp", f), os.path.join(OUT, "export", f))
    csv_path = os.path.join(OUT, "export", exported[0]) if exported else None
    if csv_path:
        content = open(csv_path, encoding="utf-8-sig").read()
        lines = content.splitlines()
        check("导出：表头含身份/关系列与「补充备注」", lines[0].endswith("交易ID,原交易ID,转入账户,手续费,分期组,补充备注"), lines[0])
        check("导出：3 行代表 5 笔", len(lines) == 4, f"{len(lines) - 1} 行")
        check("导出：转账行「转账支出」+ 转入账户 + 手续费", any(",转账支出,500.00,," in l and "iwalk-card,2.00," in l for l in lines))
        import csv as _csv, io
        rows = list(_csv.reader(io.StringIO(content.lstrip("\ufeff"))))
        check("导出：每行列数 = 表头列数", all(len(r) == len(rows[0]) for r in rows), str([len(r) for r in rows]))
        remark_cell = next((r[-1] for r in rows[1:] if r[2] == "支出" and r[3] == "1000.00"), "")
        check("导出：「补充备注」列带着备注原文（含逗号与引号）", "remark, with" in remark_cell and "quotes" in remark_cell, remark_cell)
        hdr = rows[0]
        i_id, i_orig, i_to, i_fee = hdr.index("交易ID"), hdr.index("原交易ID"), hdr.index("转入账户"), hdr.index("手续费")
        check("导出：转账行三要素（转出账户 / 转入账户 / 手续费）列位正确", any(r[2] == "转账支出" and r[6] == "现金" and "iwalk-card" in r[i_to] and r[i_fee] == "2.00" for r in rows[1:]))
        check("导出：退款行「原交易ID」= 支出行「交易ID」", next((r[i_orig] for r in rows[1:] if r[2] == "退款"), "") == next((r[i_id] for r in rows[1:] if r[2] == "支出"), "x"))
        check("导出：时间精确到秒", all(len(l.split(",")[1]) == 8 for l in lines[1:]))
        json.dump({"file": exported[0], "lines": lines}, open(os.path.join(OUT, "export", "exported_content.json"), "w", encoding="utf-8"), ensure_ascii=False, indent=1)

    # A7 导出 JSON 完整备份（勾「包含小票图片」）→ 保存到「文件」
    json_saved = export_json_backup(since=walk_start)
    check("「保存到文件」确实落进了「我的 iPhone」（JSON 备份，本次新文件）", json_saved is not None, json_saved or "没找到 HOLO_*.json / HOLO_*.zip")
    if json_saved:
        os.makedirs(os.path.join(OUT, "export"), exist_ok=True)
        shutil.copy(json_saved, os.path.join(OUT, "export", os.path.basename(json_saved)))

    # ---------------------------------------------------------------- 空白设备
    fresh_install()
    enter_finance()
    step("B01_blank_ledger", "空白设备（卸载重装）：账本为空")
    check("空白设备账本为空", has("本月支出 ¥0.00"))

    last_picked = None

    def import_once(tag, want):
        """设置 › 导入数据 → 系统文件选择器 → 预览页，返回（识别格式, 总行数, 按钮文字）。
        「最近项目」按最后使用时间横排，每导一次顺序就会变（刚用过的排到第 0 列）：按「上次导的是哪种」猜列位，
        到了预览页再核对识别格式，猜错就取消重来换另一列。选择器的辅助功能树是空的，列位置按截图量
        （第 0 列 x≈71、第 1 列 x≈153），want = "csv" / "json" """
        nonlocal last_picked
        for attempt in range(2):
            if attempt == 0:
                ui.tapxy(361, 785); time.sleep(2.5)
                ui.swipe(200, 700, 200, 350); time.sleep(1.5)
            ui.tap("导入数据"); time.sleep(4)
            ui.step(f"{tag}_picker", "导入数据 → 系统文件选择器（最近项目：CSV 与 JSON 备份横排，刚用过的排第 0 列）")
            ui.tapxy(71 if last_picked == want else 153, 256); time.sleep(5)
            ui.swipe(200, 700, 200, 300); time.sleep(1.5)
            ui.step(f"{tag}_preview", "导入预览页")
            t = texts()
            fmt = next((x for x in t if x in ("HOLO", "Holo 备份")), "")
            total = next((x for x in t if "条记录" in x), "")
            btn = next((x for x in t if x.startswith("导入 ") and x.endswith(" 条")), "")
            if (want == "json") == (fmt == "Holo 备份"):
                last_picked = want
                return fmt, total, btn
            ui.tap("取消", exact=True); time.sleep(2)
        raise SystemExit(f"{tag}: 文件选择器里没找到要导入的 {want} 文件")

    fmt, total, btn = import_once("B02", "csv")
    check("预览：识别格式 HOLO", fmt == "HOLO", fmt)
    check("预览：总行数 3 条记录", total == "3 条记录", total)
    check("预览按钮「导入 3 条」= 实际将新增", btn == "导入 3 条", btn)
    ui.tap("导入 3 条"); time.sleep(6)
    step("B03_import_result", "点「导入 3 条」→ 结果页")
    check("结果页：导入完成", has("导入完成"))
    check("结果页：成功导入 3 条", has("3 条"))
    check("结果页：已关联退款 1 笔", has("已关联退款"))

    # 撤回
    ui.tap("撤回此次导入"); time.sleep(2)
    step("B04_undo_confirm", "结果页「撤回此次导入」→ 确认弹窗")
    ui.tap("确认撤回"); time.sleep(4)
    ui.tapxy(120, 785); time.sleep(2.5)
    step("B05_after_undo_ledger", "撤回后账本页")
    check("撤回后：账本回到 0", has("本月支出 ¥0.00"))
    ui.tapxy(40, 785); time.sleep(2.5)
    step("B06_after_undo_accounts", "撤回后账户页")
    check("撤回后：自动建的账户与转账腿一起清掉", not has("uiwalk-card") and has("¥0.00"))

    # 重导
    fmt, total, btn = import_once("B07", "csv")
    check("撤回后重导：预览「导入 3 条」", btn == "导入 3 条", btn)
    ui.tap("导入 3 条"); time.sleep(6)
    step("B08_reimport_result", "撤回后重导：结果页")
    check("重导：导入完成 3 条 + 已关联退款", has("导入完成") and has("已关联退款"))
    ui.tap("完成", exact=True); time.sleep(3)   # 必须精确匹配：子串会先命中标题「导入完成」

    ui.tapxy(120, 785); time.sleep(2.5)
    step("B09_new_ledger", "新设备账本页（导入后）")
    check("新设备：本月支出 ¥702.00", has("本月支出 ¥702.00"))
    check("新设备：备注跟回来了", has("uiwalk"))
    check("新设备：「已退 ¥300.00」", has("已退 ¥300.00"))
    ui.tapxy(281, 785); time.sleep(3)
    step("B10_new_stats", "新设备统计 12 月总览（导入后）")
    check("新设备：统计 本月支出 ¥702.00 · 总收入 ¥0.00 · 3 笔", has("¥702.00") and has("¥0.00") and has("3 笔"))
    ui.tapxy(107, 133); time.sleep(2.5)
    step("B11_new_detail", "新设备统计明细（导入后）")
    new_rows = [t for t in texts() if any(k in t for k in ("手续费", "退款", "转入", "转出至", "已退"))]
    check("新设备：明细行与源设备逐行一致", sorted(src_rows) == sorted(new_rows), f"{len(new_rows)} 行")
    ui.tapxy(40, 785); time.sleep(2.5)
    step("B12_new_accounts", "新设备账户页（导入后）")
    check("新设备：现金 −¥1,202.00（与源设备一致）", has("-¥1,202.00"))
    check("新设备（CSV 导入）：uiwalk-card ¥500.00（源 1,500，差的 1,000 是期初余额——CSV 不带期初，要用 JSON 备份才带得走）", has("uiwalk-card") and has("¥500.00"))

    # 第三次导入：应全部识别为已存在
    fmt, total, btn = import_once("B13", "csv")
    check("第三次导入：预览按钮「导入 0 条」", btn == "导入 0 条", btn)
    step("B14_third_import_preview", "第三次导入预览：按钮「导入 0 条」")
    # 「可导入」的标签和数值在辅助功能树里是两个元素（「可导入」+「0 条」），按整项文字找永远找不到
    check("第三次导入：预览「可导入 0 条」与按钮同一个数（此前并存「可导入 3 条 / 导入 0 条」）",
          "0 条" in texts(), " / ".join(t for t in texts() if "条" in t)[:200])

    # ---------------------------------------------------------------- 空白设备 ②：导入 JSON 完整备份
    with_receipt = bool(json_saved and json_saved.endswith(".zip"))
    fresh_install()
    enter_finance()
    step("C01_blank_ledger_json", "空白设备（再次卸载重装）：账本为空，准备导入 JSON 备份")
    check("空白设备账本为空（JSON 腿）", has("本月支出 ¥0.00"))
    fmt, total, btn = import_once("C02", "json")
    ui.swipe(200, 600, 200, 500); time.sleep(1)   # 让检测结果卡片完整露出（可导入一行在卡片底部）
    check("JSON 预览：识别格式 Holo 备份", fmt == "Holo 备份", fmt)
    check("JSON 预览：总行数 5 条记录（转账三条腿各算一条）", total == "5 条记录", total)
    check("JSON 预览：按钮「导入 5 条」= 可导入 5 条", btn == "导入 5 条" and "5 条" in texts(), f"{btn} / {[t for t in texts() if t.endswith(' 条')]}")
    check("JSON 预览：账户去向写明「新建 1」与「按备份更新」（新设备预置账户被备份里的同名账户更新）",
          has("新建 1 ") and has("按备份更新"), " / ".join(t for t in texts() if "新建" in t))
    check("JSON 预览：没有字段映射 / 科目导入计划区块", not has("字段映射") and not has("科目导入计划"))
    if with_receipt:
        check("JSON 预览：小票图片 1 张", has("小票图片") and has("1 张"), " / ".join(t for t in texts() if "张" in t))
    ui.tap("导入 5 条"); time.sleep(10)
    step("C03_json_import_result", "JSON 备份 → 结果页")
    check("JSON 结果页：导入完成 · 成功导入 5 条 · 已关联退款 · 新建账户 1 个",
          has("导入完成") and has("5 条") and has("已关联退款") and has("1 个"), " / ".join(t for t in texts() if t in ("5 条", "1 个", "1 笔")))
    if with_receipt:
        check("JSON 结果页：恢复小票 1 张", has("恢复小票"), " / ".join(t for t in texts() if "小票" in t))
    check("JSON 结果页：不再出现对备份没有意义的「余额核对」区块", not has("余额核对"))
    ui.tap("完成", exact=True); time.sleep(3)   # 必须精确匹配：子串会先命中标题「导入完成」

    ui.tapxy(120, 785); time.sleep(2.5)
    step("C04_json_ledger", "JSON 导入后账本页")
    check("JSON 导入：本月支出 ¥702.00（与源设备一致）", has("本月支出 ¥702.00"))
    check("JSON 导入：「已退 ¥300.00」与备注都在", has("已退 ¥300.00") and has("uiwalk"))
    ui.tapxy(40, 785); time.sleep(2.5)
    step("C05_json_accounts", "JSON 导入后账户页")
    check("JSON 导入：uiwalk-card ¥1,500.00——期初余额 1,000 随备份回来了（CSV 导入只有 ¥500）",
          has("uiwalk-card") and has("¥1,500.00"), " / ".join(t for t in texts() if "¥" in t))
    check("JSON 导入：现金 −¥1,202.00（与源设备一致）", has("-¥1,202.00"))
    # 账户行在辅助功能树里是一个元素（「现金、默认、现金 · CASH、-¥1,202.00、负债」），按开头数行
    check("JSON 导入：账户页没有出现第二个「现金」（备份里的同名预置账户是更新、不是新建）",
          sum(1 for t in texts() if t.startswith("现金、")) == 1, " / ".join(t for t in texts() if t.startswith("现金"))[:160])

    if with_receipt:
        ui.tapxy(120, 785); time.sleep(2.5)
        tap_ci("已退 ¥300.00"); time.sleep(3)
        step("C05b_json_receipt_detail", "JSON 导入后：打开那笔午餐的详情，看小票是否跟着回来")
        check("JSON 导入：小票图片挂回了原账（详情页出现票根 / 相册标记）", has("票根") or has("相册"),
              " / ".join(t for t in texts() if "票" in t or "相册" in t))
        ui.tap("关闭", exact=True); time.sleep(2)              # 关掉「编辑交易」弹层（不保存，不改这笔账）

    fmt, total, btn = import_once("C06", "json")
    check("JSON 重导：预览按钮「导入 0 条」（幂等）", btn == "导入 0 条", btn)
    step("C07_json_reimport_preview", "同一份 JSON 备份第二次导入预览：按钮「导入 0 条」")

    result = {"time": time.strftime("%Y-%m-%d %H:%M:%S"), "pass": sum(c["pass"] for c in CHECKS), "fail": sum(not c["pass"] for c in CHECKS), "checks": CHECKS,
              "source_rows": src_rows, "new_rows": new_rows}
    json.dump(result, open(os.path.join(OUT, "result.json"), "w", encoding="utf-8"), ensure_ascii=False, indent=1)
    print(f"\n== {result['pass']} PASS / {result['fail']} FAIL ==")
    for c in CHECKS:
        if not c["pass"]:
            print("  FAIL:", c["check"], c["detail"])


if __name__ == "__main__":
    main()
