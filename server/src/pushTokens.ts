import {
  parseStoredPushTokens,
  upsertPushTokenRecord,
  type PushTokenRecord,
} from './pushDelivery.js';

type RedisLike = {
  get(key: string): Promise<string | null>;
  set(key: string, value: string): Promise<unknown>;
  eval?(script: string, options: { keys: string[]; arguments: string[] }): Promise<unknown>;
};

const PUSH_TOKEN_KEY_PREFIX = 'pushtoken:';
const MAX_CAS_ATTEMPTS = 20;
const MAX_LOCAL_USERS = 1000;

const PUSH_TOKEN_CAS_SCRIPT = `
local current = redis.call('GET', KEYS[1])
if (current or '') ~= ARGV[1] then
  return 0
end
redis.call('SET', KEYS[1], ARGV[2])
return 1
`;

export type PushTokenStore = {
  readForUser(userId: string): Promise<PushTokenRecord[]>;
  upsertForUser(userId: string, tokenData: PushTokenRecord): Promise<PushTokenRecord[]>;
  localSize(): number;
};

/**
 * Push token persistence backed by atomic Redis Lua CAS in production and a
 * bounded LRU map in local development. Preserves the exact `pushtoken:<userId>`
 * key layout across deployments.
 */
export function createPushTokenStore(options?: {
  redis?: RedisLike | null;
  maxLocalUsers?: number;
}): PushTokenStore {
  const redis = options?.redis ?? null;
  const maxLocalUsers = Math.max(1, options?.maxLocalUsers ?? MAX_LOCAL_USERS);
  const localStore = new Map<string, PushTokenRecord[]>();

  function setLocalBounded(userId: string, records: PushTokenRecord[]) {
    if (localStore.has(userId)) {
      localStore.delete(userId);
    } else if (localStore.size >= maxLocalUsers) {
      const oldestKey = localStore.keys().next().value;
      if (oldestKey !== undefined) {
        localStore.delete(oldestKey);
      }
    }
    localStore.set(userId, records);
  }

  async function readForUser(userId: string): Promise<PushTokenRecord[]> {
    if (redis) {
      const data = await redis.get(`${PUSH_TOKEN_KEY_PREFIX}${userId}`);
      return data ? parseStoredPushTokens(data) : [];
    }
    const existing = localStore.get(userId);
    if (!existing) return [];
    // Refresh recency for LRU ordering.
    localStore.delete(userId);
    localStore.set(userId, existing);
    return existing;
  }

  async function upsertForUser(userId: string, tokenData: PushTokenRecord): Promise<PushTokenRecord[]> {
    if (redis) {
      const key = `${PUSH_TOKEN_KEY_PREFIX}${userId}`;
      for (let attempt = 0; attempt < MAX_CAS_ATTEMPTS; attempt += 1) {
        const currentRaw = await redis.get(key);
        const existing = currentRaw ? parseStoredPushTokens(currentRaw) : [];
        const next = upsertPushTokenRecord(existing, tokenData);
        const nextRaw = JSON.stringify(next);

        if (typeof redis.eval === 'function') {
          const swapped = await redis.eval(PUSH_TOKEN_CAS_SCRIPT, {
            keys: [key],
            arguments: [currentRaw ?? '', nextRaw],
          });
          if (Number(swapped) === 1) {
            return next;
          }
          continue;
        }

        await redis.set(key, nextRaw);
        return next;
      }
      throw new Error('Concurrent push token update limit exceeded.');
    }

    const existing = localStore.get(userId) ?? [];
    const next = upsertPushTokenRecord(existing, tokenData);
    setLocalBounded(userId, next);
    return next;
  }

  return {
    readForUser,
    upsertForUser,
    localSize: () => localStore.size,
  };
}
