// 日期—金额错绑核对（2026-12-27 HoloAI 财务可信度专项）
// 真实事故：AI 把 106.57 元的猫砂写到了 12月5日（实际 12月25日），又把 1659 元治疗挪到别的日期——
// 每个数字单独看都在事实清单里，纯数字白名单拦不住。本测试锁定：
// 1. 带单位的金额与「一个具体日期」必须属于账本里那一天的某一笔；
// 2. 合法说法（跨行合计、比例、日均、多个日期、不带单位的数字）不被误伤；
// 3. flagSentenceNumbers 传入 bindings 后合并进同一轮修复/删句流程；
// 4. computeFactSheet 给财务快照产出逐日金额绑定。

import test from "node:test";
import assert from "node:assert/strict";
import {
  extractMoneyMentions,
  extractDayMentions,
  flagDateAmountMisbindings,
  flagSentenceNumbers,
} from "../src/agent/deepReport/numberCheck.js";
import { computeFactSheet } from "../src/agent/deepReport/factComputator.js";

// 合成账本（结构与事故同构，内容脱敏）：12月12日治疗 1659（退 1343，实付 316）；
// 12月25日猫砂 106.57；12月26日眼药水 45、处方粮 212
const bindings = [
  { month: 12, day: 12, values: [316, 1659, 1343] },
  { month: 12, day: 25, values: [106.57] },
  { month: 12, day: 26, values: [45, 212] },
];

test("带单位的金额提取：¥、元、万、块，千分位与小数", () => {
  const mentions = extractMoneyMentions("¥1,659 退了 ¥1343，猫砂 106.57 元，工资 1.2万元，咖啡 30块");
  assert.deepEqual(mentions.map((m) => m.value), [1659, 1343, 106.57, 12000, 30]);
  assert.deepEqual(extractMoneyMentions("共 15 笔，增长 22.2%"), [], "不带单位的数字与百分比不是金额");
});

test("具体到日的日期提取：12月5日与 12-05 都算，只到月的不算", () => {
  const days = extractDayMentions("12月5日买了猫砂，2026-12-25 又买了一次，12月整体看还行");
  assert.deepEqual(days.map((d) => [d.month, d.day]), [[12, 5], [12, 25]]);
  assert.deepEqual(extractDayMentions("12月的消费"), []);
  assert.deepEqual(extractDayMentions("2026-12"), [], "年-月不是具体到日");
});

test("真实金额配错日期：被标记", () => {
  const flagged = flagDateAmountMisbindings("12月5日买了猫砂，花了 ¥106.57。", bindings);
  assert.equal(flagged.length, 1);
  assert.match(flagged[0].numbers[0], /106\.57/);
  assert.match(flagged[0].numbers[0], /日期与金额对不上/);
});

test("真实日期配别的行的金额：被标记", () => {
  assert.equal(flagDateAmountMisbindings("12月12日花了 ¥45。", bindings).length, 1);
  assert.equal(flagDateAmountMisbindings("12-26 小石头治疗原价 1659元，退款 1343元。", bindings).length, 1,
    "治疗在 12-12，不在 12-26");
});

test("日期与金额都对得上：不标记（原价 / 实付 / 退款三种说法都合法）", () => {
  assert.deepEqual(flagDateAmountMisbindings("12月12日 小石头治疗原价 1659元，退了 1343元，实际 316元。", bindings), []);
  assert.deepEqual(flagDateAmountMisbindings("12月25日买了猫砂，花了 ¥106.57。", bindings), []);
  assert.deepEqual(flagDateAmountMisbindings("12月26日 处方粮 212 元，眼药水 45 元。", bindings), []);
});

test("合法说法不被误伤：多个日期、跨行合计、比例、日均、不带单位", () => {
  assert.deepEqual(flagDateAmountMisbindings("12月25日和12月26日一共花了 ¥363.57。", bindings), [], "两个日期：不核");
  assert.deepEqual(flagDateAmountMisbindings("12月26日支出占全月的 26%。", bindings), [], "百分比不是金额");
  assert.deepEqual(flagDateAmountMisbindings("12月26日 一共买了 2 件东西。", bindings), [], "不带单位的计数");
  assert.deepEqual(flagDateAmountMisbindings("本期日均支出 37.68 元。", bindings), [], "没有具体日期");
  assert.deepEqual(flagDateAmountMisbindings("12月26日 的处方粮比上次贵了。", bindings), [], "没有金额");
  assert.deepEqual(flagDateAmountMisbindings("12月32日 花了 ¥45。", bindings), [], "无效日期不算日期");
});

test("没有 bindings 时保持原行为", () => {
  assert.deepEqual(flagDateAmountMisbindings("12月5日买了猫砂，花了 ¥106.57。", []), []);
  assert.deepEqual(flagDateAmountMisbindings("12月5日买了猫砂，花了 ¥106.57。", undefined), []);
});

test("flagSentenceNumbers 合并错绑结果：数字在白名单里、日期对不上同样进修复清单", () => {
  const allowed = [316, 1659, 1343, 106.57, 45, 212];
  const text = "12月5日买了猫砂，花了 ¥106.57。这个月宠物实付 ¥979.57。";
  const flagged = flagSentenceNumbers(text, [...allowed, 979.57], bindings);
  assert.equal(flagged.length, 1);
  assert.equal(flagged[0].sentence, "12月5日买了猫砂，花了 ¥106.57。");
  assert.match(flagged[0].numbers.join(" "), /106\.57/);
  // 不传 bindings：白名单放行（旧行为），证明错绑检查是新增的一层
  assert.deepEqual(flagSentenceNumbers(text, [...allowed, 979.57]), []);
});

test("computeFactSheet 为财务快照产出逐日金额绑定（原价 / 实付 / 退款）", () => {
  const snapshot = {
    generatedAt: "2026-12-26T18:00:00+08:00",
    question: "这个月宠物花了多少",
    datasets: {
      "finance.transactions": {
        rows: [
          { type: "expense", amount: 316, grossAmount: 1659, refunded: 1343, occurredAt: "2026-12-12T12:00:00+08:00", category: "宠物" },
          { type: "expense", amount: 106.57, occurredAt: "2026-12-25T12:00:00+08:00", category: "宠物" },
          { type: "income", amount: 8000, occurredAt: "2026-12-03T12:00:00+08:00", category: "工资" },
        ],
      },
    },
  };
  const sheet = computeFactSheet(snapshot);
  assert.ok(Array.isArray(sheet.financeRowBindings));
  assert.equal(sheet.financeRowBindings.length, 2, "收入不进金额绑定");
  assert.deepEqual(sheet.financeRowBindings[0], { month: 12, day: 12, net: 316, gross: 1659, refunded: 1343, values: [316, 1659, 1343] });
  assert.deepEqual(sheet.financeRowBindings[1], { month: 12, day: 25, net: 106.57, gross: 106.57, refunded: 0, values: [106.57] });
  // 端到端：事实清单自带的日期金额叙述不会被自己拦下
  const dayLine = "12月12日 治疗：支出 1659.00 元，退款 1343.00 元，实际支出 316.00 元。";
  assert.deepEqual(flagDateAmountMisbindings(dayLine, sheet.financeRowBindings), []);
});
