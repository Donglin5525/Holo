import assert from "node:assert/strict";
import { test } from "node:test";

import { createApp } from "../src/app.js";
import { createDatabase } from "../src/db/database.js";

function createTestDatabase() {
  return createDatabase({ dbPath: ":memory:" });
}

function createTestApp(overrides = {}) {
  return createApp({
    database: createTestDatabase(),
    auth: { enforceAppAttest: false },
    dbPath: "/data/holo-backend.db",
    providers: {
      deepseek: {
        type: "openai-compatible",
        baseURL: "https://api.deepseek.com",
        apiKey: "secret-api-key",
      },
    },
    admin: {
      token: "secret-admin-token",
      username: "admin",
      password: "secret-password",
      sessionSecret: "secret-session",
    },
    routes: {
      intent: {
        provider: "deepseek",
        model: "deepseek-chat",
        temperature: 0,
        maxTokens: 4096,
      },
    },
    ...overrides,
  });
}

test("GET /v1/release/status returns only public release identity", async () => {
  const app = createTestApp();

  const response = await app.request("/v1/release/status");

  assert.equal(response.status, 200);
  const json = await response.json();
  assert.equal(json.ok, true);
  assert.equal(json.service, "holo-ai-gateway");
  assert.deepEqual(Object.keys(json).sort(), ["ok", "release", "service"]);
  assert.equal(json.prompts, undefined);
  assert.equal(json.routes, undefined);
  assert.equal(json.database, undefined);

  const serialized = JSON.stringify(json);
  assert.equal(serialized.includes("secret-api-key"), false);
  assert.equal(serialized.includes("secret-admin-token"), false);
  assert.equal(serialized.includes("secret-password"), false);
  assert.equal(serialized.includes("secret-session"), false);
  assert.equal(serialized.includes("/data/holo-backend.db"), false);
});

test("GET /v1/admin/release/status requires admin auth and returns deployment evidence", async () => {
  const app = createTestApp();
  const denied = await app.request("/v1/admin/release/status");
  assert.equal(denied.status, 401);

  const response = await app.request("/v1/admin/release/status", {
    headers: { "x-holo-admin-token": "secret-admin-token" },
  });
  assert.equal(response.status, 200);
  const json = await response.json();
  assert.ok(json.generatedAt);
  assert.ok(json.prompts.some((prompt) => prompt.type === "intent_recognition" && prompt.content));
  assert.equal(json.routes.intent.provider, "deepseek");
  assert.equal(json.routes.intent.model, "deepseek-chat");
  assert.equal(json.routes.intent.temperature, 0);
  assert.equal(json.routes.intent.maxTokens, 4096);
  assert.equal(json.database.configured, true);
  // 迁移核验（2026-12-22 P1-04）：发版脚本据此判断迁移全部完成，ok 必须为真且与代码期望一致
  assert.equal(json.database.migrations.ok, true);
  assert.equal(json.database.migrations.missing.length, 0);
  assert.equal(json.database.migrations.checksumMismatch.length, 0);
  assert.equal(json.database.migrations.unknown.length, 0);
  assert.equal(json.database.migrations.applied, json.database.migrations.expected);
  assert.equal(
    json.security.agentStepIdempotencyResponseEncryption,
    "aes-256-gcm-v1",
  );

  const serialized = JSON.stringify(json);
  assert.equal(serialized.includes("secret-api-key"), false);
  assert.equal(serialized.includes("secret-admin-token"), false);
  assert.equal(serialized.includes("secret-password"), false);
  assert.equal(serialized.includes("secret-session"), false);
  assert.equal(serialized.includes("/data/holo-backend.db"), false);
});
