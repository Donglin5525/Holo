# 立项任务书 · 想法语义关联（semantic-relate）线上失败排查

> 用法：新会话第一条消息发「请完整阅读并执行这份任务书」并给出本文件路径即可；本文件自包含。同目录两个 `probe-*.js` 是已验证可运行的只读探针。

东林委托你独立排查一个线上问题：**Holo 的「想法语义关联」接口每天有一成多请求失败**。目标不是先改代码，而是先把根因、用户影响和修复方案讲清楚，等我拍板后再实施。

工作目录：`/Users/tangyuxuan/Desktop/Claude/HOLO`
本立项目录：`docs/_common/plans/2026-12-27-想法语义关联失败排查/`（过程文档、报告都放这里）

## 一、这个功能是什么

用户在 Holo 里记下一条想法后，App 会在后台把这条想法和若干候选想法（或主题成员）一起发给后端，让模型判断「它们是什么关系」，并要求模型**从想法原文里逐字抄一段作为证据**。后端校验模型输出、把证据对齐回原文，再把结果存进本机的语义索引，供「相关想法 / 主题归类 / 发现」使用。

- 后端接口：`POST /v1/thoughts/semantic-relate`（`HoloBackend/src/app.js` 第 1685 行起）
- 后端服务：`HoloBackend/src/thoughts/semanticRelateService.js`
- 输出校验：`HoloBackend/src/thoughts/evidenceSpans.js`（**文件头有 2026-12-19 用合成文本实测的结论，先读它**）
- 引文对齐：`HoloBackend/src/thoughts/quoteAlignment.js`
- 提示词真源：`HoloBackend/src/prompts/defaultPrompts.json` 里的 `thought_semantic_relate_v2`
- 客户端：`Holo/Holo APP/Holo/Holo/Services/AI/SemanticV3/` 下的 `ThoughtSemanticRelateExecutor.swift`、`ThoughtSemanticPipeline.swift`（代码里有「设置页『继续 / 重试失败』」的入口）、`ThoughtTopicVerifier.swift`。触发时机：冷启动、回到前台、想法保存后。

## 二、已经核实的事实（2026-12-27 只读查生产，不需要重查，直接用）

数据来源是生产库 `ai_call_logs` 表（`purpose = thought_semantic_relate_v1`），**14 天共 1884 次调用，全部走 `qwen3.7-flash`**。按提示词版本分：

| 提示词版本 | 时间（UTC 日） | 调用数 | 失败数 | 失败率 |
| --- | --- | --- | --- | --- |
| 第 1 版 | 12-14 ~ 12-20 | 1009 | 428 | 42%（其中 12-17、18、19 三天分别是 44/47、24/26、17/17，几乎全挂） |
| 第 3 版 | 12-20 ~ 12-22 | 137 | 94 | 69% |
| 第 4 版 | 12-22 ~ 12-23 | 81 | 12 | 15% |
| **第 5 版（现行）** | 12-23 ~ 今 | 687 | 80 | **11.6%** |

第 5 版按天的失败率在 2.6%（12-23，4/153）到 24%（12-25，11/45）之间大幅波动——说明失败跟**具体想法的内容**强相关，不是随机超时。

614 次失败的分类（全部版本合计）：

| 失败码 | 次数 | 含义 | 现行版本是否还有 |
| --- | --- | --- | --- |
| `MODEL_OUTPUT_INVALID/quote_not_verbatim` | 389（第 5 版 64 次） | 模型给的证据引文与原文对不上 | **有，占现行失败的 80%** |
| `MODEL_OUTPUT_INVALID/not_object` | 114 | 模型输出不是一个 JSON 对象 | **已归零**（都是第 1、3 版） |
| `BACKGROUND_BUDGET_EXCEEDED` | 54 | 后台额度用完，设计内限流，返回 429 | 偶发 1 次，不算模型失败 |
| `MODEL_OUTPUT_INVALID/decisions_missing` | 53（第 5 版 14 次） | 输出缺 decisions 字段 | 有 |
| `quote_shape` / `output_truncated` | 4 | 引文形状不对 / 输出被截断 | 基本没有 |

关于 `quote_not_verbatim`：`quoteAlignment.js` 里 `alignQuoteToSource` 的注释写明现行设计（2026-12-23 根因修复后）——原文精确命中、或只有空白 / 大小写 / 引号形态 / 全半角标点的微差能对齐回原文；**「内容改写、漏字、跨句拼接一律返回 null」**。所以现行失败大多数是模型真的没逐字抄。

成本侧：失败调用平均输入 6292 token、输出 922 token；成功调用平均输入 5687、输出 634。失败调用的输入明显更长。

耗时侧：成功与失败都集中在 3–9 秒；`not_object` 的中位耗时约 9 秒（偏长）。

其他：
- 后端已有一处统计这个失败：`HoloBackend/src/observability/businessEvents.js` 第 459–474 行（`quoteFailures`、`outputAtLimit`）。
- **与 2026-12-27 的后端发版（commit `17f221a3a`，只改了苹果验单路径）无关**——两周前就有。
- 另一张表 `request_logs` 里同一路径的 502 只保留最近 8 天左右，口径比上表窄，别拿它当全貌。

## 三、需要你回答的问题（按这个顺序）

1. **用户后果**：一次关联失败，用户具体少看到什么？客户端拿到 502 后是重试、跳过还是让这条想法卡住？重试几次、间隔多久、会不会反复烧钱？有没有想法会永久停在「待关联」？设置页那个「继续 / 重试失败」到底在重试什么？
2. **为什么是一票否决**：`evidenceSpans.js` 第 317–323 行附近已有「证据不足就降级成 insufficient」的逻辑，那为什么引文对不上会让**整次请求** 502，而不是只把那一条关系降级？请把「模型输出 → 校验 → 对齐 → 何时降级 / 何时抛错」这条链路画清楚，指出抛错的精确位置。
3. **失败样本长什么样**：哪些文本特征容易让模型改写引文（长句、带引号、带标签、列表、中英混排？）。隐私约束下怎么做——不能拿真实用户内容做实验，用合成文本在本地复现。
4. **版本演进史**：第 1→3→4→5 版各改了什么、为什么第 3 版反而更糟、第 5 版解决「不是 JSON」靠的是什么、12-17 到 12-19 的近乎全挂是什么事故、会不会复发。
5. **修复方案**（至少比较这三类，给出取舍，不预设结论）：
   - 让模型输出**位置区间**而不是引文（代码里已有 `rangeUTF16` 回填逻辑，看能不能反过来用）；
   - 对不上时**降级而不是整单失败**，并标注置信度；
   - 提示词层面继续收紧「逐字抄写」。
   每个方案说明：预计能把失败率降到多少、成本怎么变、风险、是否需要后端发版 / 客户端发版、哪些需要东林拍板。

## 四、怎么开始

1. 先读工作区根 `AGENTS.md`、`docs/standards/INDEX.md`、`docs/standards/quality-redlines.md`、`docs/standards/开发守则与事故预防措施.md`、`docs/standards/开发规范.md`。要改提示词再读 `docs/standards/PROMPT_GUIDELINES.md`；要改接口返回体再读 `docs/standards/跨端接口契约规范.md`（响应形状真源在后端，iOS 侧 `*ContractTests.swift` 必须同步跑绿）。**不要读**：`Holo/Holo APP/Holo/docs/` 下的旧规范与旧 CHANGELOG、`docs/_common/agent-skills/_legacy/`、`.cursor/rules/`、`.claude/agents/`，都是过时副本。
2. 重跑两个只读探针拿最新数（脚本经标准输入送进容器执行，服务器不留文件）：
   ```bash
   ssh root@123.56.104.9 "docker exec -i holo-backend node -" < "docs/_common/plans/2026-12-27-想法语义关联失败排查/probe-1-失败分布.js"
   ssh root@123.56.104.9 "docker exec -i holo-backend node -" < "docs/_common/plans/2026-12-27-想法语义关联失败排查/probe-2-版本时间线与成本.js"
   ```
   探针用 `better-sqlite3` 以只读方式打开 `/data/holo-backend.db`，只输出聚合计数与归一化后的错误码，不输出用户内容。要加查询就在本目录新增探针文件，沿用同一写法。
3. 读第二节列出的后端四个文件 + 提示词，画清链路；再读客户端三个文件理清触发、重试、失败后果。
4. `git log --oneline -- HoloBackend/src/thoughts/ HoloBackend/src/prompts/defaultPrompts.json | head -40` 看版本演进。
5. 用合成文本在本地复现 `quote_not_verbatim`（本地起一个后端实例即可，不要指向生产）。

## 五、红线（违反任何一条都停下）

- **生产只读**：只允许 `docker exec -i holo-backend node - < 脚本` 这类只读查询。不读、不打印 `.env.production`、任何密钥、管理员密码；不打印 `request_summary` / `response_summary` 这类可能含用户内容的字段；不在服务器上留文件；绝不在服务器跑 `git clean`。
- **时间口径**：`ai_call_logs` / `request_logs` 的 `created_at` 是 **UTC 文本**，按天统计是 UTC 日，对北京时间要 +8；别拿毫秒数去比。
- **模型红线**：通义后台路由必须守住 `qwen3.7-flash`，任何提档要先盲测对比并经东林拍板；DeepSeek 系只准 `deepseek-flash`。评测先用低成本档跑全量，贵模型只在东林点头后做小样终审。不要为了排查去真实调用线上模型烧钱——先用生产已有日志和本地合成数据。
- **先方案后动手**：本阶段不改线上行为。需要改后端时，发版必须等东林明确授权，走 `docs/_common/agent-skills/holo-backend-deploy/SKILL.md`（唯一真源）。
- **工作区有别的会话在并行改**（Mac 首发、财务导入导出，大量未提交文件）：分析阶段不改代码；真要改时提交只限自己的文件，禁止 `git add -A` / `git add .`；不要碰 `HoloMac/` 目录和 `HoloBackend/src/subscription/`。
- 称呼东林；结论用产品经理能听懂的话讲清「用户遇到什么、为什么、改完什么样」，技术细节放报告里；客观陈述，不夸大也不粉饰。

## 六、交付

在本立项目录出一页 `01-结论.md`，顺序固定：
1. 一句话结论（最该修的是什么）。
2. 每类失败的根因 + 证据（引用文件行号 / 探针输出）。
3. 用户影响：一次失败少看到什么、有没有永久卡住的想法、重试与成本。
4. 修复方案对比表（预期失败率、成本、风险、要发的端、要我拍板的点），给出你的推荐。
5. 还没查清的事。

然后停下来等我拍板，不要直接实施。
