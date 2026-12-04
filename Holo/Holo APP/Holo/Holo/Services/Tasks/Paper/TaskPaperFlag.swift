//
//  TaskPaperFlag.swift
//  Holo
//
//  任务纸感界面（R4 列表 / 时间轴 / 新建）回退开关：默认开启，
//  关闭可一键切回旧版视图，不动数据与模型。
//

import Foundation

nonisolated enum TaskPaperFlag {
    static let defaultsKey = "uiTaskPaperV3Enabled"

    static var isEnabled: Bool {
        if let stored = UserDefaults.standard.object(forKey: defaultsKey) as? Bool {
            return stored
        }
        return true
    }
}
