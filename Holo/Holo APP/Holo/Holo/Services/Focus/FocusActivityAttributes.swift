//
//  FocusActivityAttributes.swift
//  Holo
//
//  专注 Live Activity（锁屏卡片 + 灵动岛）的数据契约，主 App 与小组件扩展共用。
//  系统只允许「倒计时文字」与「时间区间进度条」自己走，所以这里传的是起止时间，
//  不是剩余秒数；图形一律是静态小符号（见 HoloFocusLiveActivity）。
//

#if os(iOS)
import ActivityKit
import Foundation

struct FocusActivityAttributes: ActivityAttributes {

    struct ContentState: Codable, Hashable {
        /// 休息阶段（墨蓝）；否则为专注
        var isRest: Bool
        var isPaused: Bool
        /// 意向 rawValue（决定静态小符号）
        var themeRaw: String
        /// 关联对象名；未关联时是意向的单次叫法
        var title: String
        /// 运行中：进度区间 [startDate, endDate]，倒计时由系统自走
        var startDate: Date
        var endDate: Date
        /// 暂停时展示的剩余秒数（暂停期间区间不再前进）
        var pausedRemainingSeconds: Int
        var totalSeconds: Int
    }

    var sessionID: String
}

#endif
