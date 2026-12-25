export function createEntitlementResolver({
  entitlementStore,
  acceptanceStore,
  appleDeviceLinkStore = null,
}) {
  return {
    resolve(deviceId, sharingGeneration = null) {
      const acceptance = acceptanceStore.get(deviceId);
      if (acceptance) {
        return {
          tier: acceptance.tier,
          isPlusActive: acceptance.tier === "plus",
          productId: null,
          expiresAt: null,
          source: "acceptance",
          acceptanceMode: acceptance.tier,
          usageSubjectId: `acceptance:${deviceId}:${acceptance.tier}`,
        };
      }

      const verified = entitlementStore.get(deviceId);
      if (verified.isPlusActive) {
        return {
          ...verified,
          source: "backend",
          acceptanceMode: "followPurchase",
          usageSubjectId: `purchase:${deviceId}`,
        };
      }

      if (appleDeviceLinkStore && typeof entitlementStore.getBestActiveByDeviceIds === "function") {
        const appleSub = appleDeviceLinkStore.getAppleSub(deviceId, sharingGeneration);
        if (appleSub) {
          const linkedDeviceIds = appleDeviceLinkStore.listDeviceIdsByAppleSub(appleSub);
          const shared = entitlementStore.getBestActiveByDeviceIds(linkedDeviceIds);
          if (shared?.isPlusActive) {
            const { ownerDeviceId, ...entitlementFields } = shared;
            return {
              ...entitlementFields,
              source: "backend",
              acceptanceMode: "followPurchase",
              usageSubjectId: `purchase:${ownerDeviceId}`,
            };
          }
        }
      }

      return {
        ...verified,
        source: "backend",
        acceptanceMode: "followPurchase",
        usageSubjectId: `purchase:${deviceId}`,
      };
    },
  };
}
