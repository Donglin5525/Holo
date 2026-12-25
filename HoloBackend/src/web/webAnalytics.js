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
// 只保留投放短码，不采集完整落地链接和查询参数。
const campaignCode = (value) => typeof value === "string" && /^[a-zA-Z0-9_-]{1,48}$/.test(value) ? value : null;

export function webPlatform(ua = "") {
  if (/android/i.test(ua)) return "android";
  if (/iphone|ipod/i.test(ua)) return "iphone";
  if (/ipad|macintosh.*mobile/i.test(ua)) return "ipad";
  if (/macintosh/i.test(ua)) return "mac";
  return "other";
}

const botKeywords = ["bot", "spider", "crawl", "slurp", "bingpreview", "dns-tools", "sogou", "headlesschrome"];
const crawlerIP = /^(?:106\.8|116\.132|123\.182|124\.239|40\.77|69\.171|173\.252|69\.63|117\.147|111\.0\.4[0-9]|71\.132|8\.130)\./;
export function knownWebBot(ip, ua, keywords = botKeywords) {
  const agent = String(ua ?? "").toLowerCase();
  return crawlerIP.test(String(ip ?? "").replace(/^::ffff:/i, "")) ||
    keywords.some(keyword => agent.includes(keyword.toLowerCase()));
}

export function createWebAnalyticsStore(db, options = {}) {
  db.function("known_web_bot", { deterministic: true }, (ip, ua) => Number(knownWebBot(ip, ua)));
  const now = options.now ?? (() => new Date());
  const windowHours = Number(options.windowHours ?? 24);

  const insertHit = db.prepare(`
    INSERT INTO web_hits (kind, path, referrer, ip, user_agent, campaign, traffic_source)
    VALUES (?, ?, ?, ?, ?, ?, ?)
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
  function recordHit({ kind, path, referrer, ip, userAgent, campaign, trafficSource }) {
    if (kind === "view" && ip && recentDuplicateView.get(ip, path)) return false;
    insertHit.run(kind, path, referrer ?? null, ip ?? "", userAgent ?? null, campaignCode(campaign), campaignCode(trafficSource));
    return true;
  }

  const insertFirstSeen = db.prepare(`
    INSERT OR IGNORE INTO install_attribution (device_id, ip)
    VALUES (?, ?)
  `);
  const recentDownloadHit = db.prepare(`
    SELECT id FROM web_hits
    WHERE kind = 'download' AND ip = ? AND NOT known_web_bot(ip, user_agent)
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

  // 北京自然日，访问和下载使用同一批爬虫规则。历史设备归因保留原判定。
  function summary({ botUAs = botKeywords } = {}) {
    const bots = botUAs.map((b) => '%' + b.toLowerCase() + '%');
    const notBot = ["NOT known_web_bot(ip, '')", ...bots.map(() => "lower(coalesce(user_agent,'')) NOT LIKE ?")].join(" AND ");
    const dailyViews = db.prepare(`
      SELECT date(created_at, '+8 hours') AS day, COUNT(*) AS views
      FROM web_hits WHERE kind = 'view' AND ${notBot}
      GROUP BY day ORDER BY day
    `).all(...bots);
    const downloads = db.prepare(`
      SELECT date(created_at, '+8 hours') AS day, COUNT(*) AS clicks
      FROM web_hits WHERE kind = 'download' AND ${notBot} GROUP BY day ORDER BY day
    `).all(...bots);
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
      SELECT date(first_seen_at, '+8 hours') AS day, COUNT(*) AS devices
      FROM install_attribution WHERE install_source = 'web' GROUP BY day ORDER BY day DESC LIMIT 30
    `).all();
    return { dailyViews, downloads, referrers, installs, webInstalls };
  }

  return { recordHit, attributeDevice, summary };
}
