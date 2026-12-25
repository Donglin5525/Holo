#!/usr/bin/env node
// 导出想法后台入口的后端错误响应，生成 Swift 契约夹具（B3，2026-12-19）。
// 后端响应形状有变时重跑：node scripts/export-thought-error-responses.mjs
// 产出：HoloBackend/tests/fixtures/thought-error-responses.json
//       HoloTests/Services/AI/SemanticV3/ThoughtErrorBackendFixtures.swift（生成文件，勿手改）
// 维护者：AI3。
import { writeFileSync } from "node:fs";
import { fileURLToPath } from "node:url";
import { dirname, resolve } from "node:path";

import { buildThoughtErrorResponses } from "../HoloBackend/tests/fixtures/exportThoughtErrorResponses.mjs";

const root = resolve(dirname(fileURLToPath(import.meta.url)), "..");
const items = await buildThoughtErrorResponses();

writeFileSync(resolve(root, "HoloBackend/tests/fixtures/thought-error-responses.json"),
  JSON.stringify({
    source: "scripts/export-thought-error-responses.mjs",
    note: "后端真实函数产出的响应。producedBy 标明每条的产出方式；勿手改。",
    items,
  }, null, 2) + "\n");

const swiftString = (value) => {
  if (value.includes('"#')) throw new Error(`响应内容含 "# 序列：${value}`);
  return `#"${value}"#`;
};
const lines = items.map((item) => [
  `        AppleDeviceLinkBackendResponse(name: ${swiftString(item.name)}, status: ${item.status}, body: ${swiftString(item.body)}),`,
  `        // producedBy=${item.producedBy}  expect=${item.expect}  resetAtEpochMs=${item.resetAtEpochMs ?? "nil"}`,
].join("\n")).join("\n\n");
writeFileSync(resolve(root, "Holo/Holo APP/Holo/HoloTests/Services/AI/SemanticV3/ThoughtErrorBackendFixtures.swift"), `//
//  ThoughtErrorBackendFixtures.swift
//  HoloTests
//
//  本文件由 scripts/export-thought-error-responses.mjs 生成，勿手改。
//
//  内容是后端真实函数对想法后台入口产出的错误响应（状态码 + 响应体原文）。
//  真源：HoloBackend/tests/fixtures/exportThoughtErrorResponses.mjs；
//  每条的产出方式见 producedBy 注释。后端侧另有防漂移测试比对同一份数据。
//  响应体结构体复用 AppleDeviceLinkBackendResponse（同为「状态码 + 响应体原文」）。
//

enum ThoughtErrorBackendFixtures {
    /// 每条夹具：响应 + 期望的客户端识别结果 + 恢复时间的毫秒时间戳（用于校验两种 ISO 写法的解析）
    struct Item {
        let response: AppleDeviceLinkBackendResponse
        let expect: String
        let resetAtEpochMs: Int64?
    }

    static let items: [Item] = [
${items.map((item) => `        Item(response: AppleDeviceLinkBackendResponse(name: ${swiftString(item.name)}, status: ${item.status}, body: ${swiftString(item.body)}), expect: ${swiftString(item.expect)}, resetAtEpochMs: ${item.resetAtEpochMs ?? "nil"}),`).join("\n")}
    ]
}
`);

console.log(`已导出 ${items.length} 条后端响应：`);
for (const item of items) console.log(`  - ${item.name.padEnd(34)} ${String(item.status).padEnd(3)} ${item.producedBy.padEnd(20)} ${item.body.slice(0, 110)}`);
