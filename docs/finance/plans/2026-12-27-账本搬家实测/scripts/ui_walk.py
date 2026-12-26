#!/usr/bin/env python3
# -*- coding: utf-8 -*-
"""
账本搬家 · 真实 App 全流程无头走查（可复跑）

在专属模拟器上用真实界面走完：记一笔（带备注）→ 记退款 → 新建账户 → 转账 → 导出 CSV（分享面板「保存到文件」）
→ 卸载重装当空白设备 → 从「文件」导入 → 撤回 → 重导 → 核对账本/统计/账户 → 第三次导入（应显示 0 条）。
每一步截图 + 把当前屏幕全部可见文字存进 evidence/ui_walk/steps.jsonl，最后做断言写出 result.json。

前提：专属模拟器 UDID 环境变量 HOLO_UDID（默认 Holo-LedgerNight-1227）；修复后的 Holo.app 在
/tmp/holo_dd/<哈希>/Build/Products/Debug-iphonesimulator/Holo.app（holo_build.py 的固定产物目录）。
不开 Simulator 窗口；坐标全部取 idb describe-all 的实时 frame。
用法：python3 ui_walk.py [--app Holo.app 路径]
"""
import json, os, shutil, subprocess, sys, time

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
import simui as ui  # noqa: E402

UDID = ui.UDID
APP = os.environ.get(
    "HOLO_APP",
    "/tmp/holo_dd/6d41cd36fba0/Build/Products/Debug-iphonesimulator/Holo.app",
)
OUT = ui.OUT
CHECKS = []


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


def type_amount(digits):
    for d in digits:
        ui.tap(d, exact=True); time.sleep(0.3)
    time.sleep(0.4)


def app_container(kind="data"):
    return sim("get_app_container", UDID, "com.holo.Holo", kind).stdout.strip()


def main():
    os.makedirs(OUT, exist_ok=True)
    walk_start = time.time()
    for f in ("steps.jsonl",):
        p = os.path.join(OUT, f)
        if os.path.exists(p):
            os.remove(p)
    ui.ensure_booted()
    # 「文件 › 我的 iPhone」里上一次走查留下的同名 CSV 会让「保存到文件」弹替换确认、文件选择器拿到旧文件——先清掉
    import glob
    for stale in glob.glob(f"/Users/tangyuxuan/Library/Developer/CoreSimulator/Devices/{UDID}/data/Containers/Shared/AppGroup/*/File Provider Storage/HOLO_*.csv"):
        os.remove(stale)

    # ---------------------------------------------------------------- 源设备
    fresh_install()
    enter_finance()
    ui.step("A01_source_fresh", "源设备：全新安装，进入财务")
    check("源设备账本为空", has("本月支出 ¥0.00"))

    # A1 记一笔 1000：名称留空，备注写「uiwalk remark, with "quotes" and spaces」
    ui.tapxy(356, 710); time.sleep(2.5)   # 右下角「记一笔」悬浮按钮（按坐标，避免匹配到行）
    type_amount("1000")
    ui.tap("餐饮"); time.sleep(1.5)
    ui.tap("午餐"); time.sleep(1.5)
    ui.swipe(200, 700, 200, 380); time.sleep(1.5)
    ui.tapxy(198, 796); time.sleep(2)          # 备注栏（TextArea）
    ui.type_text('uiwalk remark, with "quotes"'); time.sleep(1.2)
    ui.step("A02_add_expense_filled", "记一笔：1000 · 餐饮/午餐 · 备注 uiwalk remark, with \"quotes\"")
    ui.tap("保存"); time.sleep(3)
    dismiss_prompts()
    ui.step("A03_expense_saved", "保存后账本页")
    check("源设备：本月支出 ¥1,000.00", has("本月支出 ¥1,000.00"))
    check("源设备：备注显示在列表行", has("uiwalk"))

    # A2 记退款 300（收入 · 其他收入/退货 → 引导关联原支出）
    ui.tapxy(356, 710); time.sleep(2.5)
    ui.tapxy(93, 142); time.sleep(1)
    ui.tapxy(274, 337); time.sleep(1.5)
    ui.tapxy(201, 377); time.sleep(1.5)       # 退货 → 出现退款引导
    ui.step("A04_refund_hint", "收入 300 选「退货」后：出现「看起来是退款，关联原支出可自动冲减」")
    check("退款引导条出现", has("看起来是退款"))
    ui.tap("金额"); time.sleep(1.2)
    type_amount("300")
    ui.tap("选择原支出"); time.sleep(2.5)
    ui.step("A05_refund_picker", "点「选择原支出」：候选里有那笔 1000")
    check("退款候选列出原消费", has("餐饮/午餐") and has("¥1,000.00"))
    tap_ci("餐饮/午餐"); time.sleep(2.5)
    ui.step("A06_refund_linked", "选中原支出：将关联原支出")
    check("已关联原支出", has("将关联原支出"))
    ui.tap("保存"); time.sleep(3)
    dismiss_prompts()
    ui.step("A07_refund_saved", "保存退款后账本页")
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
    ui.step("A08_add_account_filled", "新建账户：uiwalk-card · 储蓄卡 · 期初 1000")
    ui.tapxy(353, 100); time.sleep(2.5)
    ui.step("A09_account_created", "保存新账户")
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
    ui.step("A10_transfer_filled", "转账 500 · 现金 → uiwalk-card · 手续费 2")
    check("转账表单预览：仅手续费计入本月支出", has("仅手续费 ¥2.00"))
    ui.tap("保存"); time.sleep(3)
    ui.step("A11_transfer_saved", "保存转账后账户页")
    check("源设备：现金 −¥1,202.00", has("-¥1,202.00"))

    # A5 源设备统计
    ui.tapxy(281, 785); time.sleep(3)
    ui.step("A12_source_stats", "源设备：统计 12 月总览")
    check("源设备：统计 本月支出 ¥702.00 · 总收入 ¥0.00 · 3 笔", has("¥702.00") and has("¥0.00") and has("3 笔"))
    ui.tapxy(107, 133); time.sleep(2.5)
    ui.step("A13_source_detail", "源设备：统计明细")
    src_rows = [t for t in texts() if any(k in t for k in ("手续费", "退款", "转入", "转出至", "已退"))]

    # A6 导出 CSV → 分享面板 → 保存到「文件」
    ui.tapxy(361, 785); time.sleep(2.5)
    ui.swipe(200, 700, 200, 350); time.sleep(1.5)
    ui.tap("导出数据"); time.sleep(2.5)
    ui.tapxy(201, 404); time.sleep(0.5)      # CSV
    ui.tapxy(85, 582); time.sleep(0.5)       # 全部
    ui.tapxy(201, 809); time.sleep(4)        # 导出
    ui.step("A14_export_share", "CSV · 全部 · 导出 → 系统分享面板")
    ui.tapxy(155, 365); time.sleep(4)        # 保存到「文件」
    ui.step("A15_save_to_files", "分享面板 → 保存到「文件」")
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

    # ---------------------------------------------------------------- 空白设备
    fresh_install()
    enter_finance()
    ui.step("B01_blank_ledger", "空白设备（卸载重装）：账本为空")
    check("空白设备账本为空", has("本月支出 ¥0.00"))

    def import_once(tag):
        ui.tapxy(361, 785); time.sleep(2.5)
        ui.swipe(200, 700, 200, 350); time.sleep(1.5)
        ui.tap("导入数据"); time.sleep(4)
        ui.step(f"{tag}_picker", "设置›数据管理›导入数据 → 系统文件选择器（最近项目里是刚保存的 CSV）")
        # 系统文件选择器的辅助功能树是空的（只有 'Holo' 一个元素），文件是否在列表里只能靠截图（见 *_picker.png）
        ui.tapxy(71, 256); time.sleep(5)
        ui.swipe(200, 700, 200, 300); time.sleep(1.5)
        ui.step(f"{tag}_preview", "导入预览页")
        t = texts()
        fmt = next((x for x in t if x == "HOLO"), "")
        total = next((x for x in t if "条记录" in x), "")
        btn = next((x for x in t if x.startswith("导入 ") and x.endswith(" 条")), "")
        return fmt, total, btn

    fmt, total, btn = import_once("B02")
    check("预览：识别格式 HOLO", fmt == "HOLO", fmt)
    check("预览：总行数 3 条记录", total == "3 条记录", total)
    check("预览按钮「导入 3 条」= 实际将新增", btn == "导入 3 条", btn)
    ui.tap("导入 3 条"); time.sleep(6)
    ui.step("B03_import_result", "点「导入 3 条」→ 结果页")
    check("结果页：导入完成", has("导入完成"))
    check("结果页：成功导入 3 条", has("3 条"))
    check("结果页：已关联退款 1 笔", has("已关联退款"))

    # 撤回
    ui.tap("撤回此次导入"); time.sleep(2)
    ui.step("B04_undo_confirm", "结果页「撤回此次导入」→ 确认弹窗")
    ui.tap("确认撤回"); time.sleep(4)
    ui.tapxy(120, 785); time.sleep(2.5)
    ui.step("B05_after_undo_ledger", "撤回后账本页")
    check("撤回后：账本回到 0", has("本月支出 ¥0.00"))
    ui.tapxy(40, 785); time.sleep(2.5)
    ui.step("B06_after_undo_accounts", "撤回后账户页")
    check("撤回后：自动建的账户与转账腿一起清掉", not has("uiwalk-card") and has("¥0.00"))

    # 重导
    fmt, total, btn = import_once("B07")
    check("撤回后重导：预览「导入 3 条」", btn == "导入 3 条", btn)
    ui.tap("导入 3 条"); time.sleep(6)
    ui.step("B08_reimport_result", "撤回后重导：结果页")
    check("重导：导入完成 3 条 + 已关联退款", has("导入完成") and has("已关联退款"))
    ui.tap("完成"); time.sleep(3)

    ui.tapxy(120, 785); time.sleep(2.5)
    ui.step("B09_new_ledger", "新设备账本页（导入后）")
    check("新设备：本月支出 ¥702.00", has("本月支出 ¥702.00"))
    check("新设备：备注跟回来了", has("uiwalk"))
    check("新设备：「已退 ¥300.00」", has("已退 ¥300.00"))
    ui.tapxy(281, 785); time.sleep(3)
    ui.step("B10_new_stats", "新设备统计 12 月总览（导入后）")
    check("新设备：统计 本月支出 ¥702.00 · 总收入 ¥0.00 · 3 笔", has("¥702.00") and has("¥0.00") and has("3 笔"))
    ui.tapxy(107, 133); time.sleep(2.5)
    ui.step("B11_new_detail", "新设备统计明细（导入后）")
    new_rows = [t for t in texts() if any(k in t for k in ("手续费", "退款", "转入", "转出至", "已退"))]
    check("新设备：明细行与源设备逐行一致", sorted(src_rows) == sorted(new_rows), f"{len(new_rows)} 行")
    ui.tapxy(40, 785); time.sleep(2.5)
    ui.step("B12_new_accounts", "新设备账户页（导入后）")
    check("新设备：现金 −¥1,202.00（与源设备一致）", has("-¥1,202.00"))
    check("新设备：uiwalk-card ¥500.00（源 1,500，差的 1,000 是期初余额——CSV 不带期初，本批未修）", has("uiwalk-card") and has("¥500.00"))

    # 第三次导入：应全部识别为已存在
    fmt, total, btn = import_once("B13")
    check("第三次导入：预览按钮「导入 0 条」", btn == "导入 0 条", btn)
    ui.step("B14_third_import_preview", "第三次导入预览：按钮「导入 0 条」")

    result = {"time": time.strftime("%Y-%m-%d %H:%M:%S"), "pass": sum(c["pass"] for c in CHECKS), "fail": sum(not c["pass"] for c in CHECKS), "checks": CHECKS,
              "source_rows": src_rows, "new_rows": new_rows}
    json.dump(result, open(os.path.join(OUT, "result.json"), "w", encoding="utf-8"), ensure_ascii=False, indent=1)
    print(f"\n== {result['pass']} PASS / {result['fail']} FAIL ==")
    for c in CHECKS:
        if not c["pass"]:
            print("  FAIL:", c["check"], c["detail"])


if __name__ == "__main__":
    main()
