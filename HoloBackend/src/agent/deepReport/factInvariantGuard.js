// 确定性事实不变量引擎（12A P0-2 核心架构）：
// 直接从权威 snapshot 原始记录派生业务不变量，收回模型自由改写事实的权限。
// 核心原则（拒绝无限列举近义词黑名单）：
// 1. 净额默认 + 白名单豁免原则：只要存在退款（gross != net），任何未显式标明「原价/退款前」或「退款/退回」
//    的金额表述一律按净额（实付）核验——无论模型写成「自掏腰包」「扣除退款后一共支付了」「净支出金额为」还是新造词。
// 2. 多实体并行归属不变量：支持单实体绑定与「A 和 B 分别 X 和 Y」顺序 1:1 绑定，防止交换各实体金额。
// 3. 退款存在性不变量：权威记录总退款为 0 时，非否定语境下声称「全额退回/已退款/收到退款」必拦。
// 4. 同对象时序倍数/比较方向不变量：同一对象多笔交易按时间排序，确定性计算相邻大小关系（如 520 → 260 为下降 0.5x），
//    拦截「第二次是第一次的两倍/更多/更高」等方向反转。

import { splitSentences, splitClausesSafe, extractMoneyMentions } from "./numberCheck.js";

const moneyEq = (a, b) => Math.abs(Math.abs(Number(a)) - Math.abs(Number(b))) < 0.005;

const EXPLICIT_GROSS_BEFORE = /(?:原价|退款前|退前|未退款前|原始金额|原始支出|originally|gross|before\s*refund)(?:[^，,。；;]{0,6}?)(?:花了?|支出|消费|共|合计|为|是)?\s*$/i;
const EXPLICIT_REFUND_BEFORE = /(?:退款(?!前|后)|退回|退了|已退|退还|退单|返还|退款拿回|refund(?:ed)?)(?:\s*(?:金额|为|是|共|合计|约))?\s*$/i;
const EXPLICIT_NET_OVERRIDE = /(?:扣除|扣完|减掉|减去)退款后[^，,。；;]{0,12}$/;
const NEGATION_RE = /(?:没有|没(?:有)?收到|并未|并非|不是|未(?:发生|收到)?|无退款|0\s*退款|不(?:存在|包含))/;

/** 从权威 snapshot 原始财务记录派生不可违背的业务不变量 */
export function buildFinanceInvariants(snapshot) {
  const rows = snapshot?.datasets?.["finance.transactions"]?.rows ?? [];
  const expenses = rows.filter((r) => r && r.type === "expense");

  const netValues = [];
  const grossValues = [];
  const refundValues = [];
  const entityMap = new Map(); // entityName -> { netValues: Set, grossValues: Set, refundValues: Set, rows: [] }
  const dayMap = new Map(); // "m-d" -> [{ net, gross, refunded, entities }]

  let totalRefunded = 0;

  for (const r of expenses) {
    const net = Number(r.amount ?? 0);
    const gross = Number(r.grossAmount ?? r.amount ?? 0);
    const refunded = Number(r.refunded ?? Math.max(0, gross - net));
    if (!Number.isFinite(net)) continue;

    netValues.push(net);
    grossValues.push(gross);
    if (refunded > 0.004) {
      refundValues.push(refunded);
      totalRefunded += refunded;
    }

    const entities = [r.category, r.note].map((s) => String(s ?? "").trim()).filter((s) => s.length >= 2);
    const dateStr = String(r.occurredAt ?? r.date ?? "");
    const dm = dateStr.match(/^\d{4}-(\d{2})-(\d{2})/);
    const dayKey = dm ? `${Number(dm[1])}-${Number(dm[2])}` : null;
    if (dayKey) {
      if (!dayMap.has(dayKey)) dayMap.set(dayKey, []);
      dayMap.get(dayKey).push({ net, gross, refunded, entities });
    }

    for (const ent of entities) {
      if (!entityMap.has(ent)) entityMap.set(ent, { netValues: [], grossValues: [], refundValues: [], timeline: [] });
      const bucket = entityMap.get(ent);
      bucket.netValues.push(net);
      bucket.grossValues.push(gross);
      if (refunded > 0.004) bucket.refundValues.push(refunded);
      bucket.timeline.push({ dateStr, net, gross, refunded });
    }
  }

  // 对每个实体按时间排序，确定性计算首尾/相邻交易大小方向（用于「第二次是第一次的两倍/一半」校验）
  const sequenceDirections = [];
  for (const [entity, bucket] of entityMap.entries()) {
    if (bucket.timeline.length >= 2) {
      const sorted = [...bucket.timeline].sort((a, b) => a.dateStr.localeCompare(b.dateStr));
      const first = sorted[0];
      const second = sorted[1];
      if (first.net > 0 && second.net > 0 && !moneyEq(first.net, second.net)) {
        sequenceDirections.push({
          entity,
          firstNet: first.net,
          secondNet: second.net,
          direction: second.net < first.net ? "down" : "up",
        });
      }
    }
  }

  const totalNet = Math.round(netValues.reduce((a, b) => a + b, 0) * 100) / 100;
  const totalGross = Math.round(grossValues.reduce((a, b) => a + b, 0) * 100) / 100;
  const totalRefundRound = Math.round(totalRefunded * 100) / 100;
  if (expenses.length > 0) {
    netValues.push(totalNet);
    grossValues.push(totalGross);
    if (totalRefundRound > 0.004) refundValues.push(totalRefundRound);
  }

  return {
    hasExpenses: expenses.length > 0,
    hasAnyRefund: totalRefunded > 0.004,
    netValues,
    grossValues,
    refundValues,
    entityMap,
    dayMap,
    sequenceDirections,
  };
}

/**
 * 逐句执行确定性事实不变量校验：
 * 返回违背不变量的句子列表 [{ sentence, numbers: [reason...] }]
 */
export function flagInvariantViolations(reportText, invariants) {
  if (!invariants || !invariants.hasExpenses) return [];
  const flagged = [];
  const entityNames = [...invariants.entityMap.keys()].sort((a, b) => b.length - a.length);

  for (const sentence of splitSentences(reportText)) {
    const reasons = [];
    const clauses = splitClausesSafe(sentence);

    for (const clause of clauses) {
      // 不变量 1：无退款却肯定声称发生了退款/全额退回
      if (!invariants.hasAnyRefund) {
        const claimsRefund = /(?:已全额退回|全额退回|全额退款|已经退款|收到(?:了)?退款|退回了|已退回)/.test(clause);
        if (claimsRefund && !NEGATION_RE.test(clause)) {
          reasons.push("无退款记录却声称已退款/全额退回");
        }
      }

      // 不变量 2：同对象相邻交易时序倍数/比较方向反转（「第二次是第一次的两倍」而实际 520 → 260）
      for (const seq of invariants.sequenceDirections) {
        if (/第二次|后一次|第二笔/.test(clause)) {
          const saysUp = /(?:两倍|三倍|翻倍|多一倍|高于|多于|比.*多|比.*高)/.test(clause);
          const saysDown = /(?:一半|少一半|低于|少于|比.*少|比.*低)/.test(clause);
          if (seq.direction === "down" && saysUp && !saysDown) {
            reasons.push(`时序比较方向反转（${seq.entity} 第二次 ${seq.secondNet} < 第一次 ${seq.firstNet}）`);
          } else if (seq.direction === "up" && saysDown && !saysUp) {
            reasons.push(`时序比较方向反转（${seq.entity} 第二次 ${seq.secondNet} > 第一次 ${seq.firstNet}）`);
          }
        }
      }

      const money = extractMoneyMentions(clause);
      if (money.length === 0) continue;

      // 不变量 3：净额默认 + 原价/退款白名单豁免原则
      // 只要该金额仅属于原价或退款（不属于任何实付净额），除非紧邻前文显式标明「原价/退款前」或「退款/退回」，
      // 否则任何支出表述（包括「自掏腰包」「扣除退款后一共支付了」「净支出金额为」「最后实际付了」等）一律拦截！
      if (invariants.hasAnyRefund) {
        for (const m of money) {
          const before = clause.slice(Math.max(0, m.index - 24), m.index);
          const after = clause.slice(m.index + m.length, Math.min(clause.length, m.index + m.length + 8));

          const isExplicitGross = EXPLICIT_GROSS_BEFORE.test(before) && !EXPLICIT_NET_OVERRIDE.test(before);
          const isExplicitRefund = (EXPLICIT_REFUND_BEFORE.test(before) && !EXPLICIT_NET_OVERRIDE.test(before)) || /^\s*(?:退回|退款|已退)/.test(after);
          const isNet = invariants.netValues.some((v) => moneyEq(v, m.value));
          const isGross = invariants.grossValues.some((v) => moneyEq(v, m.value));
          const isRefund = invariants.refundValues.some((v) => moneyEq(v, m.value));

          if (isExplicitRefund) {
            if (!isRefund && (isNet || isGross)) {
              reasons.push(`${m.raw}（不是退款金额）`);
            }
          } else if (isExplicitGross) {
            if (!isGross && (isNet || isRefund)) {
              reasons.push(`${m.raw}（不是原价金额）`);
            }
          } else {
            // 白名单外默认按净额（实付）核验：禁止拿纯原价或纯退款充当实付/支出
            if (!isNet && (isGross || isRefund)) {
              reasons.push(`${m.raw}（未标明原价/退款，违背净额不变量）`);
            }
          }
        }
      }

      // 不变量 4：单实体与多实体并行「分别」归属核验（防止住宿 430.50 与车票 912.80 互换）
      const presentEntities = [];
      for (const name of entityNames) {
        const idx = clause.indexOf(name);
        if (idx >= 0) {
          // 避免被更长已命中实体包含
          if (!presentEntities.some((p) => idx >= p.idx && idx < p.idx + p.name.length)) {
            presentEntities.push({ name, idx, bucket: invariants.entityMap.get(name) });
          }
        }
      }
      presentEntities.sort((a, b) => a.idx - b.idx);

      if (presentEntities.length === 1) {
        const { name, bucket } = presentEntities[0];
        for (const m of money) {
          const before = clause.slice(Math.max(0, m.index - 24), m.index);
          const isExplicitGross = EXPLICIT_GROSS_BEFORE.test(before) && !EXPLICIT_NET_OVERRIDE.test(before);
          const isExplicitRefund = EXPLICIT_REFUND_BEFORE.test(before) && !EXPLICIT_NET_OVERRIDE.test(before);
          const allowedForEntity = isExplicitRefund
            ? bucket.refundValues
            : isExplicitGross
              ? bucket.grossValues
              : bucket.netValues;
          if (allowedForEntity.length > 0 && !allowedForEntity.some((v) => moneyEq(v, m.value))) {
            // 如果该金额恰好是另一个实体的金额（如把车票 912.80 写成住宿实付），立即拦截！
            const belongsToOther = invariants.netValues.some((v) => moneyEq(v, m.value)) || invariants.grossValues.some((v) => moneyEq(v, m.value));
            if (belongsToOther) {
              reasons.push(`${m.raw}（与「${name}」真实净额不符）`);
            }
          }
        }
      } else if (presentEntities.length >= 2 && /分别/.test(clause) && money.length >= presentEntities.length) {
        for (let i = 0; i < presentEntities.length; i++) {
          const { name, bucket } = presentEntities[i];
          const m = money[i];
          if (!bucket.netValues.some((v) => moneyEq(v, m.value))) {
            reasons.push(`${m.raw}（「分别」对应「${name}」净额不符）`);
          }
        }
      }
    }

    if (reasons.length > 0) {
      flagged.push({ sentence, numbers: reasons, invariantViolation: true });
    }
  }
  return flagged;
}
