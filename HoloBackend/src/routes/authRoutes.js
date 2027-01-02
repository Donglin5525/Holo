import { randomBytes } from "node:crypto";
import { createErrorResponse, describeError, GatewayError } from "../errors.js";

export function registerAuthRoutes(app, deps) {
  const {
    config,
    holoSessionService,
    appleIdentityVerifier,
    appleDeviceLinkService,
    appleDeviceLinkStore,
    appleRevokeService,
    appleTokenStore,
    deviceSessionService,
    webAnalytics,
    readJson,
    clientIp,
  } = deps;

  app.post("/v1/auth/apple/session", async (context) => {
    try {
      if (!holoSessionService) {
        throw new GatewayError("AUTH_UNAVAILABLE", "Holo session secret is not configured", 503);
      }
      const request = await readJson(context);
      let identity;
      try {
        identity = await appleIdentityVerifier.verify(request.identityToken);
      } catch {
        throw new GatewayError("INVALID_APPLE_IDENTITY", "Apple identity token is invalid", 401);
      }
      const token = await holoSessionService.issue(identity.sub);
      const session = await holoSessionService.verify(token);
      context.header("Cache-Control", "no-store");
      return context.json({
        token,
        expiresAt: session.expiresAt,
        internalDiagnostics: session.internalDiagnostics,
      });
    } catch (error) {
      return createErrorResponse(context, error);
    }
  });

  app.post("/v1/auth/apple/link-device", async (context) => {
    try {
      return await appleDeviceLinkService.handleLinkRequest(context, await readJson(context));
    } catch (error) {
      return createErrorResponse(context, error);
    }
  });

  app.delete("/v1/auth/apple/link-device", async (context) => {
    try {
      return await appleDeviceLinkService.handleUnlinkRequest(context);
    } catch (error) {
      return createErrorResponse(context, error);
    }
  });

  // App Store Guideline 5.1.1v / TN3194：账号删除时撤销 Sign in with Apple 凭证。
  app.post("/v1/auth/apple/register-revocation-token", async (context) => {
    try {
      const request = await readJson(context);
      let identity;
      try {
        identity = await appleIdentityVerifier.verify(request.identityToken);
      } catch {
        throw new GatewayError("INVALID_APPLE_IDENTITY", "Apple identity token is invalid", 401);
      }
      if (context.req.header("x-holo-sharing-generation") == null) {
        await appleDeviceLinkService.linkIncidental(context, identity);
      }
      if (!appleRevokeService.isConfigured() || !appleTokenStore.configured) {
        throw new GatewayError("APPLE_REVOKE_NOT_CONFIGURED", "Apple credential revocation is not configured", 503);
      }
      try {
        const { refreshToken } = await appleRevokeService.exchangeAuthorizationCode(
          request.authorizationCode,
          { clientId: identity.audience },
        );
        appleTokenStore.save(identity.sub, refreshToken);
      } catch (error) {
        throw new GatewayError(
          "APPLE_TOKEN_EXCHANGE_FAILED",
          error.message || "Apple authorization code exchange failed",
          502,
        );
      }
      context.header("Cache-Control", "no-store");
      return context.json({ ok: true });
    } catch (error) {
      return createErrorResponse(context, error);
    }
  });

  app.post("/v1/auth/apple/revoke", async (context) => {
    try {
      const request = await readJson(context);
      let identity;
      try {
        identity = await appleIdentityVerifier.verify(request.identityToken);
      } catch {
        throw new GatewayError("INVALID_APPLE_IDENTITY", "Apple identity token is invalid", 401);
      }
      if (!appleRevokeService.isConfigured()) {
        throw new GatewayError("APPLE_REVOKE_NOT_CONFIGURED", "Apple credential revocation is not configured", 503);
      }
      if (typeof request.authorizationCode === "string" && request.authorizationCode.length > 0
        && appleTokenStore.configured) {
        try {
          const { refreshToken } = await appleRevokeService.exchangeAuthorizationCode(
            request.authorizationCode,
            { clientId: identity.audience },
          );
          appleTokenStore.save(identity.sub, refreshToken);
        } catch {
          // 换取失败不阻断撤销——继续用已留存的 token
        }
      }
      const storedToken = appleTokenStore.lookup(identity.sub);
      if (!storedToken) {
        appleDeviceLinkStore.removeByAppleSub(identity.sub);
        context.header("Cache-Control", "no-store");
        return context.json({ ok: false, reason: "REFRESH_TOKEN_UNAVAILABLE" });
      }
      try {
        await appleRevokeService.revoke(storedToken, { clientId: identity.audience });
      } catch (error) {
        throw new GatewayError(
          "APPLE_REVOKE_FAILED",
          error.message || "Apple credential revocation failed",
          502,
        );
      }
      appleTokenStore.remove(identity.sub);
      appleDeviceLinkStore.removeByAppleSub(identity.sub);
      context.header("Cache-Control", "no-store");
      return context.json({ ok: true });
    } catch (error) {
      return createErrorResponse(context, error);
    }
  });

  app.post("/v1/app-attest/challenge", async (context) => {
    try {
      await readJson(context);
      return context.json({
        challenge: randomBytes(32).toString("base64url"),
        expiresInSeconds: 300,
      });
    } catch (error) {
      return createErrorResponse(context, error);
    }
  });

  app.post("/v1/app-attest/assert", async (context) => {
    try {
      const request = await readJson(context);

      if (!config.auth.enforceAppAttest && request.debug === true) {
        return context.json({
          ok: true,
          mode: "debug",
        });
      }

      throw new GatewayError("APP_ATTEST_REQUIRED", "App Attest is not implemented yet", 401);
    } catch (error) {
      return createErrorResponse(context, error);
    }
  });

  // 设备会话（S01）：持钥证明换短效 JWT。挑战一次性防重放；同一签名密钥不同 audience。
  app.post("/v1/auth/device/challenge", async (context) => {
    try {
      if (!deviceSessionService) {
        throw new GatewayError("AUTH_UNAVAILABLE", "Device session secret is not configured", 503);
      }
      await readJson(context);
      context.header("Cache-Control", "no-store");
      return context.json(deviceSessionService.issueChallenge());
    } catch (error) {
      return createErrorResponse(context, error);
    }
  });

  app.post("/v1/auth/device/session", async (context) => {
    try {
      if (!deviceSessionService) {
        throw new GatewayError("AUTH_UNAVAILABLE", "Device session secret is not configured", 503);
      }
      const request = await readJson(context);
      let token;
      try {
        token = await deviceSessionService.issueSession({
          deviceId: request.deviceId,
          publicKey: request.publicKey,
          signature: request.signature,
          challenge: request.challenge,
        });
      } catch (error) {
        throw new GatewayError("INVALID_DEVICE_BINDING", error.message, 401);
      }
      const session = await deviceSessionService.verifySession(token);
      // 官网下载来源归因（2026-11-30）：设备首次联网时判定一次，失败不影响登录。
      try {
        webAnalytics.attributeDevice(request.deviceId, clientIp(context));
      } catch (error) {
        console.error("[web-analytics] attribution failed:", describeError(error));
      }
      context.header("Cache-Control", "no-store");
      return context.json({
        token,
        expiresAt: session.expiresAt,
      });
    } catch (error) {
      return createErrorResponse(context, error);
    }
  });
}
