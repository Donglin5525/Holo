#!/usr/bin/env node
// 导出 Apple 设备绑定接口的后端真实响应，供 Swift 契约测试解码（B1，2026-12-19）。
//
// 为什么要这一步：跨端契约测试必须解码后端真实产出的 JSON，不能两端各手写一份「应该如此」。
// 本脚本直接调用后端模块（appleDeviceLinkService + createErrorResponse）拿到真实响应体，
// 生成两份同源产物：
//   - HoloBackend/tests/fixtures/apple-device-link-responses.json（后端防漂移测试比对用）
//   - HoloTests/Services/Auth/AppleDeviceLinkBackendFixtures.swift（Swift 契约测试解码用，勿手改）
// 后端响应形状有变时重新运行：node scripts/export-apple-device-link-fixtures.mjs
// 维护者：AI3。
import { writeFileSync } from "node:fs";
import { fileURLToPath } from "node:url";
import { dirname, resolve } from "node:path";

import { Hono } from "hono";
import { SignJWT, exportJWK, generateKeyPair } from "jose";

const here = dirname(fileURLToPath(import.meta.url));
const root = resolve(here, "..");
const backend = (path) => resolve(root, "HoloBackend", path);

const { createErrorResponse, GatewayError } = await import(backend("src/errors.js"));
const { createAppleIdentityVerifier } = await import(backend("src/auth/appleIdentityVerifier.js"));
const { APPLE_DEVICE_LINK_GENERATION_TABLE_DDL, createAppleDeviceLinkStore } = await import(backend("src/auth/appleDeviceLinkStore.js"));
const { createAppleDeviceLinkService } = await import(backend("src/auth/appleDeviceLinkService.js"));
const { createDatabase } = await import(backend("src/db/database.js"));

const LINK_PATH = "/v1/auth/apple/link-device";
const CLIENT_ID = "com.tangyuxuan.holo-app";
const now = new Date("2026-12-19T00:00:00.000Z");

// 模拟 Apple：本地公钥集 + 可控时钟
const { privateKey, publicKey } = await generateKeyPair("RS256");
const jwk = Object.assign(await exportJWK(publicKey), { kid: "fixture-key", alg: "RS256" });
const verifier = createAppleIdentityVerifier({ clientIds: [CLIENT_ID], jwks: { keys: [jwk] }, now: () => now });
const token = async ({ sub = "apple-user-a", aud = CLIENT_ID, ttlSeconds = 300, key = privateKey } = {}) =>
  new SignJWT({ sub }).setProtectedHeader({ alg: "RS256", kid: "fixture-key" })
    .setIssuer("https://appleid.apple.com").setAudience(aud)
    .setIssuedAt(Math.floor(now.getTime() / 1000)).setExpirationTime(Math.floor(now.getTime() / 1000) + ttlSeconds).sign(key);

// 与 app.js getDeviceId 等价的准入实现（真源：src/app.js getDeviceId）
const database = createDatabase({ dbPath: ":memory:" });
// 代次水位表由正式迁移创建（编号归 AI1）。迁移落地前模块自动退化为旧行为（stale 永不出现）；
// 夹具导出的是迁移落地后的行为，故先按同一份建表语句建出。
database.db.exec(APPLE_DEVICE_LINK_GENERATION_TABLE_DDL);
let deviceSession = "valid";
async function getDeviceId(context) {
  const deviceId = context.req.header("x-holo-device-id");
  if (deviceSession === "missing") throw new GatewayError("DEVICE_SESSION_REQUIRED", "Device session is required", 401);
  if (deviceSession === "invalid") throw new GatewayError("INVALID_DEVICE_SESSION", "Device session is invalid or expired", 401);
  if (deviceSession === "mismatch") throw new GatewayError("DEVICE_SESSION_MISMATCH", "Device session does not match device id", 403);
  return deviceId ?? "debug-device";
}

function buildApp(service) {
  const app = new Hono();
  app.post(LINK_PATH, async (context) => {
    try { return await service.handleLinkRequest(context, await context.req.json()); }
    catch (error) { return createErrorResponse(context, error); }
  });
  app.delete(LINK_PATH, async (context) => {
    try { return await service.handleUnlinkRequest(context); }
    catch (error) { return createErrorResponse(context, error); }
  });
  return app;
}

async function capture(name, method, path, init, service) {
  const response = await buildApp(service).request(path, init);
  return { name, status: response.status, body: await response.text() };
}

const forged = await generateKeyPair("RS256");
const newService = () => createAppleDeviceLinkService({
  appleIdentityVerifier: verifier,
  appleDeviceLinkStore: createAppleDeviceLinkStore(database.db),
  getDeviceId,
  observe: () => {},
});
const post = (identityToken, headers = {}) => ({
  method: "POST", headers: { "content-type": "application/json", "x-holo-device-id": "fixture-device", ...headers },
  body: JSON.stringify({ identityToken }),
});
const generation = (value) => ({ "x-holo-link-generation": String(value) });

const responses = [
  await capture("linked_success", "POST", LINK_PATH, post(await token()), newService()),
  await capture("unlinked_success", "DELETE", LINK_PATH, { method: "DELETE", headers: { "x-holo-device-id": "fixture-device" } }, newService()),
  await capture("identity_rejected_expired", "POST", LINK_PATH, post(await token({ ttlSeconds: -60 })), newService()),
  await capture("identity_rejected_audience", "POST", LINK_PATH, post(await token({ aud: "com.someone-else.app" })), newService()),
  await capture("identity_rejected_malformed", "POST", LINK_PATH, post("not-a-jwt"), newService()),
  await capture("key_unavailable", "POST", LINK_PATH, post(await token()), createAppleDeviceLinkService({
    appleIdentityVerifier: createAppleIdentityVerifier({
      clientIds: [CLIENT_ID], jwksURL: "http://127.0.0.1:9/auth/keys",
      fetch: async () => { throw new TypeError("fetch failed"); },
    }),
    appleDeviceLinkStore: createAppleDeviceLinkStore(database.db),
    getDeviceId,
    observe: () => {},
  })),
];
{
  const service = newService();
  await capture("linked_for_stale_setup", "POST", LINK_PATH, post(await token(), generation(3)), service);
  responses.push(await capture("link_stale", "POST", LINK_PATH, post(await token(), generation(1)), service));
}
deviceSession = "missing";
responses.push(await capture("device_session_required", "POST", LINK_PATH, post(await token()), newService()));
deviceSession = "invalid";
responses.push(await capture("device_session_invalid", "POST", LINK_PATH, post(await token()), newService()));
deviceSession = "mismatch";
responses.push(await capture("device_session_mismatch", "POST", LINK_PATH, post(await token()), newService()));
deviceSession = "valid";

const jsonPath = backend("tests/fixtures/apple-device-link-responses.json");
writeFileSync(jsonPath, JSON.stringify({
  source: "scripts/export-apple-device-link-fixtures.mjs",
  note: "后端模块真实响应。后端响应形状有变时重新运行导出脚本；勿手改。",
  responses,
}, null, 2) + "\n");

const swiftPath = resolve(root, "Holo/Holo APP/Holo/HoloTests/Services/Auth/AppleDeviceLinkBackendFixtures.swift");
/// Swift 单界定原始字符串字面量：#"…"#，不需要任何转义
const swiftString = (value) => {
  if (value.includes('"#')) throw new Error(`响应内容含 "# 序列，无法用单界定原始字符串表示：${value}`);
  return `#"${value}"#`;
};
writeFileSync(swiftPath, `//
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
${responses.map((item) => `        AppleDeviceLinkBackendResponse(name: ${swiftString(item.name)}, status: ${item.status}, body: ${swiftString(item.body)}),`).join("\n")}
    ]

    static func named(_ name: String) -> AppleDeviceLinkBackendResponse {
        guard let response = responses.first(where: { $0.name == name }) else {
            fatalError("后端响应夹具缺失：\\(name)")
        }
        return response
    }
}
`);

console.log(`已导出 ${responses.length} 条后端真实响应：`);
console.log(`  ${jsonPath}`);
console.log(`  ${swiftPath}`);
for (const item of responses) {
  console.log(`  - ${item.name.padEnd(30)} ${item.status}  ${item.body}`);
}
