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
      if (parsed.protocol !== 'https:') return false;
      if (parsed.username || parsed.password) return false;
      if (parsed.port && parsed.port !== '443') return false;
      if ((parsed.pathname && parsed.pathname !== '/') || parsed.search || parsed.hash) return false;
      const host = parsed.hostname.toLowerCase();
      if (host === 'regents.sh') return true;
      if (host.endsWith('.regents.sh')) {
        const sub = host.slice(0, -'.regents.sh'.length);
        return sub.length > 0 && !sub.startsWith('.') && !sub.endsWith('.') && /^[a-z0-9.-]+$/.test(sub);
      }
      return false;
    } catch {
      return false;
    }
  }, 'Origin must be an allowlisted https://*.regents.sh URL');

export const createQrChallengeSchema = z
  .object({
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
  set(key: string, value: string, options?: { PX?: number; NX?: boolean }): Promise<unknown>;
  eval?(script: string, options: { keys: string[]; arguments: string[] }): Promise<unknown>;
};

const REDIS_CHALLENGE_PREFIX = 'regents:qr-auth:v1:challenge:';
const REDIS_DEVICES_PREFIX = 'regents:qr-auth:v1:devices:';
const CHALLENGE_RETENTION_MS = 24 * 60 * 60 * 1000;
const MAX_CAS_ATTEMPTS = 16;

const CHALLENGE_CAS_SCRIPT = `
if redis.call('GET', KEYS[1]) ~= ARGV[1] then
  return 0
end
redis.call('SET', KEYS[1], ARGV[2], 'PX', tonumber(ARGV[3]))
return 1
`;

const DEVICES_CAS_SCRIPT = `
local current = redis.call('GET', KEYS[1])
if (current or '') ~= ARGV[1] then
  return 0
end
redis.call('SET', KEYS[1], ARGV[2])
return 1
`;

export class QrChallengeConflictError extends Error {
  constructor() {
    super('QR auth challenge identifier already exists.');
    this.name = 'QrChallengeConflictError';
  }
}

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
  recordLinkedDevice(userId: string, device: LinkedDeviceRecord): Promise<void>;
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

  async function createChallengeIfAbsent(challenge: StoredQrChallenge): Promise<void> {
    if (redis) {
      const res = await redis.set(`${REDIS_CHALLENGE_PREFIX}${challenge.challengeId}`, JSON.stringify(challenge), {
        PX: CHALLENGE_RETENTION_MS,
        NX: true,
      });
      if (res === null || res === false) {
        throw new QrChallengeConflictError();
      }
      return;
    }
    let conflict = false;
    local.update((state) => {
      if (state.challenges[challenge.challengeId]) {
        conflict = true;
        return;
      }
      state.challenges[challenge.challengeId] = challenge;
    });
    if (conflict) {
      throw new QrChallengeConflictError();
    }
  }

  async function casChallenge(challengeId: string, expectedRaw: string, next: StoredQrChallenge): Promise<boolean> {
    if (!redis) {
      return false;
    }
    const key = `${REDIS_CHALLENGE_PREFIX}${challengeId}`;
    const nextRaw = JSON.stringify(next);
    if (typeof redis.eval === 'function') {
      const result = await redis.eval(CHALLENGE_CAS_SCRIPT, {
        keys: [key],
        arguments: [expectedRaw, nextRaw, String(CHALLENGE_RETENTION_MS)],
      });
      return result === 1;
    }
    // Fallback for minimal test doubles without Lua eval
    const current = await redis.get(key);
    if (current !== expectedRaw) return false;
    await redis.set(key, nextRaw, { PX: CHALLENGE_RETENTION_MS });
    return true;
  }

  async function listLinkedDevices(userId: string): Promise<LinkedDeviceRecord[]> {
    if (redis) {
      const raw = await redis.get(`${REDIS_DEVICES_PREFIX}${userId}`);
      return raw ? (JSON.parse(raw) as LinkedDeviceRecord[]) : [];
    }
    return local.read().linkedDevices[userId] ?? [];
  }

  async function addLinkedDevice(userId: string, device: LinkedDeviceRecord): Promise<void> {
    const mergeDevice = (existing: LinkedDeviceRecord[]) => {
      const deduped = existing.filter(
        (item) => !(item.kind === device.kind && item.name.toLowerCase() === device.name.toLowerCase()),
      );
      deduped.unshift(device);
      return deduped.slice(0, MAX_LINKED_DEVICES_PER_USER);
    };

    if (redis) {
      const key = `${REDIS_DEVICES_PREFIX}${userId}`;
      for (let attempt = 0; attempt < MAX_CAS_ATTEMPTS; attempt += 1) {
        const currentRaw = await redis.get(key);
        const existing = currentRaw ? (JSON.parse(currentRaw) as LinkedDeviceRecord[]) : [];
        const nextRaw = JSON.stringify(mergeDevice(existing));

        if (currentRaw === null) {
          const created = await redis.set(key, nextRaw, { NX: true });
          if (created !== null && created !== false) {
            return;
          }
          continue;
        }

        if (typeof redis.eval === 'function') {
          const swapped = await redis.eval(DEVICES_CAS_SCRIPT, {
            keys: [key],
            arguments: [currentRaw, nextRaw],
          });
          if (Number(swapped) === 1) {
            return;
          }
          continue;
        }

        await redis.set(key, nextRaw);
        return;
      }
      throw new Error('Concurrent linked-device update limit exceeded.');
    }

    local.update((state) => {
      const existing = state.linkedDevices[userId] ?? [];
      state.linkedDevices[userId] = mergeDevice(existing);
    });
  }

  async function createChallenge(input: CreateQrChallengeInput): Promise<PublicQrChallenge> {
    const validated = createQrChallengeSchema.parse(input);
    const nowMs = now();
    const ttlMs = validated.ttlSeconds
      ? Math.min(MAX_CHALLENGE_TTL_MS, Math.max(MIN_CHALLENGE_TTL_MS, validated.ttlSeconds * 1000))
      : DEFAULT_CHALLENGE_TTL_MS;

    const challengeId = `qr_${randomBytes(18).toString('base64url')}`;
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

    await createChallengeIfAbsent(stored);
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

    const evaluateTransition = (stored: StoredQrChallenge, nowMs: number):
      | { kind: 'forbidden' }
      | { kind: 'already_used' }
      | { kind: 'expired'; next: StoredQrChallenge }
      | { kind: 'decided'; next: StoredQrChallenge; linkedDevice: LinkedDeviceRecord | null } => {
      if (
        (stored.ownerUserId !== null && stored.ownerUserId !== userId) ||
        (stored.approvedByUserId !== null && stored.approvedByUserId !== userId)
      ) {
        return { kind: 'forbidden' };
      }
      if (stored.status !== 'pending') {
        return { kind: 'already_used' };
      }
      if (Date.parse(stored.expiresAt) <= nowMs) {
        return { kind: 'expired', next: { ...stored, status: 'expired' } };
      }
      const nowIso = new Date(nowMs).toISOString();
      const resolvedDeviceName =
        validated.deviceName ??
        stored.deviceName ??
        (stored.target === 'cloak_mac' ? 'Cloak on Mac' : 'regents.sh Web');
      const next: StoredQrChallenge = {
        ...stored,
        deviceName: resolvedDeviceName,
        ownerUserId: stored.ownerUserId ?? userId,
        approvedByUserId: userId,
        approvedAt: validated.decision === 'approve' ? nowIso : null,
        status: validated.decision === 'approve' ? 'approved' : 'denied',
      };
      const linkedDevice: LinkedDeviceRecord | null =
        validated.decision === 'approve'
          ? {
              id: `dev_${randomUUID()}`,
              name: resolvedDeviceName,
              kind: stored.target === 'cloak_mac' ? 'cloak_mac' : 'web',
              lastSeenAt: nowIso,
              pairedAt: nowIso,
            }
          : null;
      return { kind: 'decided', next, linkedDevice };
    };

    if (redis) {
      const key = `${REDIS_CHALLENGE_PREFIX}${validated.challengeId}`;
      for (let attempt = 0; attempt < MAX_CAS_ATTEMPTS; attempt += 1) {
        const raw = await redis.get(key);
        if (!raw) return { kind: 'not_found' };
        const stored = JSON.parse(raw) as StoredQrChallenge;
        const nowMs = now();
        const transition = evaluateTransition(stored, nowMs);
        if (transition.kind === 'forbidden' || transition.kind === 'already_used') {
          return transition;
        }
        const swapped = await casChallenge(validated.challengeId, raw, transition.next);
        if (!swapped) continue;
        if (transition.kind === 'expired') {
          return { kind: 'expired' };
        }
        if (transition.linkedDevice) {
          await addLinkedDevice(userId, transition.linkedDevice);
        }
        return {
          kind: 'decided',
          challenge: toPublicChallenge(transition.next, nowMs),
          linkedDevice: transition.linkedDevice,
        };
      }
      return { kind: 'already_used' };
    }

    let result: DecideQrChallengeResult = { kind: 'not_found' };
    let createdDevice: LinkedDeviceRecord | null = null;
    local.update((state) => {
      const stored = state.challenges[validated.challengeId];
      if (!stored) {
        result = { kind: 'not_found' };
        return;
      }
      const nowMs = now();
      const transition = evaluateTransition(stored, nowMs);
      if (transition.kind === 'forbidden' || transition.kind === 'already_used') {
        result = transition;
        return;
      }
      state.challenges[validated.challengeId] = transition.next;
      if (transition.kind === 'expired') {
        result = { kind: 'expired' };
        return;
      }
      createdDevice = transition.linkedDevice;
      result = {
        kind: 'decided',
        challenge: toPublicChallenge(transition.next, nowMs),
        linkedDevice: transition.linkedDevice,
      };
    });

    if (createdDevice) {
      await addLinkedDevice(userId, createdDevice);
    }
    return result;
  }

  return {
    createChallenge,
    getChallengeForUser,
    decideChallenge,
    listLinkedDevices,
    recordLinkedDevice: addLinkedDevice,
  };
}
