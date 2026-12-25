// 截图识别记账 · 提示词拼装片段（生产路由 app.js 与评测脚本 scripts/eval-vision-extraction.mjs 共用）。
// 抽成零依赖模块的原因：评测必须与生产逐字同口径，此前评测脚本漏了图后收尾提醒与附言行，
// 测的不是生产实际发给模型的内容（2026-11-06 转账开放方案 §7.3）。

/** 图片之后的收尾提醒：放在离输出最近的位置，外币红线最近一次强提醒。 */
export const VISION_CLOSING_REMINDER =
  "提醒：先核对图中「合计/实付金额」行的货币符号原文，再输出理解单。实付金额本身是外币才 foreign_currency 且 transactions 为空；图中有外币标价但实付人民币的境外账单（如微信境外消费），按人民币实付正常记账。";

/** 附言行：并入提示词文本末尾（prompt 在 user 位，见 serverPromptPolicy.buildVisionExtractionMessages）。 */
export function visionCaptionLine(caption) {
  return caption ? `\n\n用户随图附言：「${caption}」` : "\n\n用户没有附言。";
}

const MAX_CUSTOM_CATEGORIES_HINT_CHARS = 3000;

/** 用户自定义记账分类提示段（可选）：让识图模型优先对齐用户自建的一级/二级分类名。 */
export function visionCustomCategoriesLine(hint) {
  if (typeof hint !== "string") return "";
  const trimmed = hint.trim();
  if (!trimmed) return "";
  const bounded = trimmed.length > MAX_CUSTOM_CATEGORIES_HINT_CHARS
    ? trimmed.slice(0, MAX_CUSTOM_CATEGORIES_HINT_CHARS)
    : trimmed;
  return `\n\n用户自定义记账分类（若图中消费/收入语义符合下列自建分类，优先将 normalizedCategoryCandidate / semanticCategoryHint 对齐到对应分类原文）：\n${bounded}`;
}

const MAX_KNOWN_ITEMS_HINT_CHARS = 1200;

/** 用户历史高频标准物品词提示段（可选）：让识图模型输出 canonicalItem 时优先对齐已有标准词，避免同名漂移。 */
export function visionKnownItemsLine(hint) {
  if (typeof hint !== "string") return "";
  const trimmed = hint.trim();
  if (!trimmed) return "";
  const bounded = trimmed.length > MAX_KNOWN_ITEMS_HINT_CHARS
    ? trimmed.slice(0, MAX_KNOWN_ITEMS_HINT_CHARS)
    : trimmed;
  return `\n\n用户历史常用物品词（若图中单品消费属于下列已有物品，canonicalItem 优先直接复用对应词，避免同物不同叫法）：\n${bounded}`;
}

/**
 * 购物小账明细提取指令（仅在客户端声明 receipt_line_items 能力时追加；
 * 老客户端返回空字符串，提示词逐字零变化）。
 */
export function visionLineItemsInstruction(enabled) {
  if (!enabled) return "";
  return `\n\n【购物小账明细提取（附加字段，不影响主账单）】\n- 若是单品消费（如一杯咖啡、一单打车）或无商品清单的纯支付截图，transactions 该笔的 "receiptDetail" 填 null。\n- 若是包含 2 件及以上商品的购物小票、超市/会员店订单、外卖多菜订单或电商结算单，在该笔交易里填 "receiptDetail"：{"merchant":"门店名","shippingFee":0,"discountTotal":0,"lineItems":[{"rawName":"商品原文","normalizedName":"去促销词的标准名","brand":"品牌或null","specText":"规格原文如2L/400g×2/30枚，看不清填null","quantity":1,"listAmount":标价数字,"paidAmount":实付数字或标价数字,"categoryCandidate":"品类词","normalizedCategoryCandidate":"归一化品类词","semanticCategoryHint":"语义大类","attributeTags":["从白名单选最多5个"],"needsReview":false,"reviewHint":null}]}\n- attributeTags 白名单：fresh_produce, fresh_meat_seafood, fresh_dairy, egg_tofu, staple_grain, snack_sweet, snack_savory, sugary_drink, unsweetened_drink, alcohol, coffee_tea, high_sodium_processed, high_saturated_fat, daily_household, personal_care, pet_supply, other。\n- 严格禁止心算满减分摊（如实抄写标价、shippingFee、discountTotal 与主账单实付金额，服务端会精确分摊）；严禁编造看不清的规格，看不清则 specText 填 null 并标 needsReview:true。`;
}

/**
 * 方案 A 一阶段快速探针指令（仅在客户端声明 receipt_line_items_async 且未声明内联 receipt_line_items 时追加）。
 * 让主账单响应回归 ~200-350 tokens，首屏 2-3s 出卡；完整明细交由独立瘦身端点异步补齐。
 */
export function visionLineItemsProbeInstruction(enabled) {
  if (!enabled) return "";
  return `\n\n【快速模式（两阶段提速）】\n- 本次不需要逐件列出商品明细："items" 固定填 []，不要输出 "receiptDetail" 字段。\n- 只需判断图里是否包含 2 件及以上商品的购物小票、超市/会员店订单、外卖多菜或电商结算单：有则在顶层 JSON 额外输出 "hasLineItems": true，否则输出 "hasLineItems": false。`;
}

/** 方案 A 二阶段商品明细上下文附加段（实付金额/门店/多图合单提示）。 */
export function visionLineItemsContextSuffix({ paidTotal = null, merchant = null, imageCount = 1 } = {}) {
  const parts = [];
  if (typeof merchant === "string" && merchant.trim()) {
    parts.push(`门店参考：${merchant.trim().slice(0, 80)}`);
  }
  const num = Number(paidTotal);
  if (Number.isFinite(num) && num > 0) {
    parts.push(`主账单实付参考：¥${num.toFixed(2)}`);
  }
  if (Number.isInteger(imageCount) && imageCount >= 2) {
    parts.push(`共 ${imageCount} 张图属于同一笔订单的长图分段或连续小票，请按顺序去重合并，严禁重复录入商品`);
  }
  return parts.length > 0 ? `\n\n【核对上下文】\n- ${parts.join("\n- ")}` : "";
}

/** 多图合单提示（仅当本次上传 ≥2 张连续小票或长图切片时追加；单图返回空字符串）。 */
export function visionMultiImageInstruction(imageCount) {
  if (!Number.isInteger(imageCount) || imageCount < 2) return "";
  return `\n\n【多图合单】以下共 ${imageCount} 张图片属于同一笔采购的长图分段或连续小票，请按顺序去重合并为同一笔消费并汇总全部商品明细，禁止重复记账。`;
}
