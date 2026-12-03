import { createHash, randomUUID } from 'node:crypto';
import { z } from 'zod';

import { createJsonFileStore } from './jsonFileStore.js';

export const ONRAMP_EVENT_TYPES = [
  'onramp.transaction.created',
  'onramp.transaction.updated',
  'onramp.transaction.success',
  'onramp.transaction.failed',
  'offramp.transaction.created',
  'offramp.transaction.updated',
  'offramp.transaction.success',
  'offramp.transaction.failed',
] as const;

export type OnrampEventType = (typeof ONRAMP_EVENT_TYPES)[number];

export type CanonicalOnrampWebhook = {
  eventType: OnrampEventType;
  transactionId: string;
  partnerUserRef?: string;
  updateFingerprint?: string;
  orderId?: string;
  txHash?: string;
  walletAddress?: string;
  purchaseAmount?: string;
  purchaseCurrency?: string;
  destinationNetwork?: string;
  failureReason?: string;
};

type TransactionWebhookEventRecord = {
  eventType: string;
  transactionId: string;
  claimedAt?: string;
  claimId?: string;
  processedAt?: string;
  status: 'processing' | 'processed';
};

export const TRANSACTION_WEBHOOK_PROCESSING_LEASE_SECONDS = 60;
const TRANSACTION_WEBHOOK_PROCESSED_TTL_SECONDS = 60 * 60 * 24 * 90;

const processedEventStore = createJsonFileStore<{
  processedEvents: Record<string, TransactionWebhookEventRecord>;
}>('transaction-webhook-events.json', () => ({ processedEvents: {} }));

const amountObjectSchema = z.object({
  value: z.string().min(1),
  currency: z.string().min(1).optional(),
});

const inboundOnrampSchema = z.object({
  eventType: z.enum([...ONRAMP_EVENT_TYPES, 'onramp.transaction.completed']),
  transactionId: z.string().min(1).optional(),
  orderId: z.string().min(1).optional(),
  txHash: z.string().optional(),
  walletAddress: z.string().optional(),
  destinationAddress: z.string().optional(),
  partnerUserRef: z.string().min(1).optional(),
  failedPartnerUserRef: z.string().min(1).optional(),
  redirectUrl: z.string().optional(),
  purchaseAmount: z.union([z.string().min(1), amountObjectSchema]).optional(),
  purchaseCurrency: z.string().min(1).optional(),
  destinationNetwork: z.string().min(1).optional(),
  purchaseNetwork: z.string().min(1).optional(),
  failureReason: z.string().min(1).optional(),
});

function normalizeOnrampWebhook(inbound: z.infer<typeof inboundOnrampSchema>): CanonicalOnrampWebhook | null {
  const eventType: OnrampEventType =
    inbound.eventType === 'onramp.transaction.completed' ? 'onramp.transaction.success' : inbound.eventType;
  const purchaseAmount =
    typeof inbound.purchaseAmount === 'object' ? inbound.purchaseAmount.value : inbound.purchaseAmount;
  const purchaseCurrency =
    inbound.purchaseCurrency ??
    (typeof inbound.purchaseAmount === 'object' ? inbound.purchaseAmount.currency : undefined);
  const destinationNetwork = inbound.destinationNetwork ?? inbound.purchaseNetwork;

  const transactionId = inbound.transactionId ?? inbound.orderId;
  if (!transactionId) return null;
  let partnerUserRef = inbound.partnerUserRef ?? inbound.failedPartnerUserRef;
  if (!partnerUserRef && inbound.redirectUrl && eventType.startsWith('offramp.')) {
    try {
      const redirect = new URL(inbound.redirectUrl);
      if (redirect.protocol === 'regentsmobile:' && redirect.hostname === 'offramp-return') {
        const candidate = redirect.searchParams.get('rampId') ?? redirect.searchParams.get('partnerUserRef');
        if (candidate && z.uuid().safeParse(candidate).success) partnerUserRef = candidate.toLowerCase();
      }
    } catch {
      /* An incomplete redirect supplies no reference. */
    }
  }
  const walletAddress = inbound.walletAddress ?? inbound.destinationAddress;
  const webhook: CanonicalOnrampWebhook = {
    eventType,
    transactionId,
    ...(inbound.orderId ? { orderId: inbound.orderId } : {}),
    ...(inbound.txHash ? { txHash: inbound.txHash } : {}),
    ...(walletAddress ? { walletAddress } : {}),
    ...(partnerUserRef ? { partnerUserRef } : {}),
    ...(purchaseAmount ? { purchaseAmount } : {}),
    ...(purchaseCurrency ? { purchaseCurrency } : {}),
    ...(destinationNetwork ? { destinationNetwork } : {}),
    ...(inbound.failureReason ? { failureReason: inbound.failureReason } : {}),
  };

  if (eventType === 'onramp.transaction.success') {
    if (
      !webhook.partnerUserRef ||
      !webhook.purchaseAmount ||
      !webhook.purchaseCurrency ||
      !webhook.destinationNetwork
    ) {
      return null;
    }
  }

  if (
    (eventType.endsWith('.failed') || eventType === 'offramp.transaction.success') &&
    !webhook.partnerUserRef
  ) {
    return null;
  }

  return webhook;
}

export function parseCanonicalTransactionWebhook(
  rawBody: string,
): { kind: 'ok'; webhook: CanonicalOnrampWebhook } | { kind: 'invalid' } {
  let parsedJson: unknown;
  try {
    parsedJson = JSON.parse(rawBody);
  } catch {
    return { kind: 'invalid' };
  }

  const onramp = inboundOnrampSchema.safeParse(parsedJson);
  if (onramp.success) {
    const webhook = normalizeOnrampWebhook(onramp.data);
    if (!webhook) return { kind: 'invalid' };
    if (webhook.eventType.endsWith('.updated'))
      webhook.updateFingerprint = createHash('sha256').update(rawBody).digest('hex');
    return { kind: 'ok', webhook };
  }

  return { kind: 'invalid' };
}

type RedisLike = {
  get(key: string): Promise<string | null>;
  set(key: string, value: string, options?: { EX?: number; NX?: boolean }): Promise<string | null>;
  eval(script: string, options: { keys: string[]; arguments: string[] }): Promise<unknown>;
};

export function transactionWebhookDedupeKey(
  webhook: Pick<CanonicalOnrampWebhook, 'eventType' | 'transactionId' | 'updateFingerprint'>,
) {
  return [webhook.eventType, webhook.transactionId, webhook.updateFingerprint].filter(Boolean).join(':');
}

function parseEventRecord(value: string | null): TransactionWebhookEventRecord | null {
  if (!value) {
    return null;
  }

  try {
    const parsed = JSON.parse(value) as TransactionWebhookEventRecord;
    return parsed.status === 'processed' || parsed.status === 'processing' ? parsed : null;
  } catch {
    return null;
  }
}

const claims = new WeakMap<CanonicalOnrampWebhook, string>();

function processingRecord(webhook: CanonicalOnrampWebhook, now = new Date()): TransactionWebhookEventRecord {
  return {
    eventType: webhook.eventType,
    transactionId: webhook.transactionId,
    claimedAt: now.toISOString(),
    claimId: randomUUID(),
    status: 'processing',
  };
}

function processedRecord(webhook: CanonicalOnrampWebhook): TransactionWebhookEventRecord {
  return {
    eventType: webhook.eventType,
    transactionId: webhook.transactionId,
    processedAt: new Date().toISOString(),
    status: 'processed',
  };
}

export async function hasProcessedTransactionWebhookEvent(
  webhook: CanonicalOnrampWebhook,
  redis?: RedisLike | null,
) {
  const key = transactionWebhookDedupeKey(webhook);

  if (redis) {
    return parseEventRecord(await redis.get(`transaction-webhook:${key}`))?.status === 'processed';
  }

  return processedEventStore.read().processedEvents[key]?.status === 'processed';
}

export async function markTransactionWebhookEventProcessed(
  webhook: CanonicalOnrampWebhook,
  redis?: RedisLike | null,
) {
  const key = transactionWebhookDedupeKey(webhook);
  const record = processedRecord(webhook);

  const claim = claims.get(webhook);
  if (!claim) throw new Error('Webhook delivery has no active claim');
  if (redis) {
    const updated = await redis.eval(
      "if redis.call('GET',KEYS[1]) ~= ARGV[1] then return 0 end redis.call('SET',KEYS[1],ARGV[2],'EX',ARGV[3]) return 1",
      {
        keys: ['transaction-webhook:' + key],
        arguments: [claim, JSON.stringify(record), String(TRANSACTION_WEBHOOK_PROCESSED_TTL_SECONDS)],
      },
    );
    if (updated !== 1) throw new Error('Webhook delivery claim expired');
    return;
  }
  processedEventStore.update((state) => {
    if (JSON.stringify(state.processedEvents[key]) !== claim)
      throw new Error('Webhook delivery claim expired');
    state.processedEvents[key] = record;
  });
}

export type TransactionWebhookClaimResult = 'claimed' | 'processing' | 'processed';

export async function claimTransactionWebhookEvent(
  webhook: CanonicalOnrampWebhook,
  redis?: RedisLike | null,
  now = new Date(),
): Promise<TransactionWebhookClaimResult> {
  const key = transactionWebhookDedupeKey(webhook);
  const record = processingRecord(webhook, now);

  if (redis) {
    const claimed =
      (await redis.set(`transaction-webhook:${key}`, JSON.stringify(record), {
        EX: TRANSACTION_WEBHOOK_PROCESSING_LEASE_SECONDS,
        NX: true,
      })) !== null;

    if (claimed) {
      claims.set(webhook, JSON.stringify(record));
      return 'claimed';
    }

    const existing = parseEventRecord(await redis.get(`transaction-webhook:${key}`));
    return existing?.status === 'processed' ? 'processed' : 'processing';
  }

  let result: TransactionWebhookClaimResult = 'processing';
  processedEventStore.update((state) => {
    const existing = state.processedEvents[key];

    if (!existing || processingLeaseExpired(existing, now)) {
      state.processedEvents[key] = record;
      claims.set(webhook, JSON.stringify(record));
      result = 'claimed';
      return;
    }

    result = existing.status === 'processed' ? 'processed' : 'processing';
  });

  return result;
}

export async function releaseTransactionWebhookEventClaim(
  webhook: CanonicalOnrampWebhook,
  redis?: RedisLike | null,
) {
  const key = transactionWebhookDedupeKey(webhook);

  const claim = claims.get(webhook);
  if (!claim) return;
  if (redis) {
    await redis.eval(
      "if redis.call('GET',KEYS[1]) == ARGV[1] then return redis.call('DEL',KEYS[1]) end return 0",
      { keys: ['transaction-webhook:' + key], arguments: [claim] },
    );
    return;
  }
  processedEventStore.update((state) => {
    if (JSON.stringify(state.processedEvents[key]) === claim) delete state.processedEvents[key];
  });
}

export function resetTransactionWebhookEventStoreForTests() {
  processedEventStore.reset();
}

function processingLeaseExpired(record: TransactionWebhookEventRecord, now: Date) {
  if (record.status !== 'processing') {
    return false;
  }

  if (!record.claimedAt) {
    return true;
  }

  const claimedAtMs = Date.parse(record.claimedAt);
  return (
    !Number.isFinite(claimedAtMs) ||
    now.getTime() - claimedAtMs >= TRANSACTION_WEBHOOK_PROCESSING_LEASE_SECONDS * 1000
  );
}
