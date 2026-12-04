//
//  PaperToneBand.swift
//  Holo
//
//  外观页「今天的纸色」24 小时色带与当前时刻刻度纯函数。
//  直接复用 HoloPaperPalette / HoloDaylightPeriod 真源，不复制色值。
//

import Foundation

nonisolated enum PaperToneBand {
    /// 24 格小时对应的纸色 hex（下标 = 小时 0…23）。
    static func cellHexes() -> [String] {
        (0..<24).map { hour in
            HoloPaperPalette.daylightPaperHex(HoloDaylightPeriod.period(forHour: hour))
        }
    }

    /// 当前时刻在 0–24 点色带上的横向比例 [0, 1]。
    static func markerFraction(at date: Date, calendar: Calendar) -> Double {
        let comps = calendar.dateComponents([.hour, .minute], from: date)
        let hour = Double(comps.hour ?? 0)
        let minute = Double(comps.minute ?? 0)
        return min(max((hour + minute / 60.0) / 24.0, 0), 1)
    }

    /// 当前时刻标签 "HH:mm"（DateFormatter + zh_CN）。
    static func nowLabel(at date: Date, calendar: Calendar) -> String {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "zh_CN")
        formatter.calendar = Calendar(identifier: .gregorian)
        formatter.timeZone = calendar.timeZone
        formatter.dateFormat = "HH:mm"
        return formatter.string(from: date)
    }
}
