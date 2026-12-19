//
//  AppleDeviceLinkBackendFixtures.swift
//  HoloTests
//
//  本文件由 scripts/export-apple-device-link-fixtures.mjs 生成，勿手改。
//
//  内容是后端模块对 Apple 设备绑定接口的真实响应（状态码 + 响应体原文），
//  真源：HoloBackend/src/auth/appleDeviceLinkService.js、HoloBackend/src/errors.js。
//  供 Swift 契约测试经 APIClient / JSONDecoder 解码，验证客户端对每种后端响应的处理。
//  后端响应形状有变时重新运行导出脚本；后端侧另有防漂移测试比对同一份数据。
//

/// 后端响应夹具：status 为 HTTP 状态码，body 为响应体原文
struct AppleDeviceLinkBackendResponse: Decodable {
    let name: String
    let status: Int
    let body: String
}

enum AppleDeviceLinkBackendFixtures {
    static let responses: [AppleDeviceLinkBackendResponse] = [
        AppleDeviceLinkBackendResponse(name: #"linked_success"#, status: 200, body: #"{"ok":true,"linked":true}"#),
        AppleDeviceLinkBackendResponse(name: #"unlinked_success"#, status: 200, body: #"{"ok":true,"linked":false}"#),
        AppleDeviceLinkBackendResponse(name: #"identity_rejected_expired"#, status: 401, body: #"{"error":{"code":"INVALID_APPLE_IDENTITY","message":"Apple 身份验证失败，请重新登录"}}"#),
        AppleDeviceLinkBackendResponse(name: #"identity_rejected_audience"#, status: 401, body: #"{"error":{"code":"INVALID_APPLE_IDENTITY","message":"Apple 身份验证失败，请重新登录"}}"#),
        AppleDeviceLinkBackendResponse(name: #"identity_rejected_malformed"#, status: 401, body: #"{"error":{"code":"INVALID_APPLE_IDENTITY","message":"Apple 身份验证失败，请重新登录"}}"#),
        AppleDeviceLinkBackendResponse(name: #"key_unavailable"#, status: 503, body: #"{"error":{"code":"APPLE_IDENTITY_UNAVAILABLE","message":"服务暂时不可用，请稍后重试"}}"#),
        AppleDeviceLinkBackendResponse(name: #"link_stale"#, status: 409, body: #"{"error":{"code":"APPLE_LINK_STALE","message":"服务暂时不可用，请稍后重试","currentGeneration":3}}"#),
        AppleDeviceLinkBackendResponse(name: #"device_session_required"#, status: 401, body: #"{"error":{"code":"DEVICE_SESSION_REQUIRED","message":"服务暂时不可用，请稍后重试"}}"#),
        AppleDeviceLinkBackendResponse(name: #"device_session_invalid"#, status: 401, body: #"{"error":{"code":"INVALID_DEVICE_SESSION","message":"服务暂时不可用，请稍后重试"}}"#),
        AppleDeviceLinkBackendResponse(name: #"device_session_mismatch"#, status: 403, body: #"{"error":{"code":"DEVICE_SESSION_MISMATCH","message":"服务暂时不可用，请稍后重试"}}"#),
    ]

    static func named(_ name: String) -> AppleDeviceLinkBackendResponse {
        guard let response = responses.first(where: { $0.name == name }) else {
            fatalError("后端响应夹具缺失：\(name)")
        }
        return response
    }
}
