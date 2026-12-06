import assert from 'node:assert/strict';
import test from 'node:test';

import {
  createRefillStore,
  formatSafeCsvCell,
  type RefillsFileState,
} from './mobileActivity.js';
import { localMobileAgentsKv } from './mobileAgents.js';
import { createPaymentRequests, markPaymentRequestPaid } from './paymentRequests.js';
import type { Ramp } from './rampStore.js';
import { AGENT_WALLET, memoryEntriesStore, PROOF_HEADERS, routeRequester } from './routeHarness.testing.js';
import { createMobileActivityRoutes } from './routes/mobileActivity.js';
import { createMobileAgentRoutes } from './routes/mobileAgents.js';

const DEST_WALLET = '0x4B0897b0513fdC7C541B6d9D7E929C4e5364D2dB';
const TX_1 = `0x${'11'.repeat(32)}`;
const TX_2 = `0x${'22'.repeat(32)}`;
const TX_3 = `0x${'33'.repeat(32)}`;

function memoryRefillFileStore() {
  let state: RefillsFileState = { users: {} };
  const clone = (v: RefillsFileState): RefillsFileState => JSON.parse(JSON.stringify(v));
  return {
    read: () => clone(state),
    update(mutator: (draft: RefillsFileState) => void) {
      const next = clone(state);
      mutator(next);
      state = next;
      return clone(next);
    },
  };
}

test('GET /mobile/activity merges ramps, payment requests, and refills chronologically with cursor pagination', async () => {
  const kv = localMobileAgentsKv(memoryEntriesStore());
  const refillStore = createRefillStore({ fileStore: memoryRefillFileStore() });
  const verifySignedRequest = async () => ({ kind: 'verified' as const, walletAddress: AGENT_WALLET });

  const rampsByUser: Record<string, Ramp[]> = {
    'did:privy:alice': [
      {
        id: 'ramp-buy-1',
        owner: 'did:privy:alice',
        direction: 'buy',
        method: 'applePay',
        walletAddress: DEST_WALLET,
        amount: '25.00',
        amountSide: 'fiat',
        currency: 'USD',
        country: 'US',
        subdivision: 'NY',
        status: 'complete',
        createdAt: '2026-12-06T10:00:00.000Z',
        updatedAt: '2026-12-06T10:01:00.000Z',
        settlement: { fiatCurrency: 'USD', fiatAmount: '25.00', cryptoAmount: '25.00' },
        transactionHash: TX_1,
      },
      {
        id: 'ramp-sell-1',
        owner: 'did:privy:alice',
        direction: 'sell',
        method: 'coinbase',
        walletAddress: DEST_WALLET,
        amount: '10.00',
        amountSide: 'crypto',
        currency: 'USD',
        country: 'US',
        subdivision: 'NY',
        status: 'pending',
        createdAt: '2026-12-06T14:00:00.000Z',
        updatedAt: '2026-12-06T14:00:00.000Z',
      },
    ],
    'did:privy:bob': [
      {
        id: 'ramp-bob',
        owner: 'did:privy:bob',
        direction: 'buy',
        method: 'coinbase',
        walletAddress: DEST_WALLET,
        amount: '99.00',
        amountSide: 'fiat',
        currency: 'USD',
        country: 'US',
        status: 'complete',
        createdAt: '2026-12-06T16:00:00.000Z',
        updatedAt: '2026-12-06T16:00:00.000Z',
      },
    ],
  };

  const agentRouter = createMobileAgentRoutes({
    kv,
    readUsdcBalances: async () => ({ kind: 'ok', balances: {} }),
    verifySignedRequest,
  });
  const activityRouter = createMobileActivityRoutes({
    rampStore: { list: async (owner) => rampsByUser[owner] ?? [] },
    kv,
    refillStore,
  });
  const request = routeRequester(agentRouter, activityRouter);

  // Pair an agent and create a paid payment request at 12:00Z
  const code = (
    await request({
      method: 'POST',
      url: '/mobile/agents/pairing-codes',
      userId: 'did:privy:alice',
      body: { name: 'Muse', kind: 'muse' },
    })
  ).body.code;
  await request({ method: 'POST', url: '/agent/pair', rawBody: JSON.stringify({ code }), headers: PROOF_HEADERS });
  await request({
    method: 'POST',
    url: `/mobile/agents/pairing-codes/${code}/confirm`,
    userId: 'did:privy:alice',
  });

  const created = await createPaymentRequests(
    AGENT_WALLET,
    { to: AGENT_WALLET, amountRaw: 5_000_000n, note: 'Weekly Venice compute' },
    { kv, now: () => Date.parse('2026-12-06T12:00:00.000Z') },
  );
  assert.equal(created.kind, 'created');
  await markPaymentRequestPaid('did:privy:alice', created.requests[0]!.id, TX_2, { kv });

  // Record a Venice refill at 15:00Z
  await refillStore.record('did:privy:alice', {
    rail: 'venice',
    title: 'Venice Credit Refill',
    subtitle: 'Cloak on Mac',
    destinationAddress: DEST_WALLET,
    amountRaw: 12_500_000n.toString(),
    status: 'complete',
    txHash: TX_3,
    createdAt: '2026-12-06T15:00:00.000Z',
  });

  // Page 1 (limit=2): Refill (15:00Z), Offramp (14:00Z)
  const page1 = await request({
    method: 'GET',
    url: '/mobile/activity?limit=2',
    userId: 'did:privy:alice',
  });
  assert.equal(page1.status, 200);
  assert.equal(page1.body.items.length, 2);
  assert.equal(page1.body.items[0].kind, 'refill');
  assert.equal(page1.body.items[0].amountUSDC, '12.50');
  assert.equal(page1.body.items[0].baseScanUrl, `https://basescan.org/tx/${TX_3}`);
  assert.equal(page1.body.items[1].kind, 'offramp');
  assert.ok(typeof page1.body.nextCursor === 'string');

  // Page 2: Payment Request (12:00Z), Onramp (10:01Z)
  const page2 = await request({
    method: 'GET',
    url: `/mobile/activity?limit=2&cursor=${encodeURIComponent(page1.body.nextCursor)}`,
    userId: 'did:privy:alice',
  });
  assert.equal(page2.status, 200);
  assert.equal(page2.body.items.length, 2);
  assert.equal(page2.body.items[0].kind, 'payment_request');
  assert.equal(page2.body.items[0].status, 'complete');
  assert.equal(page2.body.items[0].baseScanUrl, `https://basescan.org/tx/${TX_2}`);
  assert.equal(page2.body.items[1].kind, 'onramp');
  assert.equal(page2.body.items[1].direction, 'in');
  assert.equal(page2.body.items[1].baseScanUrl, `https://basescan.org/tx/${TX_1}`);
  assert.equal(page2.body.nextCursor, null);

  // Invalid cursor rejected
  const badCursor = await request({
    method: 'GET',
    url: '/mobile/activity?cursor=not-valid-base64',
    userId: 'did:privy:alice',
  });
  assert.equal(badCursor.status, 400);
  assert.equal(badCursor.body.error.code, 'InvalidCursor');

  // Bob never sees Alice's entries
  const bobPage = await request({ method: 'GET', url: '/mobile/activity', userId: 'did:privy:bob' });
  assert.equal(bobPage.body.items.length, 1);
  assert.equal(bobPage.body.items[0].id, 'ramp:ramp-bob');
});

test('GET /mobile/activity?format=csv is RFC 4180 compliant and neutralizes spreadsheet formula injection', async () => {
  assert.equal(formatSafeCsvCell('=CMD|\' /C calc\'!A0'), `"'=CMD|' /C calc'!A0"`);
  assert.equal(formatSafeCsvCell('+1+1'), `"' +1+1"`.replace(' ', ''));
  assert.equal(formatSafeCsvCell('-2+3'), `"'-2+3"`);
  assert.equal(formatSafeCsvCell('@SUM(1+1)'), `"'@SUM(1+1)"`);
  assert.equal(formatSafeCsvCell('  =HYPERLINK("http://evil")'), `"'  =HYPERLINK(""http://evil"")"`);
  assert.equal(formatSafeCsvCell('\t=1+1'), `"'\t=1+1"`);
  assert.equal(formatSafeCsvCell('Hello, "World"\nLine2'), '"Hello, ""World""\nLine2"');
  assert.equal(formatSafeCsvCell(25_000_000, true), '25000000');

  const kv = localMobileAgentsKv(memoryEntriesStore());
  const refillStore = createRefillStore({ fileStore: memoryRefillFileStore() });
  await refillStore.record('did:privy:alice', {
    rail: 'venice',
    title: '=IMPORTXML("https://evil.example")',
    subtitle: 'Quote "test", with comma',
    destinationAddress: DEST_WALLET,
    amountRaw: '5000000',
    status: 'complete',
    txHash: TX_1,
    createdAt: '2026-12-06T16:00:00.000Z',
  });

  const request = routeRequester(
    createMobileActivityRoutes({
      rampStore: { list: async () => [] },
      kv,
      refillStore,
    }),
  );

  const csvRes = await request({
    method: 'GET',
    url: '/mobile/activity?format=csv',
    userId: 'did:privy:alice',
  });
  assert.equal(csvRes.status, 200);
  assert.equal(csvRes.headers?.['content-type'], 'text/csv; charset=utf-8');
  assert.match(csvRes.headers?.['content-disposition'] ?? '', /regents-activity\.csv/);

  const csvText = csvRes.text ?? '';
  assert.ok(csvText.endsWith('\r\n'));
  const lines = csvText.split('\r\n').filter(Boolean);
  assert.equal(lines.length, 2);
  assert.equal(
    lines[0],
    'id,timestamp,kind,direction,status,title,subtitle,amountUSDC,amountMicroUSDC,counterparty,txHash,baseScanUrl',
  );
  assert.ok(lines[1]!.includes(`"'=IMPORTXML(""https://evil.example"")"`));
  assert.ok(lines[1]!.includes('"Quote ""test"", with comma"'));
});
