// probe5_import_decimal_precision.swift —— 独立复现「导入的金额带二进制尾数」
// 运行：swift probe5_import_decimal_precision.swift
// 逻辑抄自：
//   Holo/Holo APP/Holo/Holo/Services/DataImportService.swift:721,725,744   amount = Decimal(cleaned.value)（value 为 Double）
//   Holo/Holo APP/Holo/Holo/Models/FinanceRepository.swift:1044-1046        退款护栏：refunded + amount > original.amountAsDecimal 即拒绝
//   Holo/Holo APP/Holo/Holo/Views/AddTransaction/TransactionSaveHandler.swift:60   手动输入走 Decimal(string:)
//   Holo/Holo APP/Holo/Holo/Models/FinanceRepository.swift:661               分期每期 totalAmount / Decimal(periods)
// 纯数值逻辑，无简化。

import Foundation

func show(_ label: String, _ v: Decimal) { print("  \(label)：\(v)") }

print("1. 导入路径 Decimal(Double) vs 手动输入 Decimal(string:)：")
let imported = Decimal(19.99), typed = Decimal(string: "19.99")!
show("导入 19.99        ", imported)
show("手动输入 19.99    ", typed)
show("导入 1234.56      ", Decimal(1234.56))
show("差额（导入 − 手动）", imported - typed)

print("\n2. 退款护栏（FinanceRepository.swift:1044-1046）：对导入的 19.99 原单做全额退款")
let refunded: Decimal = 0
let refundAmount = typed
print("  refunded(\(refunded)) + amount(\(refundAmount)) > original(\(imported)) → \(refunded + refundAmount > imported ? true : false)  → true 即抛 refundExceedsOriginal")
var ok = false
for cents in stride(from: 1999, through: 1990, by: -1) {
    let a = Decimal(cents) / 100
    if !(refunded + a > imported) { print("  能通过护栏的最大退款额：\(a)（差 \(typed - a)）"); ok = true; break }
}
if !ok { print("  （未能找到可通过的金额）") }

print("\n3. 分期每期金额（FinanceRepository.swift:661）：1000 元分 3 期")
show("perPeriodBase", Decimal(1000) / Decimal(3))
let base = Decimal(1000) / Decimal(3)
show("末期吸收尾差", Decimal(1000) - base * 2)
print("  合计 = \(base * 2 + (Decimal(1000) - base * 2))（守恒，但前两期带 38 位长尾）")

print("\n4. 金额字符串相等比较（BillDuplicateDetector 的比对方式）：")
print("  \"\(imported)\" == \"\(typed)\" → \(String(describing: imported) == String(describing: typed))")
