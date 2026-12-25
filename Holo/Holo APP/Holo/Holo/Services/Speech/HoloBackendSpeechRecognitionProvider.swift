//
//  HoloBackendSpeechRecognitionProvider.swift
//  Holo
//
//  调用 Holo 后端网关的语音识别 Provider
//

import AVFoundation
import Foundation

final class HoloBackendSpeechRecognitionProvider: SpeechRecognitionProvider {
    private let baseURL: String
    private let session: URLSession
    private let deviceIdProvider: () -> String
    private let requestSource: String?

    init(
        baseURL: String = HoloBackendEnvironment.baseURL,
        session: URLSession = .shared,
        deviceIdProvider: @escaping () -> String = { HoloBackendDeviceIdentity.shared.deviceId },
        requestSource: String? = nil
    ) {
        self.baseURL = baseURL
        self.session = session
        self.deviceIdProvider = deviceIdProvider
        self.requestSource = requestSource
    }

    func transcribe(audioFileURL: URL, locale: String?) async throws -> SpeechRecognitionResult {
        try await transcribe(audioFileURL: audioFileURL, locale: locale, contextHint: nil)
    }

    func transcribe(audioFileURL: URL, locale: String?, contextHint: String?) async throws -> SpeechRecognitionResult {
        guard HoloAIFeatureFlags.aiDataProcessingConsentGranted else {
            throw SpeechRecognitionError.serverMessage(HoloAIDataProcessingConsent.requiredMessage)
        }
        guard HoloAIModuleSettings.isCaptureAndVoiceAIEnabled else {
            throw SpeechRecognitionError.serverMessage(String(localized: "已在 HoloAI 设置中关闭快捷输入与语音识别，可在 HoloAI 设置中开启。"))
        }

        guard let url = URL(string: "\(baseURL)/v1/asr/transcriptions") else {
            throw SpeechRecognitionError.serverMessage(String(localized: "语音识别服务地址无效"))
        }

        let audioData = try Data(contentsOf: audioFileURL)
        guard !audioData.isEmpty else {
            throw SpeechRecognitionError.emptyTranscript
        }

        let duration = try await Self.audioDuration(for: audioFileURL)
        let maxSeconds = await MainActor.run {
            HoloEntitlementState.shared.currentAsrMaxSeconds
        }
        // 1 秒容差：客户端倒计时按 200ms 轮询，到点自动停止时实际录音常为 60.x 秒。
        // 与后端 validateAsrDuration 的容差保持一致，避免抖动误判。
        if duration > maxSeconds + 1 {
            let isPlusActive = await MainActor.run { HoloEntitlementState.shared.isPlusActive }
            if !isPlusActive {
                await MainActor.run {
                    HoloPlusActionCoordinator.shared.requirePlus(context: .asrDuration)
                }
            }
            throw SpeechRecognitionError.serverMessage(
                isPlusActive
                    ? String(localized: "单次语音最长可识别 \(Int(maxSeconds)) 秒，请缩短录音后重试")
                    : String(localized: "免费版单次最多识别 \(Int(maxSeconds)) 秒，升级 Holo Plus 可识别更长语音")
            )
        }

        let boundary = "Boundary-\(UUID().uuidString)"
        var request = URLRequest(url: url)
        request.httpMethod = "POST"
        request.timeoutInterval = 90
        request.setValue("multipart/form-data; boundary=\(boundary)", forHTTPHeaderField: "Content-Type")
        request.setValue(deviceIdProvider(), forHTTPHeaderField: "X-Holo-Device-Id")
        request.setValue(APIRequest.quotaModeCreditsValue, forHTTPHeaderField: APIRequest.quotaModeHeader)
        if requestSource == SpeechRecognitionSource.chat.rawValue {
            request.setValue(AIQuantityInput.capabilityVersion, forHTTPHeaderField: AIQuantityInput.capabilityHeader)
        }
        // S01：直连上传也带设备会话（与 APIClient 主链路同一注入规则）
        await HoloDeviceSessionManager.shared.attachAuthorization(to: &request)

        let body = Self.multipartBody(
            audioData: audioData,
            fileName: audioFileURL.lastPathComponent.isEmpty ? "recording.wav" : audioFileURL.lastPathComponent,
            locale: locale,
            contextHint: contextHint,
            durationSeconds: duration,
            usageActionId: UUID().uuidString,
            source: requestSource,
            boundary: boundary
        )

        do {
            let (data, response) = try await session.upload(for: request, from: body)
            guard let httpResponse = response as? HTTPURLResponse else {
                throw SpeechRecognitionError.networkFailure
            }

            switch httpResponse.statusCode {
            case 200...299:
                let payload = try JSONDecoder().decode(HoloBackendTranscriptionResponse.self, from: data)
                let text = payload.text.trimmingCharacters(in: .whitespacesAndNewlines)
                guard !text.isEmpty else {
                    throw SpeechRecognitionError.emptyTranscript
                }
                // 额度状态后台异步刷新，不阻塞语音识别文字返回主链路
                Task { await HoloSubscriptionService.shared.refreshStatus() }
                return SpeechRecognitionResult(text: text, duration: payload.duration, confidence: payload.confidence)
            case 429:
                if let quotaError = HoloQuotaError.decode(from: data) {
                    if quotaError.upgradeAvailable {
                        await MainActor.run {
                            HoloPlusActionCoordinator.shared.requirePlus(
                                context: quotaError.isDurationError ? .asrDuration : .asrQuota
                            )
                        }
                    }
                    throw SpeechRecognitionError.quotaExhausted(quotaError.userMessage)
                }
                throw SpeechRecognitionError.serverMessage(String(localized: "今天的语音识别次数已达上限，稍后再试"))
            case 413:
                throw SpeechRecognitionError.serverMessage(String(localized: "语音文件过大，请缩短录音后重试"))
            default:
                let message = Self.decodeErrorMessage(from: data) ?? String(localized: "语音识别失败，请稍后重试")
                throw SpeechRecognitionError.serverMessage(message)
            }
        } catch let error as SpeechRecognitionError {
            throw error
        } catch let error as URLError where error.code == .timedOut {
            throw SpeechRecognitionError.transcriptionTimedOut
        } catch {
            throw SpeechRecognitionError.networkFailure
        }
    }

    private static func multipartBody(
        audioData: Data,
        fileName: String,
        locale: String?,
        contextHint: String?,
        durationSeconds: TimeInterval,
        usageActionId: String,
        source: String?,
        boundary: String
    ) -> Data {
        var body = Data()

        body.appendString("--\(boundary)\r\n")
        body.appendString("Content-Disposition: form-data; name=\"audio\"; filename=\"\(fileName)\"\r\n")
        body.appendString("Content-Type: audio/wav\r\n\r\n")
        body.append(audioData)
        body.appendString("\r\n")

        if let locale, !locale.isEmpty {
            appendField("locale", value: locale, to: &body, boundary: boundary)
        }

        if let contextHint {
            let trimmedHint = contextHint.trimmingCharacters(in: .whitespacesAndNewlines)
            if !trimmedHint.isEmpty {
                appendField("contextHint", value: String(trimmedHint.prefix(600)), to: &body, boundary: boundary)
            }
        }

        appendField("durationSeconds", value: String(durationSeconds), to: &body, boundary: boundary)
        appendField("usageActionId", value: usageActionId, to: &body, boundary: boundary)
        if let source, !source.isEmpty {
            appendField("source", value: source, to: &body, boundary: boundary)
        }

        body.appendString("--\(boundary)--\r\n")
        return body
    }

    private static func appendField(
        _ name: String,
        value: String,
        to body: inout Data,
        boundary: String
    ) {
        body.appendString("--\(boundary)\r\n")
        body.appendString("Content-Disposition: form-data; name=\"\(name)\"\r\n\r\n")
        body.appendString(value)
        body.appendString("\r\n")
    }

    private static func audioDuration(for url: URL) async throws -> TimeInterval {
        // 优先用 AVURLAsset 读取标准 WAV 文件的时长。
        if let seconds = try? await AVURLAsset(url: url).load(.duration).seconds,
           seconds.isFinite, seconds > 0 {
            return seconds
        }
        // 兜底：当文件没有标准 WAV 头（裸 PCM）或解析失败时，
        // 按已知格式（16kHz / 单声道 / Int16 = 32000 bytes/s）反推时长。
        // 减去 44 字节 WAV 头（若有），其余按 PCM 字节计算。
        guard let attributes = try? FileManager.default.attributesOfItem(atPath: url.path),
              let fileSize = attributes[.size] as? Int, fileSize > 0 else {
            return 0
        }
        let pcmBytes = max(0, fileSize - 44)
        return TimeInterval(pcmBytes) / 32_000
    }

    private static func decodeErrorMessage(from data: Data) -> String? {
        guard let payload = try? JSONDecoder().decode(HoloBackendErrorResponse.self, from: data) else {
            return nil
        }
        return payload.error.message
    }
}

private extension HoloQuotaError {
    var isDurationError: Bool {
        if case .asrDurationExceeded = self { return true }
        return false
    }
}

private struct HoloBackendTranscriptionResponse: Decodable {
    let text: String
    let duration: TimeInterval?
    let confidence: Double?
}

private struct HoloBackendErrorResponse: Decodable {
    let error: ErrorPayload

    struct ErrorPayload: Decodable {
        let message: String
    }
}

private extension Data {
    mutating func appendString(_ string: String) {
        append(Data(string.utf8))
    }
}
