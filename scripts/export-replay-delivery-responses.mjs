#!/usr/bin/env node
// 导出云端任务领取 / 回执生命周期的后端真实响应，生成 Swift 契约夹具（A2 客户端验收，2026-12-19）。
// 后端响应形状有变时重跑：node scripts/export-replay-delivery-responses.mjs
// 维护者：AI3。
import { writeFileSync } from "node:fs";
import { fileURLToPath } from "node:url";
import { dirname, resolve } from "node:path";

import { buildReplayDeliveryResponses, normalizeReplayStep } from "../HoloBackend/tests/fixtures/exportReplayDeliveryResponses.mjs";

const root = resolve(dirname(fileURLToPath(import.meta.url)), "..");
const steps = await buildReplayDeliveryResponses();
const swiftString = (value) => {
  if (value.includes('"#')) throw new Error(`响应内容含 "# 序列：${value}`);
  return `#"${value}"#`;
};

writeFileSync(resolve(root, "HoloBackend/tests/fixtures/replay-delivery-responses.json"), JSON.stringify({
  source: "scripts/export-replay-delivery-responses.mjs",
  note: "后端真实装配 + 桩上游产出的响应，按生命周期顺序排列。任务编号与时间戳为首次导出时的值；勿手改。",
  steps,
}, null, 2) + "\n");
writeFileSync(resolve(root, "Holo/Holo APP/Holo/HoloTests/Models/ReplayDeliveryBackendFixtures.swift"), `//
//  ReplayDeliveryBackendFixtures.swift
//  HoloTests
//
//  本文件由 scripts/export-replay-delivery-responses.mjs 生成，勿手改。
//
//  内容是后端真实装配（预算包装层 + 供应商适配器 + 额度台账，上游为桩）对云端任务
//  领取 / 回执生命周期产出的响应，按发生顺序排列。真源：
//  HoloBackend/tests/fixtures/exportReplayDeliveryResponses.mjs。后端侧另有防漂移测试。
//  响应体结构体复用 AppleDeviceLinkBackendResponse（同为「状态码 + 响应体原文」）。
//

enum ReplayDeliveryBackendFixtures {
    static let steps: [AppleDeviceLinkBackendResponse] = [
${steps.map((step) => `        // ${step.note}\n        AppleDeviceLinkBackendResponse(name: ${swiftString(step.name)}, status: ${step.status}, body: ${swiftString(step.body)}),`).join("\n")}
    ]

    static func step(_ name: String) -> AppleDeviceLinkBackendResponse {
        guard let found = steps.first(where: { $0.name == name }) else { fatalError("领取生命周期夹具缺失：\\(name)") }
        return found
    }
}
`);

console.log(`已导出 ${steps.length} 步：`);
for (const step of steps) console.log(`  - ${step.name.padEnd(34)} ${String(step.status).padEnd(3)} ${step.body.slice(0, 130)}`);
