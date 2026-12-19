/**
 * Apple 账号与设备绑定表（apple_device_links）：
 * 用于打通同一 Apple ID 下 iPhone / iPad / Mac 的跨端 Plus 会员权益共享。
 *
 * 写入代次（B1c，2026-12-19）：同一设备上「A 绑定 → 退出 → B 登录」时，A 的绑定请求
 * 可能在网络上迟到，晚于 B 的写入才到达服务端。无条件 upsert 会让设备最终绑回 A，
 * B 因此继承 A 的会员。新客户端每个写请求带单调递增的 generation，服务端只接受
 * 比已记录水位更新的写入；迟到的旧代次写入被拒（stale），不落库。
 *
 * 水位表 apple_device_link_generations 由正式迁移创建（迁移编号归 AI1）。表尚不存在时
 * （迁移未落地 / 旧库）条件写入自动退化为旧行为——本文件对旧调用方零变化。
 */

/**
 * 水位表建表语句的唯一真源：迁移文件（AI1 落编号）与测试建表都引用这一份，防止两处不一致。
 * 增量兼容：新表、不改既有表、旧代码不读它。
 */
export const APPLE_DEVICE_LINK_GENERATION_TABLE_DDL = `
  CREATE TABLE IF NOT EXISTS apple_device_link_generations (
    device_id TEXT PRIMARY KEY,
    generation INTEGER NOT NULL,
    updated_at TEXT NOT NULL DEFAULT CURRENT_TIMESTAMP
  );
`;

export function createAppleDeviceLinkStore(db) {
  const upsertStatement = db.prepare(`
    INSERT INTO apple_device_links (device_id, apple_sub, linked_at, updated_at)
    VALUES (?, ?, CURRENT_TIMESTAMP, CURRENT_TIMESTAMP)
    ON CONFLICT(device_id) DO UPDATE SET
      apple_sub = excluded.apple_sub,
      updated_at = CURRENT_TIMESTAMP
  `);

  const unlinkStatement = db.prepare(`
    DELETE FROM apple_device_links WHERE device_id = ?
  `);

  const getSubStatement = db.prepare(`
    SELECT apple_sub FROM apple_device_links WHERE device_id = ?
  `);

  const listDevicesStatement = db.prepare(`
    SELECT device_id FROM apple_device_links
    WHERE apple_sub = ?
    ORDER BY updated_at DESC
  `);

  const removeBySubStatement = db.prepare(`
    DELETE FROM apple_device_links WHERE apple_sub = ?
  `);

  const GENERATION_TABLE = "apple_device_link_generations";

  // 水位表语句必须惰性预编译：迁移落地前表不存在，构造时就 prepare 会让
  // SQLite 解析表名报错、整个服务启动失败。确认表已建出后才编译并复用。
  let getGenerationStatement = null;
  let upsertGenerationStatement = null;

  /// 读取设备的代次水位与当前绑定账号
  function linkState(deviceId) {
    const row = getGenerationStatement.get(deviceId);
    return { generation: row ? Number(row.generation) : null, appleSub: getSubStatement.get(deviceId)?.apple_sub ?? null };
  }

  // 水位读写与绑定表写入必须在同一事务里，否则两个并发写之间会留下「水位已过、绑定未换」的窗口
  const linkIfNewerTransaction = db.transaction((deviceId, appleSub, generation) => {
    const state = linkState(deviceId);
    if (isStaleLink(state, generation, appleSub)) {
      return { applied: false, stale: true, currentGeneration: state.generation };
    }
    // 同代次同账号 = 上一次写入的响应在路上丢了、客户端原样重发：幂等成功，不重复写
    if (generation === state.generation && state.appleSub === appleSub) {
      return { applied: true, stale: false, currentGeneration: state.generation };
    }
    // 水位行不存在（该设备从未经条件写入）视作 0：任何正代次都更新
    upsertGenerationStatement.run(deviceId, generation);
    upsertStatement.run(deviceId, appleSub);
    return { applied: true, stale: false, currentGeneration: generation };
  });

  // 解绑同样推进水位：解绑之后迟到的旧绑定会被 linkIfNewer 拒掉，共享权益不会复活
  const unlinkIfNewerTransaction = db.transaction((deviceId, generation) => {
    const state = linkState(deviceId);
    // 旧代次：之后已有更新的写入，不得回退。同代次但仍有绑定：该代次属于绑定而非解绑，不得删
    if (state.generation != null && (generation < state.generation || (generation === state.generation && state.appleSub))) {
      return { applied: false, stale: true, currentGeneration: state.generation };
    }
    // 同代次且已无绑定 = 上一次解绑的响应丢了、客户端原样重发：幂等成功
    if (generation === state.generation) {
      return { applied: true, stale: false, currentGeneration: state.generation };
    }
    upsertGenerationStatement.run(deviceId, generation);
    unlinkStatement.run(deviceId);
    return { applied: true, stale: false, currentGeneration: generation };
  });

  /// 水位表是否已由迁移建出。否定结果不缓存：迁移在进程启动早期完成，但测试与
  /// 灰度环境可能在建库之后才补表，每次绑定写入重查一次的代价可以忽略。
  let generationTableConfirmed = false;
  function hasGenerationTable() {
    if (generationTableConfirmed) return true;
    const row = db.prepare(
      `SELECT name FROM sqlite_master WHERE type = 'table' AND name = ?`,
    ).get(GENERATION_TABLE);
    if (!row) return false;
    getGenerationStatement = db.prepare(`
      SELECT generation FROM ${GENERATION_TABLE} WHERE device_id = ?
    `);
    upsertGenerationStatement = db.prepare(`
      INSERT INTO ${GENERATION_TABLE} (device_id, generation, updated_at)
      VALUES (?, ?, CURRENT_TIMESTAMP)
      ON CONFLICT(device_id) DO UPDATE SET
        generation = excluded.generation,
        updated_at = CURRENT_TIMESTAMP
    `);
    generationTableConfirmed = true;
    return true;
  }

  /// 迟到判定：代次比设备已记录的旧；或代次相同但账号不同（同一次登录不可能换账号）
  function isStaleLink(state, generation, appleSub) {
    if (state.generation == null) return false;
    return generation < state.generation || (generation === state.generation && state.appleSub !== appleSub);
  }

  return {
    link(deviceId, appleSub) {
      if (!deviceId || !appleSub) return;
      upsertStatement.run(deviceId, appleSub);
    },

    unlink(deviceId) {
      if (!deviceId) return;
      unlinkStatement.run(deviceId);
    },

    getAppleSub(deviceId, expectedGeneration = null) {
      if (!deviceId) return null;
      // 旧客户端无头，沿用原逻辑。新版只有已确认的绑定代次才能使用共享权益。
      if (expectedGeneration != null) {
        if (!hasGenerationTable() || !Number.isSafeInteger(expectedGeneration) || expectedGeneration < 1) return null;
        const state = linkState(deviceId);
        return state.generation === expectedGeneration ? state.appleSub : null;
      }
      const row = getSubStatement.get(deviceId);
      return row?.apple_sub ?? null;
    },

    listDeviceIdsByAppleSub(appleSub) {
      if (!appleSub) return [];
      return listDevicesStatement.all(appleSub).map((row) => row.device_id);
    },

    removeByAppleSub(appleSub) {
      if (!appleSub) return;
      removeBySubStatement.run(appleSub);
    },

    /**
     * 带写入代次的绑定。generation 为 null（旧客户端）或水位表未建出时按旧行为无条件写入。
     * 返回 { applied, stale, currentGeneration }：stale 表示该写入的代次不比设备已记录的更新，已拒绝。
     */
    linkIfNewer(deviceId, appleSub, generation) {
      if (!deviceId || !appleSub) {
        return { applied: false, stale: false, currentGeneration: null };
      }
      if (!Number.isInteger(generation) || generation < 1 || !hasGenerationTable()) {
        upsertStatement.run(deviceId, appleSub);
        return { applied: true, stale: false, currentGeneration: null };
      }
      return linkIfNewerTransaction(deviceId, appleSub, generation);
    },

    /// 带写入代次的解绑，语义同 linkIfNewer。未传 generation 时保持旧的无条件删除。
    unlinkIfNewer(deviceId, generation) {
      if (!deviceId) return { applied: true, stale: false, currentGeneration: null };
      if (!Number.isInteger(generation) || generation < 1 || !hasGenerationTable()) {
        unlinkStatement.run(deviceId);
        return { applied: true, stale: false, currentGeneration: null };
      }
      return unlinkIfNewerTransaction(deviceId, generation);
    },
  };
}
