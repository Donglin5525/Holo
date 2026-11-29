// 官网流量统计与下载来源归因（2026-11-30）。
//
// 数据流：官网「下载」按钮点击 → POST /v1/web/hit（记录 IP+UA）→ 用户去 App Store 下载
// → 首次启动 App → /v1/auth/device/session 签发会话时 attributeDevice() 以「新设备」为
// 触发点，查同 IP 时间窗内是否有下载点击，有则标 install_source='web'。
//
// 模糊匹配口径（东林拍板方向）：浏览器与 App 的 UA 必然不同，可对上的是 IP + 时间窗
// （默认 24h，HOLO_WEB_ATTRIBUTION_WINDOW_HOURS 可调）。同家庭/办公网很准，换网络漏计、
// 共享出口网偶有误判——定位是方向性统计，不做计费依据。

const VIEW_DEDUPE_MINUTES = 10;

export function createWebAnalyticsStore(db, options = {}) {
  const now = options.now ?? (() => new Date());
  const windowHours = Number(options.windowHours ?? 24);

  const insertHit = db.prepare(`
    INSERT INTO web_hits (kind, path, referrer, ip, user_agent)
    VALUES (?, ?, ?, ?, ?)
  `);
  const recentDuplicateView = db.prepare(`
    SELECT id FROM web_hits
    WHERE kind = 'view' AND ip = ? AND path = ?
      AND created_at >= datetime('now', '-${VIEW_DEDUPE_MINUTES} minutes')
    LIMIT 1
  `);

  /**
   * 记录一条官网埋点。view 按 IP+路径 10 分钟去重（防刷新刷表），download 全记。
   * @returns {boolean} 是否真正入库
   */
  function recordHit({ kind, path, referrer, ip, userAgent }) {
    if (kind === "view" && ip && recentDuplicateView.get(ip, path)) return false;
    insertHit.run(kind, path, referrer ?? null, ip ?? "", userAgent ?? null);
    return true;
  }

  const insertFirstSeen = db.prepare(`
    INSERT OR IGNORE INTO install_attribution (device_id, ip)
    VALUES (?, ?)
  `);
  const recentDownloadHit = db.prepare(`
    SELECT id FROM web_hits
    WHERE kind = 'download' AND ip = ?
      AND created_at >= datetime('now', '-' || ? || ' hours')
    ORDER BY id DESC LIMIT 1
  `);
  const stampSource = db.prepare(`
    UPDATE install_attribution
    SET install_source = 'web', matched_hit_id = ?, matched_at = ?
    WHERE device_id = ?
  `);

  /**
   * 设备首次联网时判定来源。只在 install_attribution 里第一次出现该设备时判定一次，
   * 之后重复调用（会话续期）不再改动。
   * @returns {'web'|'unknown'|null} null = 该设备之前已见过，本次未判定
   */
  function attributeDevice(deviceId, ip) {
    const info = insertFirstSeen.run(deviceId, ip ?? "");
    if (info.changes === 0) return null;
    if (!ip) return "unknown";
    const hit = recentDownloadHit.get(ip, String(windowHours));
    if (!hit) return "unknown";
    stampSource.run(hit.id, now().toISOString(), deviceId);
    return "web";
  }

  /** 报表：官网流量概览 + 归因装机数。botUAs 过滤已知爬虫 UA 关键词。 */
  function summary({ botUAs = ["bot", "spider", "crawl", "slurp", "bingpreview", "dns-tools"] } = {}) {
    const bots = botUAs.map((b) => `%${b.toLowerCase()}%`);
    const notBot = `(user_agent IS NULL OR (${bots.map(() => "lower(user_agent) NOT LIKE ?").join(" AND ")}))`;
    const dailyViews = db.prepare(`
      SELECT substr(created_at, 1, 10) AS day, COUNT(*) AS views
      FROM web_hits WHERE kind = 'view' AND ${notBot}
      GROUP BY day ORDER BY day
    `).all(...bots);
    const downloads = db.prepare(`
      SELECT substr(created_at, 1, 10) AS day, COUNT(*) AS clicks
      FROM web_hits WHERE kind = 'download' GROUP BY day ORDER BY day
    `).all();
    const referrers = db.prepare(`
      SELECT COALESCE(NULLIF(referrer, ''), '(direct)') AS referrer, COUNT(*) AS hits
      FROM web_hits WHERE kind = 'view' AND ${notBot}
      GROUP BY referrer ORDER BY hits DESC LIMIT 10
    `).all(...bots);
    const installs = db.prepare(`
      SELECT install_source, COUNT(*) AS devices
      FROM install_attribution GROUP BY install_source
    `).all();
    const webInstalls = db.prepare(`
      SELECT substr(first_seen_at, 1, 10) AS day, COUNT(*) AS devices
      FROM install_attribution WHERE install_source = 'web' GROUP BY day ORDER BY day DESC LIMIT 30
    `).all();
    return { dailyViews, downloads, referrers, installs, webInstalls };
  }

  return { recordHit, attributeDevice, summary };
}
