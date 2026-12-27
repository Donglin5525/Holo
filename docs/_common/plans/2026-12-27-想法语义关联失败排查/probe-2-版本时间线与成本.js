// 只读探针 2：prompt 版本切换时间线 + 失败调用的 token 消耗（不含用户内容）
const Database = require("better-sqlite3");
const db = new Database("/data/holo-backend.db", { readonly: true });
const since = new Date(Date.now() - 14 * 864e5).toISOString();
const P = "thought_semantic_relate_v1";
const failed = "error_message IS NOT NULL AND error_message <> ''";
console.log("=== prompt_version × day (UTC): n / failed ===");
for (const r of db.prepare(`SELECT prompt_version v, substr(created_at,1,10) d, COUNT(*) n,
    SUM(CASE WHEN ${failed} THEN 1 ELSE 0 END) failed
    FROM ai_call_logs WHERE created_at >= ? AND purpose = ? GROUP BY v, d ORDER BY d, v`).all(since, P)) console.log(JSON.stringify(r));
console.log("=== tokens: failed vs ok (sum / avg per call) — completion tokens are the cost driver ===");
for (const r of db.prepare(`SELECT CASE WHEN ${failed} THEN 'failed' ELSE 'ok' END s, COUNT(*) n,
    SUM(prompt_tokens) pt, SUM(completion_tokens) ct, AVG(prompt_tokens) apt, AVG(completion_tokens) act
    FROM ai_call_logs WHERE created_at >= ? AND purpose = ? GROUP BY s`).all(since, P)) console.log(JSON.stringify(r));
console.log("=== failure class by prompt_version (current picture) ===");
const rows = db.prepare(`SELECT prompt_version v, error_message e FROM ai_call_logs
    WHERE created_at >= ? AND purpose = ? AND ${failed}`).all(since, P);
const norm = (s) => { try { return JSON.parse(s).code || String(s).slice(0, 40); } catch { return String(s).replace(/\d+/g, "N").slice(0, 40); } };
const agg = {};
for (const r of rows) { const k = r.v + " | " + norm(r.e); agg[k] = (agg[k] || 0) + 1; }
for (const [k, n] of Object.entries(agg).sort((a, b) => b[1] - a[1])) console.log(n, "|", k);
