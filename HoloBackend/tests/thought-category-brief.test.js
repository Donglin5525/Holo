import test from "node:test";
import assert from "node:assert/strict";
import { validateBriefRequest, validateBriefModelOutput, BRIEF_LIMITS } from "../src/thoughts/categoryBriefSchema.js";
import { createThoughtCategoryBriefService } from "../src/thoughts/categoryBriefService.js";
import { GatewayError } from "../src/errors.js";

// 归档类别理解器契约（2026-10-12 主题双通道·零打扰）：
// 请求=成员证据（用户确认优先标注）+移出反证；输出=定义+排除边界+逐字证据。

function briefBody(extra = {}) {
  return {
    schemaVersion: 1,
    operationId: "op-" + Math.random().toString(36).slice(2, 10),
    engineVersion: "thought_semantic_v3.2",
    topic: { title: "碎碎念", userDefinition: null, currentBrief: null },
    members: [
      { ref: "R0", text: "食堂两个肉菜 53 块，这定价是认真的吗。", source: "user" },
      { ref: "R1", text: "出门喂猫的时候发现楼下的桂花开了，顺手记一下。", source: "user" },
      { ref: "R2", text: "Agent 越来越能干之后，人反而更不敢拍板了，记下这个感受。", source: "ai" },
      { ref: "R3", text: "地铁上听到一段对话，回家想想还是记下来。", source: "legacy" },
    ],
    removals: [],
    ...extra,
  };
}

// ─────────────────────────── 输入契约 ───────────────────────────

test("validateBriefRequest 接受合法请求并保留证据结构", () => {
  const parsed = validateBriefRequest(briefBody());
  assert.equal(parsed.members.length, 4);
  assert.equal(parsed.members[0].source, "user");
  assert.equal(parsed.topic.userDefinition, null);
});

test("validateBriefRequest 拒绝成员不足/来源非法/重复 ref/越界长度", () => {
  assert.throws(() => validateBriefRequest(briefBody({ schemaVersion: 2 })));
  assert.throws(() => validateBriefRequest(briefBody({ members: [
    { ref: "R0", text: "片段", source: "user" },
    { ref: "R1", text: "片段", source: "user" },
  ] })));
  assert.throws(() => validateBriefRequest(briefBody({ members: [
    { ref: "R0", text: "片段", source: "user" },
    { ref: "R1", text: "片段", source: "weird" },
    { ref: "R2", text: "片段", source: "ai" },
  ] })));
  assert.throws(() => validateBriefRequest(briefBody({ members: [
    { ref: "R0", text: "片段", source: "user" },
    { ref: "R0", text: "片段二", source: "user" },
    { ref: "R1", text: "片段", source: "ai" },
  ] })));
  assert.throws(() => validateBriefRequest(briefBody({ topic: { title: "长".repeat(BRIEF_LIMITS.titleMaxUTF16 + 1) } })));
});

// ─────────────────────────── 输出校验 ───────────────────────────

test("validateBriefModelOutput 接受合法定义并归一化排除项", () => {
  const parsed = validateBriefRequest(briefBody());
  const out = validateBriefModelOutput({
    schemaVersion: 1,
    operationId: parsed.operationId,
    brief: { definition: "个人生活片段、即时感受、吐槽，以及由生活或工作触发的个人观察与反思。", exclusions: ["纯转载", " 纯转载 ", "任务清单"] },
    evidence: [{ ref: "R0", quote: "这定价是认真的吗" }],
  }, parsed);
  assert.equal(out.malformed, undefined);
  assert.deepEqual(out.brief.exclusions, ["纯转载", "任务清单"], "排除项去空格去重");
});

test("validateBriefModelOutput 拒绝伪造证据、空定义与自造 ref", () => {
  const parsed = validateBriefRequest(briefBody());
  assert.equal(validateBriefModelOutput({
    brief: { definition: "定义", exclusions: [] },
    evidence: [{ ref: "R0", quote: "不在原文里的字" }],
  }, parsed).reason, "quote_not_verbatim");
  assert.equal(validateBriefModelOutput({
    brief: { definition: "", exclusions: [] },
    evidence: [{ ref: "R0", quote: "这定价是认真的吗" }],
  }, parsed).reason, "definition_shape");
  assert.equal(validateBriefModelOutput({
    brief: { definition: "定义", exclusions: [] },
    evidence: [{ ref: "NOPE", quote: "片段" }],
  }, parsed).reason, "evidence_ref_not_allowed");
});

// ─────────────────────────── 服务编排（mock provider） ───────────────────────────

function stubCompletion(content) {
  return {
    choices: [{ index: 0, message: { role: "assistant", content }, finish_reason: "stop" }],
    usage: { prompt_tokens: 120, completion_tokens: 40 },
  };
}

function stubProvider(handler) {
  return new Map([["stub", { async complete(request) { return handler(request); } }]]);
}

function makeConfig() {
  return {
    aiCallLogs: { enabled: false },
    routes: {
      thought_category_brief_v1: { provider: "stub", model: "stub-model", temperature: 0, maxTokens: 600 },
    },
    thoughtSemanticRelate: {
      enabled: true,
      privacyVerified: true,
      deadlineMs: 5_000,
      budgets: { perSubjectDailyCNY: 1, moderationPerCallCNY: 0 },
      pricing: { inputPerMillionCNY: 2, outputPerMillionCNY: 8 },
    },
  };
}

test("端到端：合法输出回传 definition/exclusions/evidence", async () => {
  const service = createThoughtCategoryBriefService({
    config: makeConfig(),
    providers: stubProvider(() => stubCompletion(JSON.stringify({
      schemaVersion: 1,
      brief: { definition: "个人生活片段、即时感受、吐槽与观察反思。", exclusions: ["纯转载"] },
      evidence: [{ ref: "R0", quote: "这定价是认真的吗" }],
    }))),
    adminLogStore: null,
    budgetStore: makeBudgetStore(),
    contentModeration: null,
  });
  const result = await service.brief({ deviceId: "d1", subjectId: "s1", body: briefBody(), clientSignal: null });
  assert.equal(result.brief.definition, "个人生活片段、即时感受、吐槽与观察反思。");
  assert.deepEqual(result.brief.exclusions, ["纯转载"]);
});

test("端到端：模型输出 malformed 返回 502 且不二次调用", async () => {
  let calls = 0;
  const service = createThoughtCategoryBriefService({
    config: makeConfig(),
    providers: stubProvider(() => { calls += 1; return stubCompletion("{\"brief\":{}}"); }),
    adminLogStore: null,
    budgetStore: makeBudgetStore(),
    contentModeration: null,
  });
  await assert.rejects(
    () => service.brief({ deviceId: "d1", subjectId: "s1", body: briefBody(), clientSignal: null }),
    (error) => error instanceof GatewayError && error.status === 502,
  );
  assert.equal(calls, 1);
});

function makeBudgetStore() {
  const operations = new Map();
  return {
    beginOperation({ operationId }) {
      if (operations.has(operationId)) return { allowed: false, reason: "in_progress" };
      operations.set(operationId, true);
      return { allowed: true };
    },
    settleOperation() {},
  };
}

// —— 请求内证据编号（2026-12-22 P2-07）——
// 线上失败 evidence_ref_not_allowed.ref_unknown：模型把成员 ref（想法 UUID）抄错。
// 现在给模型的是 m1…mn 短编号，服务端映射回原始 ref 后再走原有逐字校验。

const UUID_MEMBERS = [
  { ref: "7F3C1A6E-0B2D-4E5F-9A01-222222222222", text: "食堂两个肉菜 53 块，这定价是认真的吗。", source: "user" },
  { ref: "9A0B1C2D-3E4F-4A5B-8C6D-333333333333", text: "出门喂猫的时候发现楼下的桂花开了，顺手记一下。", source: "user" },
  { ref: "0D1E2F3A-4B5C-4D6E-7F80-444444444444", text: "Agent 越来越能干之后，人反而更不敢拍板了，记下这个感受。", source: "ai" },
];
function uuidBody(removals = []) {
  return {
    schemaVersion: 1,
    operationId: "op-uuid",
    engineVersion: "fixture-engine",
    topic: { title: "生活见闻" },
    members: UUID_MEMBERS,
    removals,
  };
}

test("发给模型的成员只用短编号 m1…mn，不含想法 UUID，移出笔记只给正文", async () => {
  let sent = null;
  const service = createThoughtCategoryBriefService({
    config: makeConfig(),
    providers: stubProvider((request) => {
      sent = JSON.parse(request.messages.at(-1).content);
      return stubCompletion(JSON.stringify({
        brief: { definition: "生活里顺手记下的见闻与感受。", exclusions: [] },
        evidence: [{ ref: "m2", quote: "楼下的桂花开了" }],
      }));
    }),
    adminLogStore: null,
    budgetStore: makeBudgetStore(),
    contentModeration: null,
  });
  const result = await service.brief({
    deviceId: "d1", subjectId: "s1",
    body: uuidBody([{ ref: "removal-ref-1", text: "转载了一篇行业报告全文。" }]),
    clientSignal: null,
  });
  assert.deepEqual(sent.members.map((member) => member.ref), ["m1", "m2", "m3"]);
  assert.equal(sent.members[1].text, UUID_MEMBERS[1].text);
  assert.equal(sent.members[1].source, "user");
  assert.deepEqual(sent.removals, [{ text: "转载了一篇行业报告全文。" }]);
  const serialized = JSON.stringify(sent);
  for (const member of UUID_MEMBERS) assert.equal(serialized.includes(member.ref), false, "想法 UUID 不进模型输入");
  assert.equal(serialized.includes("removal-ref-1"), false);
  // 回给客户端的仍是原始 ref
  assert.deepEqual(result.evidence, [{ ref: UUID_MEMBERS[1].ref, quote: "楼下的桂花开了" }]);
});

test("短编号映射：输入顺序变化时编号跟随顺序；模型只能引用给出的编号", async () => {
  const seen = [];
  const run = async (members, evidenceRef) => {
    const service = createThoughtCategoryBriefService({
      config: makeConfig(),
      providers: stubProvider((request) => {
        seen.push(JSON.parse(request.messages.at(-1).content).members.map((member) => member.ref));
        return stubCompletion(JSON.stringify({
          brief: { definition: "生活里顺手记下的见闻与感受。", exclusions: [] },
          evidence: [{ ref: evidenceRef, quote: "食堂两个肉菜 53 块" }],
        }));
      }),
      adminLogStore: null,
      budgetStore: makeBudgetStore(),
      contentModeration: null,
    });
    return service.brief({ deviceId: "d1", subjectId: "s1", body: { ...uuidBody(), members }, clientSignal: null });
  };
  // 把原本第三个成员换到第一位：它成为 m1
  const reordered = [UUID_MEMBERS[2], UUID_MEMBERS[0], UUID_MEMBERS[1]];
  const result = await run(reordered, "m2");
  assert.deepEqual(seen[0], ["m1", "m2", "m3"]);
  assert.equal(result.evidence[0].ref, UUID_MEMBERS[0].ref, "m2 对应重排后的第二个成员");
});

test("未知编号与自造标识一律拒绝，不猜测、不就近替换", async () => {
  const cases = [
    ["m9", "evidence_ref_not_allowed.ref_out_of_range", "超出给出的编号范围"],
    ["M1 ", "evidence_ref_not_allowed.ref_unknown", "带空格的变体不算 m1"],
    ["e1", "evidence_ref_not_allowed.ref_unknown", "没给过这种写法"],
    ["1", "evidence_ref_not_allowed.ref_unknown", "纯数字不是给出的编号"],
    ["7F3C1A6E-0B2D-4E5F-9A01-", "evidence_ref_not_allowed.ref_unknown", "抄残的标识"],
  ];
  for (const [ref, failureClass, note] of cases) {
    let calls = 0;
    const service = createThoughtCategoryBriefService({
      config: makeConfig(),
      providers: stubProvider(() => {
        calls += 1;
        return stubCompletion(JSON.stringify({
          brief: { definition: "生活里顺手记下的见闻与感受。", exclusions: [] },
          evidence: [{ ref, quote: "食堂两个肉菜 53 块" }],
        }));
      }),
      adminLogStore: null,
      budgetStore: makeBudgetStore(),
      contentModeration: null,
    });
    await assert.rejects(
      () => service.brief({ deviceId: "d1", subjectId: "s1", body: uuidBody(), clientSignal: null }),
      (error) => error.code === "MODEL_OUTPUT_INVALID" && error.status === 502 && error.failureClass === failureClass,
      `${note}：${ref}`,
    );
    assert.equal(calls, 1, "不二次调用");
  }
});

test("短编号映射后逐字校验照常生效：编号对但引文不是该成员原文仍然拒绝", async () => {
  const service = createThoughtCategoryBriefService({
    config: makeConfig(),
    providers: stubProvider(() => stubCompletion(JSON.stringify({
      brief: { definition: "生活里顺手记下的见闻与感受。", exclusions: [] },
      evidence: [{ ref: "m2", quote: "这定价是认真的吗" }],
    }))),
    adminLogStore: null,
    budgetStore: makeBudgetStore(),
    contentModeration: null,
  });
  await assert.rejects(
    () => service.brief({ deviceId: "d1", subjectId: "s1", body: uuidBody(), clientSignal: null }),
    (error) => error.code === "MODEL_OUTPUT_INVALID"
      && error.failureClass === "quote_not_verbatim.quote_rewritten",
  );
});

test("重复编号与空证据集在映射后仍被原有规则拒绝", async () => {
  const duplicate = createThoughtCategoryBriefService({
    config: makeConfig(),
    providers: stubProvider(() => stubCompletion(JSON.stringify({
      brief: { definition: "生活里顺手记下的见闻与感受。", exclusions: [] },
      evidence: [
        { ref: "m1", quote: "食堂两个肉菜 53 块" },
        { ref: UUID_MEMBERS[0].ref, quote: "这定价是认真的吗" },
      ],
    }))),
    adminLogStore: null,
    budgetStore: makeBudgetStore(),
    contentModeration: null,
  });
  await assert.rejects(
    () => duplicate.brief({ deviceId: "d1", subjectId: "s1", body: uuidBody(), clientSignal: null }),
    (error) => error.code === "MODEL_OUTPUT_INVALID" && error.malformedReason === "evidence_ref_duplicated",
    "短编号与原始 ref 指向同一成员，算重复",
  );

  const empty = createThoughtCategoryBriefService({
    config: makeConfig(),
    providers: stubProvider(() => stubCompletion(JSON.stringify({
      brief: { definition: "生活里顺手记下的见闻与感受。", exclusions: [] },
      evidence: [],
    }))),
    adminLogStore: null,
    budgetStore: makeBudgetStore(),
    contentModeration: null,
  });
  await assert.rejects(
    () => empty.brief({ deviceId: "d1", subjectId: "s1", body: uuidBody(), clientSignal: null }),
    (error) => error.code === "MODEL_OUTPUT_INVALID" && error.malformedReason === "evidence_shape",
  );
});

test("长文本成员：短编号映射不受正文长度与换行影响", async () => {
  const longMembers = UUID_MEMBERS.map((member, index) => ({
    ...member,
    text: `${member.text}\n${"补充一行。".repeat(40)}（第${index + 1}条）`,
  }));
  const service = createThoughtCategoryBriefService({
    config: makeConfig(),
    providers: stubProvider(() => stubCompletion(JSON.stringify({
      brief: { definition: "生活里顺手记下的见闻与感受。", exclusions: [] },
      evidence: [{ ref: "m3", quote: "（第3条）" }],
    }))),
    adminLogStore: null,
    budgetStore: makeBudgetStore(),
    contentModeration: null,
  });
  const result = await service.brief({
    deviceId: "d1", subjectId: "s1",
    body: { ...uuidBody(), members: longMembers },
    clientSignal: null,
  });
  assert.deepEqual(result.evidence, [{ ref: UUID_MEMBERS[2].ref, quote: "（第3条）" }]);
});
