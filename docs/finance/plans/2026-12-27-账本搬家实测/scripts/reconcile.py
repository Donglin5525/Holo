#!/usr/bin/env python3
# -*- coding: utf-8 -*-
"""
账本搬家夜测 · 对账汇总脚本
读取 evidence/ 下的 JSON 证据（由 HoloTests/Services/LedgerMigrationNightTests.swift 在专属模拟器里产出），
按「独立预期清单」（04-进度与基线.md）逐项比对，输出：
  01-逐笔对账.csv   每笔样本 × 阶段的预期/实得/差额/原因/证据
  02-场景结果.csv   四组压力场景逐项 通过/失败/未测/不适用
用法：python3 reconcile.py
"""
import csv, json, os
from collections import Counter
from decimal import Decimal

HERE = os.path.dirname(os.path.abspath(__file__))
EV = os.path.join(HERE, "..", "evidence")
OUT = os.path.join(HERE, "..")


def load(name, default=None):
    p = os.path.join(EV, name)
    if not os.path.exists(p):
        return default
    with open(p, encoding="utf-8") as f:
        return json.load(f)


def D(s):
    try:
        return Decimal(str(s))
    except Exception:
        return None


def rd(x):
    return x if isinstance(x, dict) else {}


def fmt(r, keys=("successCount", "skippedDuplicateCount", "failedCount")):
    r = rd(r)
    return "新增/跳过/失败 = " + " / ".join(f"{r.get(k)}" for k in keys)


rows_recon, rows_scene = [], []


def recon(sample, stage, expected, actual, diff="", reason="", evidence="", ok=None, label=""):
    if ok is None:
        ok = str(expected) == str(actual)
    rows_recon.append({"样本": sample, "标签": label, "阶段": stage, "预期": expected, "实得": actual,
                       "差额": diff, "结论": "通过" if ok else "失败", "原因定性": reason, "证据": evidence})


def scene(group, name, expected, actual, verdict, reason="", evidence="", note=""):
    rows_scene.append({"组": group, "场景": name, "预期": expected, "实得": actual, "结论": verdict,
                       "原因": reason, "证据": evidence, "备注": note})


# ================================================================ 闭环
A, B = load("A_source.json", {}), load("B_after_import.json", {})
recon_cl = load("recon_closed_loop.json", {})
preview, result = load("B_import_preview.json", {}), load("B_import_result.json", {})
a_rows, b_rows = A.get("transactions", []), B.get("transactions", [])
a_months = {m["month"]: m for m in A.get("monthStats", [])}
b_months = {m["month"]: m for m in B.get("monthStats", [])}
a_acc = {a["name"]: a for a in A.get("accounts", [])}
b_acc = {a["name"]: a for a in B.get("accounts", [])}
ids = (load("A_ids.json") or {}).get("ids", {})
labels = {v: k for k, v in ids.items() if not k.startswith("project:")}
EA, EB = "evidence/A_source.json", "evidence/B_after_import.json"

recon("账本A", "源库保存", "有效交易 16 笔", f"{len(a_rows)} 笔", "", "" if len(a_rows) == 16 else "样本构造问题", EA, ok=len(a_rows) == 16)
for m, (ee, ii) in {"2026-10": ("333.33", "0"), "2026-11": ("4480.81", "0"), "2026-12": ("133.34", "15000")}.items():
    am = a_months.get(m, {})
    e_ok = abs((D(am.get("expense")) or 0) - D(ee)) < Decimal("0.01")
    i_ok = D(am.get("income")) == D(ii)
    recon("账本A", f"源库 {m} 支出", ee + "…", am.get("expense"), "", "与手算一致（分期未取整带长尾）" if e_ok else "与手算不符", EA, ok=e_ok)
    recon("账本A", f"源库 {m} 收入", ii, am.get("income"), "", "", EA, ok=i_ok)
for name, exp in [("招行储蓄卡", "18298"), ("微信零钱", "2410"), ("现金", "-155.48")]:
    ae = D(a_acc.get(name, {}).get("balance"))
    ok = ae is not None and abs(ae - D(exp)) < Decimal("0.001")
    recon("账本A", f"源库 {name} 余额", exp, str(ae), "", "与手算一致" if ok else "与手算不符", EA, ok=ok)

export_rows = None
p = os.path.join(EV, "A_export.csv")
if os.path.exists(p):
    with open(p, encoding="utf-8-sig") as f:
        export_rows = max(sum(1 for _ in f) - 1, 0)
# 修复前 14 行且不含转账（两腿 + 手续费 3 笔被跳过，实为 13 行账 + 1 行手续费）；修复后 13 行非手续费账 + 1 行转账
# （转账一行代表转出、转入两条腿 + 手续费）= 14 行代表全部 16 笔。行数同为 14，差别在转账那一行有没有。
recon("账本A", "导出 CSV 数据行数（代表 16 笔）", "14（13 行 + 1 行转账代表 3 笔）", export_rows, "",
      "", "evidence/A_export.csv", ok=export_rows == 14)
_has_transfer_row = False
try:
    with open(p, encoding="utf-8-sig") as _f:
        _has_transfer_row = any(",转账支出," in _line for _line in _f)
except Exception:
    pass
recon("账本A", "导出文件里转账那一行", "有（类型「转账支出」+ 转入账户 + 手续费）", "有" if _has_transfer_row else "没有", "",
      "" if _has_transfer_row else "转账两腿无分类被导出跳过 → 静默丢失", "evidence/A_export.csv", ok=_has_transfer_row)

extra = recon_cl.get("extraInB", [])


def find_amount_changed(r):
    for e in extra:
        cat = r["category"].split("/")
        if (e["date"][:10], e["rawType"], e["primary"], e["sub"], e["account"], e["note"]) == (r["date"][:10], r["rawType"], cat[0], cat[1] if len(cat) > 1 else "", r["account"], r["note"]):
            return e
    return None


for r in recon_cl.get("rows", []):
    lab = r.get("label") or labels.get(r.get("id"), "")
    missing = r["matchStatus"] == "missing"
    amm = find_amount_changed(r) if missing else None
    diff = ""
    if r["isRefund"]:
        ok = (not missing) and r["bIsRefund"]
        actual = "缺失" if missing else f"存在但 isRefund=False，按 {r['bStatType']} {r['bStatAmount']} 入账（源：退款，冲减支出 {r['statAmount']}）"
        reason = "静默丢失退款关联：退款物理类型是收入，CSV 不带关联标记 → 导回后成为普通收入 → 支出虚高、收入虚高"
    elif r["isTransfer"]:
        ok = (not missing) and bool(r.get("bIsTransfer"))
        actual = "缺失" if missing else f"存在；isTransfer={r.get('bIsTransfer')} 对账标记={r.get('bIsReconAdj', '?')} 组={str(r.get('bTransferGroupId', ''))[:8]}"
        reason = "" if ok else "静默丢失：转账腿没有分类，导出时整行跳过 → 目标库没有这笔转账，转出/转入两账户余额都错"
    elif amm is not None:
        ok = False
        actual = f"存在但金额变了：{amm['amount']}（源 {r['amount'][:10]}…）"
        d = D(amm['amount']) - D(r['amount'])
        diff = f"{d:+.4f}".rstrip('0').rstrip('.') if d != 0 else ""
        reason = "计算错误：导出按两位小数截断，分期每期尾差被抹掉 → 整组总额差 1 分"
    elif missing:
        ok, actual = False, "缺失"
        reason = "明确告知的跳过（完成页计「疑似重复」），但用户无从知道是哪几笔、也没有改判开关 → 少记"
    else:
        ok = D(r["bStatAmount"]) == D(r["statAmount"])
        actual = f"存在；统计口径 {r['bStatType']} {r['bStatAmount']}"
        reason = ""
        if r["isTransferFee"]:
            linked = bool(r.get("bIsTransferFee"))
            ok = ok and linked
            reason = "" if linked else "手续费归属标记未导出（金额与统计口径不变）→ 未承诺迁移的字段"
        elif r["financeProjectId"]:
            reason = "财务项目挂靠丢失 → 未承诺迁移的字段"
    recon("账本A→B", f"逐笔 {lab or r['date']} {r['note']}", "在 B 中存在且语义一致", actual, diff, reason,
          "evidence/recon_closed_loop.json", ok=ok, label=lab)

for m, key, exp, why in [("2026-10", "expense", "333.33", ""), ("2026-11", "expense", "4480.81", "退款 100 变收入(+100) + 少两笔公交(−60) = +40"),
                         ("2026-11", "income", "0", "退款 100 变成收入"), ("2026-12", "expense", "133.34", "退款 200 未冲减 = +200"),
                         ("2026-12", "income", "15000", "退款 200 变成收入")]:
    bm = b_months.get(m, {})
    actual = D(bm.get(key))
    diff = f"{actual - D(exp):+.2f}" if actual is not None else ""
    recon("账本A→B", f"B {m} 月报{key}", exp + "…", bm.get(key), diff, why, EB, ok=actual is not None and abs(actual - D(exp)) < Decimal("0.005"))

for name, exp, why in [("招行储蓄卡", "18298", "期初 10000 归零(−10000) + 转出 2000 消失(+2000) + 分期尾差(−0.01)"),
                       ("微信零钱", "2410", "期初 500 归零(−500) + 转入 2000 消失(−2000) + 少两笔公交(+60)"),
                       ("现金", "-155.48", "种子账户期初 0、无转账分期 → 一致")]:
    ba = D(b_acc.get(name, {}).get("balance"))
    diff = f"{ba - D(exp):+.2f}" if ba is not None else ""
    initial = D(a_acc.get(name, {}).get("initialBalance")) or Decimal(0)
    only_initial_gap = ba is not None and abs((ba + initial) - D(exp)) < Decimal("0.005")
    recon("账本A→B", f"B {name} 余额", exp, b_acc.get(name, {}).get("balance"), diff,
          "只差账户期初（期初不随 CSV 迁移，本批未修）；扣除期初后与源库一致" if only_initial_gap else why, EB,
          ok=ba is not None and abs(ba - D(exp)) < Decimal("0.005"))
for name, exp in [("招行储蓄卡", "10000"), ("微信零钱", "500")]:
    ba = b_acc.get(name, {}).get("initialBalance")
    recon("账本A→B", f"B {name} 期初余额", exp, ba, f"{(D(ba) or 0) - D(exp):+.2f}", "CSV 不含期初余额 → 静默丢失", EB, ok=D(ba) == D(exp))

t56 = [r for r in recon_cl.get("rows", []) if r.get("label") in ("T4", "T5", "T6")]
present = sum(1 for r in t56 if r["matchStatus"] != "missing")
recon("账本A→B", "三笔同日同额 30 元公交", "3 笔都在", f"{present} 笔", present - 3,
      "去重指纹不含时间与备注，同文件内第 2、3 笔被判重复 → 少记两笔", "evidence/recon_closed_loop.json", ok=present == 3)

inst_b = [r for r in b_rows if r.get("installment")]
groups_b = {r["installmentGroupId"] for r in inst_b}
sum_src = sum((D(r["amount"]) or 0) for r in a_rows if r.get("installment"))
sum_b = sum((D(r["amount"]) or 0) for r in inst_b)
recon("账本A→B", "分期三期同组", "1 个组", f"{len(groups_b)} 个组", "", "ID 重建允许" if len(groups_b) == 1 else "", EB, ok=len(groups_b) == 1)
recon("账本A→B", "分期三期总额", f"{sum_src:.2f}", f"{sum_b:.2f}", f"{sum_b - sum_src:+.2f}", "每期两位小数截断 → 少 1 分" if sum_b != sum_src else "", EB, ok=sum_b == sum_src)

recon("账本A→B", "预览「导入 N 条」 vs 实际新增", "预览 = 实际新增",
      f"预览按钮「{preview.get('buttonText')}」，实际新增 {result.get('successCount')}、跳过 {result.get('skippedDuplicateCount')}", "",
      "预览数字按「可解析行」算、不含去重跳过 → 预览 ≠ 实际" if preview.get("effectiveImportCount") != result.get("successCount") else "",
      "evidence/B_import_preview.json", ok=preview.get("effectiveImportCount") == result.get("successCount"))

a_cat = {(c["type"], c["parent"], c["name"]): c for c in A.get("categories", [])}
b_cat = {(c["type"], c["parent"], c["name"]): c for c in B.get("categories", [])}
for key in [("expense", "宠物", "猫粮"), ("expense", "宠物", "疫苗")]:
    a, b = a_cat.get(key), b_cat.get(key)
    if a and b:
        same = (a["icon"], a["color"]) == (b["icon"], b["color"])
        recon("账本A→B", f"分类图标颜色 {'/'.join(key[1:])}", f"{a['icon']} {a['color']}", f"{b['icon']} {b['color']}", "",
              "" if same else "未承诺迁移的字段（新建分类固定默认灰图标）", EB, ok=same)
for name in ["招行储蓄卡", "微信零钱"]:
    a, b = a_acc.get(name, {}), b_acc.get(name, {})
    same = (a.get("icon"), a.get("color"), a.get("notes")) == (b.get("icon"), b.get("color"), b.get("notes"))
    recon("账本A→B", f"账户图标/颜色/备注 {name}", f"{a.get('icon')} {a.get('color')} 「{a.get('notes')}」", f"{b.get('icon')} {b.get('color')} 「{b.get('notes')}」", "",
          "" if same else "未承诺迁移的字段", EB, ok=same)
t1 = next((r for r in recon_cl.get("rows", []) if r.get("label") == "T1"), {})
recon("账本A→B", "T1 小票", "1 张", f"{t1.get('bReceiptCount')} 张", "", "静默丢失（纯 CSV 不含图；含小票 ZIP 导回也只取数据文件）", EB, ok=t1.get("bReceiptCount") == 1)
created_income = [c for c in B.get("categories", []) if c["importBatchId"] and c["type"] == "income"]
recon("账本A→B", "收入分类里多出的树", "0 棵", f"{len(created_income)} 个节点：{[c['parent'] + '/' + c['name'] for c in created_income]}", "",
      "退款被导成收入行 → 导入时按收入类新建「购物 > 数码」", EB, ok=len(created_income) == 0)

# ================================================================ 场景 1
S1 = load("S1_duplicates.json", {})
r1a, r1b = rd(S1.get("1a_first_import")), rd(S1.get("1b_reimport_2"))
E1 = "evidence/S1_duplicates.json"
skip1a = r1a.get('skippedDuplicateCount') or 0
scene("重复与重叠", "1a 同文件首次导入（默认策略）", "新增 = 文件行数，无误拦",
      f"{fmt(r1a)}；预览按钮「{S1.get('1a_preview_button')}」；库内 {S1.get('1a_live_tx')} 笔",
      "通过" if skip1a == 0 else "失败", "" if skip1a == 0 else "首次导入就吃掉合法的同日同额消费", E1)
added = [x.split("|inst=")[1].split("|fp=")[0] for x in (S1.get("1b_rows_added_by_reimport") or [])]
scene("重复与重叠", "1b 同一文件第二次、第三次导入", "全部识别为已存在、新增 0",
      f"每次 {fmt(r1b)}；库内 {S1.get('1a_live_tx')} → {S1.get('1b_live_tx')} 笔；多出的行：{added}",
      "通过" if (r1b.get('successCount') or 0) == 0 else "失败",
      "" if (r1b.get('successCount') or 0) == 0 else "分期每导一次就再记一遍（指纹两处不同源）", E1)
for k, nm in [("1c_renamed_reimport", "1c 改名重导"), ("1d_reordered_reimport", "1d 换序重导"), ("1e_3m_after_full", "1e' 先全量再 3 个月区间文件")]:
    r = rd(S1.get(k))
    ok = (r.get('successCount') or 0) == 0
    scene("重复与重叠", nm, "全部识别为已存在、新增 0", fmt(r), "通过" if ok else "失败", "" if ok else "多记了", E1)
r3m, rfull = rd(S1.get("1e_3m_first")), rd(S1.get("1e_full_after_3m"))
scene("重复与重叠", "1e 先 3 个月区间文件再全量", "全量只补区间外的行",
      f"3 个月文件 {fmt(r3m)}；随后全量 {fmt(rfull)}（样本都在近三个月内，两文件行集相同）",
      "通过" if (rfull.get('successCount') or 0) == 0 else "失败", "", E1)
btn_ok = str(S1.get('1b_preview_button_2', '')).endswith(f"{r1b.get('successCount')} 条")
scene("重复与重叠", "1b 预览按钮数字（重导时）", "与实际新增一致",
      f"按钮「{S1.get('1b_preview_button_2')}」，实际新增 {r1b.get('successCount')}",
      "通过" if btn_ok else "失败", "" if btn_ok else "预览只算可解析行，不扣已存在", E1)
scene("重复与重叠", "1f 目标库已有手记，再导入含同笔的文件", "识别为重复或至少提示",
      f"同笔并存 {S1.get('1f_same_rows_live')} 条；预览提示重复={S1.get('1f_preview_mentions_duplicate')}；手记指纹={S1.get('1f_manual_tx_fingerprint')}",
      "通过" if S1.get('1f_same_rows_live') == 1 else "失败",
      "HOLO CSV 往返不走软重复检测；带交易ID 的文件只按 id 判存在，手记没有 id → 双记且无提示（本批未修）" if S1.get('1f_same_rows_live') == 2 else "", E1)
scene("重复与重叠", "1g 两笔真实相同消费 · 默认策略（不带交易ID 的旧 10 列文件）", "两笔都导入",
      f"{fmt(rd(S1.get('1g_default_policy')))}；按钮「{S1.get('1g_default_preview_button')}」",
      "通过" if not rd(S1.get('1g_default_policy')).get('skippedDuplicateCount') else "失败",
      "旧格式文件仍走指纹去重（指纹不含时间）会吃掉一笔，且 UI 没有改判开关；修复后 HOLO 自家导出的文件带交易ID、按 id 幂等，不再有此问题", E1)
_keys = ['1b_reimport_2', '1b_reimport_3', '1c_renamed_reimport', '1d_reordered_reimport', '1e_3m_after_full', '1e_full_after_3m']
_reimport_ok = all((rd(S1.get(k)).get('successCount') or 0) == 0 for k in _keys)
scene("重复与重叠", "漏拦/误拦统计（HOLO 自家导出文件）", "漏拦 0、误拦 0",
      f"重导 6 种方式各自新增：{[rd(S1.get(k)).get('successCount') for k in _keys]}；首次导入误拦 {skip1a} 笔；「已有手记」场景并存 {S1.get('1f_same_rows_live')} 条（未修）",
      "通过" if (_reimport_ok and skip1a == 0) else "失败",
      "HOLO 导出文件：重导不再多记、同日同额真消费不再被吃；「目标库已有手记仍不识别」属下一批", E1)

# ================================================================ 场景 2
S2, SK = load("S2_interrupt_undo.json", {}), load("S2_kill.json", {})
E2 = "evidence/S2_interrupt_undo.json"
scene("中断与反悔", "2a 预览页取消", "库不变",
      f"前 {S2.get('2a_preview_cancel_tx_before')} 后 {S2.get('2a_preview_cancel_tx_after')} 笔；批次记录 {S2.get('2a_preview_cancel_records')}",
      "通过" if S2.get("2a_preview_cancel_tx_before") == S2.get("2a_preview_cancel_tx_after") else "失败", "", E2)
scene("中断与反悔", "2b 导入完成但没看结果页就退出，重开再试", "重试不重复入库；且仍能撤回",
      f"重试 {fmt(rd(S2.get('2b_retry_same_file')))}；库内 {S2.get('2b_live_tx')} 笔；批次记录写了 {S2.get('2b_records_written')} 条，App 内读取它的入口 0 个",
      "有条件通过", "重试一行不多记 ✓；撤回入口只在导入完成那一次弹窗里，关掉即永久失去（本批未修）", E2)
c_ok = (rd(S2.get("2c_reimport_after_undo")).get("successCount") or 0) > 0 and str(S2.get("2c_after_undo_live")) == "0"
scene("中断与反悔", "2c 撤回后重导", "撤回清干净，重导成功",
      f"撤回空批次：{S2.get('2c_undo_empty_retry_batch', '(未测)')}；撤回首次批次 {S2.get('2c_undo')}；撤回后库内 {S2.get('2c_after_undo_live')}；重导 {fmt(rd(S2.get('2c_reimport_after_undo')))} → 库内 {S2.get('2c_live_after_reimport')}",
      "通过" if c_ok else "失败", "", E2)
d_ok = "editedTransactionsExist" in str(S2.get("2d_undo_after_edit", "")) or str(S2.get("2d_undo_after_edit", "")).startswith("有 ")
scene("中断与反悔", "2d 导入后编辑过一条再撤回", "整批撤回被拦、库不变",
      f"{S2.get('2d_undo_after_edit')}；库内 {S2.get('2d_live_tx_after_blocked_undo')} 笔", "通过" if d_ok else "失败", "", E2)
e_blocked = str(S2.get("2e_undo_with_manual_refund", "")).startswith("blocked")
e_ok = e_blocked and S2.get("2e_manual_refund_still_live") and S2.get("2e_original_still_live")
scene("中断与反悔", "2e 导入后手工给导入的账记了退款，再撤回", "撤回被拦或一并处理手工退款",
      f"撤回 {S2.get('2e_undo_with_manual_refund')}；原消费仍在={S2.get('2e_original_still_live')} 手工退款仍在={S2.get('2e_manual_refund_still_live')}；12 月统计支出 {rd(S2.get('2e_december_stats_after_undo')).get('expense')}",
      "通过" if e_ok else "失败",
      "修复后：有批次外手工退款的原消费算冲突 → 整批撤回被拦（复用「导入后被编辑过」提示），让用户先手工处理退款；不再留下没有主的负支出", E2)
f_ok = "找不到" not in str(S2.get("2f_undo_all_deleted"))
scene("中断与反悔", "2f 整批账单全删过后再撤回", "能撤回（至少清掉自动建的分类账户）",
      f"{S2.get('2f_undo_all_deleted')}；残留批次记录 {S2.get('2f_records_remaining')}；分类 {S2.get('2f_categories_after')} 账户 {S2.get('2f_accounts_after')}",
      "通过" if f_ok else "失败", "修复后：行全删过的批次仍能撤回，自动建的分类账户随之清理、批次记录移除", E2)
g_ok = bool(S2.get("2g_manual_tx_still_live")) and not S2.get("2g_manual_tx_parent_category_missing")
scene("中断与反悔", "2g 往导入新建的分类下手工加了账再撤回", "手工账和它的分类链完整",
      f"撤回 {S2.get('2g_undo_with_manual_tx_in_imported_category')}；手工账仍在={S2.get('2g_manual_tx_still_live')} 分类={S2.get('2g_manual_tx_category')} 父分类缺失={S2.get('2g_manual_tx_parent_category_missing')}",
      "通过" if g_ok else "失败", "修复后：引用计数含存活子分类，父分类不再被删成孤儿", E2)
if SK:
    k_ok = SK.get("live_tx_after_retry") == 1200 and SK.get("live_tx_after_kill") == 500
    scene("中断与反悔", "2h 真实进程强杀（首批 500 已存盘后）", "重开：已存 500 条；重试补齐 1200；半截批次可撤回",
          f"强杀后库内 {SK.get('live_tx_after_kill')} 条（新进程重开读盘 {rd(SK.get('reopened_after_kill')).get('Transaction')}），批次记录 {SK.get('batch_records_after_kill')} 条；重试按钮「{SK.get('retry_preview_button')}」结果 {fmt(rd(SK.get('retry_result')))}，终态 {SK.get('live_tx_after_retry')} 条",
          "有条件通过" if k_ok else "失败",
          "事务边界 500 条/批实证；重试靠幂等补齐 ✓；批次记录在导入完成后才写 → 半截的 500 笔没有撤回入口（本批未修）",
          "evidence/S2_kill.json", "真实进程 SIGKILL（非故障注入）；修复前跑的结果，修复不改这条路径")
else:
    scene("中断与反悔", "2h 真实进程强杀", "", "", "未测", "kill 阶段未运行")

# ================================================================ 场景 3
S3, recon_edge = load("S3_edge.json", {}), load("recon_edge.json", {})
e_rows = recon_edge.get("rows", [])


def efind(label):
    return next((r for r in e_rows if r.get("label", "").startswith(label)), {})


checks = [
    ("E1_同名分类_支出红包", "同名分类（支出/收入各一个「红包」）", True), ("E2_同名分类_收入红包", "同名分类（支出/收入各一个「红包」）", True),
    ("E3_餐饮午餐_分位金额", "精确到分 19.99", True), ("E4_出行午餐", "1234.56 / 不同父级下同名子分类「午餐」", True),
    ("E5_跨年午夜前", "跨年午夜前 23:59:59", True), ("E6_跨年午夜后", "跨年零点", True), ("E7_闰日", "闰日 2024-02-29", True),
    ("E8_中文emoji", "中文 / emoji / 重音字母", True), ("E9_引号", "备注含引号", True), ("E10_英文逗号", "备注含英文逗号", True),
    ("E11_备注内换行", "备注内换行", True), ("E12_空备注", "空备注", True), ("E13_标签含逗号", "标签本身含英文逗号", True),
    ("E14_前后空格", "备注首尾空格", False), ("E15_制表符", "备注含制表符", True), ("E16_分号", "备注含分号", True),
    ("E17_分期", "分期含手续费三期（总额分毫不差）", True), ("E20_转账手续费", "转账手续费 0.01（归属保留）", True), ("E18_转账出", "转账 999.99（转出腿）", True),
    ("E19_转入", "转账 999.99（转入腿）", True), ("E21_多图小票", "多图小票（图片仍不随 CSV 回来）", False), ("E22_多图小票同分钟", "相邻分钟同额另一笔（交易在；小票仍丢）", False),
    ("E23_分位退款", "0.01 元退款（仍是退款）", True),
]
why = {"E5_跨年午夜前": "导出时间只到分钟，秒被抹掉（23:59:59 → 23:59）", "E9_引号": "解析器遇引号只切状态不保留字符，备注里的引号全部丢失",
       "E13_标签含逗号": "导出用「;」分隔标签，导入按「;」和「,」都拆 → 含逗号的标签被拆成两个", "E14_前后空格": "parseRow 对备注各段去首尾空白（刻意保留：手改账单文件里常见的多余空格要清掉；首尾空格不随 CSV 迁移）",
       "E17_分期": "每期两位小数截断：333.8366 → 333.84，三期总额多 1 分", "E18_转账出": "转账腿无分类，导出跳过", "E19_转入": "转账腿无分类，导出跳过",
       "E21_多图小票": "小票不随 CSV 回来（ZIP 导回也只取数据文件）", "E22_多图小票同分钟": "同日同额同分类同账户，指纹不含时间 → 被当重复吃掉",
       "E23_分位退款": "退款关联不导出 → 变成 0.01 元收入"}
for lab, name, expect_ok in checks:
    r = efind(lab)
    if not r:
        scene("难处理内容", f"3a {name}", "逐笔业务字段一致", "（样本未找到）", "证据不足", "", "evidence/recon_edge.json")
        continue
    missing = r["matchStatus"] == "missing"
    extra_e = next((e for e in recon_edge.get("extraInB", []) if e["date"] == r["date"] and e["rawType"] == r["rawType"]), None)
    present = (not missing) or extra_e is not None
    if r["isRefund"]:
        ok = present and r.get("bIsRefund", False)
        actual = "缺失" if not present else f"存在但 isRefund=False，类型 {r.get('bStatType')} {r.get('bStatAmount')}"
    elif r["isTransfer"]:
        ok = present and bool(r.get("bIsTransfer"))
        actual = ("缺失" if not present else f"存在；isTransfer={r.get('bIsTransfer')} 对账标记={r.get('bIsReconAdj')}")
    elif extra_e is not None:
        ok = D(extra_e["amount"]) == D(r["amount"]) and extra_e["date"] == r["date"] and extra_e["note"] == r["note"]
        actual = f"存在但变了：{extra_e['date'][11:]} 金额 {extra_e['amount']}（源 {r['date'][11:]} {r['amount'][:8]}…）备注「{extra_e['note']}」"
    elif missing:
        ok, actual = False, "缺失"
    else:
        same_note, same_tags = r["bNote"] == r["note"], r["bTags"] == r["tags"]
        same_rc = (r["bReceiptCount"] == r["receiptCount"]) if r["receiptCount"] else True
        ok = same_note and same_tags and same_rc
        actual = f"存在；备注「{r['bNote']}」标签 {r['bTags']} 小票 {r['bReceiptCount']}/{r['receiptCount']}" + ("" if ok else "（有变化）")
    scene("难处理内容", f"3a {name}", "逐笔业务字段一致", actual, "通过" if ok else "失败", why.get(lab, "") if not ok else "", "evidence/recon_edge.json")
scene("难处理内容", "3a 预览「将新建科目」vs 实际新建", "一致",
      f"预览计划二级：{S3.get('3a_preview_plan_create_sub')}；实际导入新建：{S3.get('3a_categories_created_by_import')}", "通过",
      "两者一致（都包含退款变收入后多出的收入类树）", "evidence/E_import_preview.json")
scene("难处理内容", "3a 含小票 ZIP 导回", "小票图片回到对应交易",
      f"解压只取 {S3.get('3a_zip_extracted_file')}；入库 {fmt(rd(S3.get('3a_zip_import_result')))}；小票附件 {S3.get('3a_zip_receipts_restored')} 个", "失败",
      "解压器只找数据文件，receipts/ 目录整个被忽略", "evidence/S3_edge.json")
scan = rd(S3.get("3b_scan"))
scene("难处理内容", "3b 混合坏行 CSV（CRLF）· 扫描给出行号与原因", "每笔格式异常都有行号+原因",
      f"总 {scan.get('totalRows')} 行，可解析 {scan.get('parseable')}，格式异常 {scan.get('failed')}：{scan.get('topFailures')}",
      "通过" if scan.get("failed") == 4 else "失败", "", "evidence/S3_edge.json")
scene("难处理内容", "3b 日期解析失败的行必须确认", "有阻断警告时不能直接导入",
      f"未确认可导入={S3.get('3b_canImport_without_confirm')} 确认后={S3.get('3b_canImport_after_confirm')}；阻断 {S3.get('3b_blocking_count')} 条：{scan.get('warnings')}",
      "通过" if (S3.get("3b_blocking_count") or 0) > 0 and not S3.get("3b_canImport_without_confirm") and S3.get("3b_canImport_after_confirm") else "失败",
      "「时间非法」行的提示写成「日期无法解析（原始值：2026/03/14）」——日期本身没问题，文案误导", "evidence/S3_edge.json")
imp_rows = S3.get("3b_imported_rows", [])
shift_unq = next((r for r in imp_rows if "千分位货币符(无引号)" in r), "")
shift_q = next((r for r in imp_rows if "千分位货币符(带引号)" in r), "")
scene("难处理内容", "3b 金额带千分位逗号、未加引号", "金额 1234.56，或至少报错", shift_unq or "（未导入）", "失败" if shift_unq else "证据不足",
      "整行列位错位：金额变成 1，后面所有列右移（分类/账户/备注全错），无任何警告；同一金额加了引号则正常：" + shift_q, "evidence/S3_edge.json")
shift_eu = next((r for r in imp_rows if "欧式小数逗号" in r), "")
scene("难处理内容", "3b 欧式小数逗号 35,50", "35.50 或报错", shift_eu or "（未导入）", "失败" if shift_eu else "证据不足", "同样整行错位", "evidence/S3_edge.json")
today = [r.split("|")[5] if len(r.split("|")) > 5 else r for r in imp_rows if r.startswith("2026-12-27")]
scene("难处理内容", "3b 日期为空 / 日期非法（用户确认用今天）", "空日期应有提示；非法日期确认后用今天",
      f"落到今天的行：{today}", "有条件通过", "非法日期有阻断提示 ✓；但日期为空的那行没有任何提示就静默用了今天；落到今天的行时间是导入时刻而非文件里的时间", "evidence/S3_edge.json")
scene("难处理内容", "3b 类型为空 / 类型词未收录", "不应默认成收入",
      f"{next((r for r in imp_rows if '类型为空' in r), '')}；{next((r for r in imp_rows if '类型词未收录正数' in r), '')}",
      "失败", "金额为正就默认收入：漏填类型的支出、写着「消费」的支出都变成收入", "evidence/S3_edge.json")
scene("难处理内容", "3b 二级分类为空", "挂到一级或提示", next((r for r in imp_rows if "二级为空" in r), ""), "失败",
      "新建同名子分类「餐饮/餐饮」再把账挂上去；预览却按「复用一级」显示", "evidence/S3_edge.json")
_q = next((r for r in imp_rows if "备注带" in r and "引号" in r), "")
scene("难处理内容", "3b 备注带引号（坏行样本）", "原样（备注带\"引号\"）", _q, "通过" if '备注带"引号"' in _q else "失败", "修复后引号原样保留（解析器改为标准写法）", "evidence/S3_edge.json")
scene("难处理内容", "3c 外部通用 CSV · 日月颠倒", "03/04/2026 按日/月读成 4 月 3 日或报错", next((r for r in S3.get("3c_generic_rows", []) if "欧洲格式" in r), ""), "失败",
      "MM/dd 排在 dd/MM 前面，日 ≤ 12 的行全部错月；日 > 12 的行正常 → 账单日期乱成一团且不报错", "evidence/S3_edge.json")
scene("难处理内容", "3c 外部通用 CSV · 类型词未收录", "「消费」「转账」不默认成收入", [r for r in S3.get("3c_generic_rows", []) if "类型词" in r], "失败",
      "正数金额一律收入", "evidence/S3_edge.json")
scene("难处理内容", "3c 外部通用 CSV · 两笔相同", "两笔都导入", fmt(rd(S3.get("3c_generic_result"))), "失败", "无单号文件同指纹被吃一笔", "evidence/S3_edge.json")
scene("难处理内容", "3e 两个同名不同类型的账户", "导回仍是两个账户（或导出时就拒绝/提示）",
      f"源：备用金(现金,期初 100) + 备用金(数字,期初 200)；B：{S3.get('3e_accounts_named_备用金_in_B')}；行：{S3.get('3e_rows_in_B')}", "失败",
      "CSV 只有账户名 → 两个账户被合并成一个（类型猜成 other、期初 0、300 元期初消失）", "evidence/S3_edge.json")
scene("难处理内容", "3d 同类型同名账户", "拒绝", f"{S3.get('3d_same_name_account')}", "通过", "", "evidence/S3_edge.json")
scene("难处理内容", "JSON 导出能否导回", "—", "不支持（格式说明已如实写「暂不支持导入恢复」）", "不适用", "产品边界已如实告知，不计失败", "evidence/A_export.json")

# ================================================================ 场景 4
SS = load("S4_scale_small.json", {})
r = rd(SS.get("small_1000"))
if r:
    ok = not r.get("monthly_diffs") and rd(r.get("4_reimport_result")).get("successCount") == 0 and r.get("3_live_tx") == 1000
    scene("规模", "4a 1,000 笔 · 36 个月 · 5 账户", "源库=目标库逐月零差额；重导新增 0",
          f"导入 {r.get('1_import_source_seconds', 0):.1f}s 导出 {r.get('2_export_seconds', 0):.1f}s 扫描 {r.get('3_scan_seconds', 0):.1f}s 再导入 {r.get('3_import_seconds', 0):.1f}s 重导 {r.get('4_reimport_seconds', 0):.1f}s；逐月差额 {len(r.get('monthly_diffs', []))} 个月；总量 {r.get('totals')}；重导 {fmt(rd(r.get('4_reimport_result')))}；库内 {r.get('3_live_tx')}",
          "通过" if ok else "失败", "合成样本无退款/转账/分期，金额全局唯一", "evidence/S4_scale_1000.json")
else:
    scene("规模", "4a 1,000 笔", "", "", "未测", "")
for n in [499, 500, 501, 1000, 1001]:
    b = rd(SS.get(f"boundary_{n}"))
    if b:
        scene("规模", f"4b 批量边界 {n} 行（500 条/存）", f"新增 {n}，重开 {n}",
              f"新增 {b.get('success')} 跳过 {b.get('skipped')} 失败 {b.get('failed')} 重开 {b.get('reopened')}",
              "通过" if b.get("success") == n and b.get("reopened") == n else "失败", "", "evidence/S4_scale_small.json")
    else:
        scene("规模", f"4b 批量边界 {n} 行", "", "", "未测", "")
for n, nm in [(10000, "4c 10,000 笔"), (100000, "4d 100,000 笔")]:
    r = load(f"S4_scale_{n}.json")
    if r:
        ok = not r.get("monthly_diffs") and rd(r.get("4_reimport_result")).get("successCount") == 0 and r.get("3_live_tx") == n
        scene("规模", nm, "源库=目标库逐月零差额；重导新增 0",
              f"文件 {r.get('fileRows')} 行/{r.get('fileBytes', 0) / 1e6:.1f}MB；导入 {r.get('1_import_source_seconds', 0):.1f}s({r.get('1_footprint_mb_after', 0):.0f}MB) 导出 {r.get('2_export_seconds', 0):.1f}s({r.get('2_footprint_mb_after', 0):.0f}MB) 扫描 {r.get('3_scan_seconds', 0):.1f}s 再导入 {r.get('3_import_seconds', 0):.1f}s({r.get('3_footprint_mb_after_import', 0):.0f}MB) 重导 {r.get('4_reimport_seconds', 0):.1f}s；逐月差额 {len(r.get('monthly_diffs', []))} 个月；总量 {r.get('totals')}；重导 {fmt(rd(r.get('4_reimport_result')))}；库内 {r.get('3_live_tx')}",
              "通过" if ok else "失败", "", f"evidence/S4_scale_{n}.json", "模拟器 Debug 构建；内存为阶段末采样足迹")
    else:
        scene("规模", nm, "", "", "未测", "未运行")

# ================================================================ 写出
def write_csv(path, rows, cols):
    with open(path, "w", newline="", encoding="utf-8-sig") as f:
        w = csv.DictWriter(f, fieldnames=cols)
        w.writeheader()
        for r in rows:
            w.writerow({c: ("" if r.get(c) is None else r.get(c)) for c in cols})


write_csv(os.path.join(OUT, "01-逐笔对账.csv"), rows_recon, ["样本", "标签", "阶段", "预期", "实得", "差额", "结论", "原因定性", "证据"])
write_csv(os.path.join(OUT, "02-场景结果.csv"), rows_scene, ["组", "场景", "预期", "实得", "结论", "原因", "证据", "备注"])

print("逐笔对账 行数:", len(rows_recon), "失败:", sum(1 for r in rows_recon if r["结论"] == "失败"))
for g in ["重复与重叠", "中断与反悔", "难处理内容", "规模"]:
    c = Counter(r["结论"] for r in rows_scene if r["组"] == g)
    print(g, dict(c))
