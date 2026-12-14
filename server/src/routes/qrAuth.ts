import { Router, type Request, type Response } from 'express';

import { sendError } from '../httpResponses.js';
import {
  approveQrChallengeSchema,
  challengeIdSchema,
  createQrChallengeSchema,
  QrChallengeConflictError,
  type ApproveQrChallengeInput,
  type LinkedDeviceRecord,
  type PublicQrChallenge,
  type QrAuthStatus,
  type QrAuthStore,
  type QrAuthTarget,
} from '../qrAuth.js';
import {
  buildValidatedBridgeUrl,
  DEFAULT_BRIDGE_TIMEOUT_MS,
  extractBridgeErrorCode,
  extractPrivyForwardHeaders,
  fetchBridgeJson,
  resolveBridgeBaseUrl,
  type BridgeJsonResult,
} from '../regentsBridge.js';

export type QrBridgeFetch = (
  url: string,
  init: { method: 'GET' | 'POST'; headers: Record<string, string>; body?: string; signal: AbortSignal },
) => Promise<{ ok: boolean; status: number; json(): Promise<unknown> }>;

function currentUserId(req: Request, res: Response) {
  if (req.userId) {
    return req.userId;
  }
  sendError(res, 401, 'Unauthorized', 'Sign in to approve QR authentication challenges.');
  return null;
}

function mapBridgeTarget(raw: unknown): QrAuthTarget {
  const norm = typeof raw === 'string' ? raw.trim().toLowerCase() : '';
  if (norm === 'cloak_mac' || norm === 'cloak_desktop') {
    return 'cloak_mac';
  }
  return 'regents_web';
}

function mapBridgeStatus(raw: unknown): QrAuthStatus {
  const norm = typeof raw === 'string' ? raw.trim().toLowerCase() : '';
  if (norm === 'pending' || norm === 'approved' || norm === 'denied' || norm === 'expired') {
    return norm;
  }
  if (norm === 'consumed') {
    return 'approved';
  }
  return 'expired';
}

function mapBridgeChallenge(raw: any, fallbackId: string): PublicQrChallenge & Record<string, unknown> {
  const challengeId =
    (typeof raw?.challengeId === 'string' && raw.challengeId.trim()) ||
    (typeof raw?.linkId === 'string' && raw.linkId.trim()) ||
    fallbackId;
  const expiresAt =
    (typeof raw?.expiresAt === 'string' && raw.expiresAt.trim()) ||
    (typeof raw?.expiresAtUnix === 'number' ? new Date(raw.expiresAtUnix * 1000).toISOString() : new Date().toISOString());

  return {
    challengeId,
    target: mapBridgeTarget(raw?.target),
    origin: typeof raw?.origin === 'string' && raw.origin.trim() ? raw.origin.trim() : 'https://regents.sh',
    deviceName:
      (typeof raw?.deviceName === 'string' && raw.deviceName.trim()) ||
      (typeof raw?.deviceLabel === 'string' && raw.deviceLabel.trim()) ||
      null,
    locationHint: typeof raw?.locationHint === 'string' && raw.locationHint.trim() ? raw.locationHint.trim() : null,
    expiresAt,
    status: mapBridgeStatus(raw?.status),
    approvedAt: typeof raw?.approvedAt === 'string' ? raw.approvedAt : null,
    ...(typeof raw?.linkId === 'string' ? { linkId: raw.linkId } : {}),
    ...(typeof raw?.shortCode === 'string' ? { shortCode: raw.shortCode } : {}),
    ...(typeof raw?.platform === 'string' ? { platform: raw.platform } : {}),
    ...(raw?.tailscaleOrigin !== undefined ? { tailscaleOrigin: raw.tailscaleOrigin } : {}),
  };
}

function mapBridgeLinkedDevice(raw: any, fallbackName?: string) {
  if (!raw || typeof raw !== 'object') {
    return null;
  }
  const id =
    (typeof raw.id === 'string' && raw.id.trim()) ||
    (typeof raw.deviceId === 'string' && raw.deviceId.trim()) ||
    null;
  if (!id) {
    return null;
  }
  const nowIso = new Date().toISOString();
  const platform = typeof raw.platform === 'string' ? raw.platform.trim() : null;
  const platformLower = platform?.toLowerCase() ?? '';
  const kind =
    raw.kind === 'iphone' || raw.kind === 'cloak_mac' || raw.kind === 'agent' || raw.kind === 'web'
      ? raw.kind
      : platformLower === 'macos' || platformLower === 'windows' || platformLower === 'linux' || platformLower === 'cloak_desktop'
        ? 'cloak_mac'
        : platformLower === 'ios' || platformLower === 'android'
          ? 'iphone'
          : 'web';

  const lastSeenAt =
    typeof raw.lastSeenAt === 'string'
      ? raw.lastSeenAt
      : typeof raw.lastSeenAtUnix === 'number' && Number.isFinite(raw.lastSeenAtUnix)
        ? new Date(raw.lastSeenAtUnix * 1000).toISOString()
        : nowIso;

  return {
    id,
    deviceId: typeof raw.deviceId === 'string' ? raw.deviceId : id,
    name:
      (typeof raw.name === 'string' && raw.name.trim()) ||
      (typeof raw.label === 'string' && raw.label.trim()) ||
      fallbackName ||
      'Cloak Desktop',
    kind,
    lastSeenAt,
    pairedAt: typeof raw.pairedAt === 'string' ? raw.pairedAt : nowIso,
    ...(platform !== null ? { platform } : {}),
    ...(raw.tailscaleOrigin !== undefined ? { tailscaleOrigin: raw.tailscaleOrigin } : {}),
    ...(raw.fingerprint !== undefined ? { fingerprint: raw.fingerprint } : {}),
    ...(raw.boxPubKeyB64Url !== undefined ? { boxPubKeyB64Url: raw.boxPubKeyB64Url } : {}),
    ...(typeof raw.activeAtKeyboard === 'boolean' ? { activeAtKeyboard: raw.activeAtKeyboard } : {}),
  };
}

function toLocalLinkedDeviceRecord(
  device: ReturnType<typeof mapBridgeLinkedDevice>,
): LinkedDeviceRecord | null {
  if (!device || (device.kind !== 'cloak_mac' && device.kind !== 'web')) {
    return null;
  }
  return {
    id: device.id,
    name: device.name,
    kind: device.kind,
    lastSeenAt: device.lastSeenAt ?? null,
    pairedAt: device.pairedAt,
  };
}

async function callBridge(input: {
  bridgeBaseUrl: string;
  path: string;
  method: 'GET' | 'POST';
  headers: Record<string, string>;
  body?: unknown;
  fetchImpl?: typeof fetch;
  bridgeFetch?: QrBridgeFetch;
}): Promise<BridgeJsonResult | null> {
  if (input.bridgeFetch) {
    const targetUrl = buildValidatedBridgeUrl(input.bridgeBaseUrl, input.path);
    if (!targetUrl) {
      return null;
    }
    const headers: Record<string, string> = { ...input.headers };
    let encodedBody: string | undefined;
    if (input.body !== undefined) {
      headers['Content-Type'] = 'application/json';
      encodedBody = JSON.stringify(input.body);
    }
    const controller = new AbortController();
    const timeout = setTimeout(() => controller.abort(), DEFAULT_BRIDGE_TIMEOUT_MS);
    try {
      const response = await input.bridgeFetch(targetUrl.toString(), {
        method: input.method,
        headers,
        ...(encodedBody !== undefined ? { body: encodedBody } : {}),
        signal: controller.signal,
      });
      const parsed = await response.json().catch(() => null);
      return {
        status: response.status,
        ok: response.ok,
        body: parsed,
      };
    } catch {
      return null;
    } finally {
      clearTimeout(timeout);
    }
  }

  return fetchBridgeJson({
    bridgeBaseUrl: input.bridgeBaseUrl,
    path: input.path,
    method: input.method,
    headers: input.headers,
    ...(input.body !== undefined ? { body: input.body } : {}),
    ...(input.fetchImpl ? { fetchImpl: input.fetchImpl } : {}),
  });
}

function useLegacyMobileQrBridge(challengeId: string, bridgeFetch?: QrBridgeFetch): boolean {
  // regents.sh MobileAccountController issues web QR challenges with the `qr_` prefix
  // at `/api/v1/mobile/qr-auth/*`, while Trio Cloak Desktop challenges (`lnk_*` or short
  // codes `XXXX-XXXX`) live at `/api/v1/cloak/device-link/*`.
  return Boolean(bridgeFetch) || challengeId.startsWith('qr_');
}

export function createQrAuthRoutes(input: {
  store: QrAuthStore;
  bridgeBaseUrl?: string | null;
  fetchImpl?: typeof fetch;
  bridgeFetch?: QrBridgeFetch;
}) {
  const router = Router();

  router.post('/mobile/qr-auth/challenges', async (req, res) => {
    res.setHeader('Cache-Control', 'private, no-store');
    const userId = currentUserId(req, res);
    if (!userId) {
      return;
    }

    const bridgeBaseUrl = resolveBridgeBaseUrl(input.bridgeBaseUrl);
    if (bridgeBaseUrl) {
      return sendError(
        res,
        410,
        'QrAuthBridgeOwned',
        'QR sign-in and device-link challenges are initiated by regents.sh (/api/v1/cloak/device-link/start).',
      );
    }

    const parsed = createQrChallengeSchema.safeParse(req.body);
    if (!parsed.success) {
      return sendError(res, 400, 'BadRequest', 'Provide a valid QR auth challenge target and origin.');
    }

    // Bind newly initiated challenges to the authenticated owner unless omitted only in trusted code.
    if (parsed.data.ownerUserId && parsed.data.ownerUserId !== userId) {
      return sendError(res, 403, 'Forbidden', 'Cannot create a QR challenge for another user.');
    }

    try {
      const challenge = await input.store.createChallenge({
        ...parsed.data,
        ownerUserId: parsed.data.ownerUserId ?? userId,
      });
      return res.status(201).json({ challenge });
    } catch (error) {
      if (error instanceof QrChallengeConflictError) {
        return sendError(res, 409, 'QrChallengeConflict', 'This QR challenge already exists.');
      }
      throw error;
    }
  });

  router.get('/mobile/qr-auth/:challengeId', async (req, res) => {
    res.setHeader('Cache-Control', 'private, no-store');
    const userId = currentUserId(req, res);
    if (!userId) {
      return;
    }

    const parsedId = challengeIdSchema.safeParse(req.params.challengeId);
    if (!parsedId.success) {
      return sendError(res, 400, 'BadRequest', 'That QR challenge identifier is not valid.');
    }

    const bridgeBaseUrl = resolveBridgeBaseUrl(input.bridgeBaseUrl);
    if (bridgeBaseUrl) {
      const isLegacyQr = useLegacyMobileQrBridge(parsedId.data, input.bridgeFetch);
      const path = isLegacyQr
        ? `/api/v1/mobile/qr-auth/${encodeURIComponent(parsedId.data)}`
        : `/api/v1/cloak/device-link/${encodeURIComponent(parsedId.data)}`;

      const upstream = await callBridge({
        bridgeBaseUrl,
        path,
        method: 'GET',
        headers: extractPrivyForwardHeaders(req, userId),
        ...(input.fetchImpl ? { fetchImpl: input.fetchImpl } : {}),
        ...(input.bridgeFetch ? { bridgeFetch: input.bridgeFetch } : {}),
      });

      if (!upstream) {
        return sendError(res, 502, 'QrAuthBridgeUnavailable', 'Unable to reach regents.sh to inspect this QR challenge.');
      }
      if (upstream.ok && upstream.body?.challenge) {
        return res.json({ challenge: mapBridgeChallenge(upstream.body.challenge, parsedId.data) });
      }
      const upstreamCode = extractBridgeErrorCode(upstream.body);
      if (upstream.status === 404 && upstreamCode === 'account_not_found') {
        return sendError(
          res,
          404,
          'AccountNotFound',
          'No Regents account exists for this sign-in yet. Sign in on regents.sh first.',
        );
      }
      if (upstream.status === 404) {
        return sendError(res, 404, 'QrChallengeNotFound', 'This QR sign-in challenge could not be found.');
      }
      if (upstream.status === 401) {
        return sendError(res, 401, 'Unauthorized', 'Sign in to inspect QR authentication challenges.');
      }
      if (upstream.status === 403) {
        return sendError(res, 403, 'Forbidden', 'This QR sign-in challenge belongs to another account.');
      }
      if (upstream.status === 410 || upstreamCode === 'challenge_expired') {
        return sendError(res, 410, 'QrChallengeExpired', 'This QR sign-in challenge expired. Scan a new QR code.');
      }
      return sendError(res, 502, 'QrAuthBridgeUnavailable', 'Unable to reach regents.sh to inspect this QR challenge.');
    }

    const result = await input.store.getChallengeForUser(parsedId.data, userId);
    if (result.kind === 'not_found') {
      return sendError(res, 404, 'QrChallengeNotFound', 'This QR sign-in challenge could not be found.');
    }
    if (result.kind === 'forbidden') {
      return sendError(res, 403, 'Forbidden', 'This QR sign-in challenge belongs to another account.');
    }

    return res.json({ challenge: result.challenge });
  });

  router.post('/mobile/qr-auth/approve', async (req, res) => {
    res.setHeader('Cache-Control', 'private, no-store');
    const userId = currentUserId(req, res);
    if (!userId) {
      return;
    }

    const parsed = approveQrChallengeSchema.safeParse(req.body);
    if (!parsed.success) {
      return sendError(
        res,
        400,
        'BadRequest',
        'Send challengeId, decision ("approve" or "deny"), and biometricVerified.',
      );
    }

    // Fail-closed biometric gate enforced locally before bridging OR touching local storage.
    if (parsed.data.decision === 'approve' && parsed.data.biometricVerified !== true) {
      return sendError(
        res,
        403,
        'BiometricVerificationRequired',
        'Confirm with Face ID or Touch ID before approving this sign-in.',
      );
    }

    const bridgeBaseUrl = resolveBridgeBaseUrl(input.bridgeBaseUrl);
    if (bridgeBaseUrl) {
      const payload: ApproveQrChallengeInput = parsed.data;
      const isLegacyQr = useLegacyMobileQrBridge(payload.challengeId, input.bridgeFetch);
      const path = isLegacyQr
        ? '/api/v1/mobile/qr-auth/approve'
        : `/api/v1/cloak/device-link/${encodeURIComponent(payload.challengeId)}/decision`;
      const body = isLegacyQr
        ? payload
        : {
            decision: payload.decision,
            biometricVerified: payload.biometricVerified,
            ...(payload.deviceName ? { deviceName: payload.deviceName } : {}),
          };

      const upstream = await callBridge({
        bridgeBaseUrl,
        path,
        method: 'POST',
        headers: extractPrivyForwardHeaders(req, userId),
        body,
        ...(input.fetchImpl ? { fetchImpl: input.fetchImpl } : {}),
        ...(input.bridgeFetch ? { bridgeFetch: input.bridgeFetch } : {}),
      });

      if (!upstream) {
        return sendError(res, 502, 'QrAuthBridgeUnavailable', 'Unable to reach regents.sh to record this QR decision.');
      }
      if (upstream.ok && upstream.body?.challenge) {
        const linkedDevice = mapBridgeLinkedDevice(upstream.body.linkedDevice, payload.deviceName);
        const localRecord = toLocalLinkedDeviceRecord(linkedDevice);
        if (localRecord) {
          await input.store.recordLinkedDevice(userId, localRecord).catch(() => undefined);
        }
        return res.json({
          challenge: mapBridgeChallenge(upstream.body.challenge, payload.challengeId),
          linkedDevice,
        });
      }

      const upstreamCode = extractBridgeErrorCode(upstream.body);
      if (upstream.status === 403 && upstreamCode === 'biometric_verification_required') {
        return sendError(
          res,
          403,
          'BiometricVerificationRequired',
          'Confirm with Face ID or Touch ID before approving this sign-in.',
        );
      }
      if (upstream.status === 403) {
        return sendError(res, 403, 'Forbidden', 'This QR sign-in challenge belongs to another account.');
      }
      if (upstream.status === 404 && upstreamCode === 'account_not_found') {
        return sendError(
          res,
          404,
          'AccountNotFound',
          'No Regents account exists for this sign-in yet. Sign in on regents.sh first.',
        );
      }
      if (upstream.status === 404) {
        return sendError(res, 404, 'QrChallengeNotFound', 'This QR sign-in challenge could not be found.');
      }
      if (upstream.status === 409 || upstreamCode === 'challenge_already_used') {
        return sendError(res, 409, 'QrChallengeAlreadyUsed', 'This QR sign-in challenge has already been used.');
      }
      if (upstream.status === 410 || upstreamCode === 'challenge_expired') {
        return sendError(res, 410, 'QrChallengeExpired', 'This QR sign-in challenge expired. Scan a new QR code.');
      }
      if (upstream.status === 401) {
        return sendError(res, 401, 'Unauthorized', 'Sign in to approve QR authentication challenges.');
      }
      return sendError(res, 502, 'QrAuthBridgeUnavailable', 'Unable to reach regents.sh to record this QR decision.');
    }

    const result = await input.store.decideChallenge(userId, parsed.data);
    switch (result.kind) {
      case 'biometric_required':
        return sendError(
          res,
          403,
          'BiometricVerificationRequired',
          'Confirm with Face ID or Touch ID before approving this sign-in.',
        );
      case 'not_found':
        return sendError(res, 404, 'QrChallengeNotFound', 'This QR sign-in challenge could not be found.');
      case 'forbidden':
        return sendError(res, 403, 'Forbidden', 'This QR sign-in challenge belongs to another account.');
      case 'already_used':
        return sendError(res, 409, 'QrChallengeAlreadyUsed', 'This QR sign-in challenge has already been used.');
      case 'expired':
        return sendError(res, 410, 'QrChallengeExpired', 'This QR sign-in challenge expired. Scan a new QR code.');
      case 'decided':
        return res.json({
          challenge: result.challenge,
          linkedDevice: result.linkedDevice,
        });
    }
  });

  return router;
}
