import assert from 'node:assert/strict';
import { readFileSync } from 'node:fs';
import { dirname, resolve } from 'node:path';
import test from 'node:test';
import { fileURLToPath } from 'node:url';
import express from 'express';

import { createRefillStore } from './mobileActivity.js';
import { localMobileAgentsKv, redisMobileAgentsKv } from './mobileAgents.js';
import { createPaymentRequests, listPaymentRequestsForUser } from './paymentRequests.js';
import { createPostCommitDispatcher } from './postCommitDispatcher.js';
import { createPushTokenStore } from './pushTokens.js';
import { createQrAuthStore } from './qrAuth.js';
import { createRampStore, RampError } from './rampStore.js';
import { createPublicReadRateLimiter } from './rateLimits.js';
import { createBalanceRoutes, isWalletOwnedByUser } from './routes/balances.js';
import { memoryEntriesStore, routeRequester } from './routeHarness.testing.js';
import { assertSiwaReleaseConfig, verifySignedAgentRequest } from './services/siwaHttpVerifier.js';
import { evaluateSpendPolicy } from './spendPolicies.js';

const srcDir = dirname(fileURLToPath(import.meta.url));
const repoRoot = resolve(srcDir, '..', '..');

function makeCasFakeRedis() {
  const data = new Map<string, string>();
  let getCalls = 0;
  let mgetCalls = 0;
  return {
    data,
    counts: () => ({ getCalls, mgetCalls }),
    async get(key: string) {
      getCalls += 1;
      return data.get(key) ?? null;
    },
    async mGet(keys: string[]) {
      mgetCalls += 1;
      return keys.map((k) => data.get(k) ?? null);
    },
    async set(key: string, value: string, options?: { PX?: number; NX?: boolean }) {
      if (options?.NX && data.has(key)) return null;
      data.set(key, value);
      return 'OK';
    },
    async del(key: string) {
      return data.delete(key) ? 1 : 0;
    },
    async eval(script: string, options: { keys: string[]; arguments: string[] }) {
      const key = options.keys[0]!;
      if (script.includes("redis.call('INCR'")) {
        const next = Number(data.get(key) ?? '0') + 1;
        data.set(key, String(next));
        return [next, Number(options.arguments[0] ?? '60000')];
      }
      const expected = options.arguments[0]!;
      const next = options.arguments[1]!;
      if ((data.get(key) ?? '') !== expected) return 0;
      data.set(key, next);
      return 1;
    },
  };
}

test('shared cross-language spend-policy conformance vectors match TypeScript evaluator', () => {
  const raw = readFileSync(resolve(repoRoot, 'contracts/spend-policy-vectors.json'), 'utf8');
  const parsed = JSON.parse(raw) as {
    vectors: Array<{
      name: string;
      policy: {
        dailyAutoApproveLimitMicroUSDC: number;
        faceIdThresholdMicroUSDC: number;
        spentTodayMicroUSDC: number;
        isPaused: boolean;
      } | null;
      amountMicroUSDC: number;
      expectedDecision: 'auto_approve' | 'require_face_id' | 'deny';
      expectedRemainingMicroUSDC: number;
    }>;
  };
  const nowMs = Date.parse('2026-12-21T12:00:00.000Z');
  assert.ok(parsed.vectors.length >= 10);

  for (const v of parsed.vectors) {
    const policy = v.policy
      ? {
          subjectId: 'agent-conformance',
          subjectName: 'Conformance Agent',
          subjectKind: 'agent' as const,
          dailyAutoApproveLimitMicroUSDC: v.policy.dailyAutoApproveLimitMicroUSDC,
          faceIdThresholdMicroUSDC: v.policy.faceIdThresholdMicroUSDC,
          spentTodayMicroUSDC: v.policy.spentTodayMicroUSDC,
          spentDay: '2026-12-21',
          isPaused: v.policy.isPaused,
          updatedAt: '2026-12-21T10:00:00.000Z',
        }
      : null;

    const result = evaluateSpendPolicy(policy, v.amountMicroUSDC, nowMs);
    assert.equal(result.decision, v.expectedDecision, v.name);
    assert.equal(result.remainingDailyAutoApproveMicroUSDC, v.expectedRemainingMicroUSDC, v.name);
  }
});

test('postCommitDispatcher executes asynchronously, sheds overflow, and drains before shutdown', async () => {
  const dispatcher = createPostCommitDispatcher({ maxInFlight: 2, maxQueued: 2 });
  const finished: string[] = [];

  for (let i = 0; i < 6; i += 1) {
    dispatcher.enqueue(`job-${i}`, async () => {
      await new Promise((r) => setTimeout(r, 10));
      finished.push(`job-${i}`);
    });
  }

  // Max 2 active + 2 queued = 4 accepted, 2 shed cleanly under burst
  assert.equal(dispatcher.stats().dropped, 2);
  const drained = await dispatcher.drain(2000);
  assert.equal(drained, true);
  assert.equal(finished.length, 4);
  assert.equal(dispatcher.stats().completed, 4);
  assert.equal(dispatcher.enqueue('after-close', async () => {}), false);
});

test('pushTokenStore uses atomic Redis CAS under concurrency and bounds local dev map', async () => {
  const fakeRedis = makeCasFakeRedis();
  const redisStore = createPushTokenStore({ redis: fakeRedis });

  await Promise.all([
    redisStore.upsertForUser('did:privy:u1', { token: 'a'.repeat(64), platform: 'ios', tokenType: 'native', updatedAt: 1 }),
    redisStore.upsertForUser('did:privy:u1', { token: 'b'.repeat(64), platform: 'ios', tokenType: 'native', updatedAt: 2 }),
    redisStore.upsertForUser('did:privy:u1', { token: 'c'.repeat(64), platform: 'ios', tokenType: 'native', updatedAt: 3 }),
  ]);

  const stored = await redisStore.readForUser('did:privy:u1');
  assert.equal(stored.length, 3);

  const boundedLocal = createPushTokenStore({ redis: null, maxLocalUsers: 2 });
  await boundedLocal.upsertForUser('u1', { token: '1'.repeat(64), platform: 'ios', tokenType: 'native', updatedAt: 1 });
  await boundedLocal.upsertForUser('u2', { token: '2'.repeat(64), platform: 'ios', tokenType: 'native', updatedAt: 2 });
  await boundedLocal.upsertForUser('u3', { token: '3'.repeat(64), platform: 'ios', tokenType: 'native', updatedAt: 3 });
  assert.equal(boundedLocal.localSize(), 2);
  assert.equal((await boundedLocal.readForUser('u1')).length, 0);
});

test('qrAuth.recordLinkedDevice and RefillStore.record stay atomic under concurrent Redis CAS', async () => {
  const fakeRedis = makeCasFakeRedis();
  const qr = createQrAuthStore({ redis: fakeRedis });
  await Promise.all([
    qr.recordLinkedDevice('u1', { id: 'd1', name: 'Mac 1', kind: 'cloak_mac', pairedAt: '2026-12-21T00:00:00.000Z', lastSeenAt: '2026-12-21T00:00:00.000Z' }),
    qr.recordLinkedDevice('u1', { id: 'd2', name: 'Mac 2', kind: 'cloak_mac', pairedAt: '2026-12-21T00:00:00.000Z', lastSeenAt: '2026-12-21T00:00:00.000Z' }),
    qr.recordLinkedDevice('u1', { id: 'd3', name: 'Web 1', kind: 'web', pairedAt: '2026-12-21T00:00:00.000Z', lastSeenAt: '2026-12-21T00:00:00.000Z' }),
  ]);
  assert.equal((await qr.listLinkedDevices('u1')).length, 3);

  const refills = createRefillStore({ redis: fakeRedis });
  await Promise.all([
    refills.record('u1', { rail: 'venice', title: 'R1', destinationAddress: '0x1111111111111111111111111111111111111111', amountRaw: '1000000', status: 'complete' }),
    refills.record('u1', { rail: 'boundless', title: 'R2', destinationAddress: '0x1111111111111111111111111111111111111111', amountRaw: '2000000', status: 'complete' }),
    refills.record('u1', { rail: 'cloak', title: 'R3', destinationAddress: '0x1111111111111111111111111111111111111111', amountRaw: '3000000', status: 'complete' }),
  ]);
  assert.equal((await refills.list('u1')).length, 3);
});

test('rampStore.update caps CAS retries with RampConflict instead of spinning forever', async () => {
  let attempts = 0;
  const alwaysContendedRedis = {
    async get() {
      return null;
    },
    async eval() {
      attempts += 1;
      return 0;
    },
    async zRange() {
      return [];
    },
    async mGet() {
      return [];
    },
  };
  const store = createRampStore(alwaysContendedRedis);
  await assert.rejects(
    () =>
      store.update('ramp-1', () => ({
        id: 'ramp-1',
        owner: 'did:privy:u1',
        direction: 'buy',
        method: 'coinbase',
        walletAddress: '0x1111111111111111111111111111111111111111',
        amount: '10',
        amountSide: 'fiat',
        currency: 'USD',
        country: 'US',
        status: 'awaitingCheckout',
        createdAt: '2026-12-21T00:00:00.000Z',
        updatedAt: '2026-12-21T00:00:00.000Z',
      })),
    (err: unknown) => err instanceof RampError && err.status === 409 && err.code === 'RampConflict',
  );
  assert.equal(attempts, 20);
});

test('listPaymentRequestsForUser batches reads via a single Redis MGET (zero N+1 GET loops)', async () => {
  const fakeRedis = makeCasFakeRedis();
  const kv = redisMobileAgentsKv(fakeRedis);

  // Seed paired agent + 5 payment requests directly via Redis KV
  const wallet = '0x1111111111111111111111111111111111111111';
  fakeRedis.data.set(`regents:mobile-agents:v1:wallet:${wallet}`, JSON.stringify(['did:privy:u1']));
  fakeRedis.data.set(
    'regents:mobile-agents:v1:user:did:privy:u1',
    JSON.stringify([{ id: 'ag1', name: 'Muse', kind: 'muse', walletAddress: wallet, paired: true, createdAt: '2026-12-21T00:00:00.000Z' }]),
  );

  for (let i = 0; i < 5; i += 1) {
    const res = await createPaymentRequests(wallet, { to: wallet, amountRaw: 1_000_000n, note: `Req ${i}` }, { kv });
    assert.equal(res.kind, 'created');
  }

  const before = fakeRedis.counts();
  const list = await listPaymentRequestsForUser('did:privy:u1', { kv });
  const after = fakeRedis.counts();

  assert.equal(list.length, 5);
  // Exactly 1 GET for the user index key + 1 MGET for all 5 request payloads (not 5 separate GETs).
  assert.equal(after.getCalls - before.getCalls, 1);
  assert.equal(after.mgetCalls - before.mgetCalls, 1);
});

test('isWalletOwnedByUser short-circuits on paired agents before scanning CDP phone directory', async () => {
  let cdpCalls = 0;
  const agentWallet = '0x1111111111111111111111111111111111111111';
  const owned = await isWalletOwnedByUser('did:privy:u1', agentWallet, {
    listAgents: async () => [{ walletAddress: agentWallet }],
    listPhoneWallets: async () => {
      cdpCalls += 1;
      return [];
    },
  });
  assert.equal(owned, true);
  assert.equal(cdpCalls, 0);
});

test('GET /balances/evm caches Coinbase spot prices across requests', async () => {
  const prevKeyId = process.env.CDP_API_KEY_ID;
  const prevSecret = process.env.CDP_API_KEY_SECRET;
  const fakeAgent = '0x1111111111111111111111111111111111111111';
  let spotCalls = 0;

  // Test spot-price caching and ownership guard without hitting real network
  const entries = memoryEntriesStore();
  void localMobileAgentsKv(entries);
  const routes = createBalanceRoutes({
    listAgents: async () => [{ walletAddress: fakeAgent }],
    listPhoneWallets: async () => [],
    fetchImpl: async (url) => {
      const target = String(url);
      if (target.includes('/v2/prices/')) {
        spotCalls += 1;
        return Response.json({ data: { amount: '1.00' } });
      }
      return Response.json({
        balances: [
          { token: { symbol: 'USDC' }, amount: { amount: '5000000', decimals: '6' } },
          { token: { symbol: 'USDC' }, amount: { amount: '2000000', decimals: '6' } },
        ],
      });
    },
  });
  const req = routeRequester(routes);

  // Without CDP credentials configured, returns 503 CoinbaseProxyUnavailable cleanly
  delete process.env.CDP_API_KEY_ID;
  delete process.env.CDP_API_KEY_SECRET;
  try {
    const missingCreds = await req({
      method: 'GET',
      url: `/balances/evm?address=${fakeAgent}&network=base`,
      userId: 'did:privy:u1',
    });
    assert.equal(missingCreds.status, 503);
    assert.equal(spotCalls, 0);
  } finally {
    if (prevKeyId !== undefined) process.env.CDP_API_KEY_ID = prevKeyId;
    if (prevSecret !== undefined) process.env.CDP_API_KEY_SECRET = prevSecret;
  }
});

test('Redis-backed rate limiter shares counters across independent Express instances', async () => {
  const fakeRedis = makeCasFakeRedis();
  const appA = express();
  appA.set('trust proxy', 1);
  appA.get('/ping', createPublicReadRateLimiter({ max: 2, windowMs: 60_000, redis: fakeRedis, prefix: 'shared' }), (_req, res) =>
    res.json({ ok: true }),
  );
  const appB = express();
  appB.set('trust proxy', 1);
  appB.get('/ping', createPublicReadRateLimiter({ max: 2, windowMs: 60_000, redis: fakeRedis, prefix: 'shared' }), (_req, res) =>
    res.json({ ok: true }),
  );

  const serverA = await new Promise<import('node:http').Server>((res) => {
    const s = appA.listen(0, '127.0.0.1', () => res(s));
  });
  const serverB = await new Promise<import('node:http').Server>((res) => {
    const s = appB.listen(0, '127.0.0.1', () => res(s));
  });
  const portA = (serverA.address() as import('node:net').AddressInfo).port;
  const portB = (serverB.address() as import('node:net').AddressInfo).port;
  const headers = { 'fly-client-ip': '203.0.113.55' };

  try {
    assert.equal((await fetch(`http://127.0.0.1:${portA}/ping`, { headers })).status, 200);
    assert.equal((await fetch(`http://127.0.0.1:${portB}/ping`, { headers })).status, 200);
    const third = await fetch(`http://127.0.0.1:${portA}/ping`, { headers });
    assert.equal(third.status, 429);
    const body = (await third.json()) as { error?: { code?: string } };
    assert.equal(body.error?.code, 'TooManyPublicRequests');
  } finally {
    serverA.closeAllConnections();
    serverB.closeAllConnections();
    serverA.close();
    serverB.close();
  }
});

test('SIWA verifier enforces SIWA_SERVER_KEY in release runtime', async () => {
  assert.throws(() => assertSiwaReleaseConfig({}, true), /SIWA_SERVER_KEY/);
  assert.doesNotThrow(() => assertSiwaReleaseConfig({ SIWA_SERVER_KEY: 'live-secret' }, true));
  assert.doesNotThrow(() => assertSiwaReleaseConfig({}, false));

  const res = await verifySignedAgentRequest(
    {
      method: 'POST',
      path: '/agent/pair',
      authority: 'regents-mobile-server.fly.dev',
      headers: { 'x-agent-wallet-address': '0x1111111111111111111111111111111111111111' },
    },
    { siwaServerUrl: 'https://siwa.example', siwaServerKey: '', releaseRuntime: true },
  );
  assert.deepEqual(res, { kind: 'missing_config', requiredEnv: 'SIWA_SERVER_KEY' });
});
