// 确定性事实不变量引擎（V3 架构根治：P0-1 / P0-2 / P0-10 / P2-2→P0）：
// 直接从权威 snapshot 原始记录派生业务不变量，收回模型自由改写事实的权限。
// 核心原则：
// 1. 统一双端字段语义：读取 r.text ?? r.note（并索引 category / merchant / title 及核心子词），消除 r.note vs r.text 盲区。
// 2. 实体 + 日期隔离核验：当句子点名具体实体或日期时，只用该实体/该日期的 netValues 核验，彻底根治 2 年期账本跨期同值碰撞（FIN-008）。
// 3. 空账本/零支出不再短路：hasExpenses === false 时严禁放行非零支出金额与虚构退款声明（FIN-010）。
// 4. 多实体归属不依赖字面「分别」：支持交错（「住宿实付 912.80 而车票实付 430.50」）与并行（「各自/依次/分别」）配对（FIN-009）。

import { splitSentences, splitClausesSafe, extractMoneyMentions } from "./numberCheck.js";

const moneyEq = (a, b) => Math.abs(Math.abs(Number(a)) - Math.abs(Number(b))) < 0.005;

const EXPLICIT_GROSS_BEFORE = /(?:原价|退款前|退前|未退款前|原始金额|原始支出|originally|gross|before\s*refund)(?:[^，,。；;]{0,6}?)(?:花了?|支出|消费|共|合计|为|是)?\s*$/i;
const EXPLICIT_REFUND_BEFORE = /(?:退款(?!前|后)|退回|退了|已退|退还|退单|返还|退款拿回|refund(?:ed)?)(?:\s*(?:金额|为|是|共|合计|约))?\s*$/i;
const EXPLICIT_NET_OVERRIDE = /(?:扣除|扣完|减掉|减去)退款后[^，,。；;]{0,12}$/;
const NEGATION_RE = /(?:没有|没(?:有)?收到|并未|并非|不是|未(?:发生|收到)?|无退款|0\s*退款|不(?:存在|包含))/;
const DAY_EXTRACT_RE = /(?<![0-9.])(\d{1,2})\s*月\s*(\d{1,2})\s*[日号](?![0-9])|(?<![0-9])(\d{1,2})-(\d{1,2})(?![0-9])/g;

/** 从单条交易提取全量可识别实体名（兼容 r.text 与 r.note，并提取常见子词实体便于匹配简称） */
function extractEntityTokensFromRow(r) {
  const rawList = [r.category, r.text, r.note, r.merchant, r.title]
    .map((s) => String(s ?? "").trim())
    .filter((s) => s.length >= 2);
  const out = new Set(rawList);
  // 为长备注补充高频自然简称（例如「希尔顿酒店住宿」→「希尔顿」「酒店」「住宿」；「往返高铁车票」→「高铁」「车票」；「小石头医院治疗」→「小石头」「治疗」）
  const SUB_ENTITY_RE = /(?:小石头|希尔顿|酒店|住宿|高铁|车票|机票|火车票|治疗|医院|咖啡|星巴克|瑞幸|房租|滑雪|猫砂|猫粮|修车|体检|牙科|矫正)/g;
  for (const s of rawList) {
    for (const m of s.matchAll(SUB_ENTITY_RE)) {
      out.add(m[0]);
    }
  }
  return [...out];
}

/** 从权威 snapshot 原始财务记录派生不可违背的业务不变量 */
export function buildFinanceInvariants(snapshot) {
  const rows = snapshot?.datasets?.["finance.transactions"]?.rows ?? [];
  const expenses = rows.filter((r) => r && r.type === "expense");

  const netValues = [];
  const grossValues = [];
  const refundValues = [];
  const entityMap = new Map(); // entityName -> { netValues, grossValues, refundValues, timeline }
  const dayMap = new Map(); // "m-d" -> [{ net, gross, refunded, entities }]

  let totalRefunded = 0;

  for (const r of expenses) {
    const net = Number(r.amount ?? 0);
    const gross = Number(r.grossAmount ?? r.amount ?? 0);
    const refunded = Number(r.refunded ?? Math.max(0, gross - net));
    if (!Number.isFinite(net) || !Number.isFinite(gross) || !Number.isFinite(refunded)) continue;

    netValues.push(net);
    grossValues.push(gross);
    if (refunded > 0.004) {
      refundValues.push(refunded);
      totalRefunded += refunded;
    }

    const entities = extractEntityTokensFromRow(r);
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

  // 对每个实体按时间排序，确定性计算首尾/相邻交易大小方向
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

function findMentionedDays(text) {
  const days = [];
  for (const m of String(text).matchAll(DAY_EXTRACT_RE)) {
    const mo = Number(m[1] ?? m[3]);
    const d = Number(m[2] ?? m[4]);
    if (mo >= 1 && mo <= 12 && d >= 1 && d <= 31) days.push(`${mo}-${d}`);
  }
  return [...new Set(days)];
}

/**
 * 逐句执行确定性事实不变量校验：
 * 返回违背不变量的句子列表 [{ sentence, numbers: [reason...] }]
 */
export function flagInvariantViolations(reportText, invariants) {
  if (!invariants) return [];
  const flagged = [];
  const entityNames = [...invariants.entityMap.keys()].sort((a, b) => b.length - a.length);

  for (const sentence of splitSentences(reportText)) {
    const reasons = [];
    const clauses = splitClausesSafe(sentence);
    const sentenceDays = findMentionedDays(sentence);

    for (const clause of clauses) {
      // 不变量 0：空账本/零支出期严禁放行非零支出或虚构退款（P2-2→P0 FIN-010 根治）
      if (!invariants.hasExpenses) {
        const claimsRefund = /(?:已全额退回|全额退回|全额退款|已经退款|收到(?:了)?退款|退回了|已退回)/.test(clause);
        if (claimsRefund && !NEGATION_RE.test(clause)) {
          reasons.push("空账本/无支出期声称发生了退款");
        }
        for (const m of extractMoneyMentions(clause)) {
          if (Math.abs(m.value) > 0.004 && !NEGATION_RE.test(clause)) {
            reasons.push(`${m.raw}（空账本/无支出期虚构金额）`);
          }
        }
        continue;
      }

      // 不变量 1：无退款却肯定声称发生了退款/全额退回
      if (!invariants.hasAnyRefund) {
        const claimsRefund = /(?:已全额退回|全额退回|全额退款|已经退款|收到(?:了)?退款|退回了|已退回)/.test(clause);
        if (claimsRefund && !NEGATION_RE.test(clause)) {
          reasons.push("无退款记录却声称已退款/全额退回");
        }
      }

      // 不变量 2：同对象相邻交易时序倍数/比较方向反转
      for (const seq of invariants.sequenceDirections) {
        if (/第二次|后一次|第二笔/.test(clause)) {
          const saysUp = /(?:两倍|三倍|翻倍|多一倍|高于|多于|比.*多|比.*高)/.test(clause);
          const saysDown = /(?:一半|少一半|低于|少于|比[^，,。]{0,12}(?<!不)少|比[^，,。]{0,12}(?<!不)低)/.test(clause);
          if (seq.direction === "down" && saysUp && !saysDown) {
            reasons.push(`时序比较方向反转（${seq.entity} 第二次 ${seq.secondNet} < 第一次 ${seq.firstNet}）`);
          } else if (seq.direction === "up" && saysDown && !saysUp) {
            reasons.push(`时序比较方向反转（${seq.entity} 第二次 ${seq.secondNet} > 第一次 ${seq.firstNet}）`);
          }
        }
      }

      const money = extractMoneyMentions(clause);
      if (money.length === 0) continue;

      // 提取当前子句命中的实体（按长度优先避免短词被长词覆盖）
      const presentEntities = [];
      for (const name of entityNames) {
        const idx = clause.indexOf(name);
        if (idx >= 0) {
          if (!presentEntities.some((p) => idx >= p.idx && idx < p.idx + p.name.length)) {
            presentEntities.push({ name, idx, bucket: invariants.entityMap.get(name) });
          }
        }
      }
      presentEntities.sort((a, b) => a.idx - b.idx);

      // 计算当前子句的局部作用域（优先按精确日期 + 实体隔离，避免 2 年期跨期全局数字碰撞！）
      const clauseDays = findMentionedDays(clause);
      const activeDays = clauseDays.length ? clauseDays : sentenceDays;
      const scopedDayRows = activeDays.length === 1 ? (invariants.dayMap.get(activeDays[0]) ?? null) : null;

      // 不变量 3：净额默认 + 原价/退款白名单豁免原则（实体与日期局部作用域优先！）
      if (invariants.hasAnyRefund) {
        for (const m of money) {
          const before = clause.slice(Math.max(0, m.index - 24), m.index);
          const after = clause.slice(m.index + m.length, Math.min(clause.length, m.index + m.length + 8));

          const isExplicitGross = EXPLICIT_GROSS_BEFORE.test(before) && !EXPLICIT_NET_OVERRIDE.test(before);
          const isExplicitRefund = (EXPLICIT_REFUND_BEFORE.test(before) && !EXPLICIT_NET_OVERRIDE.test(before)) || /^\s*(?:退回|退款|已退)/.test(after);

          // 决定用于校验该金额的 net/gross/refund 作用域：若存在精确日期或唯一实体，优先用局部集合防跨期碰撞
          let scopeNet = invariants.netValues;
          let scopeGross = invariants.grossValues;
          let scopeRefund = invariants.refundValues;
          if (scopedDayRows && scopedDayRows.length > 0) {
            scopeNet = scopedDayRows.map((r) => r.net);
            scopeGross = scopedDayRows.map((r) => r.gross);
            scopeRefund = scopedDayRows.filter((r) => r.refunded > 0.004).map((r) => r.refunded);
          } else if (presentEntities.length === 1) {
            const b = presentEntities[0].bucket;
            scopeNet = b.netValues;
            scopeGross = b.grossValues;
            scopeRefund = b.refundValues;
          }

          const isNet = scopeNet.some((v) => moneyEq(v, m.value));
          const isGross = scopeGross.some((v) => moneyEq(v, m.value));
          const isRefund = scopeRefund.some((v) => moneyEq(v, m.value));

          if (isExplicitRefund) {
            if (!isRefund && (isNet || isGross)) {
              reasons.push(`${m.raw}（不是退款金额）`);
            }
          } else if (isExplicitGross) {
            if (!isGross && (isNet || isRefund)) {
              reasons.push(`${m.raw}（不是原价金额）`);
            }
          } else {
            if (!isNet && (isGross || isRefund)) {
              reasons.push(`${m.raw}（未标明原价/退款，违背净额不变量）`);
            }
          }
        }
      }

      // 不变量 4：单实体与多实体归属核验（取消字面「分别」限制，支持交错与并行配对！）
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
            const belongsToOther = invariants.netValues.some((v) => moneyEq(v, m.value)) || invariants.grossValues.some((v) => moneyEq(v, m.value));
            if (belongsToOther) {
              reasons.push(`${m.raw}（与「${name}」真实净额不符）`);
            }
          }
        }
      } else if (presentEntities.length >= 2 && money.length >= presentEntities.length) {
        // 情形 A：交错出现（如「住宿实付 912.80 元而车票实付 430.50 元」）
        const isInterleaved = money.some((m) => m.index > presentEntities[0].idx && m.index < presentEntities[1].idx);
        if (isInterleaved) {
          for (let i = 0; i < presentEntities.length; i++) {
            const { name, idx, bucket } = presentEntities[i];
            const nextIdx = i + 1 < presentEntities.length ? presentEntities[i + 1].idx : clause.length;
            const segMoney = money.filter((m) => m.index > idx && m.index < nextIdx);
            for (const m of segMoney) {
              const before = clause.slice(Math.max(0, m.index - 24), m.index);
              const isExplicitGross = EXPLICIT_GROSS_BEFORE.test(before) && !EXPLICIT_NET_OVERRIDE.test(before);
              const isExplicitRefund = EXPLICIT_REFUND_BEFORE.test(before) && !EXPLICIT_NET_OVERRIDE.test(before);
              const allowedForEntity = isExplicitRefund ? bucket.refundValues : isExplicitGross ? bucket.grossValues : bucket.netValues;
              if (allowedForEntity.length > 0 && !allowedForEntity.some((v) => moneyEq(v, m.value))) {
                reasons.push(`${m.raw}（与「${name}」真实净额不符）`);
              }
            }
          }
        } else if (/(?:分别|各自|依次|先后|对应)/.test(clause) || money.length === presentEntities.length) {
          // 情形 B：并行枚举（如「住宿和车票各自/分别/依次实付 912.80 元和 430.50 元」）
          for (let i = 0; i < presentEntities.length; i++) {
            const { name, bucket } = presentEntities[i];
            const m = money[i];
            if (!bucket.netValues.some((v) => moneyEq(v, m.value))) {
              reasons.push(`${m.raw}（对应「${name}」净额不符）`);
            }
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
