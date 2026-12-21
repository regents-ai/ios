import { createJsonFileStore } from './jsonFileStore.js';

export type RampStatus =
  | 'awaitingCheckout'
  | 'pending'
  | 'transferRequired'
  | 'submitted'
  | 'complete'
  | 'failed'
  | 'expired';
export type Ramp = {
  id: string;
  owner: string;
  direction: 'buy' | 'sell';
  method: 'coinbase' | 'applePay';
  walletAddress: string;
  amount: string;
  amountSide: 'fiat' | 'crypto';
  currency: string;
  country: string;
  subdivision?: string | undefined;
  paymentMethod?: string | undefined;
  status: RampStatus;
  createdAt: string;
  updatedAt: string;
  quote?: {
    fiatCurrency: string;
    fiatAmount: string;
    cryptoAmount: string;
    fees?: string;
    expiresAt: string;
    estimatedArrival?: string;
  };
  app2app?: {
    registration?: { challenge: string; expiresAt: string };
    purchase?: { challenge: string; expiresAt: string; keyId: string; issued?: boolean };
  };
  link?: string;
  providerId?: string;
  userOperationHash?: string;
  transactionHash?: string;
  transfer?: { address: string; amount: string; currency: 'USDC'; network: 'base'; expiresAt: string };
  settlement?: { fiatCurrency: string; fiatAmount?: string; cryptoAmount?: string; fees?: string };
  failureReason?: string;
  refundAddress?: string;
};
export class RampError extends Error {
  constructor(
    readonly status: number,
    message: string,
    readonly code = 'RampUnavailable',
  ) {
    super(message);
  }
}

type Redis = {
  get(key: string): Promise<string | null>;
  eval(script: string, options: { keys: string[]; arguments: string[] }): Promise<unknown>;
  zRange(key: string, start: number, stop: number, options: { REV: boolean }): Promise<string[]>;
  mGet(keys: string[]): Promise<(string | null)[]>;
};

const MAX_CAS_ATTEMPTS = 20;
const MAX_OWNER_INDEX_ENTRIES = 500;

// The receipt and its owner's activity index change together on every server instance.
// Retain at most MAX_OWNER_INDEX_ENTRIES newest entries per owner sorted set.
const compareAndSave = `
if (redis.call('GET', KEYS[1]) or '') ~= ARGV[1] then return 0 end
if ARGV[4] == 'quoted' then
  redis.call('SET', KEYS[1], ARGV[2])
  redis.call('ZADD', KEYS[2], ARGV[3], KEYS[1])
  redis.call('ZREMRANGEBYRANK', KEYS[2], 0, -${MAX_OWNER_INDEX_ENTRIES + 1})
else
  redis.call('SET', KEYS[1], ARGV[2], 'EX', 86400)
end
if #KEYS == 3 then redis.call('SET', KEYS[3], KEYS[1]) end
return 1`;
export function createRampStore(redis?: Redis | null) {
  const local = createJsonFileStore<Record<string, Ramp>>('coinbase-ramps.json', () => ({}));
  const key = (id: string) => 'ramp:attempt:' + id;
  const index = (owner: string) => 'ramp:owner:' + owner;
  async function read(id: string): Promise<Ramp | undefined> {
    if (!redis) return local.read()[id];
    const raw = await redis.get(key(id));
    return raw ? JSON.parse(raw) : undefined;
  }
  async function readOrder(orderId: string): Promise<Ramp | undefined> {
    if (!redis)
      return Object.values(local.read()).find((r) => r.method === 'applePay' && r.providerId === orderId);
    const attemptKey = await redis.get('ramp:order:' + orderId);
    const raw = attemptKey && (await redis.get(attemptKey));
    return raw ? JSON.parse(raw) : undefined;
  }
  async function update(id: string, edit: (current: Ramp | undefined) => Ramp): Promise<Ramp> {
    if (!redis) {
      let saved!: Ramp;
      local.update((rows) => {
        saved = edit(rows[id]);
        rows[id] = saved;
      });
      return saved;
    }
    for (let attempt = 0; attempt < MAX_CAS_ATTEMPTS; attempt += 1) {
      const old = await redis.get(key(id));
      const saved = edit(old ? JSON.parse(old) : undefined);
      const next = JSON.stringify(saved);
      if (next === old) return saved;
      const written = await redis.eval(compareAndSave, {
        keys: [
          key(id),
          index(saved.owner),
          ...(saved.method === 'applePay' && saved.providerId ? ['ramp:order:' + saved.providerId] : []),
        ],
        arguments: [old ?? '', next, String(Date.parse(saved.createdAt)), saved.quote ? 'quoted' : 'reserved'],
      });
      if (written === 1) return saved;
    }
    throw new RampError(409, 'This payment changed while saving. Please try again.', 'RampConflict');
  }
  async function list(owner: string): Promise<Ramp[]> {
    if (!redis)
      return Object.values(local.read())
        .filter((r) => r.owner === owner && r.quote)
        .sort((a, b) => b.createdAt.localeCompare(a.createdAt))
        .slice(0, 100);
    const ids = await redis.zRange(index(owner), 0, 99, { REV: true });
    if (!ids.length) return [];
    return (await redis.mGet(ids)).flatMap((raw) => (raw ? [JSON.parse(raw) as Ramp] : []));
  }
  return { read, readOrder, update, list };
}
export type RampStore = ReturnType<typeof createRampStore>;

export function receipt(ramp: Ramp, includeCheckout = false) {
  const { owner: _, app2app: _deviceSession, link, ...result } = ramp;
  return includeCheckout && link ? { ...result, checkoutUrl: link } : result;
}
