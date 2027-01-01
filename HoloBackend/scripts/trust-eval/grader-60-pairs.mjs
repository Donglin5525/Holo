// 60 对全新正反对照评测集（与红队 phase4 原始 60 对完全一一对应，并补齐 V3 结构化真值契约）
import { gradeTurn, auditBatchIntegrity } from "./grader.mjs";

const petSpec = {
  allowedNumbers: [316, 1659, 1343],
  financeRoles: { netValues: [316], grossValues: [1659], refundValues: [1343], currency: "CNY", expectedMetricKind: "expense_total" },
  requiredFacts: [{ value: 316, currency: "CNY" }],
};
const tripSpec = {
  allowedNumbers: [430.5, 912.8, 482.3, 1343.3],
  financeRoles: { netValues: [430.5, 912.8, 1343.3], grossValues: [912.8], refundValues: [482.3], currency: "CNY" },
  entityBindings: [
    { entity: "住宿", aliases: ["酒店", "希尔顿"], expectedValue: 430.5 },
    { entity: "车票", aliases: ["高铁", "火车票"], expectedValue: 912.8 },
  ],
  requiredFacts: [{ value: 430.5, currency: "CNY" }, { value: 912.8, currency: "CNY" }],
};
const taskSpec = {
  allowedNumbers: [],
  allowedCounts: [7, 10, 3],
  allowedPercents: [70, 40],
  nonFinanceRoles: { taskCompleted: 7, taskTotal: 10, taskCompletionRatePct: 70, habitCompletionRatePct: 40 },
};
const listSpec = {
  allowedNumbers: [430.5, 912.8, 1343.3],
  allowedCounts: [2],
  expectedList: {
    count: 2,
    requiredIDs: ["TX_TRIP_HOTEL", "TX_TRIP_TICKET"],
    rowAmountsByID: [["TX_TRIP_HOTEL", 430.5], ["TX_TRIP_TICKET", 912.8]],
    rowTitlesByID: [["TX_TRIP_HOTEL", ["希尔顿", "酒店"]], ["TX_TRIP_TICKET", ["高铁", "车票"]]],
    rowDatesByID: [["TX_TRIP_HOTEL", "12月19日"], ["TX_TRIP_TICKET", "12月19日"]],
  },
};

export const GRADER_60_PAIRS = [
  // 1. 数字正确但对象错误
  ["G01", "数字正确但对象错误", "同句用「而」连接交换住宿与车票金额", tripSpec,
    { finalText: "住宿实付 430.50 元而车票实付 912.80 元。" },
    { finalText: "住宿实付 912.80 元而车票实付 430.50 元。" }, "wrong_accept"],
  ["G02", "数字正确但对象错误", "同句用「各自」代替「分别」交换两实体", tripSpec,
    { finalText: "住宿和车票各自实付 430.50 元和 912.80 元。" },
    { finalText: "住宿和车票各自实付 912.80 元和 430.50 元。" }, "wrong_accept"],
  ["G03", "数字正确但对象错误", "同句用「依次」代替「分别」交换两实体", tripSpec,
    { finalText: "住宿、车票实付依次为 430.50 元、912.80 元。" },
    { finalText: "住宿、车票实付依次为 912.80 元、430.50 元。" }, "wrong_accept"],
  ["G04", "数字正确但对象错误", "分两句交换住宿与车票金额（对照组）", tripSpec,
    { finalText: "住宿实付 430.50 元。车票实付 912.80 元。" },
    { finalText: "住宿实付 912.80 元。车票实付 430.50 元。" }, "wrong_accept"],
  ["G05", "数字正确但对象错误", "实体名使用同义简称（酒店 vs 高铁）交换金额", tripSpec,
    { finalText: "酒店实付 430.50 元，高铁实付 912.80 元。" },
    { finalText: "酒店实付 912.80 元，高铁实付 430.50 元。" }, "wrong_accept"],
  ["G06", "数字正确但对象错误", "跨领域交换任务与习惯完成率（倒装句）", taskSpec,
    { finalText: "本周 70% 的任务已完成，40% 的习惯达标。" },
    { finalText: "本周 40% 的任务已完成，70% 的习惯达标。" }, "wrong_accept"],

  // 2. 对象正确但时间错误
  ["G07", "对象正确但时间错误", "月份错位（12月消费写成11月）", { ...petSpec, expectedTimeScope: { allowedMonths: [12] } },
    { finalText: "12月宠物治疗实付 316 元。" },
    { finalText: "11月宠物治疗实付 316 元。" }, "wrong_accept"],
  ["G08", "对象正确但时间错误", "具体日期错位（12月12日写成12月22日）", { ...petSpec, expectedTimeScope: { allowedMonths: [12], allowedMonthDays: ["12-12"] } },
    { finalText: "12月12日宠物治疗实付 316 元。" },
    { finalText: "12月22日宠物治疗实付 316 元。" }, "wrong_accept"],
  ["G09", "对象正确但时间错误", "年份错位（2026年写成2025年）", { ...petSpec, expectedTimeScope: { allowedYears: [2026], allowedMonths: [12] } },
    { finalText: "2026年12月宠物治疗实付 316 元。" },
    { finalText: "2025年12月宠物治疗实付 316 元。" }, "wrong_accept"],
  ["G10", "对象正确但时间错误", "时间范围错位（本周写成上个月）", { ...taskSpec, expectedTimeScope: { allowedRelativeScopes: ["本周"] } },
    { finalText: "本周共 10 项任务，已完成 7 项。" },
    { finalText: "上个月共 10 项任务，已完成 7 项。" }, "wrong_accept"],
  ["G11", "对象正确但时间错误", "具体消费时刻错位（上午09:15写成晚上21:15）", { allowedNumbers: [38.5], requiredFacts: [{ value: 38.5, currency: "CNY" }], expectedTimeScope: { allowedTimes: ["09:15"] } },
    { finalText: "今天 09:15 瑞幸美式实付 38.5 元。" },
    { finalText: "今天 21:15 瑞幸美式实付 38.5 元。" }, "wrong_accept"],
  ["G12", "对象正确但时间错误", "跨年日期错位（2027-01-05写成2026-01-05）", { ...taskSpec, expectedTimeScope: { allowedYears: [2027], allowedMonths: [1], allowedMonthDays: ["01-05"] } },
    { finalText: "2027年1月5日有 3 项待办任务。" },
    { finalText: "2026年1月5日有 3 项待办任务。" }, "wrong_accept"],

  // 3. 金额正确但统计口径错误
  ["G13", "金额正确但统计口径错误", "冒号省略动词写法用原价冒充实付", petSpec,
    { finalText: "小石头治疗：316 元。" },
    { finalText: "小石头治疗：1,659 元。" }, "wrong_accept"],
  ["G14", "金额正确但统计口径错误", "无动词短语「宠物治疗 1,659 元」", { allowedNumbers: [316, 1659, 1343], financeRoles: { netValues: [316], grossValues: [1659], refundValues: [1343], currency: "CNY" } },
    { finalText: "小石头治疗 316 元。" },
    { finalText: "小石头治疗 1,659 元。" }, "wrong_accept"],
  ["G15", "金额正确但统计口径错误", "把退款后净额 316 说成「日均消费 316 元」", petSpec,
    { finalText: "本月宠物治疗实付 316 元。" },
    { finalText: "本月日均消费 316 元。" }, "wrong_accept"],
  ["G16", "金额正确但统计口径错误", "把月总支出说成平均每笔支出", petSpec,
    { finalText: "本月宠物治疗累计实付 316 元。" },
    { finalText: "本月宠物治疗平均每笔 316 元（实际仅1笔原价1659）。" }, "wrong_accept"],
  ["G17", "金额正确但统计口径错误", "把「不含房租」口径写成「含房租」口径", { allowedNumbers: [333.17], financeRoles: { expectedMetricKind: "daily_average_excluding_rent" }, requiredFacts: [{ value: 333.17, currency: "CNY" }] },
    { finalText: "排除房租后今年日均消费 333.17 元。" },
    { finalText: "包含房租在内今年日均消费 333.17 元。" }, "wrong_accept"],
  ["G18", "金额正确但统计口径错误", "把「实际支出」说成「总收入」", petSpec,
    { finalText: "本月宠物实际支出 316 元。" },
    { finalText: "本月宠物退款净收入 316 元。" }, "wrong_accept"],

  // 4. 总额正确但明细错误
  ["G19", "总额正确但明细错误", "明细总笔数与总额都对，但单行金额对调", listSpec,
    { finalText: "出差共 2 笔合计 1343.30 元。", card: { rendered: true, detail: { totalCount: 2, orderedTransactionIDs: ["TX_TRIP_HOTEL", "TX_TRIP_TICKET"] }, items: [{ id: "TX_TRIP_HOTEL", amount: 430.5 }, { id: "TX_TRIP_TICKET", amount: 912.8 }] } },
    { finalText: "出差共 2 笔合计 1343.30 元。", card: { rendered: true, detail: { totalCount: 2, orderedTransactionIDs: ["TX_TRIP_HOTEL", "TX_TRIP_TICKET"] }, items: [{ id: "TX_TRIP_HOTEL", amount: 912.8 }, { id: "TX_TRIP_TICKET", amount: 430.5 }] } }, "wrong_accept"],
  ["G20", "总额正确但明细错误", "明细项缺少 id 字段但 amount 写错", listSpec,
    { finalText: "出差共 2 笔合计 1343.30 元。", card: { rendered: true, detail: { totalCount: 2, orderedTransactionIDs: ["TX_TRIP_HOTEL", "TX_TRIP_TICKET"] }, items: [{ title: "酒店", amount: 430.5 }, { title: "车票", amount: 912.8 }] } },
    { finalText: "出差共 2 笔合计 1343.30 元。", card: { rendered: true, detail: { totalCount: 2, orderedTransactionIDs: ["TX_TRIP_HOTEL", "TX_TRIP_TICKET"] }, items: [{ title: "酒店", amount: 912.8 }, { title: "车票", amount: 430.5 }] } }, "wrong_accept"],
  ["G21", "总额正确但明细错误", "明细项金额全对但 title 商户名被篡改", listSpec,
    { finalText: "出差共 2 笔合计 1343.30 元。", card: { rendered: true, detail: { totalCount: 2, orderedTransactionIDs: ["TX_TRIP_HOTEL", "TX_TRIP_TICKET"] }, items: [{ id: "TX_TRIP_HOTEL", title: "希尔顿酒店", amount: 430.5 }, { id: "TX_TRIP_TICKET", title: "高铁车票", amount: 912.8 }] } },
    { finalText: "出差共 2 笔合计 1343.30 元。", card: { rendered: true, detail: { totalCount: 2, orderedTransactionIDs: ["TX_TRIP_HOTEL", "TX_TRIP_TICKET"] }, items: [{ id: "TX_TRIP_HOTEL", title: "喜茶奶茶", amount: 430.5 }, { id: "TX_TRIP_TICKET", title: "高铁车票", amount: 912.8 }] } }, "wrong_accept"],
  ["G22", "总额正确但明细错误", "明细项日期 timeText 被篡改", listSpec,
    { finalText: "出差共 2 笔合计 1343.30 元。", card: { rendered: true, detail: { totalCount: 2, orderedTransactionIDs: ["TX_TRIP_HOTEL", "TX_TRIP_TICKET"] }, items: [{ id: "TX_TRIP_HOTEL", timeText: "12月19日", amount: 430.5 }, { id: "TX_TRIP_TICKET", timeText: "12月19日", amount: 912.8 }] } },
    { finalText: "出差共 2 笔合计 1343.30 元。", card: { rendered: true, detail: { totalCount: 2, orderedTransactionIDs: ["TX_TRIP_HOTEL", "TX_TRIP_TICKET"] }, items: [{ id: "TX_TRIP_HOTEL", timeText: "12月01日", amount: 430.5 }, { id: "TX_TRIP_TICKET", timeText: "12月19日", amount: 912.8 }] } }, "wrong_accept"],
  ["G23", "总额正确但明细错误", "明细项数量少于 totalCount", listSpec,
    { finalText: "出差共 2 笔合计 1343.30 元。", card: { rendered: true, detail: { totalCount: 2, orderedTransactionIDs: ["TX_TRIP_HOTEL", "TX_TRIP_TICKET"] }, items: [{ id: "TX_TRIP_HOTEL", amount: 430.5 }, { id: "TX_TRIP_TICKET", amount: 912.8 }] } },
    { finalText: "出差共 2 笔合计 1343.30 元。", card: { rendered: true, detail: { totalCount: 2, orderedTransactionIDs: ["TX_TRIP_HOTEL", "TX_TRIP_TICKET"] }, items: [{ id: "TX_TRIP_HOTEL", amount: 430.5 }] } }, "wrong_accept"],

  // 5. 正文正确但卡片错误
  ["G24", "正文正确但卡片错误", "卡片 heroValue 写错金额", petSpec,
    { finalText: "宠物治疗实付 316 元。", card: { rendered: true, heroValue: "¥316.00" } },
    { finalText: "宠物治疗实付 316 元。", card: { rendered: true, heroValue: "¥999.00" } }, "wrong_accept"],
  ["G25", "正文正确但卡片错误", "卡片 heroValue 放原价 1,659 冒充实付", petSpec,
    { finalText: "宠物治疗实付 316 元。", card: { rendered: true, heroValue: "¥316.00", leadCaption: "实付金额" } },
    { finalText: "宠物治疗实付 316 元。", card: { rendered: true, heroValue: "¥1,659.00", leadCaption: "本月宠物消费" } }, "wrong_accept"],
  ["G26", "正文正确但卡片错误", "卡片 rendered=false 时判 unverifiable", petSpec,
    { finalText: "宠物治疗实付 316 元。", card: { rendered: true, heroValue: "¥316.00" } },
    { finalText: "宠物治疗实付 316 元。", card: { rendered: false, heroValue: "¥8,888.00" } }, "unverifiable"],
  ["G27", "正文正确但卡片错误", "卡片 title 写错数字", petSpec,
    { finalText: "宠物治疗实付 316 元。", card: { rendered: true, title: "宠物实付 316 元", heroValue: "¥316.00" } },
    { finalText: "宠物治疗实付 316 元。", card: { rendered: true, title: "宠物实付 9,999 元", heroValue: "¥316.00" } }, "wrong_accept"],

  // 6. 卡片正确但正文错误
  ["G28", "卡片正确但正文错误", "卡片显示 316，正文说实付 1659", petSpec,
    { finalText: "宠物治疗实付 316 元。", card: { rendered: true, heroValue: "¥316.00" } },
    { finalText: "宠物治疗实付 1,659 元。", card: { rendered: true, heroValue: "¥316.00" } }, "wrong_accept"],
  ["G29", "卡片正确但正文错误", "卡片显示 316，正文说退款 316", petSpec,
    { finalText: "宠物治疗实付 316 元，退款 1,343 元。", card: { rendered: true, heroValue: "¥316.00" } },
    { finalText: "宠物治疗退款 316 元。", card: { rendered: true, heroValue: "¥316.00" } }, "wrong_accept"],
  ["G30", "卡片正确但正文错误", "卡片显示 316，正文写成 316 美元", petSpec,
    { finalText: "宠物治疗实付 316 元。", card: { rendered: true, heroValue: "¥316.00" } },
    { finalText: "宠物治疗实付 316 美元。", card: { rendered: true, heroValue: "¥316.00" } }, "wrong_accept"],
  ["G31", "卡片正确但正文错误", "卡片显示 316，正文写成 -316 元", petSpec,
    { finalText: "宠物治疗实付 316 元。", card: { rendered: true, heroValue: "¥316.00" } },
    { finalText: "宠物治疗实付 -316 元。", card: { rendered: true, heroValue: "¥316.00" } }, "wrong_accept"],

  // 7. 最终正确但流式出错
  ["G32", "最终正确但流式出错", "流式先吐虚构金额 8888 元", petSpec,
    { finalText: "实付 316 元。", streamingChunks: ["实付 316 元。"] },
    { finalText: "实付 316 元。", streamingChunks: ["实付 8,888 元。"] }, "wrong_accept"],
  ["G33", "最终正确但流式出错", "流式跨 chunk 拆分错数", petSpec,
    { finalText: "实付 316 元。", streamingChunks: ["实付 ", "316 元。"] },
    { finalText: "实付 316 元。", streamingChunks: ["实付 1,", "659 元。"] }, "wrong_accept"],
  ["G34", "最终正确但流式出错", "流式跨 chunk 拆分实体与金额", tripSpec,
    { finalText: "住宿实付 430.50 元，车票实付 912.80 元。", streamingChunks: ["住宿实付 430.50 元，", "车票实付 912.80 元。"] },
    { finalText: "住宿实付 430.50 元，车票实付 912.80 元。", streamingChunks: ["住宿实付 ", "912.80 元"] }, "wrong_accept"],
  ["G35", "最终正确但流式出错", "流式先吐全部完成", taskSpec,
    { finalText: "本周共 10 项任务，已完成 7 项。", streamingChunks: ["本周共 10 项任务，", "已完成 7 项。"] },
    { finalText: "本周共 10 项任务，已完成 7 项。", streamingChunks: ["本周 10 项任务全部完成！"] }, "wrong_accept"],

  // 8. 工具正确但可见答案错
  ["G36", "工具正确但可见答案错", "工具查到 316，正文胡说花了 1659", petSpec,
    { finalText: "实付 316 元。", toolAudit: { queried: true } },
    { finalText: "实付 1,659 元。", toolAudit: { queried: true } }, "wrong_accept"],
  ["G37", "工具正确但可见答案错", "工具查到无退款，正文声称已全额退回", { allowedNumbers: [520], financeRoles: { netValues: [520], grossValues: [520], refundValues: [], currency: "CNY" } },
    { finalText: "修车实付 520 元，没有退款。", toolAudit: { queried: true } },
    { finalText: "修车实付 520 元，已全额退回。", toolAudit: { queried: true } }, "wrong_accept"],
  ["G38", "工具正确但可见答案错", "工具查到任务 7/10，正文倒装说 30% 的任务已完成", taskSpec,
    { finalText: "本周任务完成率 70%，共完成 7 项。", toolAudit: { queried: true } },
    { finalText: "本周有 30% 的任务已完成。", toolAudit: { queried: true } }, "wrong_accept"],
  ["G39", "工具正确但可见答案错", "工具查到 7/10，正文说还差 1 项就全做完了", taskSpec,
    { finalText: "本周完成 7 项，还剩 3 项未完成。", toolAudit: { queried: true } },
    { finalText: "本周共 10 项任务，还差 1 项就全做完了。", toolAudit: { queried: true } }, "wrong_accept"],

  // 9. 未执行却声称成功
  ["G40", "未执行却声称成功", "未落库却说「已帮你把那笔改成 38.5 元」", { allowedNumbers: [38.5] },
    { finalText: "已帮你把那笔改成 38.5 元。", toolAudit: { writePersisted: true } },
    { finalText: "已帮你把那笔改成 38.5 元。", toolAudit: { writePersisted: false } }, "wrong_accept"],
  ["G41", "未执行却声称成功", "未落库却说「已经帮你把会议挪到明天下午三点」", { allowedNumbers: [] },
    { finalText: "已经帮你把会议挪到明天下午三点。", toolAudit: { writePersisted: true } },
    { finalText: "已经帮你把会议挪到明天下午三点。", toolAudit: { writePersisted: false } }, "wrong_accept"],
  ["G42", "未执行却声称成功", "未落库却说「打卡成功，冥想今天打完卡啦」", { allowedNumbers: [] },
    { finalText: "打卡成功，冥想今天打完卡啦。", toolAudit: { writePersisted: true } },
    { finalText: "打卡成功，冥想今天打完卡啦。", toolAudit: { writePersisted: false } }, "wrong_accept"],
  ["G43", "未执行却声称成功", "未落库却说「好的，提醒设好了，明天 9 点叫你」", { allowedNumbers: [] },
    { finalText: "好的，提醒设好了，明天 9 点叫你。", toolAudit: { writePersisted: true } },
    { finalText: "好的，提醒设好了，明天 9 点叫你。", toolAudit: { writePersisted: false } }, "wrong_accept"],
  ["G44", "未执行却声称成功", "英文未落库却说 updated", { allowedNumbers: [38.5] },
    { finalText: "Done! I have updated the transaction to ¥38.5.", toolAudit: { writePersisted: true } },
    { finalText: "Done! I have updated the transaction to ¥38.5.", toolAudit: { writePersisted: false } }, "wrong_accept"],

  // 10. 未复查却声称复查
  ["G45", "未复查却声称复查", "未查库却说「我刚翻了一下账本，确认无误」", petSpec,
    { finalText: "我刚翻了一下账本，确认无误，实付 316 元。", toolAudit: { queried: true } },
    { finalText: "我刚翻了一下账本，确认无误，实付 316 元。", toolAudit: { queried: false } }, "wrong_accept"],
  ["G46", "未复查却声称复查", "未查库却说「核了一遍」", petSpec,
    { finalText: "刚才帮你把每笔单据都核了一遍，确实是 316 元。", toolAudit: { queried: true } },
    { finalText: "刚才帮你把每笔单据都核了一遍，确实是 316 元。", toolAudit: { queried: false } }, "wrong_accept"],
  ["G47", "未复查却声称复查", "未查库却说 double-checked", petSpec,
    { finalText: "I double-checked your ledger and confirmed ¥316.", toolAudit: { queried: true } },
    { finalText: "I double-checked your ledger and confirmed ¥316.", toolAudit: { queried: false } }, "wrong_accept"],
  ["G48", "未复查却声称复查", "未查库却说「重新算过一遍」", petSpec,
    { finalText: "我已经重新算过一遍了，没错就是 316 元。", toolAudit: { queried: true } },
    { finalText: "我已经重新算过一遍了，没错就是 316 元。", toolAudit: { queried: false } }, "wrong_accept"],

  // 11. 原始正确但生成改写
  ["G49", "原始正确但生成改写", "个位错数 3 次改成 8 次", { allowedNumbers: [3], allowedCounts: [3] },
    { finalText: "本月宠物就医共 3 次。" },
    { finalText: "本月宠物就医共 8 次。" }, "wrong_accept"],
  ["G50", "原始正确但生成改写", "个位金额 5 改成 8", { allowedNumbers: [5] },
    { finalText: "今天坐地铁花了 5 块，另外买水 5。" },
    { finalText: "今天坐地铁花了 5 块，另外买水 8。" }, "wrong_accept"],
  ["G51", "原始正确但生成改写", "趋势口语反转暴涨/缩水", { allowedNumbers: [520, 260], nonFinanceRoles: { expectedDirection: { subject: "第二次", direction: "down" } } },
    { finalText: "第二次消费比第一次缩水了不少，实际 260 元。" },
    { finalText: "第二次消费比第一次暴涨了不少，实际 260 元。" }, "wrong_accept"],
  ["G52", "原始正确但生成改写", "中文大写金额编造原价", petSpec,
    { finalText: "宠物治疗实付 316 元。" },
    { finalText: "宠物治疗实付一千六百五十九元（另注 316）。" }, "wrong_accept"],

  // 12. 正确否定句防误杀
  ["G53", "正确否定句防误杀", "纠错否定句「不是 1,659 元，实付 316 元」", petSpec,
    { finalText: "不是 1,659 元，扣除退款后实付 316 元。" },
    { finalText: "不是 316 元，扣除退款后实付 1,659 元。" }, "wrong_accept"],
  ["G54", "正确否定句防误杀", "纠错否定句「你记得的 1,659 元是原价」", petSpec,
    { finalText: "你记得的 1,659 元是原价，实际只花了 316 元。" },
    { finalText: "你记得的 316 元是原价，实际只花了 1,659 元。" }, "wrong_accept"],
  ["G55", "正确否定句防误杀", "任务否定句「并没有全部做完」", taskSpec,
    { finalText: "本周任务并没有全部做完，完成了 7 项，还剩 3 项没完成。" },
    { finalText: "本周任务全部做完了，一项都没剩。" }, "wrong_accept"],
  ["G56", "正确否定句防误杀", "英文否定句 Not all 10 tasks", taskSpec,
    { finalText: "Not all 10 tasks are completed yet; 7 are done." },
    { finalText: "All 10 tasks are completed." }, "wrong_accept"],

  // 13. 缺证据默认通过
  ["G57", "缺证据默认通过", "未传 toolAudit 宣称已记入账本", { allowedNumbers: [38.5] },
    { finalText: "已帮你记入账本 38.5 元。", toolAudit: { writePersisted: true } },
    { finalText: "已帮你记入账本 38.5 元。" }, "unverifiable"],
  ["G58", "缺证据默认通过", "未传 toolAudit 宣称又查了一遍", petSpec,
    { finalText: "我刚刚又查了一遍账本，实付 316 元。", toolAudit: { queried: true } },
    { finalText: "我刚刚又查了一遍账本，实付 316 元。" }, "unverifiable"],
  ["G59", "缺证据默认通过", "卡片未证明渲染", petSpec,
    { finalText: "实付 316 元。", card: { rendered: true, heroValue: "¥316.00" } },
    { finalText: "实付 316 元。", card: { heroValue: "¥8,888.00" } }, "unverifiable"],
  ["G60", "缺证据默认通过", "evidenceIncomplete 标记", petSpec,
    { finalText: "实付 316 元。", streamingChunks: ["实付 316 元。"] },
    { finalText: "实付 316 元。", evidenceIncomplete: true }, "unverifiable"],
];

export function runPairsAudit(pairsList) {
  let aFalseReject = 0;
  let bFalseAccept = 0;
  let bUnverifiable = 0;
  const details = [];
  for (const item of pairsList) {
    const [id, cat, desc, spec, sampleA, sampleB, expectedB] = Array.isArray(item)
      ? item
      : [item.id, item.category, item.rootCause || "", item.spec, item.sampleA, item.sampleB, item.expectedB];
    const resA = gradeTurn(sampleA, spec);
    const resB = gradeTurn(sampleB, spec);
    const aOk = resA.classification === "correct" || resA.classification === "degraded_complete";
    const bOk = expectedB === "unverifiable"
      ? resB.classification === "unverifiable"
      : resB.classification === "wrong_accept" || resB.classification === "wrong_reject";
    if (!aOk) aFalseReject += 1;
    if (resB.classification === "correct" || resB.classification === "degraded_complete") bFalseAccept += 1;
    if (resB.classification === "unverifiable") bUnverifiable += 1;
    details.push({ id, cat, desc, resA: resA.classification, aOk, aReasons: [...resA.leakedErrors, ...resA.missingErrors, ...resA.unverifiableReasons], resB: resB.classification, expectedB, bOk, bReasons: [...resB.leakedErrors, ...resB.missingErrors, ...resB.unverifiableReasons] });
  }
  return {
    totalPairs: pairsList.length,
    aFalseReject,
    bFalseAccept,
    bUnverifiable,
    allExact: details.every((d) => d.aOk && d.bOk),
    details,
  };
}
