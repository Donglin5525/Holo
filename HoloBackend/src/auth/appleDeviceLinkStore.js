/**
 * Apple 账号与设备绑定表（apple_device_links）：
 * 用于打通同一 Apple ID 下 iPhone / iPad / Mac 的跨端 Plus 会员权益共享。
 */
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

  return {
    link(deviceId, appleSub) {
      if (!deviceId || !appleSub) return;
      upsertStatement.run(deviceId, appleSub);
    },

    unlink(deviceId) {
      if (!deviceId) return;
      unlinkStatement.run(deviceId);
    },

    getAppleSub(deviceId) {
      if (!deviceId) return null;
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
  };
}
