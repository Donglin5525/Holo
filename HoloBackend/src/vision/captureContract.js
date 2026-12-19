// 全能截图捕捉 · 统一理解单契约（Schema v5，2026-11-30）
// 职责：将视觉模型自由 JSON 收口为确定性结构（账单 / 任务 / 想法 / 复合 / 拒识），
// 账单部分完全复用 understandingContract.js 护栏（货币红线、未付款拦截、转账边界）。

import {
  extractJsonContent,
  normalizeUnderstanding,
  resolveVisionCapabilities,
  UNDERSTANDING_IMAGE_TYPES,
} from "./understandingContract.js";

export { extractJsonContent, resolveVisionCapabilities };

export const CAPTURE_SCHEMA_VERSION = 5;
export const CAPTURE_INTENTS = ["bill", "task", "thought", "mixed", "reject"];
export const CAPTURE_DOMAINS = ["bill", "task", "thought"];
export const CAPTURE_IMAGE_TYPES = [
  ...UNDERSTANDING_IMAGE_TYPES,
  "chat_action",
  "schedule_notice",
  "inspiration_note",
  "article_clip",
  "mixed",
];

const BILL_UNDERSTANDING_TYPES = new Set([
  "receipt",
  "payment_screenshot",
  "personal_transfer",
  "transfer_screenshot",
  "wealth_screenshot",
  "foreign_currency",
  "pending_order",
]);

const ISO_DATE = /^\d{4}-\d{2}-\d{2}$/;
const ISO_DATETIME_LOCAL = /^\d{4}-\d{2}-\d{2}T\d{2}:\d{2}(?::\d{2})?$/;

function clampString(value, maxLength) {
  if (typeof value !== "string") return null;
  const trimmed = value.trim();
  return trimmed.length > 0 ? trimmed.slice(0, maxLength) : null;
}

function clampConfidence(value) {
  if (value === undefined || value === null) return null;
  const number = Number(value);
  if (!Number.isFinite(number)) return null;
  return Math.min(1, Math.max(0, number));
}

function clampDate(value) {
  return typeof value === "string" && ISO_DATE.test(value.trim()) ? value.trim() : null;
}

function clampPlannedRange(startRaw, endRaw) {
  const start = typeof startRaw === "string" ? startRaw.trim() : "";
  const end = typeof endRaw === "string" ? endRaw.trim() : "";
  if (!start && !end) return { plannedStart: null, plannedEnd: null, cleared: false };
  if (!ISO_DATETIME_LOCAL.test(start) || !ISO_DATETIME_LOCAL.test(end)) {
    return { plannedStart: null, plannedEnd: null, cleared: true };
  }
  // 日界校验：必须同一天且结束晚于开始（对齐 iOS TaskInputContract）
  if (start.slice(0, 10) !== end.slice(0, 10) || end <= start) {
    return { plannedStart: null, plannedEnd: null, cleared: true };
  }
  return { plannedStart: start, plannedEnd: end, cleared: false };
}

/**
 * 解析客户端声明启用的域（["bill","task","thought"] 子集）。
 * 缺失、非数组或无有效元素一律回落默认全开。
 */
export function resolveCaptureEnabledDomains(body) {
  if (!Array.isArray(body?.enabledDomains)) {
    return [...CAPTURE_DOMAINS];
  }
  const filtered = [...new Set(
    body.enabledDomains.filter((d) => typeof d === "string" && CAPTURE_DOMAINS.includes(d)),
  )];
  return filtered.length > 0 ? filtered : [...CAPTURE_DOMAINS];
}

function normalizeTaskItem(raw, index, guards) {
  if (!raw || typeof raw !== "object") return null;
  const title = clampString(raw.title, 120);
  if (!title) return null;

  const dueDate = clampDate(raw.dueDate);
  if (raw.dueDate !== undefined && raw.dueDate !== null && dueDate === null) {
    guards.push({ field: `tasks[${index}].dueDate`, reason: "invalid_date_cleared" });
  }

  const range = clampPlannedRange(raw.plannedStart, raw.plannedEnd);
  if (range.cleared) {
    guards.push({ field: `tasks[${index}].plannedRange`, reason: "invalid_planned_range_cleared" });
  }

  const subtasks = Array.isArray(raw.subtasks)
    ? raw.subtasks
      .slice(0, 10)
      .map((item) => clampString(item, 80))
      .filter(Boolean)
    : [];

  const confRaw = raw.confidence && typeof raw.confidence === "object" ? raw.confidence : {};
  return {
    title,
    notes: clampString(raw.notes, 500),
    dueDate,
    dueDateOriginalText: clampString(raw.dueDateOriginalText, 60),
    isAllDay: raw.isAllDay === true,
    plannedStart: range.plannedStart,
    plannedEnd: range.plannedEnd,
    subtasks,
    sourceQuote: clampString(raw.sourceQuote, 160),
    confidence: {
      intent: clampConfidence(confRaw.intent),
      title: clampConfidence(confRaw.title),
      time: clampConfidence(confRaw.time),
    },
  };
}

function normalizeThought(raw) {
  if (!raw || typeof raw !== "object") return null;
  const content = clampString(raw.content, 2000);
  if (!content) return null;
  const confRaw = raw.confidence && typeof raw.confidence === "object" ? raw.confidence : {};
  return {
    title: clampString(raw.title, 80),
    content,
    sourceHint: clampString(raw.sourceHint, 40),
    keepOriginalImage: raw.keepOriginalImage !== false,
    confidence: {
      intent: clampConfidence(confRaw.intent),
      content: clampConfidence(confRaw.content),
    },
  };
}

function buildBillingSource(source, topImageType) {
  const rawBilling = source.billing && typeof source.billing === "object" ? source.billing : {};
  const hasRawTransactions = Array.isArray(rawBilling.transactions) && rawBilling.transactions.length > 0;
  let billingImageType = typeof rawBilling.imageType === "string"
    ? rawBilling.imageType
    : topImageType;

  if (billingImageType === "mixed") {
    billingImageType = hasRawTransactions ? "payment_screenshot" : "unrelated";
  } else if (!BILL_UNDERSTANDING_TYPES.has(billingImageType)) {
    billingImageType = hasRawTransactions ? "payment_screenshot" : "unrelated";
  }

  return {
    imageType: billingImageType,
    confidence: rawBilling.confidence ?? source.confidence,
    paymentStatus: rawBilling.paymentStatus ?? source.paymentStatus,
    paymentStatusOriginalText: rawBilling.paymentStatusOriginalText ?? source.paymentStatusOriginalText,
    summary: rawBilling.summary ?? source.summary,
    merchant: rawBilling.merchant ?? source.merchant,
    paidAt: rawBilling.paidAt ?? source.paidAt,
    paymentChannel: rawBilling.paymentChannel ?? source.paymentChannel,
    currency: rawBilling.currency ?? source.currency,
    amountOriginalText: rawBilling.amountOriginalText ?? source.amountOriginalText,
    items: rawBilling.items ?? source.items ?? [],
    lineItems: rawBilling.lineItems ?? source.lineItems,
    receiptDetail: rawBilling.receiptDetail ?? source.receiptDetail,
    shippingFee: rawBilling.shippingFee ?? source.shippingFee,
    discountTotal: rawBilling.discountTotal ?? source.discountTotal,
    transactions: rawBilling.transactions ?? source.transactions ?? [],
    rejectReason: rawBilling.rejectReason ?? source.rejectReason,
  };
}

/**
 * 归一化 + 全能护栏。返回 { capture, guards }。
 */
export function normalizeCapture(
  raw,
  { allowPersonalTransfer = true, allowReceiptLineItems = false, enabledDomains = CAPTURE_DOMAINS } = {},
) {
  const guards = [];
  const source = raw && typeof raw === "object" ? raw : {};
  const domainSet = new Set(enabledDomains);

  let imageType = CAPTURE_IMAGE_TYPES.includes(source.imageType) ? source.imageType : "unrelated";
  if (source.imageType !== imageType) {
    guards.push({ field: "imageType", from: source.imageType ?? null, to: imageType });
  }

  const confidenceRaw = Number(source.confidence);
  const confidence = Number.isFinite(confidenceRaw)
    ? Math.min(1, Math.max(0, confidenceRaw))
    : 0.5;

  // 1. 账单域：直接委托给经过五轮评测的 understandingContract 护栏
  const billingSource = buildBillingSource(source, imageType);
  const billingResult = normalizeUnderstanding(billingSource, {
    allowPersonalTransfer,
    allowReceiptLineItems,
  });
  if (BILL_UNDERSTANDING_TYPES.has(imageType) || billingSource.transactions.length > 0) {
    for (const g of billingResult.guards) {
      guards.push({ ...g, domain: "bill" });
    }
    if (imageType !== "mixed" && BILL_UNDERSTANDING_TYPES.has(billingResult.understanding.imageType)) {
      imageType = billingResult.understanding.imageType;
    }
  }

  let billing = {
    paymentStatus: billingResult.understanding.paymentStatus,
    paymentStatusOriginalText: billingResult.understanding.paymentStatusOriginalText,
    currency: billingResult.understanding.currency,
    merchant: billingResult.understanding.merchant,
    paidAt: billingResult.understanding.paidAt,
    paymentChannel: billingResult.understanding.paymentChannel,
    amountOriginalText: billingResult.understanding.amountOriginalText,
    transactions: billingResult.understanding.transactions,
  };

  // 2. 任务域
  let tasks = Array.isArray(source.tasks)
    ? source.tasks.slice(0, 8).map((item, idx) => normalizeTaskItem(item, idx, guards)).filter(Boolean)
    : [];
  if (Array.isArray(source.tasks) && tasks.length !== Math.min(source.tasks.length, 8)) {
    guards.push({ field: "tasks", reason: "invalid_task_entries_dropped" });
  }

  // 3. 想法域
  let thought = normalizeThought(source.thought);

  // 4. 按 enabledDomains 过滤关闭的域
  let disabledCleared = false;
  if (!domainSet.has("bill") && billing.transactions.length > 0) {
    billing = { ...billing, transactions: [] };
    guards.push({ field: "billing", reason: "domain_disabled_cleared" });
    disabledCleared = true;
  }
  if (!domainSet.has("task") && tasks.length > 0) {
    tasks = [];
    guards.push({ field: "tasks", reason: "domain_disabled_cleared" });
    disabledCleared = true;
  }
  if (!domainSet.has("thought") && thought !== null) {
    thought = null;
    guards.push({ field: "thought", reason: "domain_disabled_cleared" });
    disabledCleared = true;
  }

  // 5. 收敛 captureIntent（以护栏清洗后的实际非空域为准，防止自相矛盾）
  const hasBill = billing.transactions.length > 0;
  const hasTask = tasks.length > 0;
  const hasThought = thought !== null;
  const activeCount = (hasBill ? 1 : 0) + (hasTask ? 1 : 0) + (hasThought ? 1 : 0);

  let captureIntent = "reject";
  if (activeCount >= 2) {
    captureIntent = "mixed";
  } else if (hasBill) {
    captureIntent = "bill";
  } else if (hasTask) {
    captureIntent = "task";
  } else if (hasThought) {
    captureIntent = "thought";
  }

  let rejectReason = null;
  if (captureIntent === "reject") {
    rejectReason = clampString(source.rejectReason, 200)
      ?? billingResult.understanding.rejectReason
      ?? (disabledCleared
        ? "当前已在设置中关闭该识别类型，未保存"
        : "这张截图里没有可识别的账单、待办或想法内容");
  }

  return {
    capture: {
      schemaVersion: CAPTURE_SCHEMA_VERSION,
      captureIntent,
      imageType,
      confidence,
      rejectReason,
      billing,
      tasks,
      thought,
    },
    guards,
  };
}
