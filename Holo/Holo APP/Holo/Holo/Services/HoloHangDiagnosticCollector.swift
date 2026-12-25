#if canImport(UIKit)
//
//  HoloHangDiagnosticCollector.swift
//  Holo
//
//  卡顿取证装置（2026-10-08 掉帧诊断批次）+ 崩溃 / 卡顿上报（2026-12-10 闪退上报）
//
//  背景：东林真机反馈「各功能模块阶段性卡几秒自愈」，代码侧最大嫌疑是
//  CloudKit 分批导入触发的全 App 数据刷新连锁，但按「日志先行」纪律需
//  卡顿时刻的真实主线程调用树才能定罪动手。
//
//  原理：MetricKit 会在主线程挂起 ≥250ms 时自动生成 MXHangDiagnostic
//  （含完整调用树），本采集器只订阅、落盘、打日志，不改变任何运行行为。
//  报告写入 Documents/HangDiagnostics/*.json，真机用
//  devicectl copy from --domain-type appDataContainer 拉回符号化分析。
//  与 CloudImportRelay 的同步批次 os_log 对时，即可回答
//  「卡顿发生时是否恰有 iCloud 导入批次在落地」。
//
//  2026-12-10 起兼任崩溃上报的采集端（东林：用户反馈下载后闪退，而崩溃那一刻 App
//  已死、产品埋点来不及说，装上就崩的用户在服务端完全看不见）。MetricKit 同一份
//  payload 里还会给 MXCrashDiagnostic，本类一并接收：崩溃全部入上报队列，卡顿
//  ≥2 秒的入队，交回即经 HoloProductAnalytics 补报到后端 crash_reports 表。
//

import CryptoKit
import Foundation
import MetricKit
import os.log

final class HoloHangDiagnosticCollector: NSObject, MXMetricManagerSubscriber {

    static let shared = HoloHangDiagnosticCollector()

    private let logger = Logger(subsystem: "com.holo.app", category: "HangMonitor")

    /// 已落盘报告数（日志侧对账用）
    private var savedCount = 0

    private var storageDirectory: URL {
        let dir = URL.documentsDirectory.appendingPathComponent("HangDiagnostics", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }

    private override init() {
        super.init()
    }

    /// 幂等启动（HoloApp.init 调用；hosted test 宿主不装配）
    private var started = false
    func startIfNeeded() {
        guard !started else { return }
        started = true
        MXMetricManager.shared.add(self)
        logger.notice("卡顿取证已启动，既有报告将由系统择机回调")
    }

    // MARK: - MXMetricManagerSubscriber

    func didReceive(_ payloads: [MXDiagnosticPayload]) {
        // 系统择机回调（通常下次启动后），时间戳用收到时刻即可——精确时长在报告内
        // 单份诊断不带发生时刻，payload 只给一个 24 小时窗口；逐个 payload 展开，
        // 取不到原文时间戳的诊断以窗口起点计
        let hangs = payloads.flatMap { payload in
            payload.hangDiagnostics?.map { ($0, payload.timeStampBegin) } ?? []
        }
        let crashes = payloads.flatMap { payload in
            payload.crashDiagnostics?.map { ($0, payload.timeStampBegin) } ?? []
        }
        for (hang, windowBegin) in hangs {
            save(hang, windowBegin: windowBegin)
        }
        for (crash, windowBegin) in crashes {
            save(crash, windowBegin: windowBegin)
        }
        if !hangs.isEmpty {
            logger.notice("收到卡顿报告 \(hangs.count) 份（累计落盘 \(self.savedCount)），拉取路径 Documents/HangDiagnostics")
        }
        if !crashes.isEmpty {
            logger.notice("收到崩溃报告 \(crashes.count) 份（累计落盘 \(self.savedCount)），拉取路径 Documents/HangDiagnostics")
        }
        guard !hangs.isEmpty || !crashes.isEmpty else { return }
        // 交回即报：崩溃循环的用户可能等不到下一次冲刷，这一刻是唯一的上报窗口
        Task { await HoloProductAnalytics.shared.uploadPendingDiagnosticsIfNeeded() }
    }

    /// 卡顿：全部照旧落盘供 devicectl 拉回分析；≥ 2 秒的另入上报队列
    /// （MetricKit 门槛是 250ms，短卡顿量大且多数是系统调度噪声，不占上报额度）。
    private func save(_ hang: MXHangDiagnostic, windowBegin: Date) {
        let durationMs = Int(hang.hangDuration.converted(to: .seconds).value * 1000)
        let json = hang.jsonRepresentation()
        let file = storageDirectory
            .appendingPathComponent("hang-\(Self.fileStamp.string(from: Date()))-\(durationMs)ms.json")
        do {
            try json.write(to: file, options: .atomic)
            savedCount += 1
            // 关键字段同步打日志：不拉文件也能先做粗判（挂起时长 + 落盘文件名对时）
            logger.notice("卡顿 \(durationMs)ms 调用树已落 \(file.lastPathComponent, privacy: .public)")
        } catch {
            logger.error("卡顿报告落盘失败：\(error.localizedDescription, privacy: .public)")
        }
        guard durationMs >= Self.uploadHangThresholdMs else { return }
        enqueue(.hang, windowBegin: windowBegin, json: json, extra: ["durationMs": String(durationMs)])
    }

    /// 崩溃：落盘 + 入上报队列。崩溃是这次上报的主角，一份不漏。
    private func save(_ crash: MXCrashDiagnostic, windowBegin: Date) {
        let json = crash.jsonRepresentation()
        let signal = crash.signal?.intValue ?? 0
        let file = storageDirectory
            .appendingPathComponent("crash-\(Self.fileStamp.string(from: Date()))-sig\(signal).json")
        do {
            try json.write(to: file, options: .atomic)
            savedCount += 1
            logger.notice("崩溃 signal=\(signal, privacy: .public) 调用树已落 \(file.lastPathComponent, privacy: .public)")
        } catch {
            logger.error("崩溃报告落盘失败：\(error.localizedDescription, privacy: .public)")
        }
        enqueue(.crash, windowBegin: windowBegin, json: json, extra: [:])
    }

    private static let uploadHangThresholdMs = 2000

    /// 诊断原文进上报队列。id = 类型 + 原文内容指纹：单份诊断没有自己的时间戳，
    /// 按时间编号会撞，按内容编号则同一份诊断无论被系统派发几次都是同一个号，
    /// 本地与服务端都据此去重。
    private func enqueue(
        _ kind: HoloDiagnosticReportKind,
        windowBegin: Date,
        json: Data,
        extra: [String: String]
    ) {
        var summary = HoloDiagnosticSummary.make(
            json: json,
            executableName: Bundle.main.infoDictionary?["CFBundleExecutable"] as? String,
            extra: extra
        )
        summary["appBuild"] = Bundle.main.infoDictionary?["CFBundleVersion"] as? String
        // 诊断可能延迟交回，不能将接收它的进程误当作崩溃进程。
        summary["reportingLaunchId"] = HoloProductAnalytics.launchID
        let occurred = HoloDiagnosticSummary.occurredDate(json: json, fallback: windowBegin)
        summary["timeBasis"] = occurred == windowBegin ? "window" : "payload"
        let fingerprint = SHA256.hash(data: json).map { String(format: "%02x", $0) }.joined().prefix(24)
        let report = HoloDiagnosticReport(
            id: "\(kind.rawValue)-\(fingerprint)",
            kind: kind,
            timestampMs: Int64(occurred.timeIntervalSince1970 * 1000),
            appVersion: HoloProductAnalytics.appVersion,
            buildChannel: HoloProductAnalytics.buildChannel,
            deviceModel: HoloProductAnalytics.diagnosticDeviceModel,
            osVersion: HoloProductAnalytics.diagnosticOSVersion,
            summary: summary,
            payload: String(data: json, encoding: .utf8)
        )
        HoloProductAnalytics.diagnosticStore.append(report)
        logger.notice("诊断报告入上报队列 kind=\(kind.rawValue, privacy: .public)")
    }

    private static let fileStamp: DateFormatter = {
        let formatter = DateFormatter()
        formatter.dateFormat = "yyyyMMdd-HHmmss"
        formatter.locale = Locale(identifier: "en_US_POSIX")
        return formatter
    }()
}
#endif
