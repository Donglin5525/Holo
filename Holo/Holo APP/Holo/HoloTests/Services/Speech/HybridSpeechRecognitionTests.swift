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

        init(partialToEmit: String? = nil, finishResult: Result<SpeechRecognitionResult, Error>) {
            self.partialToEmit = partialToEmit
            self.finishResult = finishResult
        }

        func appendAudio(_ data: Data) async throws {
            if let partialToEmit {
                onPartialTranscript?(partialToEmit)
            }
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
}
