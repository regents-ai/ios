import assert from 'node:assert/strict';
import crypto from 'node:crypto';
import test, { beforeEach } from 'node:test';

import {
  claimTransactionWebhookEvent,
  hasProcessedTransactionWebhookEvent,
  markTransactionWebhookEventProcessed,
  parseCanonicalTransactionWebhook,
  releaseTransactionWebhookEventClaim,
  resetTransactionWebhookEventStoreForTests,
  TRANSACTION_WEBHOOK_PROCESSING_LEASE_SECONDS,
  transactionWebhookDedupeKey,
} from './onrampWebhook.js';
import { verifyWebhookSignature } from './verifyWebhookSignature.js';

const successWebhook = {
  eventType: 'onramp.transaction.success',
  transactionId: 'tx-1',
  partnerUserRef: 'user-1',
  purchaseAmount: '25.00',
  purchaseCurrency: 'USDC',
  destinationNetwork: 'base',
} as const;

beforeEach(() => {
  resetTransactionWebhookEventStoreForTests();
});

test('onramp webhook parser normalizes widget completed events and rejects offramp or malformed payloads', () => {
  const canonical = parseCanonicalTransactionWebhook(JSON.stringify(successWebhook));
  assert.equal(canonical.kind, 'ok');

  const widget = parseCanonicalTransactionWebhook(JSON.stringify({
    eventType: 'onramp.transaction.completed',
    transactionId: 'tx-widget',
    partnerUserRef: 'user-1',
    purchaseAmount: { value: '4.81', currency: 'USDC' },
    purchaseNetwork: 'base',
  }));
  assert.equal(widget.kind, 'ok');
  if (widget.kind === 'ok') {
    assert.equal(widget.webhook.eventType, 'onramp.transaction.success');
    assert.equal(widget.webhook.purchaseAmount, '4.81');
    assert.equal(widget.webhook.purchaseCurrency, 'USDC');
    assert.equal(widget.webhook.destinationNetwork, 'base');
    assert.equal(transactionWebhookDedupeKey(widget.webhook), 'onramp.transaction.success:tx-widget');
  }

  assert.equal(parseCanonicalTransactionWebhook(JSON.stringify({ eventType: 'offramp.transaction.success', transactionId: 'off-1' })).kind, 'invalid');
  assert.equal(parseCanonicalTransactionWebhook('{').kind, 'invalid');
  assert.equal(parseCanonicalTransactionWebhook(JSON.stringify({ ...successWebhook, partnerUserRef: undefined })).kind, 'invalid');
});

test('webhook claims enforce short lease, retryability, and idempotent completion', async () => {
  const parsed = parseCanonicalTransactionWebhook(JSON.stringify(successWebhook));
  assert.equal(parsed.kind, 'ok');
  if (parsed.kind !== 'ok') return;

  const t0 = new Date('2026-05-13T12:00:00.000Z');
  const afterLease = new Date(t0.getTime() + TRANSACTION_WEBHOOK_PROCESSING_LEASE_SECONDS * 1000);

  assert.equal(await claimTransactionWebhookEvent(parsed.webhook, null, t0), 'claimed');
  assert.equal(await claimTransactionWebhookEvent(parsed.webhook, null, t0), 'processing');
  assert.equal(await claimTransactionWebhookEvent(parsed.webhook, null, afterLease), 'claimed');
  await releaseTransactionWebhookEventClaim(parsed.webhook);
  assert.equal(await claimTransactionWebhookEvent(parsed.webhook, null, t0), 'claimed');
  await markTransactionWebhookEventProcessed(parsed.webhook);
  assert.equal(await hasProcessedTransactionWebhookEvent(parsed.webhook), true);
  assert.equal(await claimTransactionWebhookEvent(parsed.webhook, null, afterLease), 'processed');
});

test('webhook signature verifier rejects non-numeric timestamps and mismatched signature lengths', () => {
  const timestamp = String(Math.floor(Date.now() / 1000));
  const headers = { 'content-type': 'application/json' };
  const rawBody = JSON.stringify(successWebhook);
  const signedPayload = [timestamp, 'content-type', 'application/json', rawBody].join('.');
  const signature = crypto.createHmac('sha256', 'test-secret').update(signedPayload).digest('hex');

  assert.equal(verifyWebhookSignature(`t=${timestamp},h=content-type,v1=${signature}`, headers, rawBody, 'test-secret'), true);
  assert.equal(verifyWebhookSignature(`t=notanumber,h=content-type,v1=${signature}`, headers, rawBody, 'test-secret'), false);
  assert.equal(verifyWebhookSignature(`t=${timestamp},h=content-type,v1=deadbeef`, headers, rawBody, 'test-secret'), false);
});
