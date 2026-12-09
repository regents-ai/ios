import { Router, type Request, type Response } from 'express';
import { z } from 'zod';

import { sendError } from '../httpResponses.js';
import {
  approveQrChallengeSchema,
  challengeIdSchema,
  createQrChallengeSchema,
  QR_AUTH_STATUSES,
  QR_AUTH_TARGETS,
  QrChallengeConflictError,
  type ApproveQrChallengeInput,
  type LinkedDeviceRecord,
  type PublicQrChallenge,
  type QrAuthStore,
} from '../qrAuth.js';
import { isReleaseRuntime } from '../runtime.js';

const BRIDGE_TIMEOUT_MS = 5_000;

const bridgedChallengeSchema = z.object({
  challengeId: challengeIdSchema,
  target: z.enum(QR_AUTH_TARGETS),
  origin: z.string().min(1).max(256),
  deviceName: z.string().nullable().optional(),
  locationHint: z.string().nullable().optional(),
  expiresAt: z.string().min(1),
  status: z.enum(QR_AUTH_STATUSES),
  approvedAt: z.string().nullable().optional(),
});

const bridgedLinkedDeviceSchema = z.object({
  id: z.string().min(1),
  name: z.string().min(1),
  kind: z.enum(['cloak_mac', 'web']),
  lastSeenAt: z.string().nullable().optional(),
  pairedAt: z.string().min(1),
});

const bridgedGetPayloadSchema = z.object({
  challenge: bridgedChallengeSchema,
});

const bridgedApprovePayloadSchema = z.object({
  challenge: bridgedChallengeSchema,
  linkedDevice: bridgedLinkedDeviceSchema.nullable().optional(),
});

const bridgedErrorPayloadSchema = z.object({
  error: z.object({
    code: z.string().optional(),
    message: z.string().optional(),
  }),
});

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

function headerValue(req: Request, name: string): string | undefined {
  const value = req.headers[name.toLowerCase()];
  if (typeof value === 'string' && value.trim()) {
    return value.trim();
  }
  if (Array.isArray(value) && typeof value[0] === 'string' && value[0].trim()) {
    return value[0].trim();
  }
  return undefined;
}

function resolveBridgeUrl(baseUrl: string | null | undefined, path: string): URL | null {
  const trimmed = baseUrl?.trim();
  if (!trimmed) {
    return null;
  }
  try {
    const target = new URL(path, trimmed);
    if (target.protocol !== 'https:') {
      if (isReleaseRuntime() || target.protocol !== 'http:') {
        console.warn('⚠️ [QR AUTH] Refusing non-HTTPS bridge base URL.');
        return null;
      }
    }
    return target;
  } catch {
    return null;
  }
}

function buildBridgeHeaders(req: Request, userId: string, includeJsonBody: boolean): Record<string, string> {
  const headers: Record<string, string> = {
    Accept: 'application/json',
    'X-Privy-User-Id': userId,
  };
  if (includeJsonBody) {
    headers['Content-Type'] = 'application/json';
  }
  const authorization = headerValue(req, 'authorization');
  if (authorization) {
    headers.Authorization = authorization;
  }
  const privyIdToken = headerValue(req, 'privy-id-token') ?? headerValue(req, 'x-privy-id-token');
  if (privyIdToken) {
    headers['Privy-Id-Token'] = privyIdToken;
  }
  return headers;
}

function normalizeChallenge(raw: z.infer<typeof bridgedChallengeSchema>): PublicQrChallenge {
  return {
    challengeId: raw.challengeId,
    target: raw.target,
    origin: raw.origin,
    deviceName: raw.deviceName ?? null,
    locationHint: raw.locationHint ?? null,
    expiresAt: raw.expiresAt,
    status: raw.status,
    approvedAt: raw.approvedAt ?? null,
  };
}

function normalizeLinkedDevice(raw: z.infer<typeof bridgedLinkedDeviceSchema> | null | undefined): LinkedDeviceRecord | null {
  if (!raw) {
    return null;
  }
  return {
    id: raw.id,
    name: raw.name,
    kind: raw.kind,
    lastSeenAt: raw.lastSeenAt ?? null,
    pairedAt: raw.pairedAt,
  };
}

function sendMappedBridgeError(res: Response, status: number, rawBody: unknown) {
  const parsed = bridgedErrorPayloadSchema.safeParse(rawBody);
  const code = parsed.success ? parsed.data.error.code : undefined;

  switch (code) {
    case 'biometric_verification_required':
      return sendError(
        res,
        403,
        'BiometricVerificationRequired',
        'Confirm with Face ID or Touch ID before approving this sign-in.',
      );
    case 'challenge_already_used':
      return sendError(res, 409, 'QrChallengeAlreadyUsed', 'This QR sign-in challenge has already been used.');
    case 'challenge_expired':
      return sendError(res, 410, 'QrChallengeExpired', 'This QR sign-in challenge expired. Scan a new QR code.');
    case 'forbidden':
      return sendError(res, 403, 'Forbidden', 'This QR sign-in challenge belongs to another account.');
    case 'account_not_found':
      return sendError(
        res,
        404,
        'AccountNotFound',
        'No Regents account exists for this sign-in yet. Sign in on regents.sh first.',
      );
    case 'challenge_not_found':
      return sendError(res, 404, 'QrChallengeNotFound', 'This QR sign-in challenge could not be found.');
    default:
      if (status === 403) {
        return sendError(res, 403, 'Forbidden', 'This QR sign-in challenge belongs to another account.');
      }
      if (status === 409) {
        return sendError(res, 409, 'QrChallengeAlreadyUsed', 'This QR sign-in challenge has already been used.');
      }
      if (status === 410) {
        return sendError(res, 410, 'QrChallengeExpired', 'This QR sign-in challenge expired. Scan a new QR code.');
      }
      return sendError(res, 404, 'QrChallengeNotFound', 'This QR sign-in challenge could not be found.');
  }
}

export function createQrAuthRoutes(input: {
  store: QrAuthStore;
  bridgeBaseUrl?: string | null;
  bridgeFetch?: QrBridgeFetch;
}) {
  const router = Router();
  const fetcher: QrBridgeFetch = input.bridgeFetch ?? ((url, init) => fetch(url, init));

  async function forwardGetToRegents(req: Request, res: Response, challengeId: string, userId: string) {
    const targetUrl = resolveBridgeUrl(
      input.bridgeBaseUrl,
      `/api/v1/mobile/qr-auth/${encodeURIComponent(challengeId)}`,
    );
    if (!targetUrl) {
      return sendError(res, 404, 'QrChallengeNotFound', 'This QR sign-in challenge could not be found.');
    }

    const controller = new AbortController();
    const timeout = setTimeout(() => controller.abort(), BRIDGE_TIMEOUT_MS);
    try {
      const upstream = await fetcher(targetUrl.toString(), {
        method: 'GET',
        headers: buildBridgeHeaders(req, userId, false),
        signal: controller.signal,
      });
      const rawBody = await upstream.json().catch(() => null);
      if (!upstream.ok) {
        return sendMappedBridgeError(res, upstream.status, rawBody);
      }
      const parsed = bridgedGetPayloadSchema.safeParse(rawBody);
      if (!parsed.success) {
        return sendError(res, 404, 'QrChallengeNotFound', 'This QR sign-in challenge could not be found.');
      }
      return res.json({ challenge: normalizeChallenge(parsed.data.challenge) });
    } catch {
      return sendError(res, 404, 'QrChallengeNotFound', 'This QR sign-in challenge could not be found.');
    } finally {
      clearTimeout(timeout);
    }
  }

  async function forwardApproveToRegents(
    req: Request,
    res: Response,
    payload: ApproveQrChallengeInput,
    userId: string,
  ) {
    if (payload.decision === 'approve' && payload.biometricVerified !== true) {
      return sendError(
        res,
        403,
        'BiometricVerificationRequired',
        'Confirm with Face ID or Touch ID before approving this sign-in.',
      );
    }

    const targetUrl = resolveBridgeUrl(input.bridgeBaseUrl, '/api/v1/mobile/qr-auth/approve');
    if (!targetUrl) {
      return sendError(res, 404, 'QrChallengeNotFound', 'This QR sign-in challenge could not be found.');
    }

    const controller = new AbortController();
    const timeout = setTimeout(() => controller.abort(), BRIDGE_TIMEOUT_MS);
    try {
      const upstream = await fetcher(targetUrl.toString(), {
        method: 'POST',
        headers: buildBridgeHeaders(req, userId, true),
        body: JSON.stringify(payload),
        signal: controller.signal,
      });
      const rawBody = await upstream.json().catch(() => null);
      if (!upstream.ok) {
        return sendMappedBridgeError(res, upstream.status, rawBody);
      }
      const parsed = bridgedApprovePayloadSchema.safeParse(rawBody);
      if (!parsed.success) {
        return sendError(res, 502, 'BadGateway', 'Could not read QR sign-in confirmation from regents.sh.');
      }
      const linkedDevice = normalizeLinkedDevice(parsed.data.linkedDevice);
      if (linkedDevice) {
        await input.store.recordLinkedDevice(userId, linkedDevice).catch(() => undefined);
      }
      return res.json({
        challenge: normalizeChallenge(parsed.data.challenge),
        linkedDevice,
      });
    } catch {
      return sendError(res, 503, 'ServiceUnavailable', 'Could not reach regents.sh to confirm this QR code.');
    } finally {
      clearTimeout(timeout);
    }
  }

  router.post('/mobile/qr-auth/challenges', async (req, res) => {
    res.setHeader('Cache-Control', 'private, no-store');
    const userId = currentUserId(req, res);
    if (!userId) {
      return;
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

    const result = await input.store.getChallengeForUser(parsedId.data, userId);
    if (result.kind === 'not_found') {
      return forwardGetToRegents(req, res, parsedId.data, userId);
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
        return forwardApproveToRegents(req, res, parsed.data, userId);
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
