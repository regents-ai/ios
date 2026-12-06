import { z } from 'zod';

import { createJsonFileStore } from './jsonFileStore.js';

/**
 * Per-agent / Cloak Mac spend guardrails persisted in JsonFileStore (or Redis
 * in release runtimes). Amounts are integer micro-USDC (1 USDC = 1_000_000).
 *
 * Policy evaluation is strictly fail-closed:
 * - Invalid or non-positive amounts are denied.
 * - Missing policies never auto-approve (`require_face_id`).
 * - Paused policies are always denied.
 * - Any single payment above `faceIdThresholdMicroUSDC` or pushing daily spend
 *   above `dailyAutoApproveLimitMicroUSDC` requires Face ID confirmation.
 */

export const MAX_MICRO_USDC = 1_000_000_000_000; // $1,000,000.00
export const MAX_POLICIES_PER_USER = 100;

export const SPEND_POLICY_SUBJECT_KINDS = ['agent', 'cloak_mac'] as const;
export type SpendPolicySubjectKind = (typeof SPEND_POLICY_SUBJECT_KINDS)[number];

export const spendPolicySubjectKindSchema = z.enum(SPEND_POLICY_SUBJECT_KINDS);

export const microUsdcSchema = z
  .number()
  .int()
  .min(0)
  .max(MAX_MICRO_USDC)
  .refine((n) => Number.isSafeInteger(n), 'Amount must be a safe integer');

export const spendPolicyUpsertSchema = z
  .object({
    subjectId: z
      .string()
      .trim()
      .min(1)
      .max(128)
      .regex(/^[a-zA-Z0-9._:@-]+$/, 'Invalid subject identifier'),
    subjectName: z.string().trim().min(1).max(80),
    subjectKind: spendPolicySubjectKindSchema,
    dailyAutoApproveLimitMicroUSDC: microUsdcSchema,
    faceIdThresholdMicroUSDC: microUsdcSchema,
    isPaused: z.boolean(),
  })
  .strict();

export type SpendPolicyUpsertInput = z.infer<typeof spendPolicyUpsertSchema>;

const storedSpendPolicySchema = z
  .object({
    subjectId: z.string().min(1),
    subjectName: z.string().min(1),
    subjectKind: spendPolicySubjectKindSchema,
    dailyAutoApproveLimitMicroUSDC: microUsdcSchema,
    faceIdThresholdMicroUSDC: microUsdcSchema,
    spentTodayMicroUSDC: microUsdcSchema,
    spentDay: z.string().regex(/^\d{4}-\d{2}-\d{2}$/),
    isPaused: z.boolean(),
    updatedAt: z.string().datetime(),
  })
  .strict();

export type StoredSpendPolicy = z.infer<typeof storedSpendPolicySchema>;

export type SpendPolicyRecord = {
  subjectId: string;
  subjectName: string;
  subjectKind: SpendPolicySubjectKind;
  dailyAutoApproveLimitMicroUSDC: number;
  faceIdThresholdMicroUSDC: number;
  spentTodayMicroUSDC: number;
  isPaused: boolean;
  updatedAt: string;
  resetAt: string;
};

export type SpendPolicyDecision = 'auto_approve' | 'require_face_id' | 'deny';

export type SpendPolicyEvaluationReason =
  | 'within_policy'
  | 'no_policy'
  | 'policy_paused'
  | 'exceeds_face_id_threshold'
  | 'exceeds_daily_limit'
  | 'invalid_amount';

export type SpendPolicyEvaluation = {
  decision: SpendPolicyDecision;
  reason: SpendPolicyEvaluationReason;
  requiresFaceId: boolean;
  remainingDailyAutoApproveMicroUSDC: number;
};

export type SpendPoliciesFileState = {
  users: Record<string, Record<string, StoredSpendPolicy>>;
};

export type SpendPoliciesFileStore = {
  read(): SpendPoliciesFileState;
  update(mutator: (state: SpendPoliciesFileState) => void): SpendPoliciesFileState;
};

type RedisLike = {
  get(key: string): Promise<string | null>;
  set(key: string, value: string): Promise<unknown>;
};

const REDIS_PREFIX = 'regents:spend-policies:v1:user:';

export function utcDayKey(nowMs: number): string {
  return new Date(nowMs).toISOString().slice(0, 10);
}

export function nextUtcMidnightIso(nowMs: number): string {
  const date = new Date(nowMs);
  const nextMidnight = Date.UTC(date.getUTCFullYear(), date.getUTCMonth(), date.getUTCDate() + 1, 0, 0, 0, 0);
  return new Date(nextMidnight).toISOString();
}

export function effectiveSpentToday(policy: Pick<StoredSpendPolicy, 'spentTodayMicroUSDC' | 'spentDay'>, nowMs: number): number {
  return policy.spentDay === utcDayKey(nowMs) ? policy.spentTodayMicroUSDC : 0;
}

export function toPublicSpendPolicy(policy: StoredSpendPolicy, nowMs: number): SpendPolicyRecord {
  return {
    subjectId: policy.subjectId,
    subjectName: policy.subjectName,
    subjectKind: policy.subjectKind,
    dailyAutoApproveLimitMicroUSDC: policy.dailyAutoApproveLimitMicroUSDC,
    faceIdThresholdMicroUSDC: policy.faceIdThresholdMicroUSDC,
    spentTodayMicroUSDC: effectiveSpentToday(policy, nowMs),
    isPaused: policy.isPaused,
    updatedAt: policy.updatedAt,
    resetAt: nextUtcMidnightIso(nowMs),
  };
}

/**
 * Pure, fail-closed spend policy evaluator.
 * Accepts integer micro-USDC (number or bigint). Any non-positive, non-finite,
 * or out-of-range amount fails closed as `deny`.
 */
export function evaluateSpendPolicy(
  policy: SpendPolicyRecord | StoredSpendPolicy | null | undefined,
  amountMicroUSDC: number | bigint,
  nowMs: number = Date.now(),
): SpendPolicyEvaluation {
  let amount: number;
  if (typeof amountMicroUSDC === 'bigint') {
    if (amountMicroUSDC <= 0n || amountMicroUSDC > BigInt(MAX_MICRO_USDC)) {
      return {
        decision: 'deny',
        reason: 'invalid_amount',
        requiresFaceId: false,
        remainingDailyAutoApproveMicroUSDC: 0,
      };
    }
    amount = Number(amountMicroUSDC);
  } else {
    if (!Number.isSafeInteger(amountMicroUSDC) || amountMicroUSDC <= 0 || amountMicroUSDC > MAX_MICRO_USDC) {
      return {
        decision: 'deny',
        reason: 'invalid_amount',
        requiresFaceId: false,
        remainingDailyAutoApproveMicroUSDC: 0,
      };
    }
    amount = amountMicroUSDC;
  }

  if (!policy) {
    return {
      decision: 'require_face_id',
      reason: 'no_policy',
      requiresFaceId: true,
      remainingDailyAutoApproveMicroUSDC: 0,
    };
  }

  if (policy.isPaused) {
    return {
      decision: 'deny',
      reason: 'policy_paused',
      requiresFaceId: false,
      remainingDailyAutoApproveMicroUSDC: 0,
    };
  }

  const spentToday = 'spentDay' in policy ? effectiveSpentToday(policy, nowMs) : policy.spentTodayMicroUSDC;
  const remaining = Math.max(0, policy.dailyAutoApproveLimitMicroUSDC - spentToday);

  if (amount > policy.faceIdThresholdMicroUSDC) {
    return {
      decision: 'require_face_id',
      reason: 'exceeds_face_id_threshold',
      requiresFaceId: true,
      remainingDailyAutoApproveMicroUSDC: remaining,
    };
  }

  if (policy.dailyAutoApproveLimitMicroUSDC <= 0 || spentToday + amount > policy.dailyAutoApproveLimitMicroUSDC) {
    return {
      decision: 'require_face_id',
      reason: 'exceeds_daily_limit',
      requiresFaceId: true,
      remainingDailyAutoApproveMicroUSDC: remaining,
    };
  }

  return {
    decision: 'auto_approve',
    reason: 'within_policy',
    requiresFaceId: false,
    remainingDailyAutoApproveMicroUSDC: remaining - amount,
  };
}

export class SpendPolicyLimitError extends Error {
  constructor() {
    super(`You can configure up to ${MAX_POLICIES_PER_USER} spend policies.`);
    this.name = 'SpendPolicyLimitError';
  }
}

export type SpendPolicyStore = {
  list(userId: string): Promise<SpendPolicyRecord[]>;
  get(userId: string, subjectId: string): Promise<SpendPolicyRecord | null>;
  upsert(userId: string, input: SpendPolicyUpsertInput): Promise<SpendPolicyRecord>;
  recordSpend(userId: string, subjectId: string, amountMicroUSDC: number | bigint): Promise<SpendPolicyRecord | null>;
  evaluate(userId: string, subjectId: string, amountMicroUSDC: number | bigint): Promise<SpendPolicyEvaluation>;
};

const storedUserPoliciesSchema = z.record(z.string(), storedSpendPolicySchema);

export function createSpendPolicyStore(options?: {
  redis?: RedisLike | null;
  fileStore?: SpendPoliciesFileStore;
  now?: () => number;
}): SpendPolicyStore {
  const redis = options?.redis ?? null;
  const local =
    options?.fileStore ??
    createJsonFileStore<SpendPoliciesFileState>('spend-policies.json', () => ({ users: {} }));
  const now = options?.now ?? Date.now;

  async function readUserMap(userId: string): Promise<Record<string, StoredSpendPolicy>> {
    if (redis) {
      const raw = await redis.get(`${REDIS_PREFIX}${userId}`);
      if (!raw) return {};
      return storedUserPoliciesSchema.parse(JSON.parse(raw));
    }
    const userPolicies = local.read().users[userId];
    return userPolicies ? storedUserPoliciesSchema.parse(userPolicies) : {};
  }

  async function writeUserMap(userId: string, next: Record<string, StoredSpendPolicy>): Promise<void> {
    if (redis) {
      await redis.set(`${REDIS_PREFIX}${userId}`, JSON.stringify(next));
      return;
    }
    local.update((state) => {
      state.users[userId] = next;
    });
  }

  async function list(userId: string): Promise<SpendPolicyRecord[]> {
    const nowMs = now();
    const map = await readUserMap(userId);
    return Object.values(map)
      .map((policy) => toPublicSpendPolicy(policy, nowMs))
      .sort((a, b) => a.subjectName.localeCompare(b.subjectName) || a.subjectId.localeCompare(b.subjectId));
  }

  async function get(userId: string, subjectId: string): Promise<SpendPolicyRecord | null> {
    const nowMs = now();
    const map = await readUserMap(userId);
    const found = map[subjectId];
    return found ? toPublicSpendPolicy(found, nowMs) : null;
  }

  async function upsert(userId: string, input: SpendPolicyUpsertInput): Promise<SpendPolicyRecord> {
    const validated = spendPolicyUpsertSchema.parse(input);
    const nowMs = now();
    const today = utcDayKey(nowMs);
    const map = await readUserMap(userId);
    const existing = map[validated.subjectId];

    if (!existing && Object.keys(map).length >= MAX_POLICIES_PER_USER) {
      throw new SpendPolicyLimitError();
    }

    const spentTodayMicroUSDC = existing ? effectiveSpentToday(existing, nowMs) : 0;
    const saved: StoredSpendPolicy = {
      subjectId: validated.subjectId,
      subjectName: validated.subjectName,
      subjectKind: validated.subjectKind,
      dailyAutoApproveLimitMicroUSDC: validated.dailyAutoApproveLimitMicroUSDC,
      faceIdThresholdMicroUSDC: validated.faceIdThresholdMicroUSDC,
      spentTodayMicroUSDC,
      spentDay: today,
      isPaused: validated.isPaused,
      updatedAt: new Date(nowMs).toISOString(),
    };

    map[validated.subjectId] = saved;
    await writeUserMap(userId, map);
    return toPublicSpendPolicy(saved, nowMs);
  }

  async function recordSpend(
    userId: string,
    subjectId: string,
    amountMicroUSDC: number | bigint,
  ): Promise<SpendPolicyRecord | null> {
    const amount = typeof amountMicroUSDC === 'bigint' ? Number(amountMicroUSDC) : amountMicroUSDC;
    if (!Number.isSafeInteger(amount) || amount <= 0) {
      return null;
    }

    const nowMs = now();
    const today = utcDayKey(nowMs);
    const map = await readUserMap(userId);
    const existing = map[subjectId];
    if (!existing) {
      return null;
    }

    const baseSpent = effectiveSpentToday(existing, nowMs);
    const updated: StoredSpendPolicy = {
      ...existing,
      spentTodayMicroUSDC: Math.min(MAX_MICRO_USDC, baseSpent + amount),
      spentDay: today,
      updatedAt: new Date(nowMs).toISOString(),
    };
    map[subjectId] = updated;
    await writeUserMap(userId, map);
    return toPublicSpendPolicy(updated, nowMs);
  }

  async function evaluate(
    userId: string,
    subjectId: string,
    amountMicroUSDC: number | bigint,
  ): Promise<SpendPolicyEvaluation> {
    const nowMs = now();
    const map = await readUserMap(userId);
    const existing = map[subjectId] ?? null;
    return evaluateSpendPolicy(existing, amountMicroUSDC, nowMs);
  }

  return {
    list,
    get,
    upsert,
    recordSpend,
    evaluate,
  };
}
