import { randomUUID } from 'node:crypto';
import { z } from 'zod';

import { createJsonFileStore } from './jsonFileStore.js';
import { evmAddressSchema, type MobileAgentsDeps } from './mobileAgents.js';
import {
  formatUsdcAmount,
  listPaymentRequestsForUser,
  parseUsdcAmount,
  txHashSchema,
  type PaymentRequestRecord,
} from './paymentRequests.js';
import type { Ramp, RampStore } from './rampStore.js';

/**
 * Unified chronological activity ledger merging:
 * 1. Coinbase Onramp / Offramp transactions (`RampStore`)
 * 2. Agent Payment Requests (`paymentRequests`)
 * 3. Refills (Venice / Boundless / Cloak Mac refills persisted in `RefillStore`)
 *
 * Supports opaque cursor pagination and RFC 4180 formula-injection-safe CSV export.
 */

export const ACTIVITY_KINDS = ['onramp', 'offramp', 'payment_request', 'refill'] as const;
export type ActivityKind = (typeof ACTIVITY_KINDS)[number];

export const ACTIVITY_STATUSES = ['pending', 'complete', 'failed', 'declined', 'expired'] as const;
export type ActivityStatus = (typeof ACTIVITY_STATUSES)[number];

export const ACTIVITY_DIRECTIONS = ['in', 'out'] as const;
export type ActivityDirection = (typeof ACTIVITY_DIRECTIONS)[number];

export type UnifiedActivityItem = {
  id: string;
  kind: ActivityKind;
  title: string;
  subtitle: string | null;
  status: ActivityStatus;
  direction: ActivityDirection;
  amountUSDC: string;
  amountMicroUSDC: number | null;
  counterparty: string | null;
  txHash: string | null;
  baseScanUrl: string | null;
  timestamp: string;
};

export const REFILL_STATUSES = ['pending', 'complete', 'failed'] as const;

export const refillRecordSchema = z
  .object({
    id: z.string().min(1),
    userId: z.string().min(1),
    rail: z.string().trim().min(1).max(40),
    title: z.string().trim().min(1).max(120),
    subtitle: z.string().trim().max(200).nullable(),
    destinationAddress: evmAddressSchema,
    amountRaw: z.string().regex(/^[1-9][0-9]*$/),
    status: z.enum(REFILL_STATUSES),
    txHash: txHashSchema.nullable(),
    createdAt: z.string().datetime(),
  })
  .strict();

export type RefillRecord = z.infer<typeof refillRecordSchema>;

export type RefillsFileState = {
  users: Record<string, RefillRecord[]>;
};

export type RefillsFileStore = {
  read(): RefillsFileState;
  update(mutator: (state: RefillsFileState) => void): RefillsFileState;
};

type RedisLike = {
  get(key: string): Promise<string | null>;
  set(key: string, value: string): Promise<unknown>;
  eval?(script: string, options: { keys: string[]; arguments: string[] }): Promise<unknown>;
};

const REDIS_REFILLS_PREFIX = 'regents:mobile-refills:v1:user:';
const MAX_REFILLS_PER_USER = 200;
const MAX_REFILL_CAS_ATTEMPTS = 20;

const REFILLS_CAS_SCRIPT = `
local current = redis.call('GET', KEYS[1])
if (current or '') ~= ARGV[1] then
  return 0
end
redis.call('SET', KEYS[1], ARGV[2])
return 1
`;

export type RefillStore = {
  list(userId: string): Promise<RefillRecord[]>;
  record(
    userId: string,
    input: {
      rail: string;
      title: string;
      subtitle?: string | null;
      destinationAddress: string;
      amountRaw: string;
      status: 'pending' | 'complete' | 'failed';
      txHash?: string | null;
      createdAt?: string;
    },
  ): Promise<RefillRecord>;
};

export function createRefillStore(options?: {
  redis?: RedisLike | null;
  fileStore?: RefillsFileStore;
  now?: () => number;
}): RefillStore {
  const redis = options?.redis ?? null;
  const local =
    options?.fileStore ??
    createJsonFileStore<RefillsFileState>('mobile-refills.json', () => ({ users: {} }));
  const now = options?.now ?? Date.now;

  async function list(userId: string): Promise<RefillRecord[]> {
    if (redis) {
      const raw = await redis.get(`${REDIS_REFILLS_PREFIX}${userId}`);
      if (!raw) return [];
      return z.array(refillRecordSchema).parse(JSON.parse(raw));
    }
    const items = local.read().users[userId] ?? [];
    return z.array(refillRecordSchema).parse(items);
  }

  async function record(
    userId: string,
    input: {
      rail: string;
      title: string;
      subtitle?: string | null;
      destinationAddress: string;
      amountRaw: string;
      status: 'pending' | 'complete' | 'failed';
      txHash?: string | null;
      createdAt?: string;
    },
  ): Promise<RefillRecord> {
    const item = refillRecordSchema.parse({
      id: randomUUID(),
      userId,
      rail: input.rail,
      title: input.title,
      subtitle: input.subtitle ?? null,
      destinationAddress: input.destinationAddress,
      amountRaw: input.amountRaw,
      status: input.status,
      txHash: input.txHash ?? null,
      createdAt: input.createdAt ?? new Date(now()).toISOString(),
    });

    if (redis) {
      const key = `${REDIS_REFILLS_PREFIX}${userId}`;
      for (let attempt = 0; attempt < MAX_REFILL_CAS_ATTEMPTS; attempt += 1) {
        const currentRaw = await redis.get(key);
        const existing = currentRaw ? z.array(refillRecordSchema).parse(JSON.parse(currentRaw)) : [];
        const nextRaw = JSON.stringify([item, ...existing].slice(0, MAX_REFILLS_PER_USER));

        if (typeof redis.eval === 'function') {
          const swapped = await redis.eval(REFILLS_CAS_SCRIPT, {
            keys: [key],
            arguments: [currentRaw ?? '', nextRaw],
          });
          if (Number(swapped) === 1) {
            return item;
          }
          continue;
        }

        await redis.set(key, nextRaw);
        return item;
      }
      throw new Error('Concurrent refill update limit exceeded.');
    }

    local.update((state) => {
      const existing = z.array(refillRecordSchema).parse(state.users[userId] ?? []);
      state.users[userId] = [item, ...existing].slice(0, MAX_REFILLS_PER_USER);
    });
    return item;
  }

  return { list, record };
}

function baseScanTxUrl(txHash: string | null | undefined): string | null {
  if (!txHash || !/^0x[a-fA-F0-9]{64}$/.test(txHash)) {
    return null;
  }
  return `https://basescan.org/tx/${txHash}`;
}

function safeMicroNumber(raw: bigint | null): number | null {
  if (raw === null) return null;
  if (raw < 0n || raw > BigInt(Number.MAX_SAFE_INTEGER)) return null;
  return Number(raw);
}

function formatDecimalUsdc(rawDecimal: string): { display: string; micro: number | null } {
  const trimmed = rawDecimal.trim();
  const parsed = parseUsdcAmount(trimmed);
  if (parsed !== null) {
    return { display: formatUsdcAmount(parsed.toString()), micro: safeMicroNumber(parsed) };
  }
  return { display: trimmed, micro: null };
}

function mapRampStatus(status: Ramp['status']): ActivityStatus {
  switch (status) {
    case 'complete':
      return 'complete';
    case 'failed':
      return 'failed';
    case 'expired':
      return 'expired';
    case 'awaitingCheckout':
    case 'pending':
    case 'transferRequired':
    case 'submitted':
      return 'pending';
  }
}

export function rampToActivityItem(ramp: Ramp): UnifiedActivityItem {
  const isBuy = ramp.direction === 'buy';
  const rawUsdc = ramp.settlement?.cryptoAmount ?? ramp.quote?.cryptoAmount ?? ramp.amount;
  const { display, micro } = formatDecimalUsdc(rawUsdc);
  const txHash = ramp.transactionHash ?? null;

  return {
    id: `ramp:${ramp.id}`,
    kind: isBuy ? 'onramp' : 'offramp',
    title: isBuy
      ? ramp.method === 'applePay'
        ? 'Apple Pay Deposit'
        : 'Coinbase Deposit'
      : 'Coinbase Cash Out',
    subtitle: `${ramp.currency} · ${ramp.method === 'applePay' ? 'Apple Pay' : 'Coinbase'}`,
    status: mapRampStatus(ramp.status),
    direction: isBuy ? 'in' : 'out',
    amountUSDC: display,
    amountMicroUSDC: micro,
    counterparty: ramp.method === 'applePay' ? 'Coinbase (Apple Pay)' : 'Coinbase',
    txHash,
    baseScanUrl: baseScanTxUrl(txHash),
    timestamp: ramp.updatedAt || ramp.createdAt,
  };
}

export function paymentRequestToActivityItem(req: PaymentRequestRecord): UnifiedActivityItem {
  const rawBigInt = BigInt(req.amountRaw);
  const status: ActivityStatus =
    req.status === 'paid' ? 'complete' : req.status === 'declined' ? 'declined' : 'pending';

  return {
    id: `payment:${req.id}`,
    kind: 'payment_request',
    title: req.agentName,
    subtitle: req.note,
    status,
    direction: 'out',
    amountUSDC: formatUsdcAmount(req.amountRaw),
    amountMicroUSDC: safeMicroNumber(rawBigInt),
    counterparty: req.to,
    txHash: req.txHash,
    baseScanUrl: baseScanTxUrl(req.txHash),
    timestamp: req.createdAt,
  };
}

export function refillToActivityItem(refill: RefillRecord): UnifiedActivityItem {
  const rawBigInt = BigInt(refill.amountRaw);
  return {
    id: `refill:${refill.id}`,
    kind: 'refill',
    title: refill.title,
    subtitle: refill.subtitle ?? refill.rail,
    status: refill.status,
    direction: 'out',
    amountUSDC: formatUsdcAmount(refill.amountRaw),
    amountMicroUSDC: safeMicroNumber(rawBigInt),
    counterparty: refill.destinationAddress,
    txHash: refill.txHash,
    baseScanUrl: baseScanTxUrl(refill.txHash),
    timestamp: refill.createdAt,
  };
}

function compareActivityNewestFirst(a: UnifiedActivityItem, b: UnifiedActivityItem): number {
  const timeDiff = Date.parse(b.timestamp) - Date.parse(a.timestamp);
  if (timeDiff !== 0 && Number.isFinite(timeDiff)) {
    return timeDiff;
  }
  const isoDiff = b.timestamp.localeCompare(a.timestamp);
  if (isoDiff !== 0) {
    return isoDiff;
  }
  return b.id.localeCompare(a.id);
}

const cursorPayloadSchema = z
  .object({
    t: z.string().datetime(),
    i: z.string().min(1).max(200),
  })
  .strict();

export function encodeActivityCursor(item: Pick<UnifiedActivityItem, 'timestamp' | 'id'>): string {
  return Buffer.from(JSON.stringify({ t: item.timestamp, i: item.id }), 'utf8').toString('base64url');
}

export function decodeActivityCursor(cursor: string): { timestamp: string; id: string } | null {
  if (!cursor || cursor.length > 512) {
    return null;
  }
  try {
    const raw = Buffer.from(cursor, 'base64url').toString('utf8');
    const parsed = cursorPayloadSchema.safeParse(JSON.parse(raw));
    if (!parsed.success) {
      return null;
    }
    return { timestamp: parsed.data.t, id: parsed.data.i };
  } catch {
    return null;
  }
}

export type UnifiedActivityPage = {
  items: UnifiedActivityItem[];
  nextCursor: string | null;
};

export async function listUnifiedActivity(input: {
  userId: string;
  rampStore: Pick<RampStore, 'list'>;
  agentsDeps: MobileAgentsDeps;
  refillStore: Pick<RefillStore, 'list'>;
  cursor?: string | null;
  limit: number;
}): Promise<{ kind: 'ok'; page: UnifiedActivityPage } | { kind: 'invalid_cursor' }> {
  let cursorPoint: { timestamp: string; id: string } | null = null;
  if (input.cursor) {
    cursorPoint = decodeActivityCursor(input.cursor);
    if (!cursorPoint) {
      return { kind: 'invalid_cursor' };
    }
  }

  const [ramps, paymentRequests, refills] = await Promise.all([
    input.rampStore.list(input.userId),
    listPaymentRequestsForUser(input.userId, input.agentsDeps),
    input.refillStore.list(input.userId),
  ]);

  const merged: UnifiedActivityItem[] = [
    ...ramps.map(rampToActivityItem),
    ...paymentRequests.map(paymentRequestToActivityItem),
    ...refills.map(refillToActivityItem),
  ].sort(compareActivityNewestFirst);

  const afterCursor = cursorPoint
    ? merged.filter((item) => {
        const cmp = compareActivityNewestFirst(item, {
          ...item,
          timestamp: cursorPoint!.timestamp,
          id: cursorPoint!.id,
        });
        return cmp > 0;
      })
    : merged;

  const pageItems = afterCursor.slice(0, input.limit);
  const hasMore = afterCursor.length > input.limit;
  const lastItem = pageItems[pageItems.length - 1];

  return {
    kind: 'ok',
    page: {
      items: pageItems,
      nextCursor: hasMore && lastItem ? encodeActivityCursor(lastItem) : null,
    },
  };
}

const CSV_COLUMNS = [
  'id',
  'timestamp',
  'kind',
  'direction',
  'status',
  'title',
  'subtitle',
  'amountUSDC',
  'amountMicroUSDC',
  'counterparty',
  'txHash',
  'baseScanUrl',
] as const;

const FORMULA_TRIGGER_PATTERN = /^[\t\r\n ]*[=+\-@]|^[\t\r]/;

/**
 * Neutralizes spreadsheet formula injection (CSV/DDE injection) and applies
 * strict RFC 4180 quoting.
 */
export function formatSafeCsvCell(value: string | number | null | undefined, isNumericColumn = false): string {
  if (value === null || value === undefined) {
    return '';
  }

  if (isNumericColumn && typeof value === 'number' && Number.isFinite(value)) {
    return String(value);
  }

  let text = String(value);
  let neutralized = false;
  if (FORMULA_TRIGGER_PATTERN.test(text)) {
    text = `'${text}`;
    neutralized = true;
  }

  const needsQuotes = neutralized || /[",\r\n]/.test(text);
  if (!needsQuotes) {
    return text;
  }
  return `"${text.replace(/"/g, '""')}"`;
}

export function serializeActivityCsv(items: UnifiedActivityItem[]): string {
  const header = CSV_COLUMNS.join(',');
  const rows = items.map((item) =>
    [
      formatSafeCsvCell(item.id),
      formatSafeCsvCell(item.timestamp),
      formatSafeCsvCell(item.kind),
      formatSafeCsvCell(item.direction),
      formatSafeCsvCell(item.status),
      formatSafeCsvCell(item.title),
      formatSafeCsvCell(item.subtitle),
      formatSafeCsvCell(item.amountUSDC),
      formatSafeCsvCell(item.amountMicroUSDC, true),
      formatSafeCsvCell(item.counterparty),
      formatSafeCsvCell(item.txHash),
      formatSafeCsvCell(item.baseScanUrl),
    ].join(','),
  );
  return `${[header, ...rows].join('\r\n')}\r\n`;
}
