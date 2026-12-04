//
//  HoloUIRollout.swift
//  Holo
//
//  个人页与设置纸本改版内部回退开关读取（不暴露用户界面）。
//  使用 UserDefaults.bool(forKey:) 以兼容启动参数传入的 "YES"/"NO" 字符串。
//

import Foundation

nonisolated enum HoloUIRollout {
    static let personalV3Key = "uiPersonalV3Enabled"

    /// 键不存在 = 默认开启；键存在 = 走 bool(forKey:) 转换（兼容 "YES"/"NO"、0/1、Bool）。
    static func isPersonalV3Enabled(defaults: UserDefaults = .standard) -> Bool {
        guard defaults.object(forKey: personalV3Key) != nil else { return true }
        return defaults.bool(forKey: personalV3Key)
    }
}
