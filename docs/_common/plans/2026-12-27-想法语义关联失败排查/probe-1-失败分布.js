// 只读探针：生产 ai_call_logs 里想法语义关联的失败分布（不含用户内容；错误信息只输出归一化模式）
const Database = require("better-sqlite3");
const db = new Database("/data/holo-backend.db", { readonly: true });
const since = new Date(Date.now() - 14 * 864e5).toISOString();
const P = "thought_semantic_relate_v1";
const failed = "error_message IS NOT NULL AND error_message <> ''";
console.log("=== by day (UTC): total | failed | failed>=8s | max duration ms ===");
for (const r of db.prepare(`SELECT substr(created_at,1,10) d, COUNT(*) n,
    SUM(CASE WHEN ${failed} THEN 1 ELSE 0 END) failed,
    SUM(CASE WHEN ${failed} AND duration_ms >= 8000 THEN 1 ELSE 0 END) failed_ge8s,
    MAX(duration_ms) maxms
    FROM ai_call_logs WHERE created_at >= ? AND purpose = ? GROUP BY d ORDER BY d`).all(since, P)) console.log(JSON.stringify(r));
console.log("=== provider / model / prompt_type / prompt_version (last 14d) ===");
for (const r of db.prepare(`SELECT provider, model, prompt_type, prompt_version, COUNT(*) n,
    SUM(CASE WHEN ${failed} THEN 1 ELSE 0 END) failed
    FROM ai_call_logs WHERE created_at >= ? AND purpose = ? GROUP BY provider, model, prompt_type, prompt_version ORDER BY n DESC`).all(since, P)) console.log(JSON.stringify(r));
console.log("=== failure classes (error_message normalized: uuid->U, digits->N; first 90 chars) ===");
const rows = db.prepare(`SELECT error_message e, duration_ms ms, model m FROM ai_call_logs
    WHERE created_at >= ? AND purpose = ? AND ${failed}`).all(since, P);
const norm = (s) => String(s).replace(/[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}/g, "U").replace(/\d+/g, "N").slice(0, 90);
const agg = {};
for (const r of rows) { const k = norm(r.e); (agg[k] ??= { n: 0, ms: [], models: new Set() }); agg[k].n++; agg[k].ms.push(r.ms || 0); agg[k].models.add(r.m); }
for (const [k, v] of Object.entries(agg).sort((a, b) => b[1].n - a[1].n).slice(0, 12)) {
  v.ms.sort((a, b) => a - b);
  console.log(v.n, "| median", v.ms[Math.floor(v.ms.length / 2)], "ms | max", v.ms[v.ms.length - 1], "ms |", [...v.models].join(","), "|", k);
}
console.log("failures with error_message:", rows.length);
console.log("=== duration buckets: succeeded vs failed (ms) ===");
for (const r of db.prepare(`SELECT CASE WHEN ${failed} THEN 'failed' ELSE 'ok' END s,
    CASE WHEN duration_ms < 3000 THEN '<3s' WHEN duration_ms < 6000 THEN '3-6s' WHEN duration_ms < 9000 THEN '6-9s' WHEN duration_ms < 12000 THEN '9-12s' ELSE '>=12s' END b,
    COUNT(*) n FROM ai_call_logs WHERE created_at >= ? AND purpose = ? GROUP BY s, b ORDER BY s, b`).all(since, P)) console.log(JSON.stringify(r));
