import { formatLocalTimestamp } from "../time.js";

export function renderAdminLogsPage({ logs, token, notice = null, error = null }) {
  const rows = logs
    .map((log) => {
      const detailHref = `/v1/admin/logs/${encodeURIComponent(log.id)}?token=${encodeURIComponent(token)}`;
      const isAsr = log.type === 'asr.transcriptions' || log.purpose === 'asr_transcription';
      return `
        <article class="log${isAsr ? ' asr-log' : ''}">
          <header>
            <strong>${isAsr ? '🎤 ASR' : escapeHtml(log.purpose)} / ${escapeHtml(log.model)}</strong>
            <span class="status ${escapeHtml(log.status)}">${escapeHtml(log.status)}</span>
            ${isAsr ? '<span class="asr-badge">ASR</span>' : ''}
          </header>
          <dl>
            <div><dt>Time</dt><dd>${escapeHtml(formatLocalTimestamp(log.startedAt))}</dd></div>
            <div><dt>Duration</dt><dd>${log.durationMs == null ? "pending" : `${log.durationMs}ms`}</dd></div>
            <div><dt>Provider</dt><dd>${escapeHtml(log.provider)}</dd></div>
            <div><dt>Device</dt><dd>${escapeHtml(log.deviceId)}</dd></div>
            ${!isAsr ? `<div><dt>Stream</dt><dd>${log.stream ? "true" : "false"}</dd></div>` : ''}
            ${isAsr && log.asrFileType ? `<div><dt>音频格式</dt><dd>${escapeHtml(log.asrFileType)}</dd></div>` : ''}
            ${isAsr && log.asrResultLength != null ? `<div><dt>转写长度</dt><dd>${log.asrResultLength} 字</dd></div>` : ''}
            <div><dt>Error</dt><dd>${escapeHtml(log.errorCode ?? log.error?.code ?? "-")}</dd></div>
            ${!isAsr ? renderCallMeta(log) : ''}
          </dl>
          ${log.detailUnavailable ? '<p class="notice">历史详情不可用：该记录产生于旧版日志策略，只保留时间、类型、耗时与用量。</p>' : ''}
          <details>
            <summary>查看元数据（请求 / 响应）</summary>
            <section class="snippet">
              <h2>Request 元数据</h2>
              <pre>${escapeHtml(JSON.stringify(log.request ?? null, null, 2))}</pre>
            </section>
            <section class="snippet">
              <h2>Response 元数据</h2>
              <pre>${escapeHtml(JSON.stringify(log.response ?? log.error ?? null, null, 2))}</pre>
            </section>
          </details>
          <a href="${detailHref}">Open JSON detail</a>
        </article>
      `;
    })
    .join("");

  return `<!doctype html>
<html lang="zh-CN">
<head>
  <meta charset="utf-8">
  <meta name="viewport" content="width=device-width, initial-scale=1">
  <meta http-equiv="refresh" content="10">
  <title>Holo Admin Logs</title>
  <style>
    :root { color-scheme: light dark; font-family: -apple-system, BlinkMacSystemFont, "Segoe UI", sans-serif; }
    body { margin: 0; padding: 24px; background: #f7f7f5; color: #1f2933; }
    main { max-width: 1040px; margin: 0 auto; }
    nav { display: flex; gap: 12px; align-items: center; margin-bottom: 20px; }
    nav a { color: #0967d2; text-decoration: none; padding: 8px 10px; border-radius: 8px; }
    nav a.active { background: #dbeafe; color: #1d4ed8; }
    h1 { margin: 0 0 6px; font-size: 24px; letter-spacing: 0; }
    p { margin: 0 0 18px; color: #52606d; }
    .toolbar { display: flex; justify-content: space-between; align-items: center; gap: 16px; margin-bottom: 16px; }
    .toolbar p { margin: 0; }
    .panel { background: #fff; border: 1px solid #d9e2ec; border-radius: 8px; padding: 16px; margin: 16px 0; }
    .panel h2 { margin: 0 0 12px; font-size: 16px; letter-spacing: 0; }
    form { display: grid; gap: 12px; }
    label { display: grid; gap: 6px; font-size: 13px; color: #52606d; }
    textarea, select { border: 1px solid #bcccdc; border-radius: 8px; padding: 10px 12px; font: inherit; background: #fff; color: #1f2933; }
    textarea { min-height: 72px; resize: vertical; }
    button { width: fit-content; height: 38px; border: 0; border-radius: 8px; padding: 0 14px; background: #0967d2; color: #fff; font: inherit; cursor: pointer; }
    .notice { padding: 10px 12px; border-radius: 8px; background: #d3f9d8; color: #1b5e20; }
    .error-message { padding: 10px 12px; border-radius: 8px; background: #ffdddd; color: #8a1c1c; }
    .log { background: #fff; border: 1px solid #d9e2ec; border-radius: 8px; padding: 16px; margin: 12px 0; }
    header { display: flex; justify-content: space-between; gap: 12px; align-items: center; }
    h2 { font-size: 13px; margin: 0 0 6px; color: #52606d; letter-spacing: 0; }
    .status { border-radius: 999px; padding: 3px 9px; font-size: 12px; background: #e4e7eb; }
    .status.success { background: #d3f9d8; color: #1b5e20; }
    .status.error { background: #ffdddd; color: #8a1c1c; }
    .asr-badge { border-radius: 999px; padding: 3px 9px; font-size: 12px; background: #fff3cd; color: #856404; }
    .asr-log { border-left: 3px solid #ffc107; }
    dl { display: grid; grid-template-columns: repeat(auto-fit, minmax(160px, 1fr)); gap: 10px 18px; margin: 14px 0; }
    dt { font-size: 12px; color: #7b8794; }
    dd { margin: 3px 0 0; overflow-wrap: anywhere; }
    pre { white-space: pre-wrap; overflow-wrap: anywhere; margin: 0 0 12px; padding: 10px 12px; border-radius: 8px; background: #f0f4f8; color: #1f2933; font: 13px/1.45 ui-monospace, SFMono-Regular, Menlo, monospace; }
    summary { cursor: pointer; color: #0967d2; margin: 8px 0 12px; }
    a { color: #0967d2; text-decoration: none; }
    .logout { margin-left: 10px; }
    a:hover { text-decoration: underline; }
    @media (prefers-color-scheme: dark) {
      body { background: #111827; color: #e5e7eb; }
      p { color: #9ca3af; }
      .panel, .log { background: #1f2937; border-color: #374151; }
      dt { color: #9ca3af; }
      h2, label { color: #9ca3af; }
      textarea, select { background: #111827; border-color: #4b5563; color: #e5e7eb; }
      pre { background: #111827; color: #e5e7eb; }
      a, nav a, summary { color: #93c5fd; }
      nav a.active { background: #1e3a8a; color: #bfdbfe; }
    }
  </style>
</head>
<body>
  <main>
    <nav>
      <a class="active" href="/admin/logs">Logs</a>
      <a href="/admin/prompts">Prompts</a>
      <a href="/admin/reports">举报</a>
      <a href="/admin/ai-metrics">AI 指标</a>
      <a href="/admin/feature-flags">功能开关</a>
      <a href="/admin/entitlements">权益管理</a>
      <a href="/admin/feedback">用户反馈</a>
      <a href="/admin/logout">退出</a>
    </nav>
    <h1>Holo Admin Logs</h1>
    <div class="toolbar" style="display:flex;align-items:center;gap:12px;">
      <p style="margin:0;">最近 AI / ASR 调用日志。页面每 10 秒自动刷新，时间按 UTC+8 展示，日志已持久化到 SQLite。日志只保留元数据（条数、长度、用量、结束原因、错误码），不保存对话正文。</p>
      <button onclick="location.reload()" style="padding:6px 16px;border:1px solid #4b5563;border-radius:6px;background:#1f2937;color:#e5e7eb;cursor:pointer;font-size:13px;">刷新</button>
    </div>
    ${renderNotice(notice, error)}
    <section class="panel">
      <h2>测试 AI 调用</h2>
      <form method="post" action="/admin/test-chat">
        <label>
          Purpose
          <select name="purpose">
            <option value="chat">chat</option>
            <option value="intent">intent</option>
            <option value="insight">insight</option>
          </select>
        </label>
        <label>
          Message
          <textarea name="message" maxlength="2000" required>午饭35</textarea>
        </label>
        <button type="submit">发送测试调用</button>
      </form>
    </section>
    ${rows || '<section class="panel"><p>暂无日志。可以先发送一条测试调用，或在 App 里触发一次 AI 请求。</p></section>'}
  </main>
</body>
</html>`;
}

export function renderAdminLoginPage({ error = null } = {}) {
  return `<!doctype html>
<html lang="zh-CN">
<head>
  <meta charset="utf-8">
  <meta name="viewport" content="width=device-width, initial-scale=1">
  <title>Holo Admin Login</title>
  <style>
    :root { color-scheme: light dark; font-family: -apple-system, BlinkMacSystemFont, "Segoe UI", sans-serif; }
    body { margin: 0; min-height: 100vh; display: grid; place-items: center; background: #f7f7f5; color: #1f2933; }
    main { width: min(360px, calc(100vw - 40px)); }
    h1 { margin: 0 0 18px; font-size: 24px; letter-spacing: 0; }
    form { display: grid; gap: 14px; }
    label { display: grid; gap: 6px; font-size: 14px; color: #52606d; }
    input { height: 42px; border: 1px solid #bcccdc; border-radius: 8px; padding: 0 12px; font: inherit; background: #fff; color: #1f2933; }
    button { height: 42px; border: 0; border-radius: 8px; background: #0967d2; color: #fff; font: inherit; cursor: pointer; }
    .error { margin: 0 0 14px; color: #b91c1c; }
    @media (prefers-color-scheme: dark) {
      body { background: #111827; color: #e5e7eb; }
      label { color: #9ca3af; }
      input { background: #1f2937; border-color: #4b5563; color: #e5e7eb; }
    }
  </style>
</head>
<body>
  <main>
    <h1>Holo Admin</h1>
    ${error ? `<p class="error">${escapeHtml(error)}</p>` : ""}
    <form method="post" action="/admin/login">
      <label>
        账号
        <input name="username" autocomplete="username" required>
      </label>
      <label>
        密码
        <input name="password" type="password" autocomplete="current-password" required>
      </label>
      <button type="submit">登录</button>
    </form>
  </main>
</body>
</html>`;
}

export function escapeHtml(value) {
  return String(value)
    .replaceAll("&", "&amp;")
    .replaceAll("<", "&lt;")
    .replaceAll(">", "&gt;")
    .replaceAll('"', "&quot;")
    .replaceAll("'", "&#39;");
}

function renderNotice(notice, error) {
  if (error === "message_required") {
    return '<p class="error-message">请输入测试消息。</p>';
  }

  if (error === "test_failed") {
    return '<p class="error-message">测试调用失败，已记录错误日志。请检查模型配置或 API Key。</p>';
  }

  if (notice === "test_sent") {
    return '<p class="notice">测试调用已发送，最新日志在下方。</p>';
  }

  return "";
}

/** 一行排障元数据：消息条数与角色、输入输出长度、结束原因。值均来自日志的安全投影。 */
function renderCallMeta(log) {
  const request = log.request ?? {};
  const response = log.response ?? {};
  const usage = log.usage;
  const cells = [
    ['消息', request.messageCount != null
      ? `${request.messageCount} 条（${(request.messageRoles ?? []).join('/')}）`
      : null],
    ['输入长度', request.contentLength ?? null],
    ['输出长度', response.contentLength ?? null],
    ['结束原因', response.finishReason ?? null],
    ['Token', usage && (usage.promptTokens != null || usage.completionTokens != null)
      ? `入 ${usage.promptTokens ?? '-'} / 出 ${usage.completionTokens ?? '-'}`
      : null],
  ];
  return cells
    .filter(([, value]) => value != null)
    .map(([label, value]) => `<div><dt>${escapeHtml(label)}</dt><dd>${escapeHtml(String(value))}</dd></div>`)
    .join("");
}

/**
 * 后台测试聊天的结果页：模型输出直接回给管理员（业务响应），日志侧只留元数据。
 * 失败时只展示受控错误码，不回显异常原文。
 */
export function renderAdminTestChatResultPage({ purpose, message, responseText, errorCode, logId }) {
  const sharedStyles = `
    :root { color-scheme: light dark; font-family: -apple-system, BlinkMacSystemFont, "Segoe UI", sans-serif; }
    body { margin: 0; padding: 24px; background: #f7f7f5; color: #1f2933; }
    main { max-width: 760px; margin: 0 auto; }
    nav { display: flex; gap: 12px; align-items: center; margin-bottom: 20px; }
    nav a { color: #0967d2; text-decoration: none; padding: 8px 10px; border-radius: 8px; }
    nav a.active { background: #dbeafe; color: #1d4ed8; }
    h1 { margin: 0 0 6px; font-size: 22px; letter-spacing: 0; }
    p { margin: 0 0 18px; color: #52606d; }
    .panel { background: #fff; border: 1px solid #d9e2ec; border-radius: 8px; padding: 16px; margin: 16px 0; }
    .panel h2 { margin: 0 0 12px; font-size: 16px; letter-spacing: 0; }
    .notice { padding: 10px 12px; border-radius: 8px; background: #d3f9d8; color: #1b5e20; }
    .error-message { padding: 10px 12px; border-radius: 8px; background: #ffdddd; color: #8a1c1c; }
    pre { white-space: pre-wrap; overflow-wrap: anywhere; margin: 0; padding: 10px 12px; border-radius: 8px; background: #f0f4f8; color: #1f2933; font: 13px/1.45 ui-monospace, SFMono-Regular, Menlo, monospace; }
    a { color: #0967d2; text-decoration: none; }
    a:hover { text-decoration: underline; }
    @media (prefers-color-scheme: dark) {
      body { background: #111827; color: #e5e7eb; }
      p { color: #9ca3af; }
      .panel { background: #1f2937; border-color: #374151; }
      pre { background: #111827; color: #e5e7eb; }
      a, nav a { color: #93c5fd; }
      nav a.active { background: #1e3a8a; color: #bfdbfe; }
    }
  `;
  const status = errorCode
    ? `<p class="error-message">测试调用失败：${escapeHtml(errorCode)}。日志只记录了错误码，未保存本次输入与模型输出。</p>`
    : (logId
      ? `<p class="notice">调用完成。日志 ${escapeHtml(String(logId))} 只记录元数据（条数、长度、用量），未保存本次输入与模型输出。</p>`
      : '<p class="notice">调用完成。</p>');
  return `<!doctype html>
<html lang="zh-CN">
<head>
  <meta charset="utf-8">
  <meta name="viewport" content="width=device-width, initial-scale=1">
  <title>Holo Admin 测试调用结果</title>
  <style>${sharedStyles}</style>
</head>
<body>
  <main>
    <nav>
      <a class="active" href="/admin/logs">Logs</a>
      <a href="/admin/prompts">Prompts</a>
      <a href="/admin/ai-metrics">AI 指标</a>
      <a href="/admin/feature-flags">功能开关</a>
      <a href="/admin/entitlements">权益管理</a>
      <a href="/admin/feedback">用户反馈</a>
      <a href="/admin/logout">退出</a>
    </nav>
    <h1>测试调用结果</h1>
    ${status}
    <section class="panel">
      <h2>输入（purpose：${escapeHtml(purpose)}）</h2>
      <pre>${escapeHtml(message)}</pre>
    </section>
    <section class="panel">
      <h2>模型输出</h2>
      <pre>${escapeHtml(responseText ?? "（无输出）")}</pre>
    </section>
    <p><a href="/admin/logs">返回日志列表</a></p>
  </main>
</body>
</html>`;
}
