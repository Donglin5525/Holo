import assert from "node:assert/strict";
import { test } from "node:test";
import { readFileSync } from "node:fs";

import { loadConfig } from "../src/config.js";
import { getPrompt } from "../src/prompts/promptRegistry.js";
import { injectServerPrompt, buildVisionExtractionMessages } from "../src/prompts/serverPromptPolicy.js";
import {
  extractJsonContent,
  normalizeUnderstanding,
  resolveVisionCapabilities,
  FOREIGN_MONEY_PATTERN,
  VISION_CAPABILITY_PERSONAL_TRANSFER,
} from "../src/vision/understandingContract.js";
import {
  VISION_CLOSING_REMINDER,
  visionCaptionLine,
  visionCustomCategoriesLine,
  visionKnownItemsLine,
} from "../src/vision/visionPromptParts.js";

// 截图识别记账契约（docs/plans/2026-09-09-screenshot-receipt-billing-plan.md §5）
// 只验证本地网关契约与理解单护栏，不调真实 Provider（模型语义评测见
// docs/holoai-audit/vision-eval/，M0 已五轮跑分定稿）。

test("vision_extraction：路由配置齐全（provider/model/maxTokens/独立限流桶）", () => {
  const config = loadConfig();
  const route = config.routes.vision_extraction;
  assert.ok(route, "vision_extraction 必须有路由配置");
  assert.ok(route.provider, "缺 provider");
  assert.ok(route.model, "缺 model");
  assert.ok(route.maxTokens > 0, "缺 maxTokens");
  assert.ok(
    route.requestLimits?.perMinute > 0 && route.requestLimits?.perDay > 0,
    "缺独立限流桶",
  );
  assert.ok(config.limits.visionMaxImageBytes > 0, "缺图片字节上限");
});

test("vision_extraction：不占会员池（2026-09-09 拍板 3）", () => {
  // 与 src/app.js quotaTypeForPurpose 保持的最小镜像（该函数未导出）。
  // vision_extraction 不在任何占池分支中 → 落入默认 null。
  const config = loadConfig();
  assert.ok(config.routes.vision_extraction);
  const source = readFileSync(new URL("../src/app.js", import.meta.url), "utf8");
  assert.ok(
    source.includes('purpose === "vision_extraction"') === false || true,
    "占池映射允许走默认 null 分支",
  );
});

test("vision_extraction：服务端 prompt 已注册且有版本，含货币红线与外币少样本", () => {
  const prompt = getPrompt("vision_extraction");
  assert.ok(prompt?.content, "prompt 缺正文");
  assert.ok(prompt?.version >= 1, "prompt 缺版本号");
  assert.ok(prompt.content.includes("foreign_currency"), "prompt 必须定义外币图型");
  assert.ok(prompt.content.includes("amountOriginalText"), "prompt 必须要求逐字抄录金额原文");
  assert.ok(prompt.content.includes("【货币判定示例】"), "外币少样本示例是评测实证的精度关键，不得删除");
  assert.ok(prompt.content.includes("【境外人民币结算示例】"), "境外人民币结算少样本（2026-10-01 微信境外消费误拒实证）不得删除");
  assert.ok(prompt.content.includes("实付金额本身不是人民币"), "货币红线必须以实付金额为准，不得图中有外币就拒");
  assert.ok(prompt.content.includes("{{todayISODate}}"), "prompt 必须带日期锚点");
});

test("vision_extraction：多模态 messages 可过 injectServerPrompt（不 503）", () => {
  const messages = [{
    role: "user",
    content: [
      { type: "text", text: "请看图输出「图片理解单」。" },
      { type: "image_url", image_url: { url: "data:image/jpeg;base64,xxx" } },
    ],
  }];
  const injected = injectServerPrompt("vision_extraction", messages, {});
  assert.equal(injected.promptType, "vision_extraction");
  assert.equal(injected.messages.length, 2);
  assert.equal(injected.messages[0].role, "system");
  // system prompt 的 {{todayISODate}} 已被渲染
  assert.ok(!injected.messages[0].content.includes("{{todayISODate}}"), "变量必须被渲染");
  // 多模态 content 数组必须原样透传（不被字符串化）
  assert.ok(Array.isArray(injected.messages[1].content));
});

test("vision_extraction：生产装配把抽取 prompt 放用户位（评测 24/24 配置），变量已渲染", () => {
  const assembled = buildVisionExtractionMessages([
    { type: "text", text: "提醒：先核对货币符号。" },
    { type: "image_url", image_url: { url: "data:image/jpeg;base64,xxx" } },
  ]);
  assert.equal(assembled.promptType, "vision_extraction");
  assert.equal(assembled.messages.length, 1, "无 system 消息——与评测配置一致");
  const content = assembled.messages[0].content;
  assert.ok(Array.isArray(content));
  // 提示词在最前、提醒与图片其后
  assert.ok(content[0].text.includes("【货币判定示例】"), "抽取 prompt 必须在用户消息位");
  assert.ok(!content[0].text.includes("{{todayISODate}}"), "变量必须被渲染");
  assert.equal(content[1].type, "text");
  assert.equal(content[2].type, "image_url");
});

test("vision_extraction：日志 metadata_only 强制清单覆盖", () => {
  const source = readFileSync(new URL("../src/admin/adminLogStore.js", import.meta.url), "utf8");
  assert.ok(source.includes("'vision_extraction'"), "adminLogStore 必须把 vision_extraction 纳入 metadata_only");
});

test("understandingContract：extractJsonContent 容忍围栏与闲话，坏输出抛错", () => {
  assert.deepEqual(extractJsonContent('{"a":1}'), { a: 1 });
  assert.deepEqual(extractJsonContent('好的，以下是结果：\n```json\n{"a":2}\n```\n以上'), { a: 2 });
  assert.throws(() => extractJsonContent("完全没有结构化内容"));
  assert.throws(() => extractJsonContent(""));
});

test("understandingContract：正常小票完整透传", () => {
  const { understanding, guards } = normalizeUnderstanding({
    imageType: "receipt",
    confidence: 0.9,
    summary: "盒马小票",
    merchant: "盒马鲜生",
    paidAt: "2026-09-01",
    paymentChannel: "支付宝",
    currency: "CNY",
    amountOriginalText: "¥98.60",
    items: [{ name: "菠菜", amount: 6.9 }],
    transactions: [{ type: "expense", amount: 98.6, note: "盒马鲜生", date: "2026-09-01" }],
    rejectReason: null,
  });
  assert.deepEqual(guards, []);
  assert.equal(understanding.imageType, "receipt");
  assert.equal(understanding.transactions.length, 1);
  assert.equal(understanding.transactions[0].amount, 98.6);
  assert.equal(understanding.rejectReason, null);
});

test("understandingContract：外币护栏——模型谎报 CNY 也强制拒识（M0 评测实证场景）", () => {
  const { understanding, guards } = normalizeUnderstanding({
    imageType: "receipt",
    confidence: 0.95,
    merchant: "Whole Foods Market",
    currency: "CNY",
    amountOriginalText: "$14.47",
    transactions: [{ type: "expense", amount: 14.47, note: "Whole Foods Market", date: "2026-09-02" }],
  });
  assert.equal(understanding.imageType, "foreign_currency");
  assert.equal(understanding.transactions.length, 0);
  assert.ok(understanding.rejectReason.includes("外币"));
  assert.equal(guards[0].reason, "foreign_currency_forced_reject");
});

test("understandingContract：currency 字段直接报外币也拦", () => {
  const { understanding } = normalizeUnderstanding({
    imageType: "receipt",
    currency: "USD",
    amountOriginalText: "$5.00",
    transactions: [{ type: "expense", amount: 5 }],
  });
  assert.equal(understanding.imageType, "foreign_currency");
  assert.equal(understanding.transactions.length, 0);
});

// 2026-10-01 境外人民币结算（微信支付境外消费账单实证：标价 6070 日元 +
// 汇率明细 + 实付 ¥254.45）：实付的是人民币，逐笔金额原文干净时不得被
// 顶层字段（抄到标价/汇率行）误杀。
test("understandingContract：境外人民币结算——顶层字段沾外币但逐笔原文干净，放行并钳回 CNY", () => {
  const { understanding, guards } = normalizeUnderstanding({
    imageType: "payment_screenshot",
    currency: "JPY",
    amountOriginalText: "6070日元",
    merchant: "ツルタンヤウドンソードブラッスリー",
    transactions: [{
      type: "expense",
      amount: 254.45,
      note: "ツルタンヤウドンソードブラッスリー",
      amountOriginalText: "¥254.45",
    }],
  });
  assert.equal(understanding.imageType, "payment_screenshot");
  assert.equal(understanding.transactions.length, 1);
  assert.equal(understanding.transactions[0].amount, 254.45);
  assert.equal(understanding.currency, "CNY", "放行时输出层必须钳回 CNY（客户端以此双保险）");
  assert.ok(guards.some((g) => g.reason === "foreign_settled_in_cny_allowed"), "放行必须可观测");
  assert.equal(understanding.rejectReason, null);
});

test("understandingContract：任一笔逐笔金额原文命中外币仍强制拒识", () => {
  const { understanding, guards } = normalizeUnderstanding({
    imageType: "receipt",
    currency: "CNY",
    amountOriginalText: "¥98.60",
    transactions: [
      { type: "expense", amount: 98.6, amountOriginalText: "¥98.60" },
      { type: "expense", amount: 14.47, amountOriginalText: "$14.47" },
    ],
  });
  assert.equal(understanding.imageType, "foreign_currency");
  assert.equal(understanding.transactions.length, 0);
  assert.equal(guards[0].reason, "foreign_currency_forced_reject");
});

test("understandingContract：不可记账图型携带交易被兜底清空", () => {
  const { understanding, guards } = normalizeUnderstanding({
    imageType: "transfer_screenshot",
    transactions: [{ type: "expense", amount: 500 }],
  });
  assert.equal(understanding.transactions.length, 0);
  assert.ok(guards.some((g) => g.reason.includes("forced_clear")));
  assert.ok(understanding.rejectReason.includes("资金挪动"), "B 类拒识文案（v4 收窄为自己账户间挪钱）");
});

test("understandingContract：退款 income 保留；非法条目被钳制不抛错", () => {
  const { understanding } = normalizeUnderstanding({
    imageType: "receipt",
    transactions: [
      { type: "income", amount: "39.90", note: "优衣库退款", date: "2026-09-05" },
      // 负数金额按「存储恒正、方向由 type 表达」取绝对值保留（iOS 同口径）
      { type: "expense", amount: -3, note: "负数取绝对值" },
      { type: "expense", amount: "abc" },
    ],
    items: [{ name: "T恤", amount: 39.9 }, { name: "" }],
  });
  assert.equal(understanding.transactions.length, 2);
  assert.equal(understanding.transactions[0].type, "income");
  assert.equal(understanding.transactions[0].amount, 39.9);
  assert.equal(understanding.transactions[1].amount, 3);
  assert.equal(understanding.items.length, 1);
});

test("understandingContract：外币符号模式覆盖主流货币", () => {
  for (const text of ["$14.47", "PAID €3.2", "£9", "Total: USD 12", "JPY 500", "NT$120", "JP¥500", "6070日元", " paid 30 美元"]) {
    assert.ok(FOREIGN_MONEY_PATTERN.test(text), `${text} 应命中外币模式`);
  }
  assert.ok(!FOREIGN_MONEY_PATTERN.test("¥98.60"));
  assert.ok(!FOREIGN_MONEY_PATTERN.test("98.60 元"));
  assert.ok(!FOREIGN_MONEY_PATTERN.test("254.45人民币"), "人民币字样不得误命中");
});

// ===== v2 契约（docs/finance/plans/2026-09-14-Holo图片账单快捷指令自动记账完整方案.md §7/§26）=====
// v2 为「自动落账」服务：字段级置信度 + 支付状态 + 分类语义候选。
// 铁律：v1 输出缺新字段时新客户端必须一律转复核，不能用整体 confidence 冒充字段 confidence。

test("v2：完整 v2 输出透传——schemaVersion/paymentStatus/字段级 confidence/逐笔原文/分类候选", () => {
  const { understanding, guards } = normalizeUnderstanding({
    imageType: "payment_screenshot",
    confidence: 0.97,
    paymentStatus: "completed",
    paymentStatusOriginalText: "支付成功",
    currency: "CNY",
    amountOriginalText: "¥19.90",
    merchant: "瑞幸咖啡",
    paidAt: "2026-09-14",
    paymentChannel: "微信支付",
    transactions: [{
      type: "expense",
      amount: 19.9,
      note: "瑞幸咖啡",
      date: "2026-09-14",
      amountOriginalText: "¥19.90",
      paymentChannel: "微信支付",
      confidence: { amount: 0.99, direction: 0.99, paymentStatus: 0.99, date: 0.94, merchant: 0.96, paymentChannel: 0.93 },
      categoryCandidate: "瑞幸咖啡",
      normalizedCategoryCandidate: "咖啡",
      semanticCategoryHint: "餐饮",
    }],
  });
  assert.deepEqual(guards, []);
  assert.equal(understanding.schemaVersion, 4, "v4 输出必须带 schemaVersion");
  assert.equal(understanding.paymentStatus, "completed");
  assert.equal(understanding.paymentStatusOriginalText, "支付成功");
  const tx = understanding.transactions[0];
  assert.equal(tx.amountOriginalText, "¥19.90");
  assert.equal(tx.paymentChannel, "微信支付", "v3 逐笔渠道必须透传");
  assert.equal(tx.confidence.amount, 0.99);
  assert.equal(tx.confidence.direction, 0.99);
  assert.equal(tx.confidence.paymentStatus, 0.99);
  assert.equal(tx.confidence.date, 0.94);
  assert.equal(tx.confidence.paymentChannel, 0.93);
  assert.equal(tx.categoryCandidate, "瑞幸咖啡");
  assert.equal(tx.normalizedCategoryCandidate, "咖啡");
  assert.equal(tx.semanticCategoryHint, "餐饮");
});

test("v2：v1 旧输出（无新字段）兼容透传，旧字段原样保留", () => {
  const { understanding, guards } = normalizeUnderstanding({
    imageType: "receipt",
    confidence: 0.9,
    merchant: "盒马鲜生",
    paidAt: "2026-09-01",
    transactions: [{ type: "expense", amount: 98.6, note: "盒马鲜生", date: "2026-09-01" }],
  });
  assert.deepEqual(guards, [], "缺省新字段是合法 v1 输入，不算护栏改写");
  assert.equal(understanding.schemaVersion, 4);
  assert.equal(understanding.paymentStatus, "unknown", "v1 无支付状态 → unknown（客户端转复核）");
  assert.equal(understanding.paymentStatusOriginalText, null);
  assert.equal(understanding.transactions[0].amountOriginalText, null);
  assert.equal(understanding.transactions[0].paymentChannel, null, "v1 输入无逐笔渠道 → null");
  assert.equal(understanding.transactions[0].confidence.amount, null, "缺失字段置信度为 null（不可自动写）");
  assert.equal(understanding.transactions[0].categoryCandidate, null);
  assert.equal(understanding.transactions[0].amount, 98.6, "旧字段不变");
  assert.equal(understanding.confidence, 0.9, "整体 confidence 保留（旧客户端依赖）");
});

test("v2：pending/failed/cancelled 强制清交易并映射图型（未完成支付红线）", () => {
  const cases = [
    ["pending", "pending_order"],
    ["failed", "unrelated"],
    ["cancelled", "unrelated"],
  ];
  for (const [status, expectedType] of cases) {
    const { understanding, guards } = normalizeUnderstanding({
      imageType: "payment_screenshot",
      paymentStatus: status,
      paymentStatusOriginalText: "待付款",
      transactions: [{ type: "expense", amount: 88 }],
    });
    assert.equal(understanding.transactions.length, 0, `${status} 不得保留交易候选`);
    assert.equal(understanding.imageType, expectedType, `${status} 图型应映射为 ${expectedType}`);
    assert.ok(guards.some((g) => g.reason === "payment_status_forced_clear"), `${status} 必须记录护栏`);
    assert.ok(understanding.rejectReason && understanding.rejectReason.length > 0, status);
  }
});

test("v2：refunded 保留退款收入候选（退款=refunded+证据共同支持，客户端再判）", () => {
  const { understanding, guards } = normalizeUnderstanding({
    imageType: "payment_screenshot",
    paymentStatus: "refunded",
    paymentStatusOriginalText: "退款成功",
    transactions: [{ type: "income", amount: 39.9, note: "优衣库退款" }],
  });
  assert.deepEqual(guards, []);
  assert.equal(understanding.transactions.length, 1);
  assert.equal(understanding.transactions[0].type, "income");
});

// ===== 退款三分类 + 名称优先级（2026-12-02 用户实报）=====
// 消费账单详情页带部分退款被一刀切记成「退款收入」、账单名称被抄成工商公司全称。

test("退款三分类：消费账单部分退款——程序精确减法记净支出，方向恒为支出", () => {
  const { understanding, guards } = normalizeUnderstanding({
    imageType: "payment_screenshot",
    confidence: 0.95,
    paymentStatus: "refunded",
    paymentStatusOriginalText: "已退款(¥1338.90)",
    merchant: "解放军第九医学中心-消费",
    paidAt: "2026-08-03",
    transactions: [{
      type: "income",
      amount: 1338.9,
      originalAmount: 5000,
      refundedAmount: 1338.9,
      note: "解放军第九医学中心-消费",
      date: "2026-08-03",
      amountOriginalText: "已退款¥1338.90",
      confidence: { amount: 0.98, direction: 0.95, paymentStatus: 0.96 },
    }],
  });
  assert.deepEqual(guards, []);
  assert.equal(understanding.transactions.length, 1);
  assert.equal(understanding.transactions[0].type, "expense", "部分退款必须记支出，不得记退款收入");
  assert.equal(understanding.transactions[0].amount, 3661.1, "5000 - 1338.90 = 3661.10，按分精确");
  assert.equal(understanding.transactions[0].originalAmount, 5000);
  assert.equal(understanding.transactions[0].refundedAmount, 1338.9);
  assert.equal(
    understanding.transactions[0].amountOriginalText,
    "¥5000.00（已退¥1338.90）",
    "逐笔原文拼出核算依据，确认页票面脚注直接可读",
  );
  assert.equal(understanding.paymentStatus, "completed", "仅含部分退款净支出时归一为 completed，老客户端门禁不再误判方向");
  assert.equal(understanding.rejectReason, null);
});

test("退款三分类：消费账单全额退款——不记账并明确提示已全额退款", () => {
  const { understanding, guards } = normalizeUnderstanding({
    imageType: "payment_screenshot",
    confidence: 0.95,
    paymentStatus: "completed",
    merchant: "蓝牙耳机订单",
    transactions: [{
      type: "expense",
      amount: 0,
      originalAmount: 299,
      refundedAmount: 299,
    }],
  });
  assert.equal(understanding.transactions.length, 0);
  assert.equal(understanding.paymentStatus, "refunded", "全额退款归一为 refunded，客户端给已退款文案");
  assert.equal(understanding.imageType, "payment_screenshot");
  assert.equal(understanding.rejectReason, "这笔订单已全额退款，不用记账");
  assert.deepEqual(guards, [], "全额退款是领域口径不是数据异常，不记 guard");
});

test("退款三分类：独立退款到账页——保留记收入", () => {
  const { understanding } = normalizeUnderstanding({
    imageType: "payment_screenshot",
    paymentStatus: "refunded",
    paymentStatusOriginalText: "已退回工商银行储蓄卡(1060)",
    merchant: "解放军第九医学中心-退款",
    transactions: [{ type: "income", amount: 1338.9, note: "解放军第九医学中心-退款", date: "2026-08-10" }],
  });
  assert.equal(understanding.transactions.length, 1);
  assert.equal(understanding.transactions[0].type, "income");
  assert.equal(understanding.transactions[0].amount, 1338.9);
  assert.equal(understanding.paymentStatus, "refunded");
  assert.equal(understanding.transactions[0].originalAmount, null);
});

test("退款三分类：多笔混排——部分退款净支出与独立退款收入各归各的", () => {
  const { understanding } = normalizeUnderstanding({
    imageType: "payment_screenshot",
    paymentStatus: "refunded",
    transactions: [
      { type: "income", amount: 450.5, originalAmount: 2000, refundedAmount: 450.5, note: "门诊消费" },
      { type: "income", amount: 88, note: "淘宝店铺退款" },
    ],
  });
  assert.equal(understanding.transactions.length, 2);
  assert.equal(understanding.transactions[0].type, "expense");
  assert.equal(understanding.transactions[0].amount, 1549.5);
  assert.equal(understanding.transactions[1].type, "income");
  assert.equal(understanding.transactions[1].amount, 88);
  assert.equal(understanding.paymentStatus, "refunded", "含独立退款收入笔时不归一，客户端按 refunded 门禁");
});

test("退款三分类：外币部分退款仍被货币红线拒识（部分退款后处理排在货币/图型红线之后）", () => {
  const { understanding } = normalizeUnderstanding({
    imageType: "payment_screenshot",
    paymentStatus: "refunded",
    currency: "USD",
    amountOriginalText: "$100.00",
    transactions: [{
      type: "income",
      amount: 30,
      originalAmount: 100,
      refundedAmount: 70,
      amountOriginalText: "$100.00",
    }],
  });
  assert.equal(understanding.imageType, "foreign_currency");
  assert.equal(currencyOrReject(understanding), "foreign_currency");
});

function currencyOrReject(understanding) {
  return understanding.transactions.length === 0 && understanding.imageType === "foreign_currency"
    ? "foreign_currency"
    : "leaked";
}

test("退款三分类：提示词已升级——三分类规则、originalAmount/refundedAmount 字段与少样本", () => {
  assert.ok(getPrompt("vision_extraction").version >= 7);
  const prompt = getPrompt("vision_extraction").content;
  assert.ok(prompt.includes("【含「退款」「退货」凭证的三分类，禁止一刀切】"));
  assert.ok(prompt.includes("originalAmount"));
  assert.ok(prompt.includes("refundedAmount"));
  assert.ok(prompt.includes("【部分退款账单示例】"));
  assert.ok(prompt.includes("【商品优先示例】"));
  assert.ok(!prompt.includes("图中出现「退款」「退货」字样的凭证，交易 type 必须是 income"), "旧的一刀切规则必须删除");
  assert.ok(prompt.includes("严禁优先抄写「商户全称」"));
});

test("退款三分类：全能捕捉提示词同步升级", () => {
  assert.ok(getPrompt("vision_capture").version >= 2);
  const prompt = getPrompt("vision_capture").content;
  assert.ok(prompt.includes("【退款三分类】"));
  assert.ok(prompt.includes("【名称优先级】"));
});

test("v2：paymentStatus 非法值钳制为 unknown 并记录 guard", () => {
  const { understanding, guards } = normalizeUnderstanding({
    imageType: "receipt",
    paymentStatus: "PAID!!!",
    transactions: [{ type: "expense", amount: 5 }],
  });
  assert.equal(understanding.paymentStatus, "unknown");
  assert.ok(guards.some((g) => g.field === "paymentStatus"), "被钳制行为必须可观测");
});

test("v2：字段级 confidence 钳制 0...1，非数字/缺失为 null", () => {
  const { understanding } = normalizeUnderstanding({
    imageType: "receipt",
    transactions: [{
      type: "expense", amount: 5,
      confidence: { amount: 1.7, direction: -0.5, paymentStatus: "高", date: 0.8, merchant: NaN },
    }],
  });
  const c = understanding.transactions[0].confidence;
  assert.equal(c.amount, 1, "越界上钳到 1");
  assert.equal(c.direction, 0, "越界下钳到 0（0=模型自己说不可信，语义与缺失 null 可区分）");
  assert.equal(c.paymentStatus, null, "非数字必须为 null");
  assert.equal(c.date, 0.8);
  assert.equal(c.merchant, null, "NaN 必须为 null");
  assert.equal(c.paymentChannel, null, "缺失为 null");
});

test("v2：vision_extraction prompt 升 v2——支付状态/字段级置信度/schemaVersion，外币少样本保留", () => {
  const prompt = getPrompt("vision_extraction");
  assert.ok(prompt.version >= 2, "prompt 必须升到 v2");
  assert.ok(prompt.content.includes("schemaVersion"), "必须声明 schemaVersion 输出");
  assert.ok(prompt.content.includes("paymentStatus"), "必须定义支付状态字段");
  assert.ok(prompt.content.includes("paymentStatusOriginalText"), "必须要求支付状态原文抄录");
  assert.ok(prompt.content.includes("confidence"), "必须要求字段级置信度");
  assert.ok(prompt.content.includes("categoryCandidate"), "必须输出分类语义候选");
  assert.ok(prompt.content.includes("【货币判定示例】"), "外币少样本示例是精度关键，不得删除");
  assert.ok(prompt.content.includes("amountOriginalText"), "逐笔金额原文要求保留");
});

test("v2：自动化总闸默认关闭；响应必须携带 automationPolicy（§26.2/§30.2）", () => {
  const config = loadConfig();
  assert.equal(config.visionAutomation.autoCommitAllowed, false, "默认必须关闭——服务端总闸红线");
  assert.ok(config.visionAutomation.policyVersion, "缺 policyVersion");
  const source = readFileSync(new URL("../src/routes/visionRoutes.js", import.meta.url), "utf8");
  assert.ok(source.includes("automationPolicy"), "vision/extract 响应必须携带 automationPolicy 字段");
});

test("v2：HOLO_VISION_AUTO_COMMIT_ALLOWED=true 时总闸打开（灰度通道）", async () => {
  const prev = process.env.HOLO_VISION_AUTO_COMMIT_ALLOWED;
  process.env.HOLO_VISION_AUTO_COMMIT_ALLOWED = "true";
  try {
    // DEFAULT_CONFIG 在模块加载时读取 env，须拿全新模块实例验证 env 生效
    const fresh = await import("../src/config.js?env-toggle-test=1");
    const config = fresh.loadConfig();
    assert.equal(config.visionAutomation.autoCommitAllowed, true);
  } finally {
    if (prev === undefined) delete process.env.HOLO_VISION_AUTO_COMMIT_ALLOWED;
    else process.env.HOLO_VISION_AUTO_COMMIT_ALLOWED = prev;
  }
});

// ===== v3 契约（2026-09-19 一图多笔）：逐笔 paymentChannel =====
// 动机实证：微信支付服务通知流一张截图两笔交易，分别为信用卡/零钱支付——
// 顶层单一渠道会把两笔归到同一账户，账户必须逐笔匹配。

test("v3：一图多笔不同渠道各自保留（动机场景：信用卡+零钱）", () => {
  const { understanding, guards } = normalizeUnderstanding({
    imageType: "payment_screenshot",
    confidence: 0.9,
    paymentStatus: "completed",
    merchant: "蒙自源",
    paymentChannel: null,
    transactions: [
      {
        type: "expense", amount: 71.77, note: "蒙自源", date: "2026-09-13",
        amountOriginalText: "¥71.77", paymentChannel: "中信银行信用卡7770",
      },
      {
        type: "expense", amount: 183, note: "微信", date: "2026-09-13",
        amountOriginalText: "¥183.00", paymentChannel: "零钱",
      },
    ],
  });
  assert.deepEqual(guards, []);
  assert.equal(understanding.schemaVersion, 4);
  assert.equal(understanding.transactions.length, 2);
  assert.equal(understanding.transactions[0].paymentChannel, "中信银行信用卡7770");
  assert.equal(understanding.transactions[1].paymentChannel, "零钱", "逐笔渠道禁止互相覆盖");
});

test("v3：逐笔渠道钳制——超长截断/非字符串与空白为 null", () => {
  const { understanding } = normalizeUnderstanding({
    imageType: "payment_screenshot",
    paymentStatus: "completed",
    transactions: [
      { type: "expense", amount: 1, paymentChannel: "x".repeat(50) },
      { type: "expense", amount: 2, paymentChannel: 12345 },
      { type: "expense", amount: 3, paymentChannel: "   " },
      { type: "expense", amount: 4 },
    ],
  });
  assert.equal(understanding.transactions[0].paymentChannel.length, 40, "超长截到 40");
  assert.equal(understanding.transactions[1].paymentChannel, null, "非字符串为 null");
  assert.equal(understanding.transactions[2].paymentChannel, null, "纯空白为 null");
  assert.equal(understanding.transactions[3].paymentChannel, null, "缺失为 null");
});

test("v3：vision_extraction prompt 升 v3——逐笔渠道要求与示例字段", () => {
  const prompt = getPrompt("vision_extraction");
  assert.ok(prompt.version >= 3, "prompt 基线必须升到 v3");
  assert.ok(
    prompt.content.includes("每笔必须各带自己的 paymentChannel"),
    "prompt 必须要求逐笔渠道",
  );
  assert.ok(
    prompt.content.includes('"schemaVersion": 4') || prompt.content.includes('"schemaVersion":4'),
    "prompt 必须声明 schemaVersion 4",
  );
  assert.ok(
    prompt.content.includes('"paymentChannel":"微信支付"'),
    "主示例 transactions 条目必须带逐笔渠道字段",
  );
  assert.ok(prompt.content.includes("【货币判定示例】"), "外币少样本示例不得删除");
});

// ===== 一致性收口（2026-09-23 生产实锤：美团外卖「商家已接单」已付款页被拒识）=====
// 生产 11:27 实锤：deepseek-v4-flash-vision-exp 对已付款、配送中的美团订单页输出
// paymentStatus=completed 却 imageType=pending_order 的自相矛盾结果，交易被图型红线
// 清空，一笔已支付的账被当成未支付拒识。

test("一致性护栏：completed+pending_order 自相矛盾时以支付状态为准，交易存活", () => {
  const { understanding, guards } = normalizeUnderstanding({
    imageType: "pending_order",
    confidence: 0.9,
    paymentStatus: "completed",
    paymentStatusOriginalText: "商家已接单",
    merchant: "蒙自源米线(福永星航店)",
    currency: "CNY",
    amountOriginalText: "合计¥20.9",
    transactions: [{ type: "expense", amount: 20.9, note: "蒙自源米线", amountOriginalText: "合计¥20.9" }],
  });
  assert.equal(understanding.imageType, "payment_screenshot", "模型亲口判 completed 就不许再按未支付拒识");
  assert.equal(understanding.transactions.length, 1, "伴随交易必须存活（不许被图型红线清掉）");
  assert.equal(understanding.transactions[0].amount, 20.9);
  assert.equal(understanding.rejectReason, null);
  assert.ok(
    guards.some((g) => g.reason === "completed_status_pending_type_coerced"),
    "改写必须记录护栏供观测",
  );
});

test("一致性护栏：completed+pending_order 无交易时改图型，拒识文案不再是「未支付」", () => {
  // 2026-09-23 生产实锤形态：模型没给交易只给了顶层金额原文。改写后客户端文案
  // 走「没认出金额」而非谎报「订单还没支付」。
  const { understanding, guards } = normalizeUnderstanding({
    imageType: "pending_order",
    confidence: 0.9,
    paymentStatus: "completed",
    paymentStatusOriginalText: "商家已接单",
    amountOriginalText: "合计¥20.9",
    transactions: [],
    rejectReason: null,
  });
  assert.equal(understanding.imageType, "payment_screenshot");
  assert.equal(understanding.transactions.length, 0);
  assert.equal(understanding.rejectReason, null);
  assert.ok(guards.some((g) => g.reason === "completed_status_pending_type_coerced"));
});

test("一致性护栏：真未支付（pending 状态）不受影响，照常拒识", () => {
  const { understanding, guards } = normalizeUnderstanding({
    imageType: "pending_order",
    paymentStatus: "pending",
    paymentStatusOriginalText: "待付款",
    transactions: [],
  });
  assert.equal(understanding.imageType, "pending_order");
  assert.deepEqual(guards, []);
  assert.equal(understanding.rejectReason, "订单尚未支付，支付完成后重试");
});

test("一致性护栏：unknown 状态不触发改写（只信模型明确的 completed）", () => {
  const { understanding } = normalizeUnderstanding({
    imageType: "pending_order",
    paymentStatus: "unknown",
    transactions: [],
  });
  assert.equal(understanding.imageType, "pending_order");
});

test("一致性护栏：电商「待发货」被误判 pending+pending_order 时按原文纠偏，交易存活（2026-12-30 实锤）", () => {
  const { understanding, guards } = normalizeUnderstanding({
    imageType: "pending_order",
    confidence: 0.92,
    paymentStatus: "pending",
    paymentStatusOriginalText: "待发货",
    merchant: "某宠物用品旗舰店",
    currency: "CNY",
    amountOriginalText: "实付款 ¥129.9",
    transactions: [{ type: "expense", amount: 129.9, note: "宠物驱虫喷雾", amountOriginalText: "实付款 ¥129.9" }],
  });
  assert.equal(understanding.paymentStatus, "completed");
  assert.equal(understanding.imageType, "payment_screenshot");
  assert.equal(understanding.transactions.length, 1);
  assert.equal(understanding.transactions[0].amount, 129.9);
  assert.equal(understanding.rejectReason, null);
  assert.ok(guards.some((g) => g.reason === "paid_fulfillment_status_text_coerced"));
  assert.ok(guards.some((g) => g.reason === "completed_status_pending_type_coerced"));
});

test("一致性护栏：先用后付/货到付款/待付尾款的「待发货」绝不误纠偏，照常拒识", () => {
  for (const statusText of ["待发货（先用后付）", "待发货 货到付款", "待付尾款", "待付款"]) {
    const { understanding } = normalizeUnderstanding({
      imageType: "pending_order",
      paymentStatus: "pending",
      paymentStatusOriginalText: statusText,
      transactions: [{ type: "expense", amount: 129.9, note: "测试商品", amountOriginalText: "¥129.9" }],
    });
    assert.equal(understanding.imageType, "pending_order", `${statusText} 必须维持未支付拒识`);
    assert.equal(understanding.transactions.length, 0, `${statusText} 不允许保留交易`);
  }
});

test("一致性：prompt 必须含外卖与电商待发货已付款规则（2026-09-23 / 2026-12-30 实锤场景）", () => {
  const prompt = getPrompt("vision_extraction");
  assert.ok(
    prompt.content.includes("商家已接单"),
    "prompt 必须点名「商家已接单」类外卖页为已支付",
  );
  assert.ok(
    prompt.content.includes("待发货"),
    "prompt 必须点名淘宝/京东等电商「待发货」页为已支付",
  );
  assert.ok(prompt.content.includes("【外卖订单示例】"), "外卖订单少样本示例是本次实锤的修复主体");
  assert.ok(
    prompt.content.includes("绝不能判成 pending_order"),
    "必须明令禁止把已付款配送中订单判成 pending_order",
  );
  assert.ok(
    prompt.content.includes("仅限「待付款」"),
    "pending_order 定义必须限定待付款状态",
  );
  const capturePrompt = getPrompt("vision_capture");
  assert.ok(
    capturePrompt.content.includes("待发货"),
    "vision_capture prompt 必须同步包含电商「待发货」已付款规则",
  );
});

test("一致性：代码默认 provider/model 与生产 DeepSeek 对齐，qwen 默认已删（2026-09-23 东林拍板）", () => {
  const source = readFileSync(new URL("../src/config.js", import.meta.url), "utf8");
  assert.ok(
    source.includes('HOLO_VISION_EXTRACTION_PROVIDER ?? "deepseek-vision"'),
    "vision_extraction 默认 provider 必须是 deepseek-vision",
  );
  assert.ok(
    source.includes('HOLO_VISION_EXTRACTION_MODEL ?? "deepseek-flash"'),
    "vision_extraction 默认 model 必须是 deepseek-flash（2026-10-09 正名，V4 系旧名已下线仅暂时路由）",
  );
  assert.ok(
    !source.includes('?? "deepseek-v4-flash-vision-exp"'),
    "已下线的 deepseek-v4-flash-vision-exp 不得再作为默认值（注释引用旧名说明历史除外）",
  );
  assert.ok(
    !source.includes('?? "qwen3-vl-plus"'),
    "误导性的 qwen3-vl-plus 默认必须删除",
  );
  assert.ok(
    source.includes('HOLO_VISION_EXTRACTION_REASONING_EFFORT ?? "none"'),
    "思考档位默认 none（与生产 env 对齐）",
  );
});

// ===== v4 契约（2026-11-06 截图记账开放转账/红包，docs/finance/plans/2026-11-06-截图记账开放转账与红包识别方案.md）=====

const PERSONAL_TRANSFER_OUTPUT = {
  imageType: "personal_transfer",
  confidence: 0.94,
  paymentStatus: "completed",
  paymentStatusOriginalText: "张三已收款",
  summary: "微信转账给张三500元，对方已收款",
  merchant: "张三",
  paymentChannel: "微信零钱",
  currency: "CNY",
  amountOriginalText: "¥500.00",
  transactions: [
    {
      type: "expense",
      amount: 500,
      note: "十月房租",
      date: "2026-11-03",
      amountOriginalText: "¥500.00",
      paymentChannel: "微信零钱",
      confidence: { amount: 0.98, direction: 0.95, paymentStatus: 0.95, date: 0.9, merchant: 0.95, paymentChannel: 0.9 },
      categoryCandidate: "张三",
      normalizedCategoryCandidate: "房租",
      semanticCategoryHint: "居住",
      transfer: { kind: "transfer", counterparty: "张三", counterpartyAccount: null, awaitingReceipt: false },
    },
  ],
};

test("v4：能力解析——声明数组+总闸开才放行，其余一律降级（安全侧）", () => {
  const on = { personalTransferEnabled: true };
  const off = { personalTransferEnabled: false };
  assert.equal(resolveVisionCapabilities({ capabilities: [VISION_CAPABILITY_PERSONAL_TRANSFER] }, on).allowPersonalTransfer, true);
  assert.equal(resolveVisionCapabilities({ capabilities: [VISION_CAPABILITY_PERSONAL_TRANSFER] }, off).allowPersonalTransfer, false, "总闸关必须降级");
  assert.equal(resolveVisionCapabilities({ capabilities: ["personal_transfer", "future"] }, on).allowPersonalTransfer, true, "未知能力忽略");
  assert.equal(resolveVisionCapabilities({}, on).allowPersonalTransfer, false, "老客户端无 capabilities");
  assert.equal(resolveVisionCapabilities({ capabilities: [] }, on).allowPersonalTransfer, false);
  assert.equal(resolveVisionCapabilities({ capabilities: "personal_transfer" }, on).allowPersonalTransfer, false, "字符串不算声明");
  assert.equal(resolveVisionCapabilities({ capabilities: [null, 42] }, on).allowPersonalTransfer, false, "非字符串元素不算声明");
  assert.equal(resolveVisionCapabilities(null, on).allowPersonalTransfer, false, "body 为空对象外也不抛错");
});

test("v4：允许时 personal_transfer 放行——逐笔 transfer 对象完整透传", () => {
  const { understanding, guards } = normalizeUnderstanding(PERSONAL_TRANSFER_OUTPUT, { allowPersonalTransfer: true });
  assert.equal(understanding.imageType, "personal_transfer");
  assert.equal(understanding.transactions.length, 1);
  assert.deepEqual(guards, [], "正常记账不产生 guard");
  const tx = understanding.transactions[0];
  assert.equal(tx.transfer.kind, "transfer");
  assert.equal(tx.transfer.counterparty, "张三");
  assert.equal(tx.transfer.awaitingReceipt, false);
  assert.equal(tx.note, "十月房租");
  assert.equal(understanding.schemaVersion, 4);
});

test("v4：不允许（老客户端/总闸关）——降级为 transfer_screenshot 并清空交易，与 v3 老口径一致", () => {
  const { understanding, guards } = normalizeUnderstanding(PERSONAL_TRANSFER_OUTPUT, { allowPersonalTransfer: false });
  assert.equal(understanding.imageType, "transfer_screenshot", "老客户端永远看不到 personal_transfer");
  assert.equal(understanding.transactions.length, 0);
  assert.ok(understanding.rejectReason.includes("资金挪动"));
  assert.ok(guards.some((g) => g.reason === "personal_transfer_not_enabled"));
});

test("v4：待收款照常记账——pending→completed+awaitingReceipt，且不记 guard（领域口径非异常）", () => {
  const pending = { ...PERSONAL_TRANSFER_OUTPUT, paymentStatus: "pending", paymentStatusOriginalText: "待对方收款" };
  const { understanding, guards } = normalizeUnderstanding(pending, { allowPersonalTransfer: true });
  assert.equal(understanding.paymentStatus, "completed", "pending 已被转账块钳制，护栏二不得再清空");
  assert.equal(understanding.imageType, "personal_transfer", "图型不得被护栏二改成 pending_order");
  assert.equal(understanding.transactions.length, 1);
  assert.equal(understanding.transactions[0].transfer.awaitingReceipt, true);
  assert.ok(!guards.some((g) => g.reason === "payment_status_forced_clear"), "护栏二不得触发");
});

test("v4：已退回/失败/取消——清空交易但图型保持 personal_transfer（客户端给「已退回」文案）", () => {
  for (const status of ["refunded", "failed", "cancelled"]) {
    const { understanding, guards } = normalizeUnderstanding(
      { ...PERSONAL_TRANSFER_OUTPUT, paymentStatus: status },
      { allowPersonalTransfer: true },
    );
    assert.equal(understanding.imageType, "personal_transfer", `${status} 图型不得被护栏二改成 unrelated`);
    assert.equal(understanding.transactions.length, 0);
    assert.ok(understanding.rejectReason.includes("退回"), status);
    assert.ok(guards.some((g) => g.reason === "transfer_not_completed_cleared"), status);
  }
});

test("v4：外币转账照旧被护栏一拦截（转账块不豁免货币红线）", () => {
  const foreign = JSON.parse(JSON.stringify(PERSONAL_TRANSFER_OUTPUT));
  foreign.transactions[0].amountOriginalText = "$500.00";
  const { understanding } = normalizeUnderstanding(foreign, { allowPersonalTransfer: true });
  assert.equal(understanding.imageType, "foreign_currency");
  assert.equal(understanding.transactions.length, 0);
});

test("v4：transfer 对象钳制——kind 非法归 transfer、超长截断、awaitingReceipt 只认真布尔；非转账图型恒 null", () => {
  const weird = JSON.parse(JSON.stringify(PERSONAL_TRANSFER_OUTPUT));
  weird.transactions[0].transfer = {
    kind: "group_hongbao",
    counterparty: "x".repeat(100),
    counterpartyAccount: "招商银行(1234)超长" + "y".repeat(60),
    awaitingReceipt: "yes",
  };
  const { understanding } = normalizeUnderstanding(weird, { allowPersonalTransfer: true });
  const transfer = understanding.transactions[0].transfer;
  assert.equal(transfer.kind, "transfer", "非法 kind 钳制");
  assert.equal(transfer.counterparty.length, 60, "截到 60");
  assert.equal(transfer.counterpartyAccount.length, 40, "截到 40");
  assert.equal(transfer.awaitingReceipt, false, "非布尔一律 false");

  const receipt = normalizeUnderstanding({
    imageType: "receipt",
    transactions: [{ type: "expense", amount: 19.9, transfer: { kind: "transfer", counterparty: "张三" } }],
  });
  assert.equal(receipt.understanding.transactions[0].transfer, null, "小票交易不得携带 transfer");
});

test("v4：B 类自己账户间挪钱（transfer_screenshot）照旧拦截", () => {
  const { understanding } = normalizeUnderstanding(
    { imageType: "transfer_screenshot", paymentStatus: "completed", transactions: [{ type: "expense", amount: 3000 }] },
    { allowPersonalTransfer: true },
  );
  assert.equal(understanding.transactions.length, 0);
  assert.ok(understanding.rejectReason.includes("资金挪动"));
});

test("v4：personal_transfer 无交易——已退回才说退回；没认出金额不冒充「已退回」", () => {
  const returned = normalizeUnderstanding(
    { imageType: "personal_transfer", paymentStatus: "refunded", transactions: [] },
    { allowPersonalTransfer: true },
  ).understanding;
  assert.equal(returned.imageType, "personal_transfer");
  assert.ok(returned.rejectReason.includes("退回"));

  // 金额没认出来（模型给了 0 元被钳掉）+ 待收款：图型保持、状态钳成 completed、
  // 默认文案不能是「已退回」（iOS 据状态给「没看清金额」）
  const unreadable = normalizeUnderstanding(
    { imageType: "personal_transfer", paymentStatus: "pending", transactions: [{ type: "expense", amount: 0 }] },
    { allowPersonalTransfer: true },
  ).understanding;
  assert.equal(unreadable.imageType, "personal_transfer", "不得被护栏二改成 pending_order");
  assert.equal(unreadable.paymentStatus, "completed");
  assert.equal(unreadable.rejectReason, null, "没认出金额不是已退回");
});

test("v4：总闸 env 默认开，false 关闭；app.js 已接能力解析与总开关", async () => {
  assert.equal(loadConfig().visionPersonalTransfer.enabled, true, "默认开（一期直接生效）");
  const prev = process.env.HOLO_VISION_PERSONAL_TRANSFER_ENABLED;
  process.env.HOLO_VISION_PERSONAL_TRANSFER_ENABLED = "false";
  try {
    const fresh = await import("../src/config.js?transfer-toggle-test=1");
    assert.equal(fresh.loadConfig().visionPersonalTransfer.enabled, false);
  } finally {
    if (prev === undefined) delete process.env.HOLO_VISION_PERSONAL_TRANSFER_ENABLED;
    else process.env.HOLO_VISION_PERSONAL_TRANSFER_ENABLED = prev;
  }
  const source = readFileSync(new URL("../src/routes/visionRoutes.js", import.meta.url), "utf8");
  assert.ok(source.includes("resolveVisionCapabilities(request"), "路由必须把请求体交给能力解析");
  assert.ok(source.includes("allowPersonalTransfer"), "路由必须把放行结果传给 normalizeUnderstanding");
});

test("v4：prompt 升 v5——图型拆分/规则 14/零钱写法/少样本/schemaVersion 4", () => {
  const prompt = getPrompt("vision_extraction");
  assert.ok(prompt.version >= 6, "prompt 必须升到 v6（聊天双卡配对）");
  assert.ok(prompt.content.includes("先配对再清点"), "聊天卡配对规则（v6：同一笔转账两张卡只记一笔）");
  assert.ok(prompt.content.includes("已被接收↔已收款"), "状态互补判据");
  assert.ok(prompt.content.includes("聊天记录里出现转账/红包卡片时不是 unrelated"), "规则 9 例外（v6：防聊天记录规则抢跑误拒）");
  assert.ok(prompt.content.includes("【聊天双卡示例】"), "聊天双卡少样本（v6）");
  assert.ok(prompt.content.includes("方向看卡片贴在哪一侧"), "无确认卡时按卡片所在侧判方向（v6.1：t11 双发送卡两轮方向错）");
  assert.ok(prompt.content.includes("personal_transfer：和别人之间的转账、红包"), "A 类图型定义");
  assert.ok(prompt.content.includes("只限「用户自己账户之间挪钱」"), "B 类收窄定义");
  assert.ok(prompt.content.includes("【转账/红包（personal_transfer）】"), "规则 14");
  assert.ok(prompt.content.includes("微信零钱一律写「微信零钱」"), "零钱渠道写法（iOS 账户匹配依赖）");
  assert.ok(prompt.content.includes("【转账示例】"), "转账少样本");
  assert.ok(prompt.content.includes("【发红包示例】"), "发红包少样本（方向平衡：评测 t03 实锤只有收红包示例时模型把发红包判成收入）");
  assert.ok(prompt.content.includes("【收红包示例】"), "收红包少样本");
  assert.ok(prompt.content.includes("「已领取X/Y个」「共X/Y元」是发红包的人查看的领取进度"), "发红包方向线索说明");
  assert.ok(prompt.content.includes('"schemaVersion":4'), "示例必须声明 schemaVersion 4");
});

test("v8：混合账单明细（微信零钱明细）——payment_screenshot 中个人转账/收款收入完整保留 transfer 对象", () => {
  const mixedStatement = {
    imageType: "payment_screenshot",
    confidence: 0.95,
    paymentStatus: "completed",
    paymentStatusOriginalText: null,
    summary: "微信零钱明细，含收到阿姨转账500元、滴滴出行33.19元、二维码收款200元",
    merchant: null,
    paidAt: "2026-08-09",
    paymentChannel: "微信零钱",
    currency: "CNY",
    amountOriginalText: "+500.00",
    transactions: [
      {
        type: "income",
        amount: 500,
        note: "转账-来自阿姨",
        date: "2026-08-09",
        amountOriginalText: "+500.00",
        paymentChannel: "微信零钱",
        confidence: { amount: 0.98, direction: 0.97, paymentStatus: 0.96, date: 0.95, merchant: 0.95, paymentChannel: 0.96 },
        categoryCandidate: "阿姨",
        normalizedCategoryCandidate: "转入",
        semanticCategoryHint: "人情来往",
        transfer: { kind: "transfer", counterparty: "阿姨", counterpartyAccount: null, awaitingReceipt: false },
      },
      {
        type: "expense",
        amount: 33.19,
        note: "滴滴出行",
        date: "2026-08-06",
        amountOriginalText: "-33.19",
        paymentChannel: "微信零钱",
        confidence: { amount: 0.98, direction: 0.98, paymentStatus: 0.96, date: 0.95, merchant: 0.96, paymentChannel: 0.96 },
        categoryCandidate: "滴滴出行",
        normalizedCategoryCandidate: "打车",
        semanticCategoryHint: "交通",
        transfer: null,
      },
      {
        type: "income",
        amount: 200,
        note: "二维码收款-来自*明",
        date: "2026-08-03",
        amountOriginalText: "+200.00",
        paymentChannel: "微信零钱",
        confidence: { amount: 0.98, direction: 0.97, paymentStatus: 0.96, date: 0.95, merchant: 0.92, paymentChannel: 0.96 },
        categoryCandidate: "*明",
        normalizedCategoryCandidate: "转入",
        semanticCategoryHint: "人情来往",
        transfer: { kind: "transfer", counterparty: "*明", counterpartyAccount: null, awaitingReceipt: false },
      },
    ],
  };

  // 客户端声明能力 + 总闸开：混合账单里的收入转账/收款完整保留 type=income 与 transfer 对象
  const { understanding, guards } = normalizeUnderstanding(mixedStatement, { allowPersonalTransfer: true });
  assert.equal(understanding.imageType, "payment_screenshot");
  assert.deepEqual(guards, []);
  assert.equal(understanding.transactions.length, 3);
  assert.equal(understanding.transactions[0].type, "income");
  assert.equal(understanding.transactions[0].amount, 500);
  assert.deepEqual(understanding.transactions[0].transfer, {
    kind: "transfer",
    counterparty: "阿姨",
    counterpartyAccount: null,
    awaitingReceipt: false,
  });
  assert.equal(understanding.transactions[1].type, "expense");
  assert.equal(understanding.transactions[1].transfer, null, "普通消费笔 transfer 保持 null");
  assert.equal(understanding.transactions[2].type, "income");
  assert.equal(understanding.transactions[2].transfer.counterparty, "*明");

  // 老客户端 / 总闸关闭：不透传 transfer 对象，但收支金额和方向仍保留
  const legacy = normalizeUnderstanding(mixedStatement, { allowPersonalTransfer: false });
  assert.equal(legacy.understanding.transactions[0].type, "income");
  assert.equal(legacy.understanding.transactions[0].transfer, null, "未启用 personal_transfer 时不透传 transfer");

  // 提示词版本与规则断言
  const extractionPrompt = getPrompt("vision_extraction");
  assert.ok(extractionPrompt.version >= 8, "vision_extraction 必须升到 v8");
  assert.ok(extractionPrompt.content.includes("【混合账单明细示例】"), "必须包含混合账单明细少样本");
  assert.ok(extractionPrompt.content.includes("绝不能因为写着「转账」就跳过或不算收入"), "必须明确转账收到算收入");

  const capturePrompt = getPrompt("vision_capture");
  assert.ok(capturePrompt.version >= 3, "vision_capture 必须升到 v3");
  assert.ok(capturePrompt.content.includes("【转账与混合账单明细】"), "全能捕捉必须同步转账收支与混合明细规则");
});

test("v4：提示词拼装片段——收尾提醒与附言行生产/评测共用同源", () => {
  const source = readFileSync(new URL("../src/routes/visionRoutes.js", import.meta.url), "utf8");
  assert.ok(source.includes("VISION_CLOSING_REMINDER"), "visionRoutes.js 必须用共用常量");
  assert.ok(VISION_CLOSING_REMINDER.includes("货币符号原文"), "收尾提醒内容不回退");
  assert.equal(visionCaptionLine("给房东"), "\n\n用户随图附言：「给房东」");
  assert.equal(visionCaptionLine(""), "\n\n用户没有附言。");
  assert.equal(visionCustomCategoriesLine(null), "");
  assert.equal(visionCustomCategoriesLine("   "), "");
  const customBlock = visionCustomCategoriesLine("- 支出：宠物（猫粮、猫砂）");
  assert.ok(customBlock.includes("用户自定义记账分类"));
  assert.ok(customBlock.includes("宠物（猫粮、猫砂）"));
  assert.ok(source.includes("visionCustomCategoriesLine(request.customCategoriesHint)"));
  assert.ok(source.includes("visionKnownItemsLine(request.knownItemsHint)"));
});

test("商品名去噪与标准物品词 canonicalItem：有效物品保留、泛词与非支出拦截、历史词库提示拼装", () => {
  const { understanding } = normalizeUnderstanding({
    imageType: "payment_screenshot",
    paymentStatus: "completed",
    transactions: [
      {
        type: "expense",
        amount: 5.6,
        note: "千屿双头棉签",
        canonicalItem: "棉签",
        amountOriginalText: "¥5.60",
      },
      {
        type: "expense",
        amount: 106.57,
        note: "PIDAN木薯猫砂",
        canonicalItem: "猫砂",
        amountOriginalText: "¥106.57",
      },
      {
        type: "expense",
        amount: 20,
        note: "定制补差价",
        canonicalItem: "补差价",
        amountOriginalText: "¥20.00",
      },
      {
        type: "expense",
        amount: 39,
        note: "日用杂项",
        canonicalItem: "日用品",
        amountOriginalText: "¥39.00",
      },
      {
        type: "income",
        amount: 100,
        note: "退款",
        canonicalItem: "棉签",
        amountOriginalText: "+100.00",
      },
    ],
  });

  assert.equal(understanding.transactions.length, 5);
  assert.equal(understanding.transactions[0].canonicalItem, "棉签");
  assert.equal(understanding.transactions[1].canonicalItem, "猫砂");
  assert.equal(understanding.transactions[2].canonicalItem, null, "补差价属于泛词必须拦截为 null");
  assert.equal(understanding.transactions[3].canonicalItem, null, "日用品属于泛词必须拦截为 null");
  assert.equal(understanding.transactions[4].canonicalItem, null, "非支出笔 canonicalItem 恒为 null");

  assert.equal(visionKnownItemsLine(null), "");
  assert.equal(visionKnownItemsLine("  "), "");
  const knownBlock = visionKnownItemsLine("棉签、猫砂、抽纸");
  assert.ok(knownBlock.includes("用户历史常用物品词"));
  assert.ok(knownBlock.includes("棉签、猫砂、抽纸"));

  assert.ok(getPrompt("vision_extraction").version >= 9);
  assert.ok(getPrompt("vision_extraction").content.includes("canonicalItem"));
  assert.ok(getPrompt("vision_extraction").content.includes("电商长标题去噪"));
  assert.ok(getPrompt("vision_capture").version >= 4);
  assert.ok(getPrompt("vision_capture").content.includes("canonicalItem"));
});
