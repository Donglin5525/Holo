//
//  StrongReminderAlarmMetadata.swift
//  Holo
//
//  AlarmKit 强提醒元数据（主 App 与 HoloWidgets 共享）。
//

import Foundation

#if canImport(AlarmKit) && os(iOS)
import AlarmKit

@available(iOS 26.0, *)
struct StrongReminderAlarmMetadata: AlarmMetadata {
    let kindRawValue: String
    let entityIDString: String
    let title: String
    let scheduledTimeText: String
}
#endif
