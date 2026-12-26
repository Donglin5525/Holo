//
//  AppleOnDeviceSpeechRecognitionProvider.swift
//  Holo
//
//  iOS 端侧实时语音识别 Provider（基于 Speech 框架 SFSpeechRecognizer）
//  特点：边说边出字、零上传、停录即出结果（<200ms）；不可用或拒权时抛错供外层无缝回退云端 ASR。
//

import AVFoundation
import Foundation
#if canImport(Speech)
import Speech
#endif

enum OnDeviceSpeechError: LocalizedError, Equatable {
    case unavailable
    case permissionDenied

    var errorDescription: String? {
        switch self {
        case .unavailable:
            return String(localized: "端侧语音识别不可用")
        case .permissionDenied:
            return String(localized: "未授权系统语音识别")
        }
    }
}

final class AppleOnDeviceSpeechRecognitionProvider: StreamingSpeechRecognitionProvider {

    private let sampleRate: Double

    init(sampleRate: Double = 16_000) {
        self.sampleRate = sampleRate
    }

    func transcribe(audioFileURL: URL, locale: String?) async throws -> SpeechRecognitionResult {
        // 离线文件转写不走端侧（由 HybridSpeechRecognitionProvider 统一交云端处理）
        throw OnDeviceSpeechError.unavailable
    }

    func makeStreamingSession(locale: String?) async throws -> SpeechRecognitionStreamingSession {
        #if canImport(Speech)
        let speechLocale = Self.resolveLocale(locale)
        guard let recognizer = SFSpeechRecognizer(locale: speechLocale),
              recognizer.isAvailable,
              recognizer.supportsOnDeviceRecognition else {
            throw OnDeviceSpeechError.unavailable
        }

        let authorized = await Self.ensureAuthorization()
        guard authorized else {
            throw OnDeviceSpeechError.permissionDenied
        }

        return try AppleOnDeviceStreamingSession(
            recognizer: recognizer,
            sampleRate: sampleRate
        )
        #else
        throw OnDeviceSpeechError.unavailable
        #endif
    }

    #if canImport(Speech)
    private static func resolveLocale(_ raw: String?) -> Locale {
        let code = (raw ?? "zh").trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        if code.hasPrefix("zh") {
            return Locale(identifier: "zh-CN")
        }
        if code.hasPrefix("en") {
            return Locale(identifier: "en-US")
        }
        return Locale(identifier: code.isEmpty ? "zh-CN" : code)
    }

    private static func ensureAuthorization() async -> Bool {
        switch SFSpeechRecognizer.authorizationStatus() {
        case .authorized:
            return true
        case .denied, .restricted:
            return false
        case .notDetermined:
            return await withCheckedContinuation { continuation in
                SFSpeechRecognizer.requestAuthorization { status in
                    continuation.resume(returning: status == .authorized)
                }
            }
        @unknown default:
            return false
        }
    }
    #endif
}

/// 端侧流式识别分段累计器：
/// 苹果端侧 SFSpeechRecognizer 在说话停顿 1~2 秒后常会重置 bestTranscription（清空或只吐停顿后的新句）。
/// 本累计器在检测到分段/重置/结束时锁定前文并拼接后续话语，同时区分同句纠错与中阿数字归一化，防止丢字与重复。
struct StreamingTranscriptAccumulator: Equatable {
    private(set) var committedSegments: [String] = []
    private(set) var currentSegment: String = ""
    private var currentFirstTimestamp: TimeInterval?
    private var currentEndTimestamp: TimeInterval?

    var fullTranscript: String {
        var parts = committedSegments
        let trimmedCurrent = currentSegment.trimmingCharacters(in: .whitespacesAndNewlines)
        if !trimmedCurrent.isEmpty {
            parts.append(trimmedCurrent)
        }
        return Self.joinSegments(parts)
    }

    @discardableResult
    mutating func update(
        text rawText: String,
        firstTimestamp: TimeInterval? = nil,
        endTimestamp: TimeInterval? = nil,
        isFinal: Bool = false
    ) -> String {
        let text = rawText.trimmingCharacters(in: .whitespacesAndNewlines)
        let validFirst = Self.validTimestamp(firstTimestamp)
        let validEnd = Self.validTimestamp(endTimestamp)

        if text.isEmpty {
            if !currentSegment.isEmpty {
                commitCurrentSegment()
            }
            return fullTranscript
        }

        if currentSegment.isEmpty {
            // 防抖去重：若系统先发了一次空回调导致前文被锁定，随后又把包含前文的完整句发回来，
            // 还原回当前句继续演进，避免出现重复拼接。
            if let lastCommitted = committedSegments.last {
                let lastCore = Self.normalizedCore(lastCommitted)
                let newCore = Self.normalizedCore(text)
                if !lastCore.isEmpty && (newCore == lastCore || (lastCore.count >= 2 && newCore.hasPrefix(lastCore))) {
                    committedSegments.removeLast()
                }
            }
            currentSegment = text
            currentFirstTimestamp = validFirst
            currentEndTimestamp = validEnd
        } else if Self.isLikelyUtteranceReset(
            previous: currentSegment,
            previousFirstTimestamp: currentFirstTimestamp,
            previousEndTimestamp: currentEndTimestamp,
            next: text,
            nextFirstTimestamp: validFirst
        ) {
            commitCurrentSegment()
            currentSegment = text
            currentFirstTimestamp = validFirst
            currentEndTimestamp = validEnd
        } else {
            currentSegment = text
            if let validFirst {
                currentFirstTimestamp = validFirst
            }
            if let validEnd {
                currentEndTimestamp = validEnd
            }
        }

        if isFinal {
            commitCurrentSegment()
        }

        return fullTranscript
    }

    mutating func commitCurrentSegment() {
        let trimmed = currentSegment.trimmingCharacters(in: .whitespacesAndNewlines)
        if !trimmed.isEmpty {
            let newCore = Self.normalizedCore(trimmed)
            let lastCore = committedSegments.last.map(Self.normalizedCore)
            if !newCore.isEmpty && lastCore != newCore {
                committedSegments.append(trimmed)
            }
        }
        currentSegment = ""
        currentFirstTimestamp = nil
        currentEndTimestamp = nil
    }

    private static func validTimestamp(_ value: TimeInterval?) -> TimeInterval? {
        guard let value, value.isFinite, value > 0 else { return nil }
        return value
    }

    static func isLikelyUtteranceReset(
        previous: String,
        previousFirstTimestamp: TimeInterval?,
        previousEndTimestamp: TimeInterval?,
        next: String,
        nextFirstTimestamp: TimeInterval?
    ) -> Bool {
        let prevCore = normalizedCore(previous)
        let newCore = normalizedCore(next)
        guard !prevCore.isEmpty, !newCore.isEmpty else { return false }

        // 明确是同句增量或包含：不判重置
        if newCore == prevCore || newCore.hasPrefix(prevCore) || newCore.contains(prevCore) {
            return false
        }
        if prevCore.hasPrefix(newCore), prevCore.count - newCore.count <= 2 {
            return false
        }
        // 中文数字 ↔ 阿拉伯数字归一化（如「二十八」→「28」、「咖啡二十八」→「咖啡28」）属于同句修正
        if isNumeralRefinement(previous: prevCore, next: newCore) {
            return false
        }

        // 信号 1：时间戳显著跳到前句末尾之后，说明系统丢弃了前段音频的词条
        if let prevFirst = previousFirstTimestamp,
           let prevEnd = previousEndTimestamp,
           let nextFirst = nextFirstTimestamp {
            if nextFirst >= prevFirst + 0.8 && nextFirst >= prevEnd - 0.15 {
                return true
            }
            if nextFirst < prevFirst + 0.4 && newCore.count * 2 >= prevCore.count {
                return false
            }
        }

        let commonPrefix = commonPrefixLength(prevCore, newCore)
        let survivalRatio = sharedCharacterRatio(reference: prevCore, candidate: newCore)

        // 信号 2A：字数突然大幅缩水（即便首字碰巧相同，如「今天午饭吃了牛肉面」→「今天」）
        if prevCore.count >= 5 && newCore.count <= prevCore.count / 2 && (prevCore.count - newCore.count) >= 3 {
            return true
        }

        // 信号 2B：字数变短且首字不同、原句字符保留率极低
        if prevCore.count >= 2 && newCore.count < prevCore.count && commonPrefix == 0 && survivalRatio < 0.35 {
            return true
        }

        // 信号 2C：原句达到一定长度，新文本完全换了一句话（首字不同且几乎无重叠字符）
        if prevCore.count >= 3 && commonPrefix == 0 && survivalRatio < 0.25 {
            return true
        }

        return false
    }

    static func joinSegments(_ segments: [String]) -> String {
        var result = ""
        for raw in segments {
            let segment = raw.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !segment.isEmpty else { continue }
            if result.isEmpty {
                result = segment
                continue
            }

            guard let lastChar = result.last, let firstChar = segment.first else {
                result += segment
                continue
            }

            if isSentenceOrClausePunctuation(lastChar) {
                if isASCIIPunctuation(lastChar) && isASCIIWordCharacter(firstChar) {
                    result += " " + segment
                } else {
                    result += segment
                }
            } else if isSentenceOrClausePunctuation(firstChar) {
                result += segment
            } else if isASCIIWordCharacter(lastChar) && isASCIIWordCharacter(firstChar) {
                result += " " + segment
            } else {
                result += "，" + segment
            }
        }
        return result
    }

    private static func normalizedCore(_ text: String) -> String {
        let scalars = text.lowercased().unicodeScalars.filter { scalar in
            !CharacterSet.whitespacesAndNewlines.contains(scalar)
                && !CharacterSet.punctuationCharacters.contains(scalar)
                && !CharacterSet.symbols.contains(scalar)
        }
        return String(String.UnicodeScalarView(scalars))
    }

    private static func commonPrefixLength(_ lhs: String, _ rhs: String) -> Int {
        var count = 0
        for (a, b) in zip(lhs, rhs) {
            if a == b {
                count += 1
            } else {
                break
            }
        }
        return count
    }

    private static func sharedCharacterRatio(reference: String, candidate: String) -> Double {
        guard !reference.isEmpty else { return 0 }
        var counts: [Character: Int] = [:]
        for ch in candidate {
            counts[ch, default: 0] += 1
        }
        var matched = 0
        for ch in reference {
            if let remain = counts[ch], remain > 0 {
                matched += 1
                counts[ch] = remain - 1
            }
        }
        return Double(matched) / Double(reference.count)
    }

    private static let chineseNumeralCharacters: Set<Character> = Set("零〇一二两三四五六七八九十百千万亿")

    private static func isNumeralRefinement(previous: String, next: String) -> Bool {
        let prevHasNum = previous.contains { $0.isNumber || chineseNumeralCharacters.contains($0) }
        let nextHasNum = next.contains { $0.isNumber || chineseNumeralCharacters.contains($0) }
        guard prevHasNum && nextHasNum else { return false }

        let prevSkeleton = previous.filter { !$0.isNumber && !chineseNumeralCharacters.contains($0) }
        let nextSkeleton = next.filter { !$0.isNumber && !chineseNumeralCharacters.contains($0) }
        return prevSkeleton == nextSkeleton
    }

    private static let punctuationSet: Set<Character> = Set("。！？，、；：.!?,;:")

    private static func isSentenceOrClausePunctuation(_ ch: Character) -> Bool {
        punctuationSet.contains(ch)
    }

    private static func isASCIIPunctuation(_ ch: Character) -> Bool {
        ch.isASCII && punctuationSet.contains(ch)
    }

    private static func isASCIIWordCharacter(_ ch: Character) -> Bool {
        ch.isASCII && (ch.isLetter || ch.isNumber)
    }
}

#if canImport(Speech)
private final class AppleOnDeviceStreamingSession: SpeechRecognitionStreamingSession {

    var onPartialTranscript: ((String) -> Void)?

    private let lock = NSLock()
    private let recognizer: SFSpeechRecognizer
    private let pcmFormat: AVAudioFormat
    private var request: SFSpeechAudioBufferRecognitionRequest?
    private var recognitionTask: SFSpeechRecognitionTask?
    private var generation: Int = 0
    private var accumulator = StreamingTranscriptAccumulator()
    private var isFinishing = false
    private var isPaused = false
    private var isCancelled = false
    private var currentTaskReceivedAudio = false
    private var consecutiveEmptyErrorCount = 0
    private var finishContinuation: CheckedContinuation<SpeechRecognitionResult, Error>?

    init(recognizer: SFSpeechRecognizer, sampleRate: Double) throws {
        guard let format = AVAudioFormat(
            commonFormat: .pcmFormatInt16,
            sampleRate: sampleRate,
            channels: 1,
            interleaved: false
        ) else {
            throw OnDeviceSpeechError.unavailable
        }
        self.recognizer = recognizer
        self.pcmFormat = format

        lock.lock()
        startNewRecognitionTaskLocked()
        lock.unlock()
    }

    deinit {
        lock.lock()
        let task = recognitionTask
        recognitionTask = nil
        request = nil
        lock.unlock()
        task?.cancel()
    }

    func appendAudio(_ data: Data) async throws {
        guard !data.isEmpty else { return }

        lock.lock()
        if isCancelled || isFinishing || isPaused {
            lock.unlock()
            return
        }
        if request == nil {
            startNewRecognitionTaskLocked()
        }
        let activeRequest = request
        currentTaskReceivedAudio = true
        lock.unlock()

        guard let activeRequest else { return }
        let frameCount = UInt32(data.count / MemoryLayout<Int16>.size)
        guard frameCount > 0,
              let buffer = AVAudioPCMBuffer(pcmFormat: pcmFormat, frameCapacity: frameCount),
              let channelData = buffer.int16ChannelData else {
            return
        }
        buffer.frameLength = frameCount
        data.withUnsafeBytes { rawBytes in
            guard let src = rawBytes.bindMemory(to: Int16.self).baseAddress else { return }
            channelData[0].update(from: src, count: Int(frameCount))
        }
        activeRequest.append(buffer)
    }

    func pause() {
        var oldRequest: SFSpeechAudioBufferRecognitionRequest?
        var oldTask: SFSpeechRecognitionTask?
        var textToEmit: String?

        lock.lock()
        guard !isCancelled, !isFinishing, !isPaused else {
            lock.unlock()
            return
        }
        isPaused = true
        accumulator.commitCurrentSegment()
        let full = accumulator.fullTranscript
        if !full.isEmpty {
            textToEmit = full
        }
        generation += 1
        oldRequest = request
        oldTask = recognitionTask
        request = nil
        recognitionTask = nil
        currentTaskReceivedAudio = false
        lock.unlock()

        oldRequest?.endAudio()
        oldTask?.cancel()
        if let textToEmit {
            onPartialTranscript?(textToEmit)
        }
    }

    func resume() {
        lock.lock()
        guard !isCancelled, !isFinishing, isPaused else {
            lock.unlock()
            return
        }
        isPaused = false
        consecutiveEmptyErrorCount = 0
        startNewRecognitionTaskLocked()
        lock.unlock()
    }

    func finish() async throws -> SpeechRecognitionResult {
        var activeRequest: SFSpeechAudioBufferRecognitionRequest?

        return try await withCheckedThrowingContinuation { continuation in
            lock.lock()
            if isCancelled {
                lock.unlock()
                continuation.resume(throwing: CancellationError())
                return
            }
            isFinishing = true

            // 若当前处于暂停态、或新一轮任务尚未收到任何新音频，直接秒出已累计的完整文本
            if isPaused || request == nil || !currentTaskReceivedAudio {
                accumulator.commitCurrentSegment()
                let text = accumulator.fullTranscript
                lock.unlock()
                if text.isEmpty {
                    continuation.resume(throwing: SpeechRecognitionError.emptyTranscript)
                } else {
                    continuation.resume(returning: SpeechRecognitionResult(text: text, duration: nil, confidence: nil))
                }
                return
            }

            activeRequest = request
            finishContinuation = continuation
            lock.unlock()

            activeRequest?.endAudio()

            // 短超时保护（1.2s）：若系统未及时发 isFinal 但已有非空累计识别文本，立即返回秒出结果
            DispatchQueue.global(qos: .userInitiated).asyncAfter(deadline: .now() + 1.2) { [weak self] in
                self?.resolveOnTimeout()
            }
        }
    }

    func cancel() {
        lock.lock()
        isCancelled = true
        generation += 1
        let pending = finishContinuation
        finishContinuation = nil
        let oldRequest = request
        let oldTask = recognitionTask
        request = nil
        recognitionTask = nil
        lock.unlock()

        oldRequest?.endAudio()
        oldTask?.cancel()
        pending?.resume(throwing: CancellationError())
    }

    private func startNewRecognitionTaskLocked() {
        let oldRequest = request
        let oldTask = recognitionTask

        generation += 1
        let taskGeneration = generation

        let newRequest = SFSpeechAudioBufferRecognitionRequest()
        newRequest.requiresOnDeviceRecognition = true
        newRequest.shouldReportPartialResults = true
        if #available(iOS 16.0, macOS 13.0, *) {
            newRequest.addsPunctuation = true
        }

        request = newRequest
        currentTaskReceivedAudio = false
        recognitionTask = recognizer.recognitionTask(with: newRequest) { [weak self] result, error in
            self?.handleRecognitionCallback(generation: taskGeneration, result: result, error: error)
        }

        if oldRequest != nil || oldTask != nil {
            DispatchQueue.global(qos: .utility).async {
                oldRequest?.endAudio()
                oldTask?.cancel()
            }
        }
    }

    private func handleRecognitionCallback(
        generation taskGeneration: Int,
        result: SFSpeechRecognitionResult?,
        error: Error?
    ) {
        var partialToEmit: String?
        var continuationToResume: CheckedContinuation<SpeechRecognitionResult, Error>?
        var outcome: Result<SpeechRecognitionResult, Error>?

        lock.lock()
        guard !isCancelled, taskGeneration == self.generation else {
            lock.unlock()
            return
        }

        if let result {
            let text = result.bestTranscription.formattedString
            let segments = result.bestTranscription.segments
            let firstTimestamp = segments.first?.timestamp
            let endTimestamp = segments.last.map { $0.timestamp + $0.duration }

            if !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                consecutiveEmptyErrorCount = 0
            }

            let combined = accumulator.update(
                text: text,
                firstTimestamp: firstTimestamp,
                endTimestamp: endTimestamp,
                isFinal: result.isFinal
            )
            if !combined.isEmpty {
                partialToEmit = combined
            }

            if result.isFinal {
                if isFinishing {
                    if let pending = finishContinuation {
                        finishContinuation = nil
                        continuationToResume = pending
                        if combined.isEmpty {
                            outcome = .failure(SpeechRecognitionError.emptyTranscript)
                        } else {
                            outcome = .success(SpeechRecognitionResult(text: combined, duration: nil, confidence: nil))
                        }
                    }
                } else if !isPaused {
                    // 录音中途因停顿触发系统提前 isFinal：已自动锁定前文，立即无感续接新一轮识别任务
                    startNewRecognitionTaskLocked()
                }
            }
        }

        if let error {
            if isFinishing {
                accumulator.commitCurrentSegment()
                let fallbackText = accumulator.fullTranscript
                if let pending = finishContinuation {
                    finishContinuation = nil
                    continuationToResume = pending
                    if !fallbackText.isEmpty {
                        outcome = .success(SpeechRecognitionResult(text: fallbackText, duration: nil, confidence: nil))
                    } else {
                        outcome = .failure(error)
                    }
                }
            } else if !isPaused {
                // 录音中途因较长静默触发识别超时/无语音错误：保留前文，等待后续音频时重建识别任务
                accumulator.commitCurrentSegment()
                if currentTaskReceivedAudio {
                    consecutiveEmptyErrorCount = 0
                } else {
                    consecutiveEmptyErrorCount += 1
                }
                let oldRequest = request
                let oldTask = recognitionTask
                generation += 1
                request = nil
                recognitionTask = nil
                currentTaskReceivedAudio = false
                if consecutiveEmptyErrorCount < 5 {
                    startNewRecognitionTaskLocked()
                }
                if oldRequest != nil || oldTask != nil {
                    DispatchQueue.global(qos: .utility).async {
                        oldRequest?.endAudio()
                        oldTask?.cancel()
                    }
                }
            }
        }
        lock.unlock()

        if let partialToEmit {
            onPartialTranscript?(partialToEmit)
        }
        if let continuationToResume, let outcome {
            continuationToResume.resume(with: outcome)
        }
    }

    private func resolveOnTimeout() {
        lock.lock()
        guard let pending = finishContinuation else {
            lock.unlock()
            return
        }
        finishContinuation = nil
        accumulator.commitCurrentSegment()
        let text = accumulator.fullTranscript
        let oldTask = recognitionTask
        lock.unlock()

        oldTask?.finish()
        if text.isEmpty {
            pending.resume(throwing: SpeechRecognitionError.emptyTranscript)
        } else {
            pending.resume(returning: SpeechRecognitionResult(text: text, duration: nil, confidence: nil))
        }
    }
}
#endif
