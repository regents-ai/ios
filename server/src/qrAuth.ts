import { randomBytes, randomUUID } from 'node:crypto';
import { z } from 'zod';

import { createJsonFileStore } from './jsonFileStore.js';

/**
 * iPhone Face ID hardware-passkey QR authentication & device linking flow.
 *
 * Security invariants:
 * - Strict expiry: expired challenges are rejected with 410 on approval.
 * - Strict single-use: once approved or denied, any replay is rejected with 409.
 * - Owner-bound: if a challenge was created for a specific owner (or already
 *   decided by one), another authenticated user receives 403.
 * - Biometric gate: approving requires `biometricVerified: true` (fail-closed).
 */

export const QR_AUTH_TARGETS = ['regents_web', 'cloak_mac'] as const;
export type QrAuthTarget = (typeof QR_AUTH_TARGETS)[number];

export const QR_AUTH_STATUSES = ['pending', 'approved', 'denied', 'expired'] as const;
export type QrAuthStatus = (typeof QR_AUTH_STATUSES)[number];

export const DEFAULT_CHALLENGE_TTL_MS = 5 * 60 * 1000;
export const MIN_CHALLENGE_TTL_MS = 30 * 1000;
export const MAX_CHALLENGE_TTL_MS = 10 * 60 * 1000;
export const MAX_LINKED_DEVICES_PER_USER = 50;

export const challengeIdSchema = z
  .string()
  .trim()
  .min(6)
  .max(128)
  .regex(/^[a-zA-Z0-9_-]+$/, 'Invalid challenge id');

const safeOriginSchema = z
  .string()
  .trim()
  .min(1)
  .max(256)
  .refine((value) => {
    try {
      const parsed = new URL(value);
      return parsed.protocol === 'https:' || parsed.protocol === 'http:';
    } catch {
      return false;
    }
  }, 'Origin must be a valid HTTP or HTTPS URL');

export const createQrChallengeSchema = z
  .object({
    challengeId: challengeIdSchema.optional(),
    target: z.enum(QR_AUTH_TARGETS),
    origin: safeOriginSchema,
    deviceName: z.string().trim().min(1).max(80).nullable().optional(),
    locationHint: z.string().trim().min(1).max(120).nullable().optional(),
    ownerUserId: z.string().trim().min(1).max(200).nullable().optional(),
    ttlSeconds: z.number().int().min(30).max(600).optional(),
  })
  .strict();

export const approveQrChallengeSchema = z
  .object({
    challengeId: challengeIdSchema,
    decision: z.enum(['approve', 'deny']),
    deviceName: z.string().trim().min(1).max(80).optional(),
    biometricVerified: z.boolean(),
  })
  .strict();

export type CreateQrChallengeInput = z.infer<typeof createQrChallengeSchema>;
export type ApproveQrChallengeInput = z.infer<typeof approveQrChallengeSchema>;

export type StoredQrChallenge = {
  challengeId: string;
  target: QrAuthTarget;
  origin: string;
  deviceName: string | null;
  locationHint: string | null;
  ownerUserId: string | null;
  approvedByUserId: string | null;
  createdAt: string;
  expiresAt: string;
  approvedAt: string | null;
  status: QrAuthStatus;
};

export type PublicQrChallenge = {
  challengeId: string;
  target: QrAuthTarget;
  origin: string;
  deviceName: string | null;
  locationHint: string | null;
  expiresAt: string;
  status: QrAuthStatus;
  approvedAt: string | null;
};

export type LinkedDeviceRecord = {
  id: string;
  name: string;
  kind: 'cloak_mac' | 'web';
  lastSeenAt: string | null;
  pairedAt: string;
};

export type QrAuthFileState = {
  challenges: Record<string, StoredQrChallenge>;
  linkedDevices: Record<string, LinkedDeviceRecord[]>;
};

export type QrAuthFileStore = {
  read(): QrAuthFileState;
  update(mutator: (state: QrAuthFileState) => void): QrAuthFileState;
};

type RedisLike = {
  get(key: string): Promise<string | null>;
  set(key: string, value: string, options?: { PX?: number }): Promise<unknown>;
};

const REDIS_CHALLENGE_PREFIX = 'regents:qr-auth:v1:challenge:';
const REDIS_DEVICES_PREFIX = 'regents:qr-auth:v1:devices:';

function toPublicChallenge(stored: StoredQrChallenge, nowMs: number): PublicQrChallenge {
  const effectiveStatus: QrAuthStatus =
    stored.status === 'pending' && Date.parse(stored.expiresAt) <= nowMs ? 'expired' : stored.status;

  return {
    challengeId: stored.challengeId,
    target: stored.target,
    origin: stored.origin,
    deviceName: stored.deviceName,
    locationHint: stored.locationHint,
    expiresAt: stored.expiresAt,
    status: effectiveStatus,
    approvedAt: stored.approvedAt,
  };
}

export type GetQrChallengeResult =
  | { kind: 'ok'; challenge: PublicQrChallenge }
  | { kind: 'not_found' }
  | { kind: 'forbidden' };

export type DecideQrChallengeResult =
  | { kind: 'decided'; challenge: PublicQrChallenge; linkedDevice: LinkedDeviceRecord | null }
  | { kind: 'not_found' }
  | { kind: 'forbidden' }
  | { kind: 'biometric_required' }
  | { kind: 'already_used' }
  | { kind: 'expired' };

export type QrAuthStore = {
  createChallenge(input: CreateQrChallengeInput): Promise<PublicQrChallenge>;
  getChallengeForUser(challengeId: string, userId: string): Promise<GetQrChallengeResult>;
  decideChallenge(userId: string, input: ApproveQrChallengeInput): Promise<DecideQrChallengeResult>;
  listLinkedDevices(userId: string): Promise<LinkedDeviceRecord[]>;
};

export function createQrAuthStore(options?: {
  redis?: RedisLike | null;
  fileStore?: QrAuthFileStore;
  now?: () => number;
}): QrAuthStore {
  const redis = options?.redis ?? null;
  const local =
    options?.fileStore ??
    createJsonFileStore<QrAuthFileState>('qr-auth.json', () => ({
      challenges: {},
      linkedDevices: {},
    }));
  const now = options?.now ?? Date.now;

  async function readChallenge(challengeId: string): Promise<StoredQrChallenge | null> {
    if (redis) {
      const raw = await redis.get(`${REDIS_CHALLENGE_PREFIX}${challengeId}`);
      return raw ? (JSON.parse(raw) as StoredQrChallenge) : null;
    }
    return local.read().challenges[challengeId] ?? null;
  }

  async function writeChallenge(challenge: StoredQrChallenge): Promise<void> {
    if (redis) {
      // Keep decided/expired challenges for 24h so replays still return 409/410 instead of 404.
      await redis.set(`${REDIS_CHALLENGE_PREFIX}${challenge.challengeId}`, JSON.stringify(challenge), {
        PX: 24 * 60 * 60 * 1000,
      });
      return;
    }
    local.update((state) => {
      state.challenges[challenge.challengeId] = challenge;
    });
  }

  async function listLinkedDevices(userId: string): Promise<LinkedDeviceRecord[]> {
    if (redis) {
      const raw = await redis.get(`${REDIS_DEVICES_PREFIX}${userId}`);
      return raw ? (JSON.parse(raw) as LinkedDeviceRecord[]) : [];
    }
    return local.read().linkedDevices[userId] ?? [];
  }

  async function addLinkedDevice(userId: string, device: LinkedDeviceRecord): Promise<void> {
    const existing = await listLinkedDevices(userId);
    const deduped = existing.filter(
      (item) => !(item.kind === device.kind && item.name.toLowerCase() === device.name.toLowerCase()),
    );
    deduped.unshift(device);
    const capped = deduped.slice(0, MAX_LINKED_DEVICES_PER_USER);

    if (redis) {
      await redis.set(`${REDIS_DEVICES_PREFIX}${userId}`, JSON.stringify(capped));
      return;
    }
    local.update((state) => {
      state.linkedDevices[userId] = capped;
    });
  }

  async function createChallenge(input: CreateQrChallengeInput): Promise<PublicQrChallenge> {
    const validated = createQrChallengeSchema.parse(input);
    const nowMs = now();
    const ttlMs = validated.ttlSeconds
      ? Math.min(MAX_CHALLENGE_TTL_MS, Math.max(MIN_CHALLENGE_TTL_MS, validated.ttlSeconds * 1000))
      : DEFAULT_CHALLENGE_TTL_MS;

    const challengeId = validated.challengeId ?? `qr_${randomBytes(18).toString('base64url')}`;
    const stored: StoredQrChallenge = {
      challengeId,
      target: validated.target,
      origin: validated.origin,
      deviceName: validated.deviceName ?? null,
      locationHint: validated.locationHint ?? null,
      ownerUserId: validated.ownerUserId ?? null,
      approvedByUserId: null,
      createdAt: new Date(nowMs).toISOString(),
      expiresAt: new Date(nowMs + ttlMs).toISOString(),
      approvedAt: null,
      status: 'pending',
    };

    await writeChallenge(stored);
    return toPublicChallenge(stored, nowMs);
  }

  async function getChallengeForUser(challengeId: string, userId: string): Promise<GetQrChallengeResult> {
    const stored = await readChallenge(challengeId);
    if (!stored) {
      return { kind: 'not_found' };
    }
    if (
      (stored.ownerUserId !== null && stored.ownerUserId !== userId) ||
      (stored.approvedByUserId !== null && stored.approvedByUserId !== userId)
    ) {
      return { kind: 'forbidden' };
    }
    return { kind: 'ok', challenge: toPublicChallenge(stored, now()) };
  }

  async function decideChallenge(userId: string, input: ApproveQrChallengeInput): Promise<DecideQrChallengeResult> {
    const validated = approveQrChallengeSchema.parse(input);

    if (validated.decision === 'approve' && validated.biometricVerified !== true) {
      return { kind: 'biometric_required' };
    }

    const stored = await readChallenge(validated.challengeId);
    if (!stored) {
      return { kind: 'not_found' };
    }

    if (
      (stored.ownerUserId !== null && stored.ownerUserId !== userId) ||
      (stored.approvedByUserId !== null && stored.approvedByUserId !== userId)
    ) {
      return { kind: 'forbidden' };
    }

    if (stored.status !== 'pending') {
      return { kind: 'already_used' };
    }

    const nowMs = now();
    if (Date.parse(stored.expiresAt) <= nowMs) {
      await writeChallenge({ ...stored, status: 'expired' });
      return { kind: 'expired' };
    }

    const nowIso = new Date(nowMs).toISOString();
    const resolvedDeviceName =
      validated.deviceName ??
      stored.deviceName ??
      (stored.target === 'cloak_mac' ? 'Cloak on Mac' : 'regents.sh Web');

    const updated: StoredQrChallenge = {
      ...stored,
      deviceName: resolvedDeviceName,
      ownerUserId: stored.ownerUserId ?? userId,
      approvedByUserId: userId,
      approvedAt: validated.decision === 'approve' ? nowIso : null,
      status: validated.decision === 'approve' ? 'approved' : 'denied',
    };

    await writeChallenge(updated);

    let linkedDevice: LinkedDeviceRecord | null = null;
    if (validated.decision === 'approve') {
      linkedDevice = {
        id: `dev_${randomUUID()}`,
        name: resolvedDeviceName,
        kind: stored.target === 'cloak_mac' ? 'cloak_mac' : 'web',
        lastSeenAt: nowIso,
        pairedAt: nowIso,
      };
      await addLinkedDevice(userId, linkedDevice);
    }

    return {
      kind: 'decided',
      challenge: toPublicChallenge(updated, nowMs),
      linkedDevice,
    };
  }

  return {
    createChallenge,
    getChallengeForUser,
    decideChallenge,
    listLinkedDevices,
  };
}
