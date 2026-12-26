//
//  HybridSpeechRecognitionTests.swift
//  HoloTests
//
//  P3 端侧实时语音识别 + 云端无缝回退单测
//

import XCTest
@testable import Holo

@MainActor
final class HybridSpeechRecognitionTests: XCTestCase {

    private final class StubStreamingSession: SpeechRecognitionStreamingSession {
        var onPartialTranscript: ((String) -> Void)?
        var partialToEmit: String?
        var finishResult: Result<SpeechRecognitionResult, Error>
        private(set) var didCancel = false
        private(set) var pauseCallCount = 0
        private(set) var resumeCallCount = 0

        init(partialToEmit: String? = nil, finishResult: Result<SpeechRecognitionResult, Error>) {
            self.partialToEmit = partialToEmit
            self.finishResult = finishResult
        }

        func appendAudio(_ data: Data) async throws {
            if let partialToEmit {
                onPartialTranscript?(partialToEmit)
            }
        }

        func pause() {
            pauseCallCount += 1
        }

        func resume() {
            resumeCallCount += 1
        }

        func finish() async throws -> SpeechRecognitionResult {
            try finishResult.get()
        }

        func cancel() {
            didCancel = true
        }
    }

    private final class StubOnDeviceProvider: StreamingSpeechRecognitionProvider {
        var sessionFactory: () throws -> SpeechRecognitionStreamingSession

        init(sessionFactory: @escaping () throws -> SpeechRecognitionStreamingSession) {
            self.sessionFactory = sessionFactory
        }

        func transcribe(audioFileURL: URL, locale: String?) async throws -> SpeechRecognitionResult {
            throw OnDeviceSpeechError.unavailable
        }

        func makeStreamingSession(locale: String?) async throws -> SpeechRecognitionStreamingSession {
            try sessionFactory()
        }
    }

    private final class StubCloudProvider: SpeechRecognitionProvider {
        var resultText: String
        private(set) var transcribeCallCount = 0

        init(resultText: String = "云端兜底结果") {
            self.resultText = resultText
        }

        func transcribe(audioFileURL: URL, locale: String?) async throws -> SpeechRecognitionResult {
            transcribeCallCount += 1
            return SpeechRecognitionResult(text: resultText, duration: nil, confidence: nil)
        }
    }

    private final class StubRecordingService: VoiceRecordingServiceProviding {
        var currentFileURL: URL? = URL(fileURLWithPath: "/tmp/test_voice.wav")
        var currentTime: TimeInterval = 2.5
        var onInterruptionBegan: (() -> Void)?
        var onInterruptionEnded: (() -> Void)?
        var onAudioPCMData: ((Data) -> Void)?
        var stopDuration: TimeInterval = 2.5

        func requestPermission() async -> Bool { true }
        func startRecording() throws {}
        func pauseRecording() {}
        func resumeRecording() {}
        func stopRecording() -> VoiceRecordingResult? {
            guard let url = currentFileURL else { return nil }
            return VoiceRecordingResult(fileURL: url, duration: stopDuration)
        }
        func cancelRecording() {}
        func deleteCurrentRecording() {}
        func cleanupStaleTempFiles() {}
        func currentPowerLevel() -> Float { -20 }
    }

    func testShortSpeechUsesOnDeviceStreamingAndUpdatesLiveTranscript() async throws {
        let session = StubStreamingSession(
            partialToEmit: "咖啡二十八",
            finishResult: .success(SpeechRecognitionResult(text: "咖啡 28", duration: nil, confidence: nil))
        )
        let onDevice = StubOnDeviceProvider { session }
        let cloud = StubCloudProvider()
        let hybrid = HybridSpeechRecognitionProvider(
            onDeviceProvider: onDevice,
            cloudProvider: cloud,
            shortSpeechMaxSeconds: 30
        )
        let recorder = StubRecordingService()
        recorder.stopDuration = 3.0

        let vm = VoiceInputViewModel(speechProvider: hybrid, recordingService: recorder)
        await vm.startRecording()
        // 模拟一帧 PCM 音频触发实时字幕
        recorder.onAudioPCMData?(Data(repeating: 1, count: 640))
        try await Task.sleep(nanoseconds: 80_000_000)

        XCTAssertEqual(vm.liveTranscript, "咖啡二十八")

        await vm.finishRecording()
        try await Task.sleep(nanoseconds: 80_000_000)

        XCTAssertEqual(vm.state, .transcriptReady("咖啡 28"))
        XCTAssertEqual(cloud.transcribeCallCount, 0, "短语音端侧成功不应调用云端")
    }

    func testLongSpeechOverThresholdFallsBackToCloudProvider() async throws {
        let session = StubStreamingSession(
            finishResult: .success(SpeechRecognitionResult(text: "端侧结果", duration: nil, confidence: nil))
        )
        let onDevice = StubOnDeviceProvider { session }
        let cloud = StubCloudProvider(resultText: "长语音云端高精度结果")
        let hybrid = HybridSpeechRecognitionProvider(
            onDeviceProvider: onDevice,
            cloudProvider: cloud,
            shortSpeechMaxSeconds: 30
        )
        let recorder = StubRecordingService()
        recorder.stopDuration = 45.0

        let vm = VoiceInputViewModel(speechProvider: hybrid, recordingService: recorder, maximumDuration: 60)
        await vm.startRecording()
        try await Task.sleep(nanoseconds: 50_000_000)
        await vm.finishRecording()
        try await Task.sleep(nanoseconds: 80_000_000)

        XCTAssertTrue(session.didCancel, "超过短语音上限应取消端侧流式会话")
        XCTAssertEqual(cloud.transcribeCallCount, 1)
        XCTAssertEqual(vm.state, .transcriptReady("长语音云端高精度结果"))
    }

    func testOnDeviceFailureSeamlesslyFallsBackToCloud() async throws {
        let session = StubStreamingSession(finishResult: .failure(SpeechRecognitionError.emptyTranscript))
        let onDevice = StubOnDeviceProvider { session }
        let cloud = StubCloudProvider(resultText: "云端回退成功")
        let hybrid = HybridSpeechRecognitionProvider(
            onDeviceProvider: onDevice,
            cloudProvider: cloud,
            shortSpeechMaxSeconds: 30
        )
        let recorder = StubRecordingService()
        recorder.stopDuration = 2.0

        let vm = VoiceInputViewModel(speechProvider: hybrid, recordingService: recorder)
        await vm.startRecording()
        try await Task.sleep(nanoseconds: 50_000_000)
        await vm.finishRecording()
        try await Task.sleep(nanoseconds: 80_000_000)

        XCTAssertEqual(cloud.transcribeCallCount, 1)
        XCTAssertEqual(vm.state, .transcriptReady("云端回退成功"))
    }

    func testOnDeviceUnavailableAtStartFallsBackToCloud() async throws {
        let onDevice = StubOnDeviceProvider { throw OnDeviceSpeechError.unavailable }
        let cloud = StubCloudProvider(resultText: "离线不可用时云端成功")
        let hybrid = HybridSpeechRecognitionProvider(
            onDeviceProvider: onDevice,
            cloudProvider: cloud,
            shortSpeechMaxSeconds: 30
        )
        let recorder = StubRecordingService()
        recorder.stopDuration = 2.0

        let vm = VoiceInputViewModel(speechProvider: hybrid, recordingService: recorder)
        await vm.startRecording()
        try await Task.sleep(nanoseconds: 50_000_000)
        await vm.finishRecording()
        try await Task.sleep(nanoseconds: 80_000_000)

        XCTAssertEqual(cloud.transcribeCallCount, 1)
        XCTAssertEqual(vm.state, .transcriptReady("离线不可用时云端成功"))
    }

    // MARK: - 停顿防丢字（StreamingTranscriptAccumulator & 暂停/继续）

    func testAccumulatorPreservesPreviousTextAfterEmptyCallbackReset() {
        var accumulator = StreamingTranscriptAccumulator()

        XCTAssertEqual(accumulator.update(text: "今天午饭吃了牛肉面"), "今天午饭吃了牛肉面")
        // 停顿后系统发送空回调，前文应被锁定而不消失
        XCTAssertEqual(accumulator.update(text: ""), "今天午饭吃了牛肉面")
        // 继续说话，新句拼接在前文之后
        XCTAssertEqual(accumulator.update(text: "明天上午十点开会"), "今天午饭吃了牛肉面，明天上午十点开会")
        XCTAssertEqual(accumulator.fullTranscript, "今天午饭吃了牛肉面，明天上午十点开会")
    }

    func testAccumulatorPreservesPreviousTextAfterDirectUtteranceOverwrite() {
        var accumulator = StreamingTranscriptAccumulator()

        XCTAssertEqual(accumulator.update(text: "帮我记一下今天买咖啡花了35块"), "帮我记一下今天买咖啡花了35块")
        // 系统未发空回调，停顿后直接吐出停顿后的新词
        XCTAssertEqual(accumulator.update(text: "然后"), "帮我记一下今天买咖啡花了35块，然后")
        XCTAssertEqual(accumulator.update(text: "然后明天提醒我交房租"), "帮我记一下今天买咖啡花了35块，然后明天提醒我交房租")
    }

    func testAccumulatorPreservesPreviousTextAfterTimestampJumpReset() {
        var accumulator = StreamingTranscriptAccumulator()

        XCTAssertEqual(
            accumulator.update(text: "今天天气不错", firstTimestamp: 0.2, endTimestamp: 1.4),
            "今天天气不错"
        )
        // 停顿 1.5 秒后即使首字恰好相同，时间戳跳到前句之后也应判为新段而非覆盖
        XCTAssertEqual(
            accumulator.update(text: "今天晚上去跑步", firstTimestamp: 2.9, endTimestamp: 4.1),
            "今天天气不错，今天晚上去跑步"
        )
    }

    func testAccumulatorHandlesMultiplePausesAndSmartPunctuation() {
        var accumulator = StreamingTranscriptAccumulator()

        _ = accumulator.update(text: "第一件事买牛奶。", isFinal: true)
        _ = accumulator.update(text: "第二件事取快递")
        _ = accumulator.update(text: "")
        _ = accumulator.update(text: "第三件事给妈妈打电话")

        XCTAssertEqual(accumulator.fullTranscript, "第一件事买牛奶。第二件事取快递，第三件事给妈妈打电话")
    }

    func testAccumulatorJoinsEnglishSegmentsWithSpace() {
        var accumulator = StreamingTranscriptAccumulator()

        _ = accumulator.update(text: "Buy milk", isFinal: true)
        _ = accumulator.update(text: "tomorrow morning")

        XCTAssertEqual(accumulator.fullTranscript, "Buy milk tomorrow morning")
    }

    func testAccumulatorDoesNotSplitOnNormalRefinementOrNumeralNormalization() {
        var accumulator = StreamingTranscriptAccumulator()

        XCTAssertEqual(accumulator.update(text: "咖啡"), "咖啡")
        XCTAssertEqual(accumulator.update(text: "咖啡二十八"), "咖啡二十八")
        XCTAssertEqual(accumulator.update(text: "咖啡28"), "咖啡28")
        XCTAssertEqual(accumulator.update(text: "咖啡28元"), "咖啡28元")
        XCTAssertEqual(accumulator.committedSegments.count, 0)
    }

    func testAccumulatorDeduplicatesWhenSameUtteranceResumesAfterTransientEmptyCallback() {
        var accumulator = StreamingTranscriptAccumulator()

        XCTAssertEqual(accumulator.update(text: "今天午饭吃了"), "今天午饭吃了")
        // 偶发空回调先锁定前文
        XCTAssertEqual(accumulator.update(text: ""), "今天午饭吃了")
        // 紧接着系统把包含前文的完整句继续发回来，不应重复拼接
        XCTAssertEqual(accumulator.update(text: "今天午饭吃了牛肉面"), "今天午饭吃了牛肉面")
    }

    func testPauseAndResumeForwardsToStreamingSessionAndKeepsLiveTranscript() async throws {
        let session = StubStreamingSession(
            partialToEmit: "前半句话",
            finishResult: .success(SpeechRecognitionResult(text: "前半句话，后半句话", duration: nil, confidence: nil))
        )
        let onDevice = StubOnDeviceProvider { session }
        let cloud = StubCloudProvider()
        let hybrid = HybridSpeechRecognitionProvider(
            onDeviceProvider: onDevice,
            cloudProvider: cloud,
            shortSpeechMaxSeconds: 30
        )
        let recorder = StubRecordingService()
        recorder.stopDuration = 5.0

        let vm = VoiceInputViewModel(speechProvider: hybrid, recordingService: recorder)
        await vm.startRecording()
        recorder.onAudioPCMData?(Data(repeating: 1, count: 640))
        try await Task.sleep(nanoseconds: 80_000_000)

        XCTAssertEqual(vm.liveTranscript, "前半句话")

        vm.pauseRecording()
        XCTAssertEqual(session.pauseCallCount, 1)
        XCTAssertEqual(vm.liveTranscript, "前半句话", "暂停时不应清空已识别字幕")

        vm.resumeRecording()
        XCTAssertEqual(session.resumeCallCount, 1)

        await vm.finishRecording()
        try await Task.sleep(nanoseconds: 80_000_000)

        XCTAssertEqual(vm.state, .transcriptReady("前半句话，后半句话"))
    }
}
