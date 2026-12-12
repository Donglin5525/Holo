//
//  FocusMotion.swift
//  Holo
//
//  专注画面的帧率驱动：把系统电量 / 温度 / 低电量模式 / 触碰时间汇总成快照，
//  交给 FocusPowerGovernor 决策，再用自定义 TimelineSchedule 按「当前应有的帧率」逐帧推进。
//  帧率会随条件实时变化而不重建视图；动画时间用绝对时钟，降帧不会让画面跳变。
//

import SwiftUI
#if os(iOS)
import UIKit
#endif

/// 线程安全的条件快照（TimelineSchedule 在非主线程迭代，主线程写入）
nonisolated final class FocusMotionBox: @unchecked Sendable {
    private let lock = NSLock()
    private var context = FocusPowerContext()
    private var lastInteraction = Date()
    private var coverCount = 0

    func update(_ edit: (inout FocusPowerContext) -> Void) {
        lock.lock(); defer { lock.unlock() }
        edit(&context)
    }

    func noteInteraction(_ date: Date = Date()) {
        lock.lock(); defer { lock.unlock() }
        lastInteraction = date
    }

    func adjustCover(_ delta: Int) {
        lock.lock(); defer { lock.unlock() }
        coverCount = max(0, coverCount + delta)
    }

    func snapshot(now: Date) -> (context: FocusPowerContext, covered: Bool) {
        lock.lock(); defer { lock.unlock() }
        var c = context
        c.secondsSinceInteraction = now.timeIntervalSince(lastInteraction)
        return (c, coverCount > 0)
    }
}

/// 单个动画视图自己的开关（是否滚出屏幕、专注是否暂停）
final class FocusFrameGate: @unchecked Sendable {
    private let lock = NSLock()
    private var visible = true
    private var frozen = false

    var isVisible: Bool {
        get { lock.lock(); defer { lock.unlock() }; return visible }
        set { lock.lock(); defer { lock.unlock() }; visible = newValue }
    }

    var isFrozen: Bool {
        get { lock.lock(); defer { lock.unlock() }; return frozen }
        set { lock.lock(); defer { lock.unlock() }; frozen = newValue }
    }
}

@MainActor
enum FocusMotion {
    nonisolated static let box = FocusMotionBox()
    private static var started = false

    /// 开始监听系统条件（幂等）。可在专注页、预览出现时调用
    static func start() {
        guard !started else { return }
        started = true
        refreshSystemConditions()
        let center = NotificationCenter.default
        center.addObserver(forName: .NSProcessInfoPowerStateDidChange, object: nil, queue: .main) { _ in
            Task { @MainActor in refreshSystemConditions() }
        }
        center.addObserver(forName: ProcessInfo.thermalStateDidChangeNotification, object: nil, queue: .main) { _ in
            Task { @MainActor in refreshSystemConditions() }
        }
        #if os(iOS)
        UIDevice.current.isBatteryMonitoringEnabled = true
        center.addObserver(forName: UIDevice.batteryLevelDidChangeNotification, object: nil, queue: .main) { _ in
            Task { @MainActor in refreshSystemConditions() }
        }
        center.addObserver(forName: UIDevice.batteryStateDidChangeNotification, object: nil, queue: .main) { _ in
            Task { @MainActor in refreshSystemConditions() }
        }
        #endif
    }

    static func refreshSystemConditions() {
        let info = ProcessInfo.processInfo
        let thermal: FocusThermalLevel = switch info.thermalState {
        case .nominal: .nominal
        case .fair: .fair
        case .serious: .serious
        case .critical: .critical
        @unknown default: .nominal
        }
        #if os(iOS)
        let device = UIDevice.current
        let level: Double? = device.batteryLevel >= 0 ? Double(device.batteryLevel) : nil
        let charging = device.batteryState == .charging || device.batteryState == .full
        #else
        let level: Double? = nil
        let charging = true
        #endif
        box.update {
            $0.lowPowerMode = info.isLowPowerModeEnabled
            $0.thermal = thermal
            $0.batteryLevel = level
            $0.isCharging = charging
        }
    }

    /// 用户触碰了屏幕（或刚进入页面）：回到「活跃档」
    static func noteInteraction() { box.noteInteraction() }

    static func setReduceMotion(_ on: Bool) { box.update { $0.reduceMotion = on } }

    /// 有全屏覆盖（弹层、专注页）盖住开始页时，预览暂停
    static func setCovered(_ covered: Bool) { box.adjustCover(covered ? 1 : -1) }
}

enum FocusFrameKind: Sendable { case session, preview }

/// 帧率调度：每一帧之间的间隔由当时的电量、温度、是否在关注实时决定
struct FocusFrameSchedule: TimelineSchedule {
    let kind: FocusFrameKind
    var gate: FocusFrameGate?

    func entries(from startDate: Date, mode: TimelineScheduleMode) -> FocusFrameEntries {
        FocusFrameEntries(cursor: startDate, kind: kind, gate: gate)
    }

    typealias Entries = FocusFrameEntries

    /// 当前目标帧率：> 0 正常；0 = 静态（每秒一帧）；-1 = 暂停（几秒才醒一次）
    static func targetFPS(kind: FocusFrameKind, gate: FocusFrameGate?, now: Date = Date()) -> Int {
        let snap = FocusMotion.box.snapshot(now: now)
        switch kind {
        case .preview:
            if snap.covered || gate?.isVisible == false { return -1 }
            return FocusPowerGovernor.previewFPS(snap.context)
        case .session:
            if gate?.isFrozen == true { return 0 }
            return FocusPowerGovernor.sessionFPS(snap.context)
        }
    }

    /// 画面细节档位（粒子、层数）
    static func detail(kind: FocusFrameKind, gate: FocusFrameGate?, now: Date = Date()) -> Double {
        let fps = targetFPS(kind: kind, gate: gate, now: now)
        return fps > 0 ? FocusPowerGovernor.detail(forFPS: fps) : 1
    }
}

struct FocusFrameEntries: Sequence, IteratorProtocol {
    var cursor: Date
    let kind: FocusFrameKind
    let gate: FocusFrameGate?

    mutating func next() -> Date? {
        let now = Date()
        let fps = FocusFrameSchedule.targetFPS(kind: kind, gate: gate, now: now)
        let step: TimeInterval = fps > 0 ? 1.0 / Double(fps) : (fps == 0 ? 1 : 4)
        cursor = Swift.max(cursor, now).addingTimeInterval(step)
        return cursor
    }
}
