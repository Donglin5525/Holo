import assert from "node:assert/strict";
import { test } from "node:test";

import { createApp } from "../src/app.js";
import { createDatabase } from "../src/db/database.js";
import { createAdminLogStore } from "../src/admin/adminLogStore.js";
import {
  VISION_CAPABILITY_RECEIPT_LINE_ITEMS,
  VISION_CAPABILITY_RECEIPT_LINE_ITEMS_ASYNC,
  parseSpecToStandard,
  computeUnitPrice,
  normalizeReceiptDetail,
} from "../src/vision/receiptLineItemsContract.js";
import { createQuotaActionLedgerStore } from "../src/usage/quotaActionLedgerStore.js";
import { normalizeUnderstanding } from "../src/vision/understandingContract.js";
import { normalizeCapture } from "../src/vision/captureContract.js";
import {
  visionLineItemsInstruction,
  visionMultiImageInstruction,
} from "../src/vision/visionPromptParts.js";

const DEVICE_A = "11111111-2222-4333-8444-555555555555";
const TINY_JPEG_BASE64 = Buffer.from([0xff, 0xd8, 0xff, 0xe0, 0x00, 0x10, 0x4a, 0x46, 0x49, 0x46]).toString("base64");

test("parseSpecToStandard 与 computeUnitPrice：覆盖容量/重量/件数与复合倍率", () => {
  assert.deepEqual(parseSpecToStandard("2L", 1), { standardAmount: 2000, standardUnit: "ml", displayUnitWord: "L" });
  assert.deepEqual(parseSpecToStandard("1.5kg", 1), { standardAmount: 1500, standardUnit: "g", displayUnitWord: "kg" });
  assert.deepEqual(parseSpecToStandard("400g×2", 1), { standardAmount: 800, standardUnit: "g", displayUnitWord: "kg" });
  assert.deepEqual(parseSpecToStandard("330ml×24", 1), { standardAmount: 7920, standardUnit: "ml", displayUnitWord: "L" });
  assert.deepEqual(parseSpecToStandard("30枚", 1), { standardAmount: 30, standardUnit: "pcs", displayUnitWord: "枚" });
  assert.deepEqual(parseSpecToStandard("1斤", 2), { standardAmount: 1000, standardUnit: "g", displayUnitWord: "kg" });
  assert.deepEqual(parseSpecToStandard("大份", 1), { standardAmount: null, standardUnit: null, displayUnitWord: null });
  assert.deepEqual(parseSpecToStandard(null, 1), { standardAmount: null, standardUnit: null, displayUnitWord: null });

  assert.deepEqual(computeUnitPrice(22.9, 2000, "ml", "L"), {
    unitPricePerStandard: 11.45,
    unitPriceLabel: "¥11.45/L",
  });
  assert.deepEqual(computeUnitPrice(138, 1200, "g", "kg"), {
    unitPricePerStandard: 115,
    unitPriceLabel: "¥115.00/kg",
  });
  assert.deepEqual(computeUnitPrice(25.9, 30, "pcs", "枚"), {
    unitPricePerStandard: 0.86,
    unitPriceLabel: "¥0.86/枚",
  });
});

test("normalizeReceiptDetail：精确对齐(exact)、比例分摊(proportional)与极端异常降级", () => {
  // exact：无需分摊
  const exact = normalizeReceiptDetail({
    merchant: "山姆会员店",
    lineItems: [
      { rawName: "MM鲜牛奶", specText: "2L", quantity: 1, paidAmount: 22.9, listAmount: 22.9, attributeTags: ["fresh_dairy", "INVALID_TAG"] },
      { rawName: "可生食鲜鸡蛋", specText: "30枚", quantity: 1, paidAmount: 25.9, listAmount: 25.9, attributeTags: ["egg_tofu"] },
    ],
  }, { transactionAmount: 48.8, transactionType: "expense", isTransfer: false });
  assert.equal(exact.allocationMode, "exact");
  assert.equal(exact.residualAmount, 0);
  assert.equal(exact.warningReason, null);
  assert.deepEqual(exact.items[0].attributeTags, ["fresh_dairy"]);
  assert.equal(exact.items[0].unitPriceLabel, "¥11.45/L");

  // proportional：满减优惠分摊，Σ paidAmount 严格等于 paidTotal（到分）
  const proportional = normalizeReceiptDetail({
    merchant: "山姆会员店",
    shippingFee: 10,
    discountTotal: 65,
    lineItems: [
      { rawName: "鲜牛奶", specText: "2L", quantity: 1, listAmount: 24.9 },
      { rawName: "眼肉牛排", specText: "1.2kg", quantity: 1, listAmount: 142.0 },
      { rawName: "车厘子", specText: "2.5kg", quantity: 1, listAmount: 129.0 },
      { rawName: "进口混合坚果", specText: null, quantity: 1, listAmount: 72.0 },
    ],
  }, { transactionAmount: 312.9, transactionType: "expense", isTransfer: false });
  assert.equal(proportional.allocationMode, "proportional");
  assert.equal(proportional.residualAmount, 0);
  const sumCents = proportional.items.reduce((acc, item) => acc + Math.round(item.paidAmount * 100), 0);
  assert.equal(sumCents, 31290, "最大余数法必须精确对齐实付到分");
  assert.equal(proportional.items[3].needsReview, true, "缺规格必须标记待核对");
  assert.equal(proportional.items[3].reviewHint, "规格待核对");

  // 极端异常标价（> 3x）→ 降级返回 null，不污染主账单
  const abnormal = normalizeReceiptDetail({
    lineItems: [
      { rawName: "牛奶", listAmount: 200 },
      { rawName: "面包", listAmount: 200 },
    ],
  }, { transactionAmount: 100, transactionType: "expense", isTransfer: false });
  assert.equal(abnormal, null);
});

test("normalizeReceiptDetail：漏拍缺项熔断防毒(partial_with_residual)，绝不拉高单价", () => {
  const partial = normalizeReceiptDetail({
    merchant: "山姆会员店",
    shippingFee: 0,
    lineItems: [
      { rawName: "MM鲜牛奶", specText: "2L", quantity: 1, listAmount: 20, paidAmount: 20 },
      { rawName: "可生食鲜鸡蛋", specText: "30枚", quantity: 1, listAmount: 30, paidAmount: 30 },
    ],
  }, { transactionAmount: 800, transactionType: "expense", isTransfer: false });

  assert.equal(partial.allocationMode, "partial_with_residual");
  assert.equal(partial.residualAmount, 750);
  assert.ok(partial.warningReason && partial.warningReason.length > 0);
  assert.equal(partial.items[0].paidAmount, 20, "绝不强摊拉高已识别商品价格");
  assert.equal(partial.items[0].unitPriceLabel, "¥10.00/L");
  assert.equal(partial.items[1].paidAmount, 30);
});

test("零侵入单品门禁、老客户端兼容与提示词开关", () => {
  assert.equal(visionLineItemsInstruction(false), "", "未声明能力时 prompt 必须逐字零变化");
  assert.ok(visionLineItemsInstruction(true).includes("receiptDetail"));
  assert.equal(visionMultiImageInstruction(1), "");
  assert.ok(visionMultiImageInstruction(3).includes("3 张图片"));

  // 单品消费（1 件）恒返回 null
  const single = normalizeReceiptDetail({
    lineItems: [{ rawName: "生椰拿铁", amount: 19.9 }],
  }, { transactionAmount: 19.9, transactionType: "expense", isTransfer: false });
  assert.equal(single, null);

  // 老客户端未声明 receipt_line_items → receiptDetail 恒 null
  const rawModel = {
    imageType: "receipt",
    confidence: 0.95,
    paymentStatus: "completed",
    currency: "CNY",
    merchant: "山姆会员店",
    amountOriginalText: "¥48.80",
    transactions: [{
      type: "expense",
      amount: 48.8,
      note: "山姆会员店",
      date: "2026-12-20",
      amountOriginalText: "¥48.80",
      receiptDetail: {
        lineItems: [
          { rawName: "牛奶", specText: "2L", paidAmount: 22.9 },
          { rawName: "鸡蛋", specText: "30枚", paidAmount: 25.9 },
        ],
      },
    }],
  };
  const legacy = normalizeUnderstanding(rawModel, { allowReceiptLineItems: false });
  assert.equal(legacy.understanding.transactions[0].receiptDetail, null);

  const enabled = normalizeUnderstanding(rawModel, { allowReceiptLineItems: true });
  assert.equal(enabled.understanding.transactions[0].receiptDetail.items.length, 2);

  // captureContract 透传 receiptDetail
  const captured = normalizeCapture({
    imageType: "receipt",
    billing: {
      paymentStatus: "completed",
      currency: "CNY",
      merchant: "山姆会员店",
      amountOriginalText: "¥48.80",
      transactions: rawModel.transactions,
    },
  }, { allowReceiptLineItems: true });
  assert.equal(captured.capture.billing.transactions[0].receiptDetail.items.length, 2);
});

test("POST /v1/ai/vision/extract：多图合单、上限拦截、老单图兼容", async () => {
  const capturedMessages = [];
  const stubProvider = {
    async complete(req) {
      capturedMessages.push(req.messages);
      return {
        choices: [{
          message: {
            content: JSON.stringify({
              schemaVersion: 4,
              imageType: "receipt",
              confidence: 0.96,
              paymentStatus: "completed",
              currency: "CNY",
              merchant: "山姆会员店",
              paidAt: "2026-12-20",
              paymentChannel: "招商信用卡",
              amountOriginalText: "¥48.80",
              transactions: [{
                type: "expense",
                amount: 48.8,
                note: "山姆会员店",
                date: "2026-12-20",
                amountOriginalText: "¥48.80",
                paymentChannel: "招商信用卡",
                receiptDetail: {
                  merchant: "山姆会员店",
                  shippingFee: 0,
                  discountTotal: 0,
                  lineItems: [
                    { rawName: "MM鲜牛奶", specText: "2L", quantity: 1, paidAmount: 22.9, listAmount: 22.9, attributeTags: ["fresh_dairy"] },
                    { rawName: "可生食鲜鸡蛋", specText: "30枚", quantity: 1, paidAmount: 25.9, listAmount: 25.9, attributeTags: ["egg_tofu"] },
                  ],
                },
              }],
            }),
          },
        }],
        usage: { prompt_tokens: 300, completion_tokens: 120 },
      };
    },
  };

  const db = createDatabase({ dbPath: ":memory:" });
  const app = createApp({
    database: db,
    adminLogStore: createAdminLogStore(db),
    auth: { enforceAppAttest: false },
    routes: {
      vision_extraction: {
        provider: "stub",
        model: "deepseek-flash",
        temperature: 0,
        maxTokens: 6000,
        reasoningEffort: "none",
        requestLimits: { perMinute: 100, perDay: 1000 },
      },
    },
    providerOverrides: [["stub", stubProvider]],
  });

  // 3 张连续截图合单
  const multiRes = await app.request("/v1/ai/vision/extract", {
    method: "POST",
    headers: { "Content-Type": "application/json", "X-Holo-Device-Id": DEVICE_A },
    body: JSON.stringify({
      images: [TINY_JPEG_BASE64, TINY_JPEG_BASE64, TINY_JPEG_BASE64],
      capabilities: ["personal_transfer", VISION_CAPABILITY_RECEIPT_LINE_ITEMS],
    }),
  });
  assert.equal(multiRes.status, 200);
  const multiBody = await multiRes.json();
  assert.equal(multiBody.understanding.transactions[0].receiptDetail.items.length, 2);
  const parts = capturedMessages[0][0].content;
  assert.equal(parts.filter((p) => p.type === "image_url").length, 3);
  assert.ok(parts[0].text.includes("【多图合单】"));
  assert.ok(parts[0].text.includes("【购物小账明细提取"));

  // 超过 4 张 → 400
  const tooManyRes = await app.request("/v1/ai/vision/extract", {
    method: "POST",
    headers: { "Content-Type": "application/json", "X-Holo-Device-Id": DEVICE_A },
    body: JSON.stringify({
      images: [TINY_JPEG_BASE64, TINY_JPEG_BASE64, TINY_JPEG_BASE64, TINY_JPEG_BASE64, TINY_JPEG_BASE64],
    }),
  });
  assert.equal(tooManyRes.status, 400);

  // 非 JPEG → 400
  const badJpegRes = await app.request("/v1/ai/vision/extract", {
    method: "POST",
    headers: { "Content-Type": "application/json", "X-Holo-Device-Id": DEVICE_A },
    body: JSON.stringify({
      images: [Buffer.from("not-a-jpeg").toString("base64")],
    }),
  });
  assert.equal(badJpegRes.status, 400);

  // 老单图且未声明能力 → 兼容且不吐明细、不注入新指令
  const legacyRes = await app.request("/v1/ai/vision/extract", {
    method: "POST",
    headers: { "Content-Type": "application/json", "X-Holo-Device-Id": DEVICE_A },
    body: JSON.stringify({ image: TINY_JPEG_BASE64 }),
  });
  assert.equal(legacyRes.status, 200);
  const legacyBody = await legacyRes.json();
  assert.equal(legacyBody.understanding.transactions[0].receiptDetail, null);
  const legacyParts = capturedMessages[1][0].content;
  assert.equal(legacyParts.filter((p) => p.type === "image_url").length, 1);
  assert.ok(!legacyParts[0].text.includes("【购物小账明细提取"));
  assert.ok(!legacyParts[0].text.includes("【多图合单】"));
});

test("方案 A：极限瘦身短键展开、金额分毫不差与缺项熔断防毒", () => {
  const detail = normalizeReceiptDetail(
    {
      m: "山姆会员商店",
      sf: 10,
      dt: 20,
      pt: 110,
      ls: [
        { n: "MM鲜牛奶", s: "2L", p: 25, c: "乳品", t: ["fresh_dairy"] },
        { n: "谷饲牛排", s: "500g", q: 1, p: 95, c: "肉蛋", t: ["fresh_meat_seafood"] },
      ],
    },
    { transactionAmount: 110, transactionType: "expense", isTransfer: false },
  );
  assert.ok(detail);
  assert.equal(detail.merchant, "山姆会员商店");
  assert.equal(detail.allocationMode, "proportional");
  assert.equal(detail.items.length, 2);
  const sum = Math.round(detail.items.reduce((acc, it) => acc + it.paidAmount, 0) * 100);
  assert.equal(sum, 11000, "Σ paidAmount 必须严格等于实付总额（分毫不差）");
  assert.equal(detail.items[0].unitPriceLabel, `¥${(detail.items[0].paidAmount / 2).toFixed(2)}/L`);
  assert.equal(detail.items[1].unitPriceLabel, `¥${(detail.items[1].paidAmount / 0.5).toFixed(2)}/kg`);

  // 缺项熔断防毒：小票漏拍时绝不强摊拉高单价
  const partial = normalizeReceiptDetail(
    {
      m: "山姆会员商店",
      pt: 500,
      ls: [
        { n: "MM鲜牛奶", s: "2L", p: 22.9, c: "乳品" },
        { n: "鸡蛋", s: "30枚", p: 25.9, c: "蛋豆" },
      ],
    },
    { transactionAmount: 500, transactionType: "expense", isTransfer: false },
  );
  assert.equal(partial.allocationMode, "partial_with_residual");
  assert.equal(partial.items[0].paidAmount, 22.9);
  assert.equal(partial.residualAmount, 451.2);
});

test("方案 A：一阶段探针与二阶段专路共享 usageActionId 仅扣 1 次额度，独立调用正常计费", async () => {
  const captured = [];
  let lineItemsPayload = {
    m: "山姆会员店",
    pt: 48.8,
    ls: [
      { n: "MM鲜牛奶", s: "2L", p: 22.9, c: "乳品", t: ["fresh_dairy"] },
      { n: "可生食鲜鸡蛋", s: "30枚", p: 25.9, c: "蛋豆", t: ["egg_tofu"] },
    ],
  };

  const stubProvider = {
    async complete(req) {
      captured.push({ purpose: req.purpose, messages: req.messages });
      if (req.purpose === "vision_line_items") {
        return {
          choices: [{ message: { content: JSON.stringify(lineItemsPayload) } }],
          usage: { prompt_tokens: 260, completion_tokens: 90 },
        };
      }
      return {
        choices: [{
          message: {
            content: JSON.stringify({
              schemaVersion: 4,
              imageType: "receipt",
              confidence: 0.96,
              paymentStatus: "completed",
              currency: "CNY",
              merchant: "山姆会员店",
              paidAt: "2026-12-20",
              paymentChannel: "招商信用卡",
              amountOriginalText: "¥48.80",
              items: [],
              hasLineItems: true,
              transactions: [{
                type: "expense",
                amount: 48.8,
                note: "山姆会员店",
                date: "2026-12-20",
                amountOriginalText: "¥48.80",
                paymentChannel: "招商信用卡",
              }],
            }),
          },
        }],
        usage: { prompt_tokens: 240, completion_tokens: 70 },
      };
    },
  };

  const db = createDatabase({ dbPath: ":memory:" });
  const quotaStore = createQuotaActionLedgerStore(db.db);
  const app = createApp({
    database: db,
    adminLogStore: createAdminLogStore(db),
    quotaActionLedgerStore: quotaStore,
    auth: { enforceAppAttest: false },
    routes: {
      vision_extraction: {
        provider: "stub",
        model: "deepseek-flash",
        temperature: 0,
        maxTokens: 6000,
        reasoningEffort: "none",
        requestLimits: { perMinute: 100, perDay: 1000 },
      },
      vision_line_items: {
        provider: "stub",
        model: "deepseek-flash",
        temperature: 0,
        maxTokens: 3500,
        reasoningEffort: "none",
        requestLimits: { perMinute: 100, perDay: 1000 },
      },
    },
    providerOverrides: [["stub", stubProvider]],
  });

  const sharedActionId = "action-shared-001";
  const headers = {
    "Content-Type": "application/json",
    "X-Holo-Device-Id": DEVICE_A,
    "X-Holo-Quota-Mode": "credits",
  };

  // Phase 1：快速探针
  const p1 = await app.request("/v1/ai/vision/extract", {
    method: "POST",
    headers,
    body: JSON.stringify({
      image: TINY_JPEG_BASE64,
      capabilities: ["personal_transfer", VISION_CAPABILITY_RECEIPT_LINE_ITEMS_ASYNC],
      usageActionId: sharedActionId,
    }),
  });
  assert.equal(p1.status, 200);
  const p1Body = await p1.json();
  assert.equal(p1Body.understanding.hasLineItems, true);
  assert.equal(p1Body.understanding.transactions[0].receiptDetail, null);
  assert.ok(captured[0].messages[0].content[0].text.includes("【快速模式"));

  const afterP1 = quotaStore.peek({
    subjectId: `purchase:${DEVICE_A}`,
    tier: "free",
    quotaType: "credits",
    mode: "credits",
  });
  const usedAfterP1 = afterP1.used;
  assert.ok(usedAfterP1 > 0, "一阶段应正常扣除 1 次识图积分");

  // Phase 2：共享同一个 usageActionId → 不得二次扣分
  const p2 = await app.request("/v1/ai/vision/extract-line-items", {
    method: "POST",
    headers,
    body: JSON.stringify({
      image: TINY_JPEG_BASE64,
      paidTotal: 48.8,
      merchant: "山姆会员店",
      usageActionId: sharedActionId,
    }),
  });
  assert.equal(p2.status, 200);
  const p2Body = await p2.json();
  assert.equal(p2Body.ok, true);
  assert.equal(p2Body.receiptDetail.items.length, 2);
  assert.equal(p2Body.receiptDetail.items[0].unitPriceLabel, "¥11.45/L");

  const afterP2 = quotaStore.peek({
    subjectId: `purchase:${DEVICE_A}`,
    tier: "free",
    quotaType: "credits",
    mode: "credits",
  });
  assert.equal(afterP2.used, usedAfterP1, "同 usageActionId 二阶段不得重复扣费");

  // 独立调用（新 usageActionId）：正常扣 1 次
  const p3 = await app.request("/v1/ai/vision/extract-line-items", {
    method: "POST",
    headers,
    body: JSON.stringify({
      image: TINY_JPEG_BASE64,
      paidTotal: 48.8,
      merchant: "山姆会员店",
      usageActionId: "action-standalone-002",
    }),
  });
  assert.equal(p3.status, 200);
  const afterP3 = quotaStore.peek({
    subjectId: `purchase:${DEVICE_A}`,
    tier: "free",
    quotaType: "credits",
    mode: "credits",
  });
  assert.equal(afterP3.used, usedAfterP1 * 2, "独立调用应正常计费 1 次");

  // 少于 2 件商品 → 返回 null 且释放本次预留不扣费
  lineItemsPayload = { m: "瑞幸", pt: 19.9, ls: [{ n: "生椰拿铁", p: 19.9 }] };
  const p4 = await app.request("/v1/ai/vision/extract-line-items", {
    method: "POST",
    headers,
    body: JSON.stringify({
      image: TINY_JPEG_BASE64,
      paidTotal: 19.9,
      usageActionId: "action-single-003",
    }),
  });
  assert.equal(p4.status, 200);
  const p4Body = await p4.json();
  assert.equal(p4Body.receiptDetail, null);
  const afterP4 = quotaStore.peek({
    subjectId: `purchase:${DEVICE_A}`,
    tier: "free",
    quotaType: "credits",
    mode: "credits",
  });
  assert.equal(afterP4.used, afterP3.used, "单品返回 null 时应释放预留不扣费");
});

test("对抗增强：英制单位换算、单件带规格包装放行与无规格单品继续排除", () => {
  const lb = parseSpecToStandard("1.5lb", 1);
  assert.equal(lb.standardUnit, "g");
  assert.ok(Math.abs(lb.standardAmount - 680.39) < 0.5);

  const flOz = parseSpecToStandard("12 fl oz", 2);
  assert.equal(flOz.standardUnit, "ml");
  assert.ok(Math.abs(flOz.standardAmount - 709.76) < 0.5);

  const oz = parseSpecToStandard("16oz", 1);
  assert.equal(oz.standardUnit, "g");
  assert.ok(Math.abs(oz.standardAmount - 453.59) < 0.5);

  // 单件但含可换算规格 → 放行
  const singlePackaged = normalizeReceiptDetail({
    merchant: "山姆会员店",
    lineItems: [{ rawName: "精品咖啡豆", specText: "500g", quantity: 1, paidAmount: 89, listAmount: 89 }],
  }, { transactionAmount: 89, transactionType: "expense", isTransfer: false });
  assert.ok(singlePackaged && singlePackaged.items.length === 1);

  // 普通单品无规格 → 继续排除返回 null
  const plainCoffee = normalizeReceiptDetail({
    merchant: "瑞幸",
    lineItems: [{ rawName: "生椰拿铁", quantity: 1, paidAmount: 19.9 }],
  }, { transactionAmount: 19.9, transactionType: "expense", isTransfer: false });
  assert.equal(plainCoffee, null);
});
