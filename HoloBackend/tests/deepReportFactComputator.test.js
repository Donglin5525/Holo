import { test } from "node:test";
import assert from "node:assert/strict";
import { computeFactSheet, resolveAnalysisWindow } from "../src/agent/deepReport/factComputator.js";

// 构造一份确定性快照：横跨两个 30 天窗口 + 4 个自然月（覆盖个人历史/固定大额）
const DAY = 86400_000;
const genMs = Date.parse("2026-11-07T12:00:00+08:00");
const curStart = Date.parse("2026-10-08T00:00:00+08:00");
const curEnd = genMs;
const prevStart = Date.parse("2026-09-08T00:00:00+08:00");
const iso = (ms) => new Date(ms + 8 * 3600_000).toISOString().replace("Z", "+08:00");

function buildSnapshot() {
  const fin = [];
  // 本期：房租 + 两笔同备注山姆 + 一笔挂项目
  fin.push({ occurredAt: iso(Date.parse("2026-11-01T00:00:00+08:00")), amount: 5000, type: "expense", category: "房租", text: "", account: "现金" });
  fin.push({ occurredAt: iso(Date.parse("2026-10-20T10:00:00+08:00")), amount: 800, type: "expense", category: "超市", text: "山姆", account: "现金" });
  fin.push({ occurredAt: iso(Date.parse("2026-10-25T10:00:00+08:00")), amount: 750.2, type: "expense", category: "超市", text: "山姆", account: "现金" });
  fin.push({ occurredAt: iso(Date.parse("2026-10-12T10:00:00+08:00")), amount: 240, type: "expense", category: "烟酒", text: "深圳市兴悦超市", account: "现金" });
  // 上期：项目支出 + 聂的两笔不同备注 + 服饰收入（疑似退款）
  fin.push({ occurredAt: iso(Date.parse("2026-09-20T10:00:00+08:00")), amount: 5711, type: "expense", category: "旅游", text: "东京酒店", project: "东京旅行", account: "现金" });
  fin.push({ occurredAt: iso(Date.parse("2026-09-29T10:00:00+08:00")), amount: 652, type: "expense", category: "送礼", text: "聂 鞋", project: "东京旅行", account: "现金" });
  fin.push({ occurredAt: iso(Date.parse("2026-09-29T11:00:00+08:00")), amount: 1299, type: "expense", category: "送礼", text: "聂 衣服", project: "东京旅行", account: "现金" });
  fin.push({ occurredAt: iso(Date.parse("2026-09-25T10:00:00+08:00")), amount: 252, type: "income", category: "服饰", text: "淘宝退款", account: "现金" });
  fin.push({ occurredAt: iso(Date.parse("2026-09-24T10:00:00+08:00")), amount: 300, type: "expense", category: "服饰", text: "衬衫", account: "现金" });
  fin.push({ occurredAt: iso(Date.parse("2026-10-29T10:00:00+08:00")), amount: 22772, type: "income", category: "工资", text: "", account: "现金" });
  // 固定大额：数码连续 4 个月同金额（分期形态）
  for (const m of ["2026-07-17", "2026-08-17", "2026-09-17", "2026-10-17"]) {
    fin.push({ occurredAt: iso(Date.parse(`${m}T10:00:00+08:00`)), amount: 1333.25, type: "expense", category: "数码", text: "macbook", account: "现金" });
  }
  // 窗口外一行（不该被算进任何窗口）
  fin.push({ occurredAt: iso(Date.parse("2026-04-01T10:00:00+08:00")), amount: 99999, type: "expense", category: "不该出现", text: "", account: "现金" });

  const habit = [];
  // 戒烟（计数型负向）：本期 20 天有量，与烟酒消费可并列
  for (let i = 0; i < 30; i += 1) {
    const t = curStart + i * DAY;
    habit.push({ occurredAt: iso(t), habit: "戒烟", type: "count", polarity: "negative", goal: 10, unit: "支", value: i % 3 === 0 ? 6 : 2 });
  }
  // 健身（打卡型）：连续 3 天、断 8 天、再连续 3 天；最近一次距 gen 5 天
  const fitDays = [-20, -19, -18, -10, -9, -8, -5];
  for (let i = 0; i < 30; i += 1) {
    const t = curStart + i * DAY;
    const done = fitDays.includes(i - 30);
    habit.push({ occurredAt: iso(t), habit: "健身", type: "check", polarity: "positive", goal: 3, value: done ? 1 : 0 });
  }
  return {
    generatedAt: iso(genMs),
    historyDays: 180,
    answerTask: { primaryTimeRange: { start: Math.floor(curStart / 1000), end: Math.floor(curEnd / 1000), label: "问句指定：最近30天" } },
    datasets: {
      "finance.transactions": { rows: fin },
      "habit.daily": { rows: habit },
      "task.daily": { rows: Array.from({ length: 30 }, (_, i) => ({ occurredAt: iso(curStart + i * DAY), value: i % 2 })) },
      "thought.daily": { rows: Array.from({ length: 30 }, (_, i) => ({ occurredAt: iso(curStart + i * DAY), value: i % 3 === 0 ? 1 : 0 })) },
    },
  };
}

test("窗口：冻结窗优先，上期=紧邻前移同长度", () => {
  const w = resolveAnalysisWindow(buildSnapshot());
  assert.equal(w.startMs, curStart);
  assert.equal(w.label, "问句指定：最近30天");
  assert.equal(w.hasPrev, true);
  assert.equal(w.prevStartMs < w.startMs, true);
});

test("一次性项目拆分：总变化归因到项目 vs 日常", () => {
  const sheet = computeFactSheet(buildSnapshot());
  const text = sheet.text;
  assert.match(text, /项目「东京旅行」：本期 0\.00 元（0 笔）；上期 7662\.00 元（3 笔）/);
  assert.match(text, /剔除项目后的日常支出/);
  assert.match(text, /两者方向相反，不能合并归因/, "项目降、日常升时不给百分比");
  // 窗口外的 99999 不进任何窗口
  assert.equal(text.includes("99999"), false);
});

test("收入构成：疑似退款标注 + 工资拆分", () => {
  const sheet = computeFactSheet(buildSnapshot());
  assert.match(sheet.text, /收入·服饰：本期 0\.00 元（0 笔）；上期 252\.00 元/);
  assert.match(sheet.text, /该分类同时也是支出分类，这类收入可能是退款或报销/);
  assert.match(sheet.text, /收入·工资：本期 22772\.00 元/);
});

test("备注归人：跨备注同词「聂」归并出合计", () => {
  const sheet = computeFactSheet(buildSnapshot());
  assert.match(sheet.text, /「聂」：2 笔，合计 1951\.00 元/);
  assert.match(sheet.text, /聂 鞋/);
});

test("固定大额：连续同金额标注分期形态", () => {
  const sheet = computeFactSheet(buildSnapshot());
  assert.match(sheet.text, /固定大额·数码：4 笔，每笔都是 1333\.25 元/);
  assert.match(sheet.text, /像是分期或固定订阅，不是一次性购买/);
});

test("习惯：中断统计与恢复日；戒断与相关消费并列", () => {
  const sheet = computeFactSheet(buildSnapshot());
  assert.match(sheet.text, /戒烟（计数型，每日上限 10 支）/);
  assert.match(sheet.text, /戒烟与相关消费并列/);
  assert.match(sheet.text, /同期相关消费 1 笔，合计 240\.00 元/);
  assert.match(sheet.text, /健身：最近一次完成是/);
});

test("任务/想法按月与本期对比", () => {
  const sheet = computeFactSheet(buildSnapshot());
  assert.match(sheet.text, /本期完成任务 15 个，分布在 15 天/);
  assert.match(sheet.text, /想法正文不在数据里/);
});

test("白名单含关键数值，供核对器使用", () => {
  const sheet = computeFactSheet(buildSnapshot());
  const near = (v) => sheet.whitelist.some((x) => Math.abs(x.value - v) <= Math.max(0.05, Math.abs(v) * 0.02));
  assert.equal(near(5711), true);
  assert.equal(near(1951), true);
  assert.equal(near(22772), true);
  assert.equal(near(1333.25), true);
  assert.equal(near(99999), false, "窗口外的值不进白名单");
});

test("个人历史：月度序列与中位数", () => {
  const sheet = computeFactSheet(buildSnapshot());
  assert.match(sheet.text, /日常支出月均/);
  assert.match(sheet.text, /中位数/);
  assert.match(sheet.text, /从低到高排第/);
});

test("固定支出：fixed 标记成节说明，不再当一次性项目剔除日常", () => {
  const snap = buildSnapshot();
  const rows = snap.datasets["finance.transactions"].rows;
  // 本期固定支出：房租（00:00 自动落账，带 project 也不算一次性项目）+ 订阅
  rows.unshift({ occurredAt: iso(Date.parse("2026-10-25T00:00:00+08:00")), amount: 4800, type: "expense", category: "房租", text: "", account: "现金", project: "住房", fixed: true });
  rows.unshift({ occurredAt: iso(Date.parse("2026-10-25T00:00:00+08:00")), amount: 25, type: "expense", category: "订阅", text: "", account: "现金", fixed: true });
  const sheet = computeFactSheet(snap);
  const text = sheet.text;
  // 固定支出单独成节，含系统生成时刻说明
  assert.match(text, /财务·固定支出（周期自动扣款/);
  assert.match(text, /本期固定支出自动记账 2 笔，合计 4825\.00 元/);
  assert.match(text, /时刻是系统生成时写入的/);
  assert.match(text, /项目「住房」，每期 4800\.00 元/);
  // 挂项目的固定支出不进「一次性项目拆分」（固定行 fixed=true 时 isProj=false）
  assert.doesNotMatch(text, /项目「住房」：本期/);
  // 数据说明：00:00 补记口径只数非固定行——本例非固定 00:00 仅基础快照 11-01 房租 1 笔（1/17≈6%），
  // 固定行（25 日两笔）不计入补记占比；固定支出另有单独说明句
  assert.match(text, /账单里 6% 的记录时刻是 00:00 整（手动补记的默认时刻）/);
  assert.match(text, /固定支出的自动记账（房租、订阅这类周期扣款），不是你手动补记的/);
});

test("00:00 补记句只统计非固定行，固定行不抬高补记占比", () => {
  const snap = buildSnapshot();
  const rows = snap.datasets["finance.transactions"].rows;
  // 10 笔手动 00:00 补记 + 1 笔固定 00:00：占比按 10/总行数，而非 11
  const before = rows.length;
  for (let i = 0; i < 10; i += 1) {
    rows.push({ occurredAt: iso(Date.parse(`2026-10-1${i}T00:00:00+08:00`)), amount: 30, type: "expense", category: "餐", text: "夜宵补记", account: "现金" });
  }
  rows.push({ occurredAt: iso(Date.parse("2026-10-26T00:00:00+08:00")), amount: 4800, type: "expense", category: "房租", text: "", account: "现金", fixed: true });
  const sheet = computeFactSheet(snap);
  // 基础快照本身有一笔 00:00 非固定房租 → 手动补记 11 笔；固定行不计入
  const share = Math.round((11 / (before + 11)) * 100);
  assert.match(sheet.text, new RegExp(`账单里 ${share}% 的记录时刻是 00:00 整（手动补记的默认时刻）`));
  assert.doesNotMatch(sheet.text, new RegExp(`账单里 ${Math.round((12 / (before + 11)) * 100)}% 的记录时刻是 00:00 整`));
});

test("退款折回原支出：单笔大额体现「支出/退款/实际支出」，合计按实际支出算", () => {
  const snap = buildSnapshot();
  // iOS 已把退款折回原支出：amount=实际支出 700，grossAmount=1000，refunded=300；退款笔本身不上云
  snap.datasets["finance.transactions"].rows.push({
    occurredAt: iso(Date.parse("2026-10-15T10:00:00+08:00")), amount: 700, grossAmount: 1000, refunded: 300,
    type: "expense", category: "数码", text: "耳机A", account: "现金",
  });
  const text = computeFactSheet(snap).text;
  assert.match(text, /支出 1000\.00 元，退款 300\.00 元，实际支出 700\.00 元，分类 数码，备注「耳机A」/);
  // 本期合计 = 5000+800+750.2+240+1333.25(macbook)+700，被退的 300 不计入
  assert.match(text, /本期支出合计 8823\.45 元，共 6 笔/);
});

test("购物小账明细事实：山姆前三占比对齐主账单净支出、零双计、肥牛每公斤/每斤单位价、无规格不给单位价", () => {
  const snap = {
    generatedAt: "2026-12-20T12:00:00+08:00",
    historyDays: 60,
    answerTask: {
      label: "12月",
      question: "山姆消费结构",
      primaryTimeRange: {
        label: "12月",
        start: Date.parse("2026-12-01T00:00:00+08:00"),
        end: Date.parse("2026-12-20T12:00:00+08:00"),
      },
    },
    datasets: {
      "finance.transactions": {
        rows: [
          { id: "tx-sams", occurredAt: "2026-12-15T14:00:00+08:00", amount: 815.32, type: "expense", category: "超市", text: "山姆" },
        ],
      },
      "finance.line_items": {
        rows: [
          { id: "li-1", transactionId: "tx-sams", occurredAt: "2026-12-15T14:00:00+08:00", itemName: "肥牛卷", brand: "MM", quantity: 1, paidAmount: 138, standardUnit: "g", unitPricePerStandard: 92, unitPricePerJin: 46 },
          { id: "li-2", transactionId: "tx-sams", occurredAt: "2026-11-15T14:00:00+08:00", itemName: "肥牛卷", brand: "MM", quantity: 1, paidAmount: 96, standardUnit: "g", unitPricePerStandard: 96, unitPricePerJin: 48 },
          { id: "li-3", transactionId: "tx-sams", occurredAt: "2026-12-15T14:00:00+08:00", itemName: "咖啡豆", quantity: 1, paidAmount: 129.9 },
          { id: "li-4", transactionId: "tx-sams", occurredAt: "2026-12-15T14:00:00+08:00", itemName: "奶粉", quantity: 1, paidAmount: 122.9 },
        ],
      },
    },
  };
  const text = computeFactSheet(snap).text;
  // 总支出仍是主账单 815.32，绝不叠加明细
  assert.match(text, /本期支出合计 815\.32 元，共 1 笔/);
  assert.match(text, /花费最多的前三样商品合计 390\.80 元，占本期主账单净支出 47\.9%/);
  // 咖啡豆无 standardUnit，不应编造单位价变化
  assert.doesNotMatch(text, /「咖啡豆」个人实付单位价变化/);
});

test("购物小账明细事实：自动排除购物袋/配送费等履约杂费并保留垃圾袋白名单", () => {
  const snap = {
    generatedAt: "2026-12-20T12:00:00+08:00",
    historyDays: 30,
    answerTask: {
      label: "12月",
      question: "超市消费结构",
      primaryTimeRange: {
        label: "12月",
        start: Date.parse("2026-12-01T00:00:00+08:00"),
        end: Date.parse("2026-12-20T12:00:00+08:00"),
      },
    },
    datasets: {
      "finance.transactions": {
        rows: [
          { id: "tx-1", occurredAt: "2026-12-10T10:00:00+08:00", amount: 58, type: "expense", category: "超市", text: "山姆" },
        ],
      },
      "finance.line_items": {
        rows: [
          { id: "i1", transactionId: "tx-1", occurredAt: "2026-12-10T10:00:00+08:00", itemName: "垃圾袋", quantity: 1, paidAmount: 30 },
          { id: "i2", transactionId: "tx-1", occurredAt: "2026-12-10T10:00:00+08:00", itemName: "购物袋", quantity: 1, paidAmount: 2 },
          { id: "i3", transactionId: "tx-1", occurredAt: "2026-12-10T10:00:00+08:00", itemName: "配送费", quantity: 1, paidAmount: 6 },
          { id: "i4", transactionId: "tx-1", occurredAt: "2026-12-10T10:00:00+08:00", itemName: "牛奶", quantity: 1, paidAmount: 20 },
        ],
      },
    },
  };
  const text = computeFactSheet(snap).text;
  assert.match(text, /已自动将 2 笔购物袋\/包装\/配送等履约杂费（共 8\.00 元）排除/);
  assert.match(text, /商品「垃圾袋」/);
  assert.doesNotMatch(text, /商品「购物袋」/);
  assert.doesNotMatch(text, /商品「配送费」/);
});

test("购物小账明细事实：跨月历史比价(1kg 96→1.5kg 138)、同票多行与买赠合并、不跳过缺规格最新一笔、异币与截断披露", () => {
  // 1) 同款肥牛卷 1kg 96 → 1.5kg 138；同票两行+0元买赠牛奶；最新一笔缺规格咖啡豆（严禁跳过）
  const snap = {
    generatedAt: "2026-12-20T12:00:00+08:00",
    historyDays: 90,
    answerTask: {
      label: "12月",
      question: "对比单品价格变化",
      primaryTimeRange: {
        label: "12月",
        start: Date.parse("2026-12-01T00:00:00+08:00"),
        end: Date.parse("2026-12-20T12:00:00+08:00"),
      },
    },
    datasets: {
      "finance.transactions": {
        rows: [
          { id: "tx-dec-beef", occurredAt: "2026-12-15T14:00:00+08:00", amount: 138, type: "expense", category: "超市", text: "山姆" },
          { id: "tx-dec-milk", occurredAt: "2026-12-16T10:00:00+08:00", amount: 90, grossAmount: 100, refunded: 10, type: "expense", category: "超市", text: "盒马" },
          { id: "tx-dec-coffee", occurredAt: "2026-12-18T10:00:00+08:00", amount: 129.9, type: "expense", category: "超市", text: "山姆" },
          { id: "tx-dec-usd", occurredAt: "2026-12-19T10:00:00+08:00", amount: 100, type: "expense", category: "超市", text: "Costco" },
        ],
      },
      "finance.line_items": {
        totalRows: 1250,
        coveredFrom: "2026-10-01T00:00:00+08:00",
        rows: [
          // 肥牛卷：11月 1kg 96 -> 12月 1.5kg 138（整盒贵 42，每kg 96->92 降 4，每斤便宜 2，-4.17%）
          { id: "b1", transactionId: "tx-nov-beef", occurredAt: "2026-11-15T14:00:00+08:00", itemName: "肥牛卷", brand: "Member's Mark", quantity: 1, paidAmount: 96, standardAmount: 1000, standardUnit: "g", unitPricePerStandard: 96, unitPricePerJin: 48 },
          { id: "b2", transactionId: "tx-dec-beef", occurredAt: "2026-12-15T14:00:00+08:00", itemName: "肥牛卷 1.5kg", brand: "MM", quantity: 1, paidAmount: 138, standardAmount: 1500, standardUnit: "g", unitPricePerStandard: 92, unitPricePerJin: 46 },
          // 和牛M9肥牛卷：不同款，绝不混进 MM 肥牛卷
          { id: "b3", transactionId: "tx-dec-beef", occurredAt: "2026-12-15T14:00:00+08:00", itemName: "和牛M9肥牛卷", brand: "极鲜", quantity: 1, paidAmount: 268, standardAmount: 1000, standardUnit: "g", unitPricePerStandard: 268, unitPricePerJin: 134 },
          // 同票多行称重 + 0 元买赠 + 未分配部分退款
          { id: "m1", transactionId: "tx-nov-milk", occurredAt: "2026-11-10T10:00:00+08:00", itemName: "鲜牛肉", brand: "盒马", quantity: 1, paidAmount: 100, standardAmount: 1000, standardUnit: "g", unitPricePerStandard: 100, unitPricePerJin: 50 },
          { id: "m2", transactionId: "tx-dec-milk", occurredAt: "2026-12-16T10:00:00+08:00", itemName: "鲜牛肉", brand: "盒马", quantity: 1, paidAmount: 48, standardAmount: 480, standardUnit: "g", hasUnallocatedRefund: true },
          { id: "m3", transactionId: "tx-dec-milk", occurredAt: "2026-12-16T10:00:00+08:00", itemName: "鲜牛肉", brand: "盒马", quantity: 1, paidAmount: 42, standardAmount: 520, standardUnit: "g", hasUnallocatedRefund: true },
          { id: "m4", transactionId: "tx-dec-milk", occurredAt: "2026-12-16T10:00:00+08:00", itemName: "鲜牛肉", brand: "盒马", quantity: 1, paidAmount: 0, standardAmount: 250, standardUnit: "g", isFreeGift: true, hasUnallocatedRefund: true },
          // 咖啡豆：前两次有规格，最新一次缺规格 -> 严禁跳过最新一次拿前两次冒充「这次」
          { id: "c1", transactionId: "tx-oct-coffee", occurredAt: "2026-10-18T10:00:00+08:00", itemName: "咖啡豆", brand: "MM", quantity: 1, paidAmount: 100, standardAmount: 1000, standardUnit: "g", unitPricePerStandard: 100, unitPricePerJin: 50 },
          { id: "c2", transactionId: "tx-nov-coffee", occurredAt: "2026-11-18T10:00:00+08:00", itemName: "咖啡豆", brand: "MM", quantity: 1, paidAmount: 120, standardAmount: 1000, standardUnit: "g", unitPricePerStandard: 120, unitPricePerJin: 60 },
          { id: "c3", transactionId: "tx-dec-coffee", occurredAt: "2026-12-18T10:00:00+08:00", itemName: "咖啡豆", brand: "MM", quantity: 1, paidAmount: 129.9 },
          // 异币：CNY vs USD 严禁直接相减比价
          { id: "u1", transactionId: "tx-nov-usd", occurredAt: "2026-11-19T10:00:00+08:00", itemName: "橄榄油", quantity: 1, paidAmount: 100, currency: "CNY", standardAmount: 1000, standardUnit: "ml", unitPricePerStandard: 100 },
          { id: "u2", transactionId: "tx-dec-usd", occurredAt: "2026-12-19T10:00:00+08:00", itemName: "橄榄油", quantity: 1, paidAmount: 20, currency: "USD", standardAmount: 1000, standardUnit: "ml", unitPricePerStandard: 20 },
        ],
      },
    },
  };
  const text = computeFactSheet(snap).text;
  assert.match(text, /明细截断提示：购物明细快照因体积上限截断（保留最新 12 \/ 总计 1250 条，覆盖至 2026-10-01）/);
  assert.match(text, /多币种提示：本期购物明细包含多种币种（CNY、USD）/);
  assert.match(text, /「MM 肥牛卷」个人实付单位价变化：整盒贵 42\.00 元，每公斤从 96\.00 元变为 92\.00 元（降 4\.00 元\/kg，每斤便宜 2\.00 元，-4\.17%）/);
  assert.match(text, /「盒马 鲜牛肉」个人实付单位价变化：整盒便宜 10\.00 元，每公斤从 100\.00 元变为 72\.00 元（降 28\.00 元\/kg，每斤便宜 14\.00 元，-28\.00%）（含 0 元赠品\/买赠合并折算）（含未分配到单品的部分退款，未强行均摊）/);
  // 最新一笔缺规格：绝不能用 100->120（+20%）冒充「这次」
  assert.match(text, /「MM 咖啡豆」本次（2026-12-18）与上次（2026-11-18）相比：本次缺少可换算规格或有效基价，不做单位价涨跌判断/);
  assert.doesNotMatch(text, /「MM 咖啡豆」个人实付单位价变化/);
  // 异币禁止相减比价
  assert.match(text, /「橄榄油」价格对比不可直接计算：两次购买币种不同（CNY vs USD）/);
});
