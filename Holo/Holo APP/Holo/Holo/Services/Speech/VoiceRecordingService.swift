//
//  VoiceRecordingService.swift
//  Holo
//
//  语音输入录音服务
//

import AVFoundation
import Foundation

struct VoiceRecordingConfiguration {
    let fileExtension: String
    let formatID: AudioFormatID
    let sampleRate: Double
    let channels: UInt32
    let quality: AVAudioQuality

    nonisolated static let `default` = VoiceRecordingConfiguration(
        fileExtension: "wav",
        formatID: kAudioFormatLinearPCM,
        sampleRate: 16_000,
        channels: 1,
        quality: .high
    )
}

struct VoiceRecordingResult: Equatable {
    let fileURL: URL
    let duration: TimeInterval
}

/// 标准 RIFF/WAVE PCM 文件头构造（16-bit Little-Endian，单声道 16kHz 等通用参数）。
enum VoiceRecordingWAVHeader {
    nonisolated static let headerSize = 44

    nonisolated static func makeHeader(
        pcmByteCount: UInt32,
        sampleRate: UInt32,
        channels: UInt16,
        bitsPerSample: UInt16 = 16
    ) -> Data {
        let byteRate = sampleRate * UInt32(channels) * UInt32(bitsPerSample / 8)
        let blockAlign = channels * (bitsPerSample / 8)
        let riffChunkSize = pcmByteCount &+ 36

        var data = Data(capacity: headerSize)
        data.append(contentsOf: Array("RIFF".utf8))
        appendLittleEndian(riffChunkSize, to: &data)
        data.append(contentsOf: Array("WAVE".utf8))
        data.append(contentsOf: Array("fmt ".utf8))
        appendLittleEndian(UInt32(16), to: &data)
        appendLittleEndian(UInt16(1), to: &data) // PCM
        appendLittleEndian(channels, to: &data)
        appendLittleEndian(sampleRate, to: &data)
        appendLittleEndian(byteRate, to: &data)
        appendLittleEndian(blockAlign, to: &data)
        appendLittleEndian(bitsPerSample, to: &data)
        data.append(contentsOf: Array("data".utf8))
        appendLittleEndian(pcmByteCount, to: &data)
        return data
    }

    nonisolated private static func appendLittleEndian<T: FixedWidthInteger>(_ value: T, to data: inout Data) {
        var le = value.littleEndian
        withUnsafeBytes(of: &le) { data.append(contentsOf: $0) }
    }
}

/// 跨音频回调线程与主线程共享的轻量状态存储，保证顺序读写且不阻塞音频渲染。
private final class VoiceRecordingIOState: @unchecked Sendable {
    private let lock = NSLock()
    private var fileHandle: FileHandle?
    private var pcmByteCount = 0
    private var averagePower: Float = -160
    private var pcmHandler: ((Data) -> Void)?

    func beginSession(fileHandle: FileHandle, pcmHandler: ((Data) -> Void)?) {
        lock.lock()
        self.fileHandle = fileHandle
        self.pcmByteCount = 0
        self.averagePower = -160
        self.pcmHandler = pcmHandler
        lock.unlock()
    }

    func updatePCMHandler(_ handler: ((Data) -> Void)?) {
        lock.lock()
        self.pcmHandler = handler
        lock.unlock()
    }

    func appendPCM(_ data: Data, power: Float) -> (handle: FileHandle?, handler: ((Data) -> Void)?) {
        lock.lock()
        let handle = self.fileHandle
        let handler = self.pcmHandler
        if handle != nil {
            self.pcmByteCount += data.count
            self.averagePower = power
        }
        lock.unlock()
        return (handle, handler)
    }

    func currentByteCount() -> Int {
        lock.lock()
        defer { lock.unlock() }
        return pcmByteCount
    }

    func currentPower() -> Float {
        lock.lock()
        defer { lock.unlock() }
        return averagePower
    }

    func endSession() -> (handle: FileHandle?, pcmByteCount: Int) {
        lock.lock()
        let handle = self.fileHandle
        let count = self.pcmByteCount
        self.fileHandle = nil
        self.pcmHandler = nil
        lock.unlock()
        return (handle, count)
    }
}

@MainActor
protocol VoiceRecordingServiceProviding: AnyObject {
    var currentFileURL: URL? { get }
    var currentTime: TimeInterval { get }
    var onInterruptionBegan: (() -> Void)? { get set }
    var onInterruptionEnded: (() -> Void)? { get set }
    var onAudioPCMData: ((Data) -> Void)? { get set }

    func requestPermission() async -> Bool
    func startRecording() throws
    func pauseRecording()
    func resumeRecording()
    func stopRecording() -> VoiceRecordingResult?
    func cancelRecording()
    func deleteCurrentRecording()
    func cleanupStaleTempFiles()
    func currentPowerLevel() -> Float
}

@MainActor
final class VoiceRecordingService: NSObject, VoiceRecordingServiceProviding, AVAudioRecorderDelegate {
    private let configuration: VoiceRecordingConfiguration
    private let fileManager: FileManager
    private let ioQueue = DispatchQueue(label: "com.holo.voice.recording.io", qos: .userInitiated)
    private let ioState = VoiceRecordingIOState()
    private var audioEngine: AVAudioEngine?
    #if canImport(UIKit)
    private var savedCategory: AVAudioSession.Category?
    private var savedOptions: AVAudioSession.CategoryOptions?
    private var savedMode: AVAudioSession.Mode?
    #endif
    private var interruptionObserver: NSObjectProtocol?
    private var didCleanupStaleFiles = false

    var onInterruptionBegan: (() -> Void)?
    var onInterruptionEnded: (() -> Void)?
    var onAudioPCMData: ((Data) -> Void)? {
        didSet {
            ioState.updatePCMHandler(onAudioPCMData)
        }
    }
    private(set) var currentFileURL: URL?

    var currentTime: TimeInterval {
        Double(ioState.currentByteCount()) / (configuration.sampleRate * Double(configuration.channels) * 2)
    }

    init(
        configuration: VoiceRecordingConfiguration? = nil,
        fileManager: FileManager = .default
    ) {
        self.configuration = configuration ?? .default
        self.fileManager = fileManager
        super.init()
    }

    deinit {
        if let interruptionObserver {
            NotificationCenter.default.removeObserver(interruptionObserver)
        }
    }

    func requestPermission() async -> Bool {
        #if canImport(UIKit)
        await withCheckedContinuation { continuation in
            if #available(iOS 17.0, *) {
                AVAudioApplication.requestRecordPermission { granted in
                    continuation.resume(returning: granted)
                }
            } else {
                AVAudioSession.sharedInstance().requestRecordPermission { granted in
                    continuation.resume(returning: granted)
                }
            }
        }
        #else
        // macOS：沙盒下必须显式请求麦克风授权（需 NSMicrophoneUsageDescription +
        // com.apple.security.device.audio-input）；不请求直接开录会拿到静音/零格式输入
        switch AVCaptureDevice.authorizationStatus(for: .audio) {
        case .authorized:
            return true
        case .notDetermined:
            return await AVCaptureDevice.requestAccess(for: .audio)
        default:
            return false
        }
        #endif
    }

    func startRecording() throws {
        if !didCleanupStaleFiles {
            cleanupStaleTempFiles()
            didCleanupStaleFiles = true
        }

        #if canImport(UIKit)
        try configureAudioSession()
        observeInterruptions()
        #endif

        let url = createTempFileURL()
        fileManager.createFile(atPath: url.path, contents: nil)
        let handle = try FileHandle(forWritingTo: url)
        let placeholderHeader = VoiceRecordingWAVHeader.makeHeader(
            pcmByteCount: 0,
            sampleRate: UInt32(configuration.sampleRate),
            channels: UInt16(configuration.channels),
            bitsPerSample: 16
        )
        try handle.write(contentsOf: placeholderHeader)
        ioState.beginSession(fileHandle: handle, pcmHandler: onAudioPCMData)

        let engine = AVAudioEngine()
        let inputNode = engine.inputNode
        let inputFormat = inputNode.outputFormat(forBus: 0)
        // 无可用输入设备 / 未授权时 inputNode 返回 0Hz 或 0 声道格式，
        // 直接 installTap 会触发 AVFoundation 的 ObjC 断言异常（Swift 无法捕获，进程直接崩）
        guard inputFormat.sampleRate > 0, inputFormat.channelCount > 0 else {
            let ended = ioState.endSession()
            try? ended.handle?.close()
            try? fileManager.removeItem(at: url)
            throw VoiceRecordingError.noAudioInputDevice
        }
        guard let targetFormat = AVAudioFormat(
            commonFormat: .pcmFormatInt16,
            sampleRate: configuration.sampleRate,
            channels: configuration.channels,
            interleaved: false
        ), let converter = AVAudioConverter(from: inputFormat, to: targetFormat) else {
            let ended = ioState.endSession()
            try? ended.handle?.close()
            try? fileManager.removeItem(at: url)
            throw VoiceRecordingError.failedToCreateAudioConverter
        }

        let ioQueue = self.ioQueue
        let ioState = self.ioState
        inputNode.installTap(onBus: 0, bufferSize: 1_024, format: inputFormat) { buffer, _ in
            Self.handleInputBuffer(
                buffer,
                converter: converter,
                targetFormat: targetFormat,
                ioQueue: ioQueue,
                ioState: ioState
            )
        }

        engine.prepare()
        do {
            try engine.start()
        } catch {
            inputNode.removeTap(onBus: 0)
            let ended = ioState.endSession()
            try? ended.handle?.close()
            try? fileManager.removeItem(at: url)
            throw error
        }

        audioEngine = engine
        currentFileURL = url
    }

    func pauseRecording() {
        audioEngine?.pause()
    }

    func resumeRecording() {
        #if canImport(UIKit)
        try? AVAudioSession.sharedInstance().setActive(true)
        #endif
        try? audioEngine?.start()
    }

    func stopRecording() -> VoiceRecordingResult? {
        audioEngine?.inputNode.removeTap(onBus: 0)
        audioEngine?.stop()
        audioEngine = nil

        let sampleRate = UInt32(configuration.sampleRate)
        let channels = UInt16(configuration.channels)
        let finalByteCount = ioQueue.sync { () -> Int in
            let ended = ioState.endSession()
            if let handle = ended.handle {
                let header = VoiceRecordingWAVHeader.makeHeader(
                    pcmByteCount: UInt32(clamping: ended.pcmByteCount),
                    sampleRate: sampleRate,
                    channels: channels,
                    bitsPerSample: 16
                )
                try? handle.seek(toOffset: 0)
                try? handle.write(contentsOf: header)
                try? handle.close()
            }
            return ended.pcmByteCount
        }
        let duration = Double(finalByteCount) / (configuration.sampleRate * Double(configuration.channels) * 2)
        #if canImport(UIKit)
        restoreAudioSession()
        #endif

        guard let currentFileURL else { return nil }
        return VoiceRecordingResult(fileURL: currentFileURL, duration: duration)
    }

    func cancelRecording() {
        audioEngine?.inputNode.removeTap(onBus: 0)
        audioEngine?.stop()
        audioEngine = nil
        ioQueue.sync {
            let ended = ioState.endSession()
            try? ended.handle?.close()
        }
        deleteCurrentRecording()
        #if canImport(UIKit)
        restoreAudioSession()
        #endif
    }

    func deleteCurrentRecording() {
        if let currentFileURL {
            try? fileManager.removeItem(at: currentFileURL)
        }
        currentFileURL = nil
    }

    func cleanupStaleTempFiles() {
        let directory = tempDirectoryURL()
        guard let files = try? fileManager.contentsOfDirectory(
            at: directory,
            includingPropertiesForKeys: nil
        ) else { return }

        for file in files {
            try? fileManager.removeItem(at: file)
        }
    }

    func currentPowerLevel() -> Float {
        ioState.currentPower()
    }

    private nonisolated static func handleInputBuffer(
        _ buffer: AVAudioPCMBuffer,
        converter: AVAudioConverter,
        targetFormat: AVAudioFormat,
        ioQueue: DispatchQueue,
        ioState: VoiceRecordingIOState
    ) {
        let ratio = targetFormat.sampleRate / buffer.format.sampleRate
        let targetCapacity = AVAudioFrameCount(Double(buffer.frameLength) * ratio) + 1
        guard let convertedBuffer = AVAudioPCMBuffer(
            pcmFormat: targetFormat,
            frameCapacity: targetCapacity
        ) else { return }

        let inputState = AudioConverterInputState()
        var conversionError: NSError?
        let inputBlock: AVAudioConverterInputBlock = { _, outStatus in
            if inputState.didProvideBuffer {
                outStatus.pointee = .noDataNow
                return nil
            }
            inputState.didProvideBuffer = true
            outStatus.pointee = .haveData
            return buffer
        }

        converter.convert(to: convertedBuffer, error: &conversionError, withInputFrom: inputBlock)
        guard conversionError == nil,
              let data = Self.pcmData(from: convertedBuffer),
              !data.isEmpty else { return }

        let averagePower = Self.averagePowerLevel(fromPCMData: data)
        ioQueue.async {
            let snapshot = ioState.appendPCM(data, power: averagePower)
            if let handle = snapshot.handle {
                try? handle.write(contentsOf: data)
            }
            if let handler = snapshot.handler {
                DispatchQueue.main.async {
                    handler(data)
                }
            }
        }
    }

    private nonisolated static func pcmData(from buffer: AVAudioPCMBuffer) -> Data? {
        guard let channelData = buffer.int16ChannelData else { return nil }
        let frameLength = Int(buffer.frameLength)
        guard frameLength > 0 else { return nil }

        let byteCount = frameLength * MemoryLayout<Int16>.size
        return Data(bytes: channelData[0], count: byteCount)
    }

    private nonisolated static func averagePowerLevel(fromPCMData data: Data) -> Float {
        let sampleCount = data.count / MemoryLayout<Int16>.size
        guard sampleCount > 0 else { return -160 }

        let sumSquares = data.withUnsafeBytes { rawBuffer in
            guard let samples = rawBuffer.bindMemory(to: Int16.self).baseAddress else {
                return 0.0
            }

            var total = 0.0
            for index in 0..<sampleCount {
                let normalizedSample = Double(samples[index]) / Double(Int16.max)
                total += normalizedSample * normalizedSample
            }
            return total
        }

        guard sumSquares > 0 else { return -160 }
        let rms = sqrt(sumSquares / Double(sampleCount))
        return max(-160, Float(20 * log10(rms)))
    }

    private func createTempFileURL() -> URL {
        let directory = tempDirectoryURL()
        try? fileManager.createDirectory(at: directory, withIntermediateDirectories: true)
        return directory.appendingPathComponent("\(UUID().uuidString).\(configuration.fileExtension)")
    }

    private func tempDirectoryURL() -> URL {
        fileManager.temporaryDirectory
            .appendingPathComponent("holo-voice-input", isDirectory: true)
    }

    #if canImport(UIKit)
    private func configureAudioSession() throws {
        let session = AVAudioSession.sharedInstance()
        savedCategory = session.category
        savedOptions = session.categoryOptions
        savedMode = session.mode

        try session.setCategory(
            .playAndRecord,
            mode: .spokenAudio,
            options: [.defaultToSpeaker, .allowBluetoothHFP]
        )
        try session.setActive(true)
    }

    private func restoreAudioSession() {
        let session = AVAudioSession.sharedInstance()
        if let savedCategory {
            try? session.setCategory(
                savedCategory,
                mode: savedMode ?? .default,
                options: savedOptions ?? []
            )
        }
        try? session.setActive(false, options: .notifyOthersOnDeactivation)
        savedCategory = nil
        savedOptions = nil
        savedMode = nil
    }

    #endif

    #if canImport(UIKit)
    private func observeInterruptions() {
        if interruptionObserver != nil { return }

        interruptionObserver = NotificationCenter.default.addObserver(
            forName: AVAudioSession.interruptionNotification,
            object: nil,
            queue: .main
        ) { [weak self] notification in
            guard let self,
                  let typeValue = notification.userInfo?[AVAudioSessionInterruptionTypeKey] as? UInt,
                  let type = AVAudioSession.InterruptionType(rawValue: typeValue) else { return }

            Task { @MainActor in
                switch type {
                case .began:
                    self.pauseRecording()
                    self.onInterruptionBegan?()
                case .ended:
                    self.onInterruptionEnded?()
                @unknown default:
                    break
                }
            }
        }
    }
    #endif
}

private final class AudioConverterInputState: @unchecked Sendable {
    nonisolated(unsafe) var didProvideBuffer = false
}

private enum VoiceRecordingError: LocalizedError {
    case failedToCreateAudioConverter
    case noAudioInputDevice

    var errorDescription: String? {
        switch self {
        case .failedToCreateAudioConverter:
            return String(localized: "无法初始化录音转换器")
        case .noAudioInputDevice:
            return String(localized: "没有可用的麦克风，请检查输入设备或麦克风权限")
        }
    }
}
