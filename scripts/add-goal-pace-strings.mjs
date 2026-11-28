#!/usr/bin/env node
// 目标「用起来」首批（节奏判断 / 调整一下 / 进展提示 / 从数据长出目标 / 每周回顾目标这周）三语词表补齐
// 用法: node scripts/add-goal-pace-strings.mjs （仓库根执行）
// 只追加缺失 key（已存在的跳过）；文本级插入不重排整文件（防抹并行会话词条）。
// 插值：字符串 → %@，整数 → %lld；英文用位置参数以免语序不同时错位。
import fs from 'node:fs';

const FILE = 'Holo/Holo APP/Holo/Holo/Localizable.xcstrings';

// key = zh-Hans 源文；[zh-Hant, en]
const ENTRIES = [
  ['已达到 %@', ['已達到 %@', 'Reached %@']],
  ['离 %@ 还差 %@', ['離 %@ 還差 %@', '%2$@ to go to %1$@']],
  ['安静', ['安靜', 'Quiet']],
  ['关键时刻', ['關鍵時刻', 'Key moments']],
  ['每次', ['每次', 'Every time']],
  ['只更新数字，不提示', ['只更新數字，不提示', 'Only update the numbers, no tips']],
  ['第一次突破、过半、达成时提一句', ['第一次突破、過半、達成時提一句', 'A short note at first breakthroughs, halfway and completion']],
  ['每次记录都告诉你离目标还差多少', ['每次記錄都告訴你離目標還差多少', 'Show how far you are from the goal on every record']],
  ['已记录 · 达成了', ['已記錄 · 達成了', 'Recorded · Goal reached']],
  ['已记录 · 过半了', ['已記錄 · 過半了', 'Recorded · Halfway there']],
  ['已记录 · 第一次低于 %@', ['已記錄 · 第一次低於 %@', 'Recorded · First time below %@']],
  ['已记录 · 第一次超过 %@', ['已記錄 · 第一次超過 %@', 'Recorded · First time above %@']],
  ['已攒到 %@ 了', ['已攢到 %@ 了', "You've saved %@"]],
  ['已记录 · 连续 %lld 天', ['已記錄 · 連續 %lld 天', 'Recorded · %lld days in a row']],
  ['已记录 · 还差 %@', ['已記錄 · 還差 %@', 'Recorded · %@ to go']],
  ['已记录 · 离 %@%@ 还差 %@', ['已記錄 · 離 %@%@ 還差 %@', 'Recorded · %3$@ to go to %1$@%2$@']],
  ['%@，能在 %@前完成', ['%@，能在 %@前完成', "%1$@, you'll finish by %2$@"]],
  ['%@，预计 %@完成', ['%@，預計 %@完成', '%1$@, expected to finish on %2$@']],
  ['按时攒够需%@ %@，%@ %@', ['按時攢夠需%@ %@，%@ %@', 'To save on time: %2$@ %1$@ · %3$@ %4$@']],
  ['减', ['減', 'lose']],
  ['增', ['增', 'gain']],
  ['按时完成需%@%@ %@，%@ %@', ['按時完成需%@%@ %@，%@ %@', 'To finish on time: %2$@ %3$@ %1$@ · %4$@ %5$@']],
  ['照最近 4 周的趋势', ['照最近 4 週的趨勢', 'Based on the last 4 weeks']],
  ['照最近 %lld 个月的节奏', ['照最近 %lld 個月的節奏', 'Based on the last %lld months']],
  ['照目前的节奏', ['照目前的節奏', 'At the current pace']],
  ['照目前的进度', ['照目前的進度', 'At the current progress']],
  ['近 4 周平均', ['近 4 週平均', 'last 4 weeks avg']],
  ['近 %lld 个月平均', ['近 %lld 個月平均', 'last %lld months avg']],
  ['目前日均', ['目前日均', 'current daily avg']],
  ['目前平均', ['目前平均', 'current avg']],
  ['按最近的节奏延后截止日', ['按最近的節奏延後截止日', 'Push back the deadline based on recent pace']],
  ['截止日改到 %@', ['截止日改到 %@', 'Move deadline to %@']],
  ['按最近的节奏调整目标值', ['按最近的節奏調整目標值', 'Adjust the target based on recent pace']],
  ['目标值改成 %@', ['目標值改成 %@', 'Change target value to %@']],
  ['这周没有记录', ['這週沒有記錄', 'No records this week']],
  ['本月 %@', ['本月 %@', 'This month %@']],
  ['按计划', ['按計劃', 'On track']],
  ['完成 %lld 步', ['完成 %lld 步', '%lld steps done']],
  ['下一步已排', ['下一步已排', 'Next step scheduled']],
  ['下一步还没排', ['下一步還沒排', 'No next step yet']],
  ['调整一下', ['調整一下', 'Adjust']],
  ['调整「%@」', ['調整「%@」', 'Adjust "%@"']],
  ['改动会记在目标的调整记录里，之后能看到改过什么。', ['改動會記在目標的調整記錄裡，之後能看到改過什麼。', "Changes are kept in the goal's adjustment history."]],
  ['目标 %@ 不变，照最近的节奏大约那时能到', ['目標 %@ 不變，照最近的節奏大約那時能到', "Target %@ stays; at your recent pace you'll get there around then"]],
  ['目标改成 %@', ['目標改成 %@', 'Change target to %@']],
  ['截止日 %@ 不变，照最近的节奏大约能到这里', ['截止日 %@ 不變，照最近的節奏大約能到這裡', 'Deadline %@ stays; at your recent pace you can reach about this']],
  ['先不改', ['先不改', 'Not now']],
  ['7 天内不再提醒调整，下周再看看', ['7 天內不再提醒調整，下週再看看', 'No adjustment prompts for 7 days']],
  ['好的，下周再看', ['好的，下週再看', "OK, let's check again next week"]],
  ['已调整', ['已調整', 'Adjusted']],
  ['没有调整成功，请稍后再试', ['沒有調整成功，請稍後再試', "Couldn't adjust. Please try again later."]],
  ['Holo 注意到', ['Holo 注意到', 'Holo noticed']],
  ['定个目标', ['定個目標', 'Set a goal']],
  ['不用了', ['不用了', 'No thanks']],
  ['好的，不再提这个', ['好的，不再提這個', "OK, I won't suggest this again"]],
  ['已经记了 %lld 周「%@」，最近 %@%@。要不要定个目标？', ['已經記了 %lld 週「%@」，最近 %@%@。要不要定個目標？', 'You\'ve tracked "%2$@" for %1$lld weeks, latest %3$@%4$@. Set a goal?']],
  ['升到', ['升到', 'up to']],
  ['%lld 周里从 %@ %@ %@%@。要不要定个目标？', ['%lld 週裡從 %@ %@ %@%@。要不要定個目標？', 'In %1$lld weeks: from %2$@ %3$@ %4$@%5$@. Set a goal?']],
  ['定个「%@」目标', ['定個「%@」目標', 'Set a "%@" goal']],
  ['%@%@ · 取自「%@」', ['%@%@ · 取自「%@」', '%1$@%2$@ · from "%3$@"']],
  ['约 %@', ['約 %@', '~%@']],
  ['什么时候', ['什麼時候', 'When']],
  ['3 个月后', ['3 個月後', 'In 3 months']],
  ['半年后', ['半年後', 'In 6 months']],
  ['照最近的速度要到 %@，比期限晚一些。可以先这样定，之后再调。', ['照最近的速度要到 %@，比期限晚一些。可以先這樣定，之後再調。', "At your recent pace you'd get there around %@, a bit after the deadline. You can set it now and adjust later."]],
  ['已创建「%@」', ['已建立「%@」', 'Created "%@"']],
  ['没有创建成功，请稍后再试', ['沒有建立成功，請稍後再試', "Couldn't create. Please try again later."]],
  ['旅行', ['旅行', 'Travel']],
  ['应急金', ['應急金', 'Emergency fund']],
  ['换电脑', ['換電腦', 'New computer']],
  ['约 4 个月', ['約 4 個月', '~4 months']],
  ['约 1 年', ['約 1 年', '~1 year']],
  ['定个储蓄目标', ['定個儲蓄目標', 'Set a savings goal']],
  ['按全部账户余额的增加计算，从今天起算', ['按全部帳戶餘額的增加計算，從今天起算', 'Counted as the increase across all account balances, starting today']],
  ['给这笔钱起个名字', ['給這筆錢起個名字', 'Name this money']],
  ['自己写', ['自己寫', 'Write my own']],
  ['比如：换相机', ['比如：換相機', 'e.g. New camera']],
  ['攒多少', ['攢多少', 'How much']],
  ['一年后', ['一年後', 'In 1 year']],
  ['%@基金 %@', ['%@基金 %@', '%1$@ fund %2$@']],
  ['GOALS · 目标这周', ['GOALS · 目標這週', 'GOALS · This week']],
  ['还有 %lld 个目标都按计划', ['還有 %lld 個目標都按計劃', '%lld more goals on track']],
  ['去安排', ['去安排', 'Plan it']],
  ['最近两个月每月都攒下 %@ 左右。要不要给它定个目标？', ['最近兩個月每月都攢下 %@ 左右。要不要給它定個目標？', "You've saved about %@ a month for the last two months. Set a goal for it?"]],
  ['记录时的进展提示', ['記錄時的進展提示', 'Progress tips when recording']],
  ['「%@」还没有下一步', ['「%@」還沒有下一步', '"%@" has no next step yet']],
  // 第二批：累计类习惯建议 + 常见目标一键起步
  ['每周', ['每週', 'Weekly']],
  ['每月', ['每月', 'Monthly']],
  ['本周', ['本週', 'This week']],
  ['本月', ['本月', 'This month']],
  ['最近 30 天记了 %lld 天「%@」，共 %@%@。要不要定个目标？', ['最近 30 天記了 %lld 天「%@」，共 %@%@。要不要定個目標？', 'Tracked "%2$@" on %1$lld of the last 30 days, totaling %3$@%4$@. Set a goal?']],
  ['取自「%@」· 最近 30 天共 %@%@', ['取自「%@」· 最近 30 天共 %@%@', 'From "%1$@" · %2$@%3$@ in the last 30 days']],
  ['累计周期', ['累計週期', 'Period']],
  ['%@目标', ['%@目標', '%@ target']],
  ['自己填', ['自己填', 'Custom']],
  ['输入数字', ['輸入數字', 'Enter a number']],
  ['常见目标', ['常見目標', 'Common goals']],
  ['减重', ['減重', 'Lose weight']],
  ['存钱', ['存錢', 'Save money']],
  ['读书', ['讀書', 'Reading']],
  ['运动', ['運動', 'Workout']],
  ['睡够', ['睡夠', 'Sleep']],
  ['换个常见目标', ['換個常見目標', 'Pick another']],
  ['进度数据（已自动连上）', ['進度數據（已自動連上）', 'Progress data (auto-linked)']],
  ['习惯 · %@（最新 %@%@）', ['習慣 · %@（最新 %@%@）', 'Habit · %1$@ (latest %2$@%3$@)']],
  ['习惯 · %@', ['習慣 · %@', 'Habit · %@']],
  ['习惯 · 体重（创建时自动新建）', ['習慣 · 體重（建立時自動新建）', 'Habit · Weight (created automatically)']],
  ['财务 · 全部账户余额增加（从今天起算）', ['財務 · 全部帳戶餘額增加（從今天起算）', 'Finance · Total balance increase (from today)']],
  ['习惯 · %@（按分钟累计）', ['習慣 · %@（按分鐘累計）', 'Habit · %@ (summed in minutes)']],
  ['习惯 · 阅读（创建时自动新建）', ['習慣 · 閱讀（建立時自動新建）', 'Habit · Reading (created automatically)']],
  ['苹果健康 · 运动时长', ['蘋果健康 · 運動時長', 'Apple Health · Workout minutes']],
  ['苹果健康 · 最近 7 晚平均睡眠', ['蘋果健康 · 最近 7 晚平均睡眠', 'Apple Health · 7-night avg sleep']],
  ['手动记录（分钟）', ['手動記錄（分鐘）', 'Manual log (min)']],
  ['手动记录（小时）', ['手動記錄（小時）', 'Manual log (hr)']],
  ['给它起个名字', ['給它起個名字', 'Name it']],
  ['比如：北海道旅行', ['比如：北海道旅行', 'e.g. Hokkaido trip']],
  ['或直接输入数字', ['或直接輸入數字', 'Or enter a number']],
  ['降到多少 %@', ['降到多少 %@', 'Target %@']],
  ['每月多少%@', ['每月多少%@', 'Monthly %@']],
  ['每周多少分钟', ['每週多少分鐘', 'Weekly minutes']],
  ['平均多少小时', ['平均多少小時', 'Average hours']],
  ['什么时候（可不设）', ['什麼時候（可不設）', 'When (optional)']],
  ['没有体重习惯时，将同时建一个「体重」习惯。', ['沒有體重習慣時，將同時建一個「體重」習慣。', 'A "Weight" habit will be created if you don\'t have one yet.']],
  ['金额按全部账户余额的增加计算，以后可以改成某个账户。', ['金額按全部帳戶餘額的增加計算，以後可以改成某個帳戶。', 'Calculated from total balance increase across all accounts; you can switch to a specific account later.']],
  ['没有阅读习惯时，将同时建一个按分钟记录的「阅读」习惯。', ['沒有閱讀習慣時，將同時建一個按分鐘記錄的「閱讀」習慣。', 'A "Reading" habit (in minutes) will be created if you don\'t have one yet.']],
  ['第一次用会请求苹果健康授权；不授权就改用手动记录。', ['第一次用會請求蘋果健康授權；不授權就改用手動記錄。', 'Apple Health permission will be requested; switch to manual log if you prefer.']],
  ['授权苹果健康', ['授權蘋果健康', 'Authorize Apple Health']],
  ['改用手动记录', ['改用手動記錄', 'Use manual log']],
  ['改用苹果健康', ['改用蘋果健康', 'Use Apple Health']],
  ['请先在记账里建一个账户', ['請先在記帳裡建一個帳戶', 'Create an account in Finance first']],
  ['先给这笔钱起个名字', ['先給這筆錢起個名字', 'Give this savings goal a name']],
  ['请先填目标数值', ['請先填目標數值', 'Enter a target value first']],
  ['减重到 %@ %@', ['減重到 %@ %@', 'Lose weight to %1$@ %2$@']],
  ['减重到 __ %@', ['減重到 __ %@', 'Lose weight to __ %@']],
  ['给%@攒 %@', ['給%@攢 %@', 'Save %2$@ for %1$@']],
  ['每月读书 %@ %@', ['每月讀書 %@ %@', 'Read %1$@ %2$@ a month']],
  ['每月读书 __ %@', ['每月讀書 __ %@', 'Read __ %@ a month']],
  ['每周运动 %@ %@', ['每週運動 %@ %@', 'Work out %1$@ %2$@ a week']],
  ['每周运动 __ %@', ['每週運動 __ %@', 'Work out __ %@ a week']],
  ['最近 7 晚平均睡 %@ %@', ['最近 7 晚平均睡 %@ %@', 'Average %1$@ %2$@ sleep over 7 nights']],
  ['最近 7 晚平均睡 __ %@', ['最近 7 晚平均睡 __ %@', 'Average __ %@ sleep over 7 nights']],
];

function entryText(key, hant, en) {
  return [
    `    ${JSON.stringify(key)} : {`,
    `      "localizations" : {`,
    `        "en" : {`,
    `          "stringUnit" : {`,
    `            "state" : "translated",`,
    `            "value" : ${JSON.stringify(en)}`,
    `          }`,
    `        },`,
    `        "zh-Hant" : {`,
    `          "stringUnit" : {`,
    `            "state" : "translated",`,
    `            "value" : ${JSON.stringify(hant)}`,
    `          }`,
    `        }`,
    `      }`,
    `    },`,
  ].join('\n');
}

const source = fs.readFileSync(FILE, 'utf8');
const anchor = '  "strings" : {\n';
const anchorIndex = source.indexOf(anchor);
if (anchorIndex < 0) throw new Error('锚点 "strings" : { 未找到');
const existing = new Set(Object.keys(JSON.parse(source).strings));

let added = 0;
let skipped = 0;
const insertion = ENTRIES.map(([key, [hant, en]]) => {
  if (existing.has(key)) { skipped += 1; return ''; }
  added += 1;
  return entryText(key, hant, en) + '\n';
}).filter(Boolean).join('');

if (added > 0) {
  const at = anchorIndex + anchor.length;
  const next = source.slice(0, at) + insertion + source.slice(at);
  JSON.parse(next); // 插入后必须仍是合法 JSON
  fs.writeFileSync(FILE, next);
}
console.log(`目标节奏词条：新增 ${added} 个，已存在跳过 ${skipped} 个`);
