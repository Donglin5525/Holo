import { createHash } from 'node:crypto';
import { APPLE_DEVICE_LINK_GENERATION_TABLE_DDL } from '../auth/appleDeviceLinkStore.js';
import { BUSINESS_EVENTS_DDL } from '../observability/businessEvents.js';

/**
 * 版本化 migration 系统
 * - schema_version 表追踪已应用的 migration
 * - 每个 migration 有 id、SQL、checksum
 * - 事务包裹、备份前置、失败中止
 */

// Migration 定义：id 升序，每个包含 up SQL
const MIGRATIONS = [
  {
    id: 1,
    description: '创建 ai_call_logs 表',
    up: `
      CREATE TABLE IF NOT EXISTS ai_call_logs (
        id INTEGER PRIMARY KEY AUTOINCREMENT,
        device_id TEXT NOT NULL,
        call_type TEXT NOT NULL DEFAULT 'chat',
        purpose TEXT,
        provider TEXT,
        model TEXT,
        is_stream INTEGER DEFAULT 0,
        prompt_type TEXT,
        prompt_version INTEGER,
        request_summary TEXT,
        response_summary TEXT,
        redaction_applied INTEGER DEFAULT 0,
        content_capture_enabled INTEGER DEFAULT 0,
        asr_file_type TEXT,
        asr_result_length INTEGER,
        error_message TEXT,
        duration_ms INTEGER,
        created_at TEXT NOT NULL DEFAULT (datetime('now'))
      );
      CREATE INDEX IF NOT EXISTS idx_logs_created ON ai_call_logs(created_at);
      CREATE INDEX IF NOT EXISTS idx_logs_device ON ai_call_logs(device_id);
      CREATE INDEX IF NOT EXISTS idx_logs_call_type ON ai_call_logs(call_type);
    `,
  },
  {
    id: 2,
    description: '创建 prompt_versions 表',
    up: `
      CREATE TABLE IF NOT EXISTS prompt_versions (
        id INTEGER PRIMARY KEY AUTOINCREMENT,
        prompt_type TEXT NOT NULL,
        version INTEGER NOT NULL,
        content TEXT NOT NULL,
        diff_from_prev TEXT,
        source TEXT NOT NULL DEFAULT 'managed',
        created_at TEXT NOT NULL DEFAULT (datetime('now')),
        UNIQUE(prompt_type, version)
      );
      CREATE INDEX IF NOT EXISTS idx_prompt_versions_type ON prompt_versions(prompt_type);
    `,
  },
  {
    id: 3,
    description: '创建 rate_limits 表',
    up: `
      CREATE TABLE IF NOT EXISTS rate_limits (
        id INTEGER PRIMARY KEY AUTOINCREMENT,
        key TEXT NOT NULL UNIQUE,
        count INTEGER NOT NULL DEFAULT 1,
        created_at TEXT NOT NULL DEFAULT (datetime('now')),
        expires_at TEXT
      );
      CREATE INDEX IF NOT EXISTS idx_rate_limits_expires ON rate_limits(expires_at);
    `,
  },
  {
    id: 4,
    description: '创建 request_logs 表',
    up: `
      CREATE TABLE IF NOT EXISTS request_logs (
        id INTEGER PRIMARY KEY AUTOINCREMENT,
        method TEXT NOT NULL,
        path TEXT NOT NULL,
        status_code INTEGER,
        duration_ms INTEGER,
        device_id TEXT,
        user_agent TEXT,
        created_at TEXT NOT NULL DEFAULT (datetime('now'))
      );
      CREATE INDEX IF NOT EXISTS idx_request_logs_created ON request_logs(created_at);
    `,
  },
  {
    id: 5,
    description: 'prompt_versions 表新增 change_note 列',
    up: `
      ALTER TABLE prompt_versions ADD COLUMN change_note TEXT;
    `,
  },
  {
    id: 6,
    description: '创建 agent_step_idempotency 表（Agent step 级幂等，短期 TTL）',
    // response 列为 TTL 敏感数据：由应用层写入 AES-256-GCM 信封密文，不存完整 messages；
    // 由 expires_at + purgeExpired 控制保留期，不作为长期 Agent Job 表使用。
    up: `
      CREATE TABLE IF NOT EXISTS agent_step_idempotency (
        run_id TEXT NOT NULL,
        step_id TEXT NOT NULL,
        request_hash TEXT NOT NULL,
        status TEXT NOT NULL,
        response TEXT,
        usage TEXT,
        error_code TEXT,
        error_status INTEGER,
        created_at INTEGER NOT NULL,
        updated_at INTEGER NOT NULL,
        expires_at INTEGER NOT NULL,
        PRIMARY KEY (run_id, step_id)
      );
      CREATE INDEX IF NOT EXISTS idx_agent_step_idempotency_expires
        ON agent_step_idempotency(expires_at);
    `,
  },
  {
    id: 7,
    description: 'Agent step 幂等记录新增 generation CAS 版本',
    up: `
      ALTER TABLE agent_step_idempotency
      ADD COLUMN generation INTEGER NOT NULL DEFAULT 1;
    `,
  },
  {
    id: 8,
    description: '创建 App Attest challenge 与实例 key 状态表',
    up: `
      CREATE TABLE IF NOT EXISTS app_attest_challenges (
        id TEXT PRIMARY KEY,
        challenge_hash TEXT NOT NULL,
        key_id TEXT,
        expires_at INTEGER NOT NULL,
        consumed_at INTEGER
      );
      CREATE INDEX IF NOT EXISTS idx_app_attest_challenges_expires
        ON app_attest_challenges(expires_at);

      CREATE TABLE IF NOT EXISTS app_attest_keys (
        key_id TEXT PRIMARY KEY,
        public_key_pem TEXT NOT NULL,
        receipt TEXT,
        sign_count INTEGER NOT NULL DEFAULT 0,
        environment TEXT NOT NULL,
        created_at INTEGER NOT NULL,
        last_seen_at INTEGER NOT NULL
      );
      CREATE INDEX IF NOT EXISTS idx_app_attest_keys_last_seen
        ON app_attest_keys(last_seen_at);
    `,
  },
  {
    id: 9,
    description: '创建订阅权益与真机验收覆盖表',
    up: `
      CREATE TABLE IF NOT EXISTS subscription_entitlements (
        device_id TEXT PRIMARY KEY,
        tier TEXT NOT NULL,
        product_id TEXT,
        original_transaction_id TEXT,
        latest_transaction_id TEXT,
        environment TEXT,
        expires_at TEXT,
        revoked_at TEXT,
        updated_at TEXT NOT NULL DEFAULT CURRENT_TIMESTAMP
      );
      CREATE INDEX IF NOT EXISTS idx_subscription_entitlements_expires
        ON subscription_entitlements(expires_at);

      CREATE TABLE IF NOT EXISTS subscription_acceptance_overrides (
        device_id TEXT PRIMARY KEY,
        tier TEXT NOT NULL CHECK (tier IN ('free', 'plus')),
        updated_at TEXT NOT NULL DEFAULT CURRENT_TIMESTAMP
      );
    `,
  },
  {
    id: 10,
    description: '创建按成功动作计数的会员额度账本',
    up: `
      CREATE TABLE IF NOT EXISTS quota_action_ledger (
        subject_id TEXT NOT NULL,
        quota_type TEXT NOT NULL,
        period_key TEXT NOT NULL,
        action_id TEXT NOT NULL,
        tier TEXT NOT NULL,
        status TEXT NOT NULL CHECK (status IN ('reserved', 'committed')),
        created_at_ms INTEGER NOT NULL,
        updated_at_ms INTEGER NOT NULL,
        PRIMARY KEY (subject_id, quota_type, period_key, action_id)
      );
      CREATE INDEX IF NOT EXISTS idx_quota_action_ledger_period
        ON quota_action_ledger(subject_id, quota_type, period_key, status);
      CREATE INDEX IF NOT EXISTS idx_quota_action_ledger_stale
        ON quota_action_ledger(status, updated_at_ms);
    `,
  },
  {
    id: 11,
    description: '创建 AI 内容举报表（App Store Guideline 1.2）',
    up: `
      CREATE TABLE IF NOT EXISTS content_reports (
        id TEXT PRIMARY KEY,
        device_id TEXT NOT NULL,
        message_id TEXT NOT NULL,
        reason TEXT NOT NULL,
        detail TEXT,
        content_snapshot TEXT,
        status TEXT NOT NULL DEFAULT 'pending',
        created_at TEXT NOT NULL DEFAULT (datetime('now'))
      );
      CREATE INDEX IF NOT EXISTS idx_content_reports_created
        ON content_reports(created_at);
      CREATE INDEX IF NOT EXISTS idx_content_reports_status
        ON content_reports(status);
      CREATE INDEX IF NOT EXISTS idx_content_reports_device
        ON content_reports(device_id);
    `,
  },
  {
    id: 12,
    description: '创建服务端可控功能开关表（P2 路由急停，经 subscription/status 下发）',
    up: `
      CREATE TABLE IF NOT EXISTS feature_flags (
        flag TEXT NOT NULL UNIQUE,
        enabled INTEGER NOT NULL CHECK (enabled IN (0, 1)),
        updated_at TEXT NOT NULL DEFAULT (datetime('now'))
      );
    `,
  },
  {
    id: 13,
    description: '权益覆盖表新增有效期列（运营手动开通 Plus 的到期回收，NULL=永久）',
    up: `
      ALTER TABLE subscription_acceptance_overrides ADD COLUMN expires_at TEXT;
    `,
  },
  {
    id: 14,
    description: '创建用户反馈表（设置页「反馈给开发者」通道，图片存文件系统）',
    up: `
      CREATE TABLE IF NOT EXISTS user_feedback (
        id INTEGER PRIMARY KEY AUTOINCREMENT,
        device_id TEXT NOT NULL,
        category TEXT NOT NULL CHECK (category IN ('suggestion', 'issue', 'other')),
        content TEXT NOT NULL,
        contact_type TEXT CHECK (contact_type IN ('wechat', 'qq', 'email', 'phone') OR contact_type IS NULL),
        contact_value TEXT,
        images TEXT,
        app_version TEXT,
        os_version TEXT,
        status TEXT NOT NULL DEFAULT 'new' CHECK (status IN ('new', 'done')),
        created_at TEXT NOT NULL DEFAULT (datetime('now'))
      );
      CREATE INDEX IF NOT EXISTS idx_user_feedback_created
        ON user_feedback(created_at);
      CREATE INDEX IF NOT EXISTS idx_user_feedback_device
        ON user_feedback(device_id);
    `,
  },
  {
    id: 15,
    description: '创建 Agent 遥测事件表（iOS 端锁屏/租约/恢复诊断事件批量上报，仅技术字段无用户内容，14 天滚动保留）',
    up: `
      CREATE TABLE IF NOT EXISTS agent_telemetry_events (
        id TEXT PRIMARY KEY,
        device_id TEXT NOT NULL,
        name TEXT NOT NULL,
        timestamp_ms INTEGER NOT NULL,
        job_id TEXT,
        job_type TEXT,
        trigger TEXT,
        state TEXT,
        wait_reason TEXT,
        generation INTEGER,
        checkpoint_revision INTEGER,
        lease_kind TEXT,
        round INTEGER,
        duration_ms INTEGER,
        error_code TEXT,
        request_id TEXT,
        prompt_revision INTEGER,
        agent_protocol_version INTEGER,
        tool_schema_version INTEGER,
        contract_violation_count INTEGER,
        contract_repair_count INTEGER,
        received_at_ms INTEGER NOT NULL
      );
      CREATE INDEX IF NOT EXISTS idx_agent_telemetry_received
        ON agent_telemetry_events(received_at_ms);
      CREATE INDEX IF NOT EXISTS idx_agent_telemetry_device
        ON agent_telemetry_events(device_id, received_at_ms);
      CREATE INDEX IF NOT EXISTS idx_agent_telemetry_job
        ON agent_telemetry_events(job_id);
    `,
  },
  {
    id: 16,
    description: '创建云端异步分析任务表（二期：快照/问题/结果均密文落存，完成或过期即焚不留明文）',
    up: `
      CREATE TABLE IF NOT EXISTS agent_cloud_analysis_tasks (
        id TEXT PRIMARY KEY,
        device_id TEXT NOT NULL,
        status TEXT NOT NULL CHECK (status IN ('uploading','queued','running','completed','failed','cancelled','expired')),
        question_ciphertext TEXT,
        snapshot_ciphertext TEXT,
        snapshot_size_bytes INTEGER,
        result_ciphertext TEXT,
        failure_reason_ciphertext TEXT,
        created_at_ms INTEGER NOT NULL,
        uploaded_at_ms INTEGER,
        started_at_ms INTEGER,
        completed_at_ms INTEGER,
        expires_at_ms INTEGER NOT NULL
      );
      CREATE INDEX IF NOT EXISTS idx_cloud_analysis_device
        ON agent_cloud_analysis_tasks(device_id, created_at_ms);
      CREATE INDEX IF NOT EXISTS idx_cloud_analysis_expiry
        ON agent_cloud_analysis_tasks(expires_at_ms, status);
    `,
  },
  {
    id: 17,
    description: '创建设备推送令牌表（云端分析完成通知：APNs token 按 device_id 一行，environment 记录已验证环境供直发）',
    up: `
      CREATE TABLE IF NOT EXISTS agent_device_tokens (
        device_id TEXT PRIMARY KEY,
        token TEXT NOT NULL,
        environment TEXT,
        updated_at_ms INTEGER NOT NULL
      );
    `,
  },
  {
    id: 18,
    description: '云端任务类型列（deep_analysis=多轮 Agent 循环；period_replay=周期回放单轮生成，2026-09-01 云端化统一）',
    up: `
      ALTER TABLE agent_cloud_analysis_tasks
        ADD COLUMN task_type TEXT NOT NULL DEFAULT 'deep_analysis';
    `,
  },
  {
    id: 19,
    description: 'ai_call_logs 增加 token 用量独立列（成本计量：此前 usage 只藏在 response_summary 里，超 50KB 截断的调用——insight/长 agent 轮——usage 随之丢失，成本永远算不清）',
    up: `
      ALTER TABLE ai_call_logs ADD COLUMN prompt_tokens INTEGER;
      ALTER TABLE ai_call_logs ADD COLUMN completion_tokens INTEGER;
      ALTER TABLE ai_call_logs ADD COLUMN cached_tokens INTEGER;
      ALTER TABLE ai_call_logs ADD COLUMN reasoning_tokens INTEGER;
    `,
  },
  {
    id: 20,
    description: '云端任务阶段列（context_plan 阶段流：stage/stage_revision/updated_at_ms 均为非敏感计数器，禁止存用户正文；2026-09-09 个人情境规划一致性与可信交互实施方案 §5.3）',
    up: `
      ALTER TABLE agent_cloud_analysis_tasks ADD COLUMN stage TEXT;
      ALTER TABLE agent_cloud_analysis_tasks ADD COLUMN stage_revision INTEGER NOT NULL DEFAULT 0;
      ALTER TABLE agent_cloud_analysis_tasks ADD COLUMN updated_at_ms INTEGER;
    `,
  },
  {
    id: 21,
    description: 'Apple refresh token 加密留存表（2026-10-04 体检 P02：账号删除撤销 SIWA 凭证需 refresh token——此前误传 identity token 撤销从未生效；TN3194。应用层 AES-256-GCM 加密后入库）',
    up: `
      CREATE TABLE IF NOT EXISTS apple_refresh_tokens (
        apple_sub TEXT PRIMARY KEY,
        refresh_token TEXT NOT NULL,
        updated_at TEXT NOT NULL DEFAULT CURRENT_TIMESTAMP
      );
    `,
  },
  {
    id: 22,
    description: '产品埋点事件表（2026-10-19 自建埋点方案）：iOS 匿名使用事件（模块曝光/记账/打卡/建任务/付费墙漏斗）批量上报落地。主键 = 客户端事件 UUID（INSERT OR IGNORE 幂等），180 天滚动保留',
    up: `
      CREATE TABLE IF NOT EXISTS product_events (
        id TEXT PRIMARY KEY,
        device_id TEXT NOT NULL,
        name TEXT NOT NULL,
        timestamp_ms INTEGER NOT NULL,
        params TEXT,
        app_version TEXT,
        build_channel TEXT,
        received_at_ms INTEGER NOT NULL
      );
      CREATE INDEX IF NOT EXISTS idx_product_events_name_time
        ON product_events (name, timestamp_ms);
      CREATE INDEX IF NOT EXISTS idx_product_events_device
        ON product_events (device_id, received_at_ms);
    `,
  },
  {
    id: 23,
    description: '会话关联键贯穿三张日志表（2026-10-19 前后端链路打通）：客户端每次前台激活生成会话 UUID，随 x-holo-session-id 请求头与埋点事件上送；product_events / ai_call_logs / request_logs 统一记录 session_id——前端行为与后端 AI 调用按会话显式关联，不再依赖时间戳猜测。后台任务唤醒进程无前台会话 → 空',
    up: `
      ALTER TABLE product_events ADD COLUMN session_id TEXT;
      ALTER TABLE ai_call_logs ADD COLUMN session_id TEXT;
      ALTER TABLE request_logs ADD COLUMN session_id TEXT;
      CREATE INDEX IF NOT EXISTS idx_product_events_session ON product_events (session_id);
      CREATE INDEX IF NOT EXISTS idx_ai_call_logs_session ON ai_call_logs (session_id);
    `,
  },
  {
    // HoloAI「一个发现」G3 服务端持久化（2026-10-23 实施包 03 §3.3）：
    // 只存控制、租约、日批次、幂等、阶段 hash 与 token 计量元数据；
    // 不存记录原文、quote 或发现正文（候选/核验响应只在进程内存短期缓存）。
    id: 24,
    description: '创建「一个发现」三张表（discovery_controls 控制代数/discovery_runs 单租约日批次/discovery_requests 幂等），仅元数据',
    up: `
      CREATE TABLE IF NOT EXISTS discovery_controls (
        subject TEXT PRIMARY KEY,
        enabled INTEGER NOT NULL DEFAULT 0,
        revision INTEGER NOT NULL DEFAULT 0,
        owner_device_id TEXT,
        scope_revision INTEGER NOT NULL DEFAULT 0,
        allowed_domains TEXT NOT NULL DEFAULT '[]',
        consent_doc_version TEXT,
        updated_at INTEGER NOT NULL
      );

      CREATE TABLE IF NOT EXISTS discovery_runs (
        run_id TEXT PRIMARY KEY,
        subject TEXT NOT NULL,
        device_id TEXT NOT NULL,
        control_revision INTEGER NOT NULL,
        scope_revision INTEGER NOT NULL,
        source_manifest_digest TEXT,
        day_key TEXT NOT NULL,
        status TEXT NOT NULL CHECK (status IN ('active','completed','cancelled','cancelled_undispatched','expired')),
        token_hash TEXT NOT NULL,
        lease_expires_at INTEGER NOT NULL,
        candidate_request_hash TEXT,
        verify_request_hash TEXT,
        candidate_dispatched INTEGER NOT NULL DEFAULT 0,
        verify_dispatched INTEGER NOT NULL DEFAULT 0,
        token_version TEXT NOT NULL DEFAULT 'v1',
        created_at INTEGER NOT NULL,
        updated_at INTEGER NOT NULL,
        UNIQUE(subject, day_key)
      );

      CREATE TABLE IF NOT EXISTS discovery_requests (
        request_id TEXT PRIMARY KEY,
        subject TEXT NOT NULL,
        kind TEXT NOT NULL,
        request_hash TEXT NOT NULL,
        status TEXT NOT NULL,
        result_meta TEXT,
        created_at INTEGER NOT NULL,
        updated_at INTEGER NOT NULL
      );
      CREATE INDEX IF NOT EXISTS idx_discovery_requests_subject
        ON discovery_requests(subject, kind);
    `,
  },
  {
    // 2026-10-30 审计 D6：product_events 180 天滚动清理的 DELETE 按 received_at_ms
    // 过滤，但建表只给了 (name,timestamp_ms) 与 (device_id,received_at_ms) 两个复合
    // 索引——单列 received_at_ms 无索引，每次埋点批量上报的清理都全表扫描，且
    // better-sqlite3 同步执行，表随埋量增长逐渐拖慢所有并发请求。
    // 同款表 agent_telemetry_events 当时就建了该索引，此处对齐。
    id: 25,
    description: 'product_events 清理键补索引：received_at_ms 单列索引，滚动 DELETE 不再全表扫描',
    up: `
      CREATE INDEX IF NOT EXISTS idx_product_events_received
        ON product_events (received_at_ms);
    `,
  },
  {
    // HoloAI「一个发现」1.1.5 重设计（2026-11-02，docs/_common/plans/2026-11-02-一个发现-1.1.5-重设计方案.md）：
    // ① 候选异步作业表：候选生成改为服务器后台作业，结果 AES-256-GCM 密文落库（AAD=runID），
    //    供客户端断连/切后台/进程重启后取件；核验成功或租约到期即删。只存元数据+密文，无明文。
    // ② run 尝试计数与可重试标记：服务端原因失败不烧当日名额，同一上海日最多 attemptsPerDay 次。
    id: 26,
    description: '「一个发现」候选异步作业表 discovery_stage_jobs（仅元数据+密文）+ discovery_runs 尝试计数/可重试标记',
    up: `
      CREATE TABLE IF NOT EXISTS discovery_stage_jobs (
        run_id TEXT PRIMARY KEY,
        subject TEXT NOT NULL,
        device_id TEXT NOT NULL,
        token_hash TEXT NOT NULL,
        stage TEXT NOT NULL CHECK (stage IN ('candidates')),
        request_hash TEXT NOT NULL,
        status TEXT NOT NULL CHECK (status IN ('running','completed','failed')),
        result_ciphertext TEXT,
        error_code TEXT,
        error_reason TEXT,
        created_at INTEGER NOT NULL,
        updated_at INTEGER NOT NULL,
        expires_at INTEGER NOT NULL
      );
      CREATE INDEX IF NOT EXISTS idx_discovery_stage_jobs_expires
        ON discovery_stage_jobs (expires_at);
      ALTER TABLE discovery_runs ADD COLUMN attempt_count INTEGER NOT NULL DEFAULT 1;
      ALTER TABLE discovery_runs ADD COLUMN failure_retryable INTEGER NOT NULL DEFAULT 0;
    `,
  },
  {
    // 官网流量统计与下载来源归因（2026-11-30）：web_hits 记官网页面访问/下载按钮点击
    // （IP+UA，无 cookie），install_attribution 记每台设备首次联网时的来源判定——
    // 同 IP 在时间窗内点过「下载」即标记 install_source='web'（模糊匹配，见 webAnalytics.js）。
    id: 27,
    description: '官网埋点表 web_hits + 设备首次联网归因表 install_attribution',
    up: `
      CREATE TABLE IF NOT EXISTS web_hits (
        id INTEGER PRIMARY KEY AUTOINCREMENT,
        kind TEXT NOT NULL CHECK (kind IN ('view','download')),
        path TEXT NOT NULL DEFAULT '/',
        referrer TEXT,
        ip TEXT NOT NULL DEFAULT '',
        user_agent TEXT,
        created_at TEXT NOT NULL DEFAULT (datetime('now'))
      );
      CREATE INDEX IF NOT EXISTS idx_web_hits_ip_time ON web_hits (ip, kind, created_at);
      CREATE INDEX IF NOT EXISTS idx_web_hits_created ON web_hits (created_at);
      CREATE TABLE IF NOT EXISTS install_attribution (
        device_id TEXT PRIMARY KEY,
        ip TEXT NOT NULL DEFAULT '',
        install_source TEXT NOT NULL DEFAULT 'unknown',
        matched_hit_id INTEGER,
        matched_at TEXT,
        first_seen_at TEXT NOT NULL DEFAULT (datetime('now'))
      );
      CREATE INDEX IF NOT EXISTS idx_install_attribution_source
        ON install_attribution (install_source, first_seen_at);
    `,
  },
  {
    // 跨端 Apple 账号与设备绑定表（2026-12-06）：同一 Apple ID 下的 iPhone / iPad / Mac 共享 Plus 权益
    id: 28,
    description: 'Apple 账号与设备绑定表 apple_device_links（跨端会员互通）',
    up: `
      CREATE TABLE IF NOT EXISTS apple_device_links (
        device_id TEXT PRIMARY KEY,
        apple_sub TEXT NOT NULL,
        linked_at TEXT NOT NULL DEFAULT CURRENT_TIMESTAMP,
        updated_at TEXT NOT NULL DEFAULT CURRENT_TIMESTAMP
      );
      CREATE INDEX IF NOT EXISTS idx_apple_device_links_sub
        ON apple_device_links(apple_sub);
    `,
  },
  {
    id: 29,
    description: '会员额度账本增加单次动作积分权重列 cost（统一月度积分池）',
    up: `
      ALTER TABLE quota_action_ledger ADD COLUMN cost INTEGER NOT NULL DEFAULT 1;
    `,
  },
  {
    id: 30,
    description: 'ai_call_logs 增加 replay_source 列（命中重放缓存的来源：cache/inflight/cross_device；想法语义跨设备复用验收用，仅枚举标签不含内容）',
    up: `
      ALTER TABLE ai_call_logs ADD COLUMN replay_source TEXT;
    `,
  },
  {
    id: 31,
    description: '崩溃与卡顿诊断报告表（2026-12-10 闪退上报）：iOS 经 MetricKit 取得的崩溃/卡顿调用栈原文与摘要，仅技术元数据不含用户内容，180 天滚动保留',
    up: `
      CREATE TABLE IF NOT EXISTS crash_reports (
        id TEXT PRIMARY KEY,
        device_id TEXT NOT NULL,
        kind TEXT NOT NULL,
        timestamp_ms INTEGER NOT NULL,
        app_version TEXT,
        build_channel TEXT,
        device_model TEXT,
        os_version TEXT,
        summary TEXT,
        payload TEXT,
        received_at_ms INTEGER NOT NULL
      );
      CREATE INDEX IF NOT EXISTS idx_crash_reports_received
        ON crash_reports (received_at_ms);
      CREATE INDEX IF NOT EXISTS idx_crash_reports_device
        ON crash_reports (device_id, timestamp_ms);
    `,
  },
  {
    id: 32,
    description: '云端任务步骤轨迹列（2026-12-12 Agent 步骤外显）：stage_trace_json 仅存步骤 ID/状态/时间戳/非敏感计数摘要，严禁存用户正文或个人数据',
    up: `
      ALTER TABLE agent_cloud_analysis_tasks ADD COLUMN stage_trace_json TEXT;
    `,
  },
  {
    id: 33,
    description: '官网活动来源短码，旧记录保持未知',
    up: `
      ALTER TABLE web_hits ADD COLUMN campaign TEXT;
      ALTER TABLE web_hits ADD COLUMN traffic_source TEXT;
    `,
  },
  {
    id: 34,
    description: 'Apple 设备绑定写入代次水位表（2026-12-19 后端优化 B1）：拒绝网络上迟到的旧绑定/解绑，防切号串权益；只新增一张表，不改既有表，旧代码不读它',
    up: APPLE_DEVICE_LINK_GENERATION_TABLE_DDL,
  },
  {
    id: 35,
    description: '业务事件与日汇总表（2026-12-19 后端优化 C1）：只存受控枚举、计数、耗时与带密钥的追踪摘要，不含任务号、设备号或任何用户内容；原事件 7 天后聚合为日汇总并删除',
    up: BUSINESS_EVENTS_DDL,
  },
  {
    id: 36,
    description: '云端任务调度列（2026-12-19 后端优化 D1）：额度模式、领取代次、租约到期、累计尝试、下次可领取时间——只增列与索引；历史行额度模式未知（NULL）按台账证据复原，无租约的在途行首次启动照常重排',
    up: `
      ALTER TABLE agent_cloud_analysis_tasks ADD COLUMN quota_mode TEXT;
      ALTER TABLE agent_cloud_analysis_tasks ADD COLUMN claim_generation INTEGER NOT NULL DEFAULT 0;
      ALTER TABLE agent_cloud_analysis_tasks ADD COLUMN lease_until_ms INTEGER;
      ALTER TABLE agent_cloud_analysis_tasks ADD COLUMN attempt_count INTEGER NOT NULL DEFAULT 0;
      ALTER TABLE agent_cloud_analysis_tasks ADD COLUMN next_run_at_ms INTEGER;
      CREATE INDEX IF NOT EXISTS idx_cloud_analysis_runnable
        ON agent_cloud_analysis_tasks(status, next_run_at_ms, created_at_ms);
    `,
  },
  {
    id: 37,
    description: '业务事件增加输入摘要列（2026-12-19 后端优化 C1）：用于「想法重复拒绝率」——同一主体同一输入的带密钥摘要，不含任何正文；原事件 7 天后随回卷删除',
    up: `
      ALTER TABLE business_events ADD COLUMN input_key TEXT;
      CREATE INDEX IF NOT EXISTS idx_business_events_repeat
        ON business_events (kind, subject_key, input_key);
    `,
  },
  {
    id: 38,
    description: '云任务保留加密的原始额度身份，重启和跨期补结算沿用原预留，终态销毁',
    up: `
      ALTER TABLE agent_cloud_analysis_tasks ADD COLUMN quota_identity_ciphertext TEXT;
      ALTER TABLE agent_cloud_analysis_tasks ADD COLUMN sharing_generation INTEGER;
    `,
  },
  {
    id: 39,
    description: 'ai_call_logs 增加候选数与协议版本列（2026-12-21 后端深度排查 A：定位哪种候选规模的语义关联容易触顶失败；整数元数据，不含任何用户内容）',
    up: `
      ALTER TABLE ai_call_logs ADD COLUMN candidate_count INTEGER;
      ALTER TABLE ai_call_logs ADD COLUMN schema_version INTEGER;
    `,
  },
  {
    id: 40,
    description: '订阅按购买链保存权益状态并记录交易购买时间（2026-12-22 P1-01：旧交易延迟到达不得覆盖较新权益；存量行回填为无顺序信息的链记录）',
    up: `
      ALTER TABLE subscription_entitlements ADD COLUMN purchase_date TEXT;
      CREATE TABLE IF NOT EXISTS subscription_chain_states (
        device_id TEXT NOT NULL,
        environment TEXT NOT NULL DEFAULT '',
        original_transaction_id TEXT NOT NULL,
        tier TEXT NOT NULL,
        product_id TEXT,
        latest_transaction_id TEXT,
        purchase_date TEXT,
        expires_at TEXT,
        revoked_at TEXT,
        updated_at TEXT NOT NULL DEFAULT CURRENT_TIMESTAMP,
        PRIMARY KEY (device_id, environment, original_transaction_id)
      );
      INSERT OR IGNORE INTO subscription_chain_states (
        device_id, environment, original_transaction_id, tier, product_id,
        latest_transaction_id, purchase_date, expires_at, revoked_at, updated_at
      )
      SELECT device_id, COALESCE(environment, ''), original_transaction_id, tier, product_id,
             latest_transaction_id, NULL, expires_at, revoked_at, updated_at
      FROM subscription_entitlements
      WHERE original_transaction_id IS NOT NULL;
    `,
  },
  {
    id: 41,
    description: '积分规则 v2（2026-12-22）：赠分记录与体验积分流水；账本行记下受理时锁定的赠分主体',
    up: `
      ALTER TABLE quota_action_ledger ADD COLUMN grant_key TEXT;
      CREATE TABLE IF NOT EXISTS quota_grants (
        grant_key TEXT NOT NULL,
        kind TEXT NOT NULL,
        amount INTEGER NOT NULL,
        issued_at_ms INTEGER NOT NULL,
        expires_at_ms INTEGER NOT NULL,
        source_action_id TEXT,
        PRIMARY KEY (grant_key, kind)
      );
      CREATE TABLE IF NOT EXISTS quota_trial_parts (
        grant_key TEXT NOT NULL,
        period_key TEXT NOT NULL,
        action_id TEXT NOT NULL,
        amount INTEGER NOT NULL,
        status TEXT NOT NULL CHECK (status IN ('reserved', 'committed')),
        updated_at_ms INTEGER NOT NULL,
        PRIMARY KEY (grant_key, period_key, action_id)
      );
      CREATE INDEX IF NOT EXISTS idx_quota_trial_parts_stale
        ON quota_trial_parts(status, updated_at_ms);
    `,
  },
  {
    id: 42,
    description: 'AI 调用日志增加阶段耗时与图片字节数列（2026-12-22 P2-09：截图识别各阶段耗时单独落结构化列，不借正文摘要列；只含非负整数）',
    up: `
      ALTER TABLE ai_call_logs ADD COLUMN stage_ms TEXT;
      ALTER TABLE ai_call_logs ADD COLUMN image_bytes INTEGER;
    `,
  },
  {
    id: 43,
    description: '额度账本增加预留归属标记（2026-12-22 P1-02：迟到的重复释放不得删掉其他执行者用同一动作号新落的预留；存量行为空，按旧写法不校验归属）',
    up: `
      ALTER TABLE quota_action_ledger ADD COLUMN owner_token TEXT;
    `,
  },
  {
    id: 44,
    description: 'ai_call_logs 增加输出形态列（2026-12-25 Qwen 关闭思考后正文混入内部分析的调查）：正文字数、思考字数、工具调用次数。正文采集关闭时 response_summary 不落库，这几个量此前只留在内存热缓存，重启即失。三列均为整数元数据，不含任何用户内容、工具参数或习惯名',
    up: `
      ALTER TABLE ai_call_logs ADD COLUMN content_chars INTEGER;
      ALTER TABLE ai_call_logs ADD COLUMN reasoning_chars INTEGER;
      ALTER TABLE ai_call_logs ADD COLUMN tool_call_count INTEGER;
    `,
  },
  {
    id: 45,
    description: 'ai_call_logs 增加想法语义关联单候选降级计数列（2026-12-27）：quote_downgrades（目标侧引文无法回源降为 insufficient）与 missing_decision_downgrades（模型漏候选补 insufficient）。两列均为非负整数元数据，正文采集关闭时也可持久化观测，不含任何用户内容',
    up: `
      ALTER TABLE ai_call_logs ADD COLUMN quote_downgrades INTEGER;
      ALTER TABLE ai_call_logs ADD COLUMN missing_decision_downgrades INTEGER;
    `,
  },
  {
    id: 46,
    description: 'ai_call_logs 增加识图图型与无关图分类枚举列（2026-12-28）：vision_image_type 与 vision_unrelated_category。两列均为受控英文短枚举，正文采集关闭时也可持久化观测，不含任何图片内容或文字',
    up: `
      ALTER TABLE ai_call_logs ADD COLUMN vision_image_type TEXT;
      ALTER TABLE ai_call_logs ADD COLUMN vision_unrelated_category TEXT;
    `,
  },
];

function computeChecksum(sql) {
  return createHash('sha256').update(sql.trim()).digest('hex').slice(0, 16);
}

/**
 * 执行所有未应用的 migration
 * @param {import('better-sqlite3').Database} db
 * @param {{ backupFn?: () => string }} options
 */
export function runMigrations(db, { backupFn } = {}) {
  // 确保 schema_version 表存在
  db.exec(`
    CREATE TABLE IF NOT EXISTS schema_version (
      id INTEGER PRIMARY KEY AUTOINCREMENT,
      migration_id INTEGER NOT NULL UNIQUE,
      description TEXT,
      checksum TEXT NOT NULL,
      applied_at TEXT NOT NULL DEFAULT (datetime('now'))
    );
  `);

  // 获取已应用的 migration
  const applied = new Map();
  const rows = db.prepare('SELECT migration_id, checksum FROM schema_version').all();
  for (const row of rows) {
    applied.set(row.migration_id, row.checksum);
  }

  // 已应用 migration 也必须核对 checksum，避免不同分支复用同一编号时静默跳过建表。
  for (const migration of MIGRATIONS) {
    const appliedChecksum = applied.get(migration.id);
    const expectedChecksum = computeChecksum(migration.up);
    if (appliedChecksum && appliedChecksum !== expectedChecksum) {
      throw new Error(
        `Migration #${migration.id} checksum 不匹配。已应用: ${appliedChecksum}, 当前: ${expectedChecksum}。可能存在编号冲突，拒绝启动。`
      );
    }
  }

  // 检查是否需要备份（有任何新 migration 需要执行）
  const pending = MIGRATIONS.filter((m) => !applied.has(m.id));
  if (pending.length === 0) return;

  // 执行前备份
  if (backupFn) {
    const backupPath = backupFn();
    console.log(`[DB] Migration 前备份: ${backupPath}`);
  }

  // 逐个执行 pending migration
  for (const migration of pending) {
    const checksum = computeChecksum(migration.up);

    // 用事务包裹整个 migration
    const transaction = db.transaction(() => {
      db.exec(migration.up);
      db.prepare(
        'INSERT INTO schema_version (migration_id, description, checksum) VALUES (?, ?, ?)'
      ).run(migration.id, migration.description, checksum);
    });

    try {
      transaction();
      console.log(`[DB] Migration #${migration.id} 完成: ${migration.description}`);
    } catch (err) {
      throw new Error(
        `Migration #${migration.id} 失败，服务拒绝启动: ${err.message}`
      );
    }
  }

  console.log(`[DB] ${pending.length} 个 migration 全部完成`);
}

/**
 * 只读迁移校验（2026-12-19 后端优化 D2）：逐条核对已应用迁移与代码里定义的是否一致。
 * 不写任何数据，供就绪检查脚本使用。schema_version 表不存在视为未初始化。
 */
export function verifyMigrations(db) {
  const table = db.prepare("SELECT name FROM sqlite_master WHERE type = 'table' AND name = 'schema_version'").get();
  if (!table) {
    return {
      ok: false, initialized: false, applied: 0, expected: MIGRATIONS.length, latestApplied: null,
      missing: MIGRATIONS.map((migration) => migration.id), checksumMismatch: [], unknown: [],
    };
  }
  const rows = db.prepare('SELECT migration_id, checksum FROM schema_version').all();
  const applied = new Map(rows.map((row) => [Number(row.migration_id), row.checksum]));
  const known = new Set(MIGRATIONS.map((migration) => migration.id));
  const missing = [];
  const checksumMismatch = [];
  for (const migration of MIGRATIONS) {
    if (!applied.has(migration.id)) missing.push(migration.id);
    else if (applied.get(migration.id) !== computeChecksum(migration.up)) checksumMismatch.push(migration.id);
  }
  const unknown = [...applied.keys()].filter((id) => !known.has(id)).sort((a, b) => a - b);
  return {
    ok: missing.length === 0 && checksumMismatch.length === 0 && unknown.length === 0,
    initialized: true,
    applied: rows.length,
    expected: MIGRATIONS.length,
    latestApplied: Math.max(0, ...applied.keys()),
    missing,
    checksumMismatch,
    unknown,
  };
}
