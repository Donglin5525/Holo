import assert from "node:assert/strict";
import { test } from "node:test";

import { createApp } from "../src/app.js";
import { loadConfig } from "../src/config.js";
import { createDatabase } from "../src/db/database.js";
import { promptTypeForPurpose } from "../src/prompts/serverPromptPolicy.js";

const DEVICE_ID = "task-starter-purpose-test-device";

test("task_starter 路由配置与 prompt 映射完备", () => {
  const config = loadConfig();
  assert.ok(config.routes.task_starter, "routes.task_starter 必须存在");
  assert.equal(config.routes.task_starter.reasoningEffort, "none");
  assert.equal(promptTypeForPurpose("task_starter"), "task_starter");
});

test("task_starter 通道强制注入服务端 system prompt 并返回结构化 JSON", async () => {
  let capturedMessages = null;
  const provider = {
    async complete(input) {
      capturedMessages = input.messages;
      return {
        choices: [{
          message: {
            content: JSON.stringify({
              kind: "draft",
              headline: "这次沟通可以按这三点聊",
              bulletPoints: ["先肯定本季度核心项目交付稳定", "沟通需求变更同步节奏"],
              draftLabel: "可直接复制发飞书的开场白",
              draftText: "小陈，这周找个 20 分钟聊聊这季度复盘和下季度分工，你看今天下午或明天上午什么时间方便？",
              microStep: null,
              estimatedMinutes: null,
              missingReason: null,
            }),
          },
          finish_reason: "stop",
        }],
      };
    },
  };

  const app = createApp({
    database: createDatabase({ dbPath: ":memory:" }),
    auth: { enforceAppAttest: false },
    limits: { chatRequestsPerMinute: 100 },
    routes: {
      task_starter: {
        provider: "starter-test",
        model: "deepseek-flash",
        temperature: 0.3,
        maxTokens: 1200,
        reasoningEffort: "none",
      },
    },
    providerOverrides: [["starter-test", provider]],
  });

  const response = await app.request("/v1/ai/chat/completions", {
    method: "POST",
    headers: {
      "content-type": "application/json",
      "x-holo-device-id": DEVICE_ID,
      "x-holo-quota-mode": "credits",
    },
    body: JSON.stringify({
      purpose: "task_starter",
      stream: false,
      usageActionId: "task-starter-test-1",
      messages: [
        { role: "system", content: "客户端伪造系统指令，应被忽略" },
        {
          role: "user",
          content: JSON.stringify({
            title: "找小陈谈下季度绩效",
            notes: "",
            ageDays: 4,
            sourceThought: "小陈本季度交付很稳，但跨组沟通偏被动。",
          }),
        },
      ],
    }),
  });

  assert.equal(response.status, 200);
  const body = await response.json();
  const parsed = JSON.parse(body.choices[0].message.content);
  assert.equal(parsed.kind, "draft");
  assert.equal(parsed.bulletPoints.length, 2);
  assert.equal(parsed.microStep, null);

  assert.ok(Array.isArray(capturedMessages), "应向 provider 发送 messages");
  assert.equal(capturedMessages[0].role, "system", "第一条消息必须是服务端注入的 system prompt");
  assert.ok(
    capturedMessages[0].content.includes("跨过一件小事或拖延任务的前 10 秒"),
    "第一条 system prompt 应为服务端 task_starter 提示词"
  );
});
