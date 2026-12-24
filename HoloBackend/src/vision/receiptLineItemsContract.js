// 截图识别记账 · 购物小账明细契约与确定性分摊防毒引擎（一期 M1，2026-12-20）
// 职责：
// 1. 规格原文确定性换算为标准单位（ml / g / pcs）与折算单位价（¥/L、¥/kg、¥/件）；
// 2. 整数「分」最大余数法分摊运费与优惠，保证 Σ paidAmount === paidTotal（分毫不差）；
// 3. 缺项熔断防毒：小票明显漏拍时绝不强摊拉高已识别商品单价，差额单列为 residualAmount；
// 4. 零侵入单品门禁：有效商品数 < 2、非支出、或个人转账一律返回 null。

export const VISION_CAPABILITY_RECEIPT_LINE_ITEMS = "receipt_line_items";
export const VISION_CAPABILITY_RECEIPT_LINE_ITEMS_ASYNC = "receipt_line_items_async";

export const ALLOWED_ATTRIBUTE_TAGS = new Set([
  "fresh_produce",
  "fresh_meat_seafood",
  "fresh_dairy",
  "egg_tofu",
  "staple_grain",
  "snack_sweet",
  "snack_savory",
  "sugary_drink",
  "unsweetened_drink",
  "alcohol",
  "coffee_tea",
  "high_sodium_processed",
  "high_saturated_fat",
  "daily_household",
  "personal_care",
  "pet_supply",
  "other",
]);

const MAX_LINE_ITEMS = 60;
const MAX_ATTRIBUTE_TAGS = 5;

function clampString(value, maxLength) {
  if (typeof value !== "string") return null;
  const trimmed = value.trim();
  return trimmed.length > 0 ? trimmed.slice(0, maxLength) : null;
}

function toPositiveCents(value) {
  const num = Number(value);
  if (!Number.isFinite(num) || num <= 0) return null;
  const cents = Math.round(num * 100);
  return cents > 0 ? cents : null;
}

function toNonNegativeCents(value) {
  const num = Number(value);
  if (!Number.isFinite(num) || num < 0) return 0;
  return Math.round(num * 100);
}

function toPositiveQuantity(value) {
  const num = Number(value);
  if (!Number.isFinite(num) || num <= 0) return 1;
  return Math.min(999, Math.round(num * 1000) / 1000);
}

function round2(value) {
  return Math.round(value * 100) / 100;
}

function normalizeAttributeTags(rawTags) {
  if (!Array.isArray(rawTags)) return [];
  const seen = new Set();
  const result = [];
  for (const tag of rawTags) {
    if (typeof tag !== "string") continue;
    const normalized = tag.trim().toLowerCase();
    if (!ALLOWED_ATTRIBUTE_TAGS.has(normalized) || seen.has(normalized)) continue;
    seen.add(normalized);
    result.push(normalized);
    if (result.length >= MAX_ATTRIBUTE_TAGS) break;
  }
  return result;
}

// 单位词归一化表：unit -> { standardUnit, factor, displayWord }
const VOLUME_UNIT_FACTORS = {
  l: 1000,
  "升": 1000,
  ml: 1,
  "毫升": 1,
  "fl oz": 29.57353,
  "fl.oz": 29.57353,
  floz: 29.57353,
  "液盎司": 29.57353,
  gal: 3785.41,
  gallon: 3785.41,
  "加仑": 3785.41,
};

const WEIGHT_UNIT_FACTORS = {
  kg: 1000,
  "千克": 1000,
  "公斤": 1000,
  "斤": 500,
  g: 1,
  "克": 1,
  lb: 453.59237,
  lbs: 453.59237,
  "磅": 453.59237,
  oz: 28.349523,
  "盎司": 28.349523,
};

const PIECE_UNITS = new Set([
  "枚", "个", "颗", "只", "包", "袋", "瓶", "罐", "盒", "片", "支", "抽", "卷", "听", "桶",
]);

// fl oz / 液盎司 必须放在 oz / 盎司 之前，避免 `12 fl oz` 被误识别为重量单位 oz
const SPEC_UNIT_PATTERN = "fl\\s*\\.?\\s*oz|floz|液盎司|gallon|gal|加仑|lbs|lb|磅|oz|盎司|kg|千克|公斤|斤|ml|毫升|l|升|g|克|枚|个|颗|只|包|袋|瓶|罐|盒|片|支|抽|卷|听|桶";
const COMPOUND_SPEC_REGEX = new RegExp(
  `(\\d+(?:\\.\\d+)?)\\s*(${SPEC_UNIT_PATTERN})\\s*[xX×*]\\s*(\\d+(?:\\.\\d+)?)`,
  "i",
);
const REVERSE_COMPOUND_SPEC_REGEX = new RegExp(
  `(\\d+(?:\\.\\d+)?)\\s*[xX×*]\\s*(\\d+(?:\\.\\d+)?)\\s*(${SPEC_UNIT_PATTERN})`,
  "i",
);
const SIMPLE_SPEC_REGEX = new RegExp(
  `(\\d+(?:\\.\\d+)?)\\s*(${SPEC_UNIT_PATTERN})`,
  "i",
);

/**
 * 确定性解析规格原文与购买数量，换算为标准单位数量（ml / g / pcs）。
 * 支持复合倍率如 "330ml×24"、"400g*2"、"24*330ml"，以及单一规格如 "2L"、"1.5kg"、"30枚"、"1斤"。
 */
export function parseSpecToStandard(specText, quantity = 1) {
  const empty = { standardAmount: null, standardUnit: null, displayUnitWord: null };
  if (typeof specText !== "string") return empty;
  const cleaned = specText.trim();
  if (!cleaned) return empty;

  const qty = toPositiveQuantity(quantity);
  let baseNum = null;
  let unitRaw = null;
  let multiplier = 1;

  const compoundMatch = cleaned.match(COMPOUND_SPEC_REGEX);
  if (compoundMatch) {
    baseNum = Number(compoundMatch[1]);
    unitRaw = compoundMatch[2];
    multiplier = Number(compoundMatch[3]);
  } else {
    const reverseMatch = cleaned.match(REVERSE_COMPOUND_SPEC_REGEX);
    if (reverseMatch) {
      multiplier = Number(reverseMatch[1]);
      baseNum = Number(reverseMatch[2]);
      unitRaw = reverseMatch[3];
    } else {
      const simpleMatch = cleaned.match(SIMPLE_SPEC_REGEX);
      if (simpleMatch) {
        baseNum = Number(simpleMatch[1]);
        unitRaw = simpleMatch[2];
      }
    }
  }

  if (!Number.isFinite(baseNum) || baseNum <= 0 || !Number.isFinite(multiplier) || multiplier <= 0 || !unitRaw) {
    return empty;
  }

  const unitKey = unitRaw.toLowerCase().replace(/\s+/g, " ").trim();
  const compactUnitKey = unitKey.replace(/[\s.]+/g, "");
  const volumeFactor = Object.hasOwn(VOLUME_UNIT_FACTORS, unitKey)
    ? VOLUME_UNIT_FACTORS[unitKey]
    : (Object.hasOwn(VOLUME_UNIT_FACTORS, compactUnitKey) ? VOLUME_UNIT_FACTORS[compactUnitKey] : null);
  if (volumeFactor !== null) {
    const totalMl = Math.round(baseNum * volumeFactor * multiplier * qty * 100) / 100;
    return { standardAmount: totalMl, standardUnit: "ml", displayUnitWord: "L" };
  }
  const weightFactor = Object.hasOwn(WEIGHT_UNIT_FACTORS, unitKey)
    ? WEIGHT_UNIT_FACTORS[unitKey]
    : (Object.hasOwn(WEIGHT_UNIT_FACTORS, compactUnitKey) ? WEIGHT_UNIT_FACTORS[compactUnitKey] : null);
  if (weightFactor !== null) {
    const totalG = Math.round(baseNum * weightFactor * multiplier * qty * 100) / 100;
    return { standardAmount: totalG, standardUnit: "g", displayUnitWord: "kg" };
  }
  if (PIECE_UNITS.has(unitRaw)) {
    const totalPcs = Math.round(baseNum * multiplier * qty * 1000) / 1000;
    return { standardAmount: totalPcs, standardUnit: "pcs", displayUnitWord: unitRaw };
  }
  return empty;
}

/**
 * 确定性计算折算单位价（¥/L、¥/kg、¥/<件词>）。
 */
export function computeUnitPrice(paidAmount, standardAmount, standardUnit, displayUnitWord) {
  const paid = Number(paidAmount);
  const std = Number(standardAmount);
  if (!Number.isFinite(paid) || paid <= 0 || !Number.isFinite(std) || std <= 0) {
    return { unitPricePerStandard: null, unitPriceLabel: null };
  }
  if (standardUnit === "ml") {
    const perLiter = round2(paid / (std / 1000));
    return { unitPricePerStandard: perLiter, unitPriceLabel: `¥${perLiter.toFixed(2)}/L` };
  }
  if (standardUnit === "g") {
    const perKg = round2(paid / (std / 1000));
    return { unitPricePerStandard: perKg, unitPriceLabel: `¥${perKg.toFixed(2)}/kg` };
  }
  if (standardUnit === "pcs") {
    const perPc = round2(paid / std);
    const word = clampString(displayUnitWord, 8) ?? "件";
    return { unitPricePerStandard: perPc, unitPriceLabel: `¥${perPc.toFixed(2)}/${word}` };
  }
  return { unitPricePerStandard: null, unitPriceLabel: null };
}

/**
 * 最大余数法（Largest Remainder Method）按整数「分」将 targetCents 按 weights 精确分摊。
 * 约束：每行至少 1 分（当 targetCents >= weights.length），输出之和严格等于 targetCents。
 */
function allocateLargestRemainderCents(weights, targetCents) {
  const n = weights.length;
  if (n === 0) return [];
  if (targetCents < n) {
    // 极端保护：目标分少于行数时无法保证每行 ≥1 分，交给调用方降级
    return null;
  }
  const sumWeights = weights.reduce((acc, w) => acc + w, 0);
  if (sumWeights <= 0) return null;

  const exact = weights.map((w) => (w / sumWeights) * targetCents);
  const floors = exact.map((e) => Math.max(1, Math.floor(e)));
  let diff = targetCents - floors.reduce((acc, v) => acc + v, 0);

  if (diff > 0) {
    const order = exact
      .map((e, i) => ({ i, remainder: e - Math.floor(e) }))
      .sort((a, b) => (b.remainder !== a.remainder ? b.remainder - a.remainder : a.i - b.i));
    let cursor = 0;
    while (diff > 0) {
      floors[order[cursor % n].i] += 1;
      cursor += 1;
      diff -= 1;
    }
  } else if (diff < 0) {
    // 因保底 1 分导致的超额，从金额最大（且 > 1）的项逐分扣回
    const order = floors
      .map((v, i) => ({ i, v, remainder: exact[i] - Math.floor(exact[i]) }))
      .sort((a, b) => (b.v !== a.v ? b.v - a.v : a.remainder - b.remainder));
    let guard = 0;
    while (diff < 0 && guard < targetCents + n) {
      let deducted = false;
      for (const entry of order) {
        if (floors[entry.i] > 1) {
          floors[entry.i] -= 1;
          diff += 1;
          deducted = true;
          if (diff === 0) break;
        }
      }
      if (!deducted) break;
      guard += 1;
    }
  }
  return floors;
}

function expandCompactLineItem(item) {
  if (!item || typeof item !== "object") return null;
  const rawName = item.rawName ?? item.name ?? item.n;
  const normalizedName = item.normalizedName ?? item.nn ?? rawName;
  const categoryCandidate = item.categoryCandidate ?? item.c;
  const normalizedCategoryCandidate = item.normalizedCategoryCandidate ?? item.c;
  return {
    rawName,
    normalizedName,
    brand: item.brand ?? item.b,
    specText: item.specText ?? item.s,
    quantity: item.quantity ?? item.q,
    listAmount: item.listAmount ?? item.p ?? item.amount ?? item.a,
    paidAmount: item.paidAmount ?? item.a ?? item.p ?? item.listAmount,
    amount: item.amount ?? item.a ?? item.p,
    categoryCandidate,
    normalizedCategoryCandidate,
    semanticCategoryHint: item.semanticCategoryHint ?? item.sc,
    attributeTags: item.attributeTags ?? item.t,
    needsReview: item.needsReview ?? item.r,
    reviewHint: item.reviewHint ?? item.h,
    confidence: item.confidence,
  };
}

function expandCompactDetailSource(rawDetailSource) {
  if (!rawDetailSource || typeof rawDetailSource !== "object") return null;
  const rawList = Array.isArray(rawDetailSource.lineItems)
    ? rawDetailSource.lineItems
    : (Array.isArray(rawDetailSource.ls) ? rawDetailSource.ls : []);
  return {
    merchant: rawDetailSource.merchant ?? rawDetailSource.m,
    shippingFee: rawDetailSource.shippingFee ?? rawDetailSource.sf,
    discountTotal: rawDetailSource.discountTotal ?? rawDetailSource.dt,
    paidTotal: rawDetailSource.paidTotal ?? rawDetailSource.pt,
    lineItems: rawList.map(expandCompactLineItem).filter(Boolean),
  };
}

/**
 * 归一化并校验购物小账明细。
 * 同时兼容完整键名（一期内联）与极限瘦身短键名（二阶段异步专路）。
 * 任一门禁不满足（非支出 / 转账 / 有效商品 < 2 / 极端异常标价）均返回 null，确保零侵入主链路。
 */
export function normalizeReceiptDetail(
  rawDetailSource,
  { transactionAmount, transactionType, isTransfer, merchantFallback = null } = {},
) {
  const expanded = expandCompactDetailSource(rawDetailSource);
  if (!expanded) return null;
  if (transactionType !== "expense" || isTransfer === true) return null;

  const effectiveAmount = toPositiveCents(transactionAmount) !== null
    ? transactionAmount
    : expanded.paidTotal;
  const paidCents = toPositiveCents(effectiveAmount);
  if (paidCents === null) return null;

  const rawItems = Array.isArray(expanded.lineItems)
    ? expanded.lineItems.slice(0, MAX_LINE_ITEMS)
    : [];

  const parsedItems = [];
  for (const item of rawItems) {
    if (!item || typeof item !== "object") continue;
    const rawName = clampString(item.rawName ?? item.name, 120);
    const normalizedName = clampString(item.normalizedName, 80) ?? rawName;
    if (!rawName) continue;

    const itemPaidCents = toPositiveCents(item.paidAmount);
    const itemListCents = toPositiveCents(item.listAmount);
    const itemFallbackCents = toPositiveCents(item.amount);
    const baseCents = itemPaidCents ?? itemListCents ?? itemFallbackCents;
    if (baseCents === null) continue;

    const listCents = itemListCents ?? baseCents;
    const quantity = toPositiveQuantity(item.quantity);
    const specText = clampString(item.specText, 40);
    const { standardAmount, standardUnit, displayUnitWord } = parseSpecToStandard(specText, quantity);
    const confidenceRaw = item.confidence === undefined || item.confidence === null ? null : Number(item.confidence);
    const lowConfidence = Number.isFinite(confidenceRaw) && confidenceRaw < 0.7;
    const needsReview = specText === null || item.needsReview === true || lowConfidence;
    const reviewHint = needsReview
      ? (clampString(item.reviewHint, 40) ?? (specText === null ? "规格待核对" : "信息待核对"))
      : null;

    parsedItems.push({
      rawName,
      normalizedName,
      brand: clampString(item.brand, 40),
      specText,
      standardAmount,
      standardUnit,
      displayUnitWord,
      quantity,
      baseCents,
      listCents,
      categoryCandidate: clampString(item.categoryCandidate, 80) ?? normalizedName,
      normalizedCategoryCandidate: clampString(item.normalizedCategoryCandidate, 40),
      semanticCategoryHint: clampString(item.semanticCategoryHint, 40),
      attributeTags: normalizeAttributeTags(item.attributeTags),
      needsReview,
      reviewHint,
    });
  }

  // 单品门禁：普通无规格单笔消费（如「生椰拿铁 19.9」）仍保持零侵入不落小账；
  // 明确带可换算规格的包装单品订单（如电商单拍「咖啡豆 500g」「肥牛卷 1.5kg」）放行进入购物小账。
  const isSinglePackagedItem =
    parsedItems.length === 1 &&
    parsedItems[0].standardAmount !== null &&
    parsedItems[0].standardUnit !== null;
  if (parsedItems.length < 2 && !isSinglePackagedItem) return null;

  const shippingCents = toNonNegativeCents(expanded.shippingFee);
  const rawDiscountCents = toNonNegativeCents(expanded.discountTotal);
  const sumBaseCents = parsedItems.reduce((acc, item) => acc + item.baseCents, 0);
  const sumListCents = parsedItems.reduce((acc, item) => acc + item.listCents, 0);

  let allocationMode = "exact";
  let finalCentsList = parsedItems.map((item) => item.baseCents);
  let residualCents = 0;
  let warningReason = null;
  let discountCents = rawDiscountCents;

  if (sumBaseCents === paidCents) {
    allocationMode = "exact";
  } else if (sumBaseCents > paidCents) {
    // 极端异常防护（如误把合计行重复算入商品清单导致 > 3 倍）→ 降级保主账单
    if (sumBaseCents > paidCents * 3) {
      return null;
    }
    const allocated = allocateLargestRemainderCents(
      parsedItems.map((item) => item.baseCents),
      paidCents,
    );
    if (!allocated) return null;
    finalCentsList = allocated;
    allocationMode = "proportional";
    if (discountCents === 0) {
      discountCents = Math.max(0, sumListCents + shippingCents - paidCents);
    }
  } else {
    // sumBaseCents < paidCents：区分合理运费/小额附加费 vs 明显漏拍缺项
    const excessCents = paidCents - sumBaseCents;
    const toleranceCents = shippingCents + Math.max(500, Math.round(paidCents * 0.05));
    if (excessCents <= toleranceCents) {
      const allocated = allocateLargestRemainderCents(
        parsedItems.map((item) => item.baseCents),
        paidCents,
      );
      if (!allocated) return null;
      finalCentsList = allocated;
      allocationMode = "proportional";
    } else {
      // 缺项熔断防毒：绝不强摊拉高已识别商品单价，差额单列 residualAmount
      allocationMode = "partial_with_residual";
      residualCents = excessCents;
      warningReason = "小票可能有部分商品未拍全或未看清，差额已单独记为未识别金额";
    }
  }

  const items = parsedItems.map((item, idx) => {
    const finalPaid = round2(finalCentsList[idx] / 100);
    const listAmount = round2(item.listCents / 100);
    const { unitPricePerStandard, unitPriceLabel } = computeUnitPrice(
      finalPaid,
      item.standardAmount,
      item.standardUnit,
      item.displayUnitWord,
    );
    return {
      index: idx,
      rawName: item.rawName,
      normalizedName: item.normalizedName,
      brand: item.brand,
      specText: item.specText,
      standardAmount: item.standardAmount,
      standardUnit: item.standardUnit,
      quantity: item.quantity,
      listAmount,
      paidAmount: finalPaid,
      unitPricePerStandard,
      unitPriceLabel,
      categoryCandidate: item.categoryCandidate,
      normalizedCategoryCandidate: item.normalizedCategoryCandidate,
      semanticCategoryHint: item.semanticCategoryHint,
      attributeTags: item.attributeTags,
      needsReview: item.needsReview,
      reviewHint: item.reviewHint,
    };
  });

  return {
    merchant: clampString(expanded.merchant, 120) ?? clampString(merchantFallback, 120),
    listTotal: round2(sumListCents / 100),
    shippingFee: round2(shippingCents / 100),
    discountTotal: round2(discountCents / 100),
    paidTotal: round2(paidCents / 100),
    allocationMode,
    residualAmount: round2(residualCents / 100),
    warningReason,
    items,
  };
}
