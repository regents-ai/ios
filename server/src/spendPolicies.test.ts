import assert from 'node:assert/strict';
import { mkdtempSync, rmSync } from 'node:fs';
import { tmpdir } from 'node:os';
import { join } from 'node:path';
import test from 'node:test';
import {
  encodeAbiParameters,
  encodeEventTopics,
  erc20Abi,
  type Address,
  type Hash,
  type Log,
} from 'viem';

import { BASE_USDC_ADDRESS } from './baseConstants.js';
import { createJsonFileStore } from './jsonFileStore.js';
import { localMobileAgentsKv } from './mobileAgents.js';
import { AGENT_WALLET, memoryEntriesStore, PROOF_HEADERS, routeRequester } from './routeHarness.testing.js';
import { createMobileAgentRoutes } from './routes/mobileAgents.js';
import { createPaymentRequestRoutes } from './routes/paymentRequests.js';
import { createSpendPolicyRoutes } from './routes/spendPolicies.js';
import {
  createSpendPolicyStore,
  evaluateSpendPolicy,
  type SpendPoliciesFileState,
} from './spendPolicies.js';

const PHONE_WALLET: Address = '0x4B0897b0513fdC7C541B6d9D7E929C4e5364D2dB';
const TX_HASH = `0x${'c3'.repeat(32)}` as Hash;

function memoryPolicyFileStore() {
  let state: SpendPoliciesFileState = { users: {} };
  const clone = (v: SpendPoliciesFileState): SpendPoliciesFileState => JSON.parse(JSON.stringify(v));
  return {
    read: () => clone(state),
    update(mutator: (draft: SpendPoliciesFileState) => void) {
      const next = clone(state);
      mutator(next);
      state = next;
      return clone(next);
    },
  };
}

function transferLog(from: Address, to: Address, value: bigint): Log {
  return {
    address: BASE_USDC_ADDRESS,
    topics: encodeEventTopics({ abi: erc20Abi, eventName: 'Transfer', args: { from, to } }) as Log['topics'],
    data: encodeAbiParameters([{ type: 'uint256' }], [value]),
    blockHash: `0x${'ef'.repeat(32)}`,
    blockNumber: 36_000_001n,
    logIndex: 1,
    transactionHash: TX_HASH,
    transactionIndex: 0,
    removed: false,
  };
}

test('evaluateSpendPolicy is strictly fail-closed across every boundary', () => {
  const nowMs = Date.parse('2026-12-06T12:00:00.000Z');
  const activePolicy = {
    subjectId: 'agent-1',
    subjectName: 'Muse',
    subjectKind: 'agent' as const,
    dailyAutoApproveLimitMicroUSDC: 5_000_000,
    faceIdThresholdMicroUSDC: 3_000_000,
    spentTodayMicroUSDC: 2_000_000,
    spentDay: '2026-12-06',
    isPaused: false,
    updatedAt: '2026-12-06T11:00:00.000Z',
  };

  // Invalid / non-positive amounts fail closed to deny
  assert.equal(evaluateSpendPolicy(activePolicy, 0, nowMs).decision, 'deny');
  assert.equal(evaluateSpendPolicy(activePolicy, -100, nowMs).decision, 'deny');
  assert.equal(evaluateSpendPolicy(activePolicy, 1.5, nowMs).decision, 'deny');
  assert.equal(evaluateSpendPolicy(activePolicy, 0n, nowMs).decision, 'deny');

  // Missing policy never auto-approves
  const missing = evaluateSpendPolicy(null, 100_000, nowMs);
  assert.equal(missing.decision, 'require_face_id');
  assert.equal(missing.reason, 'no_policy');
  assert.equal(missing.requiresFaceId, true);

  // Paused policy always denies
  const paused = evaluateSpendPolicy({ ...activePolicy, isPaused: true }, 100_000, nowMs);
  assert.equal(paused.decision, 'deny');
  assert.equal(paused.reason, 'policy_paused');

  // Within both Face ID threshold and remaining daily cap -> auto_approve
  const within = evaluateSpendPolicy(activePolicy, 3_000_000, nowMs);
  assert.equal(within.decision, 'auto_approve');
  assert.equal(within.requiresFaceId, false);
  assert.equal(within.remainingDailyAutoApproveMicroUSDC, 0);

  // Exceeds Face ID threshold -> require_face_id
  const aboveFaceId = evaluateSpendPolicy(
    { ...activePolicy, dailyAutoApproveLimitMicroUSDC: 10_000_000, spentTodayMicroUSDC: 0 },
    3_500_000,
    nowMs,
  );
  assert.equal(aboveFaceId.decision, 'require_face_id');
  assert.equal(aboveFaceId.reason, 'exceeds_face_id_threshold');

  // Exceeds remaining daily cap -> require_face_id
  const aboveDaily = evaluateSpendPolicy(activePolicy, 3_000_001, nowMs);
  assert.equal(aboveDaily.decision, 'require_face_id');
  assert.equal(aboveDaily.reason, 'exceeds_face_id_threshold');

  const aboveDailyWithinFaceId = evaluateSpendPolicy(
    { ...activePolicy, faceIdThresholdMicroUSDC: 5_000_000 },
    3_500_000,
    nowMs,
  );
  assert.equal(aboveDailyWithinFaceId.decision, 'require_face_id');
  assert.equal(aboveDailyWithinFaceId.reason, 'exceeds_daily_limit');

  // Next UTC day resets spentToday automatically
  const nextDayMs = Date.parse('2026-12-07T00:00:01.000Z');
  const rolledOver = evaluateSpendPolicy(
    { ...activePolicy, faceIdThresholdMicroUSDC: 5_000_000 },
    4_000_000,
    nextDayMs,
  );
  assert.equal(rolledOver.decision, 'auto_approve');
  assert.equal(rolledOver.remainingDailyAutoApproveMicroUSDC, 1_000_000);
});

test('GET/PUT /mobile/spend-policies validates input, isolates users, persists to JsonFileStore, and preserves spentToday', async () => {
  const tempDir = mkdtempSync(join(tmpdir(), 'regents-spend-policy-'));
  const prevStateDir = process.env.REGENTS_MOBILE_STATE_DIR;
  process.env.REGENTS_MOBILE_STATE_DIR = tempDir;

  try {
    let nowMs = Date.parse('2026-12-06T15:00:00.000Z');
    const fileStore = createJsonFileStore<SpendPoliciesFileState>('spend-policies.json', () => ({ users: {} }));
    const store = createSpendPolicyStore({ fileStore, now: () => nowMs });
    const request = routeRequester(createSpendPolicyRoutes({ store }));

    // Unauthenticated rejected
    assert.equal((await request({ method: 'GET', url: '/mobile/spend-policies' })).status, 401);

    // Invalid body rejected strictly
    const bad = await request({
      method: 'PUT',
      url: '/mobile/spend-policies',
      userId: 'did:privy:alice',
      body: {
        subjectId: 'agent-1',
        subjectName: 'Muse',
        subjectKind: 'invalid_kind',
        dailyAutoApproveLimitMicroUSDC: -5,
        faceIdThresholdMicroUSDC: 100,
        isPaused: false,
      },
    });
    assert.equal(bad.status, 400);

    // Reject extra unknown field (like attempting to overwrite spentTodayMicroUSDC)
    const spoofAttempt = await request({
      method: 'PUT',
      url: '/mobile/spend-policies',
      userId: 'did:privy:alice',
      body: {
        subjectId: 'cloak-mac-1',
        subjectName: 'Cloak on Mac',
        subjectKind: 'cloak_mac',
        dailyAutoApproveLimitMicroUSDC: 10_000_000,
        faceIdThresholdMicroUSDC: 5_000_000,
        isPaused: false,
        spentTodayMicroUSDC: 0,
      },
    });
    assert.equal(spoofAttempt.status, 400);

    // Valid upsert persists
    const saved = await request({
      method: 'PUT',
      url: '/mobile/spend-policies',
      userId: 'did:privy:alice',
      body: {
        subjectId: 'cloak-mac-1',
        subjectName: 'Cloak on Mac',
        subjectKind: 'cloak_mac',
        dailyAutoApproveLimitMicroUSDC: 10_000_000,
        faceIdThresholdMicroUSDC: 5_000_000,
        isPaused: false,
      },
    });
    assert.equal(saved.status, 200);
    assert.equal(saved.body.policy.spentTodayMicroUSDC, 0);
    assert.equal(saved.body.policy.resetAt, '2026-12-07T00:00:00.000Z');

    // Record spend and verify PUT cannot reset spentToday on same day
    await store.recordSpend('did:privy:alice', 'cloak-mac-1', 2_500_000);
    const updated = await request({
      method: 'PUT',
      url: '/mobile/spend-policies',
      userId: 'did:privy:alice',
      body: {
        subjectId: 'cloak-mac-1',
        subjectName: 'Cloak Studio Mac',
        subjectKind: 'cloak_mac',
        dailyAutoApproveLimitMicroUSDC: 20_000_000,
        faceIdThresholdMicroUSDC: 5_000_000,
        isPaused: false,
      },
    });
    assert.equal(updated.status, 200);
    assert.equal(updated.body.policy.spentTodayMicroUSDC, 2_500_000);
    assert.equal(updated.body.policy.subjectName, 'Cloak Studio Mac');

    // Reload from disk via fresh store instance to confirm JsonFileStore durability
    const reloadedStore = createSpendPolicyStore({
      fileStore: createJsonFileStore<SpendPoliciesFileState>('spend-policies.json', () => ({ users: {} })),
      now: () => nowMs,
    });
    const listAlice = await reloadedStore.list('did:privy:alice');
    assert.equal(listAlice.length, 1);
    assert.equal(listAlice[0]!.spentTodayMicroUSDC, 2_500_000);

    // User isolation: Bob sees empty list
    const listBob = await request({ method: 'GET', url: '/mobile/spend-policies', userId: 'did:privy:bob' });
    assert.equal(listBob.status, 200);
    assert.deepEqual(listBob.body.policies, []);

    // UTC day rollover resets spentToday to 0
    nowMs = Date.parse('2026-12-07T00:05:00.000Z');
    const afterMidnight = await request({ method: 'GET', url: '/mobile/spend-policies', userId: 'did:privy:alice' });
    assert.equal(afterMidnight.body.policies[0].spentTodayMicroUSDC, 0);
  } finally {
    if (prevStateDir === undefined) {
      delete process.env.REGENTS_MOBILE_STATE_DIR;
    } else {
      process.env.REGENTS_MOBILE_STATE_DIR = prevStateDir;
    }
    rmSync(tempDir, { recursive: true, force: true });
  }
});

test('spend policy is wired into payment request prepare (blocks paused, evaluates limits) and paid (tracks daily spend)', async () => {
  const nowMs = Date.parse('2026-12-06T18:00:00.000Z');
  const entries = memoryEntriesStore();
  const kv = localMobileAgentsKv(entries, () => nowMs);
  const spendPolicies = createSpendPolicyStore({ fileStore: memoryPolicyFileStore(), now: () => nowMs });
  const verifySignedRequest = async () => ({ kind: 'verified' as const, walletAddress: AGENT_WALLET });

  const request = routeRequester(
    createMobileAgentRoutes({
      kv,
      now: () => nowMs,
      readUsdcBalances: async () => ({ kind: 'ok', balances: {} }),
      verifySignedRequest,
    }),
    createSpendPolicyRoutes({ store: spendPolicies }),
    createPaymentRequestRoutes({
      kv,
      now: () => nowMs,
      spendPolicies,
      verifySignedRequest,
      readReceipt: async () => ({
        kind: 'ok',
        receipt: { status: 'success', logs: [transferLog(PHONE_WALLET, AGENT_WALLET, 3_000_000n)] },
      }),
      validateWalletToken: async (token) => {
        const [sub, wallet] = token.split('|');
        return { authenticationMethods: [{ type: 'jwt', kid: 'regents', sub: sub! }], evmSmartAccounts: [wallet!] };
      },
      notifyUser: async () => undefined,
    }),
  );

  // Pair agent
  const issued = await request({
    method: 'POST',
    url: '/mobile/agents/pairing-codes',
    userId: 'did:privy:owner',
    body: { name: 'Muse', kind: 'muse' },
  });
  await request({
    method: 'POST',
    url: '/agent/pair',
    rawBody: JSON.stringify({ code: issued.body.code }),
    headers: PROOF_HEADERS,
  });
  const confirmed = await request({
    method: 'POST',
    url: `/mobile/agents/pairing-codes/${issued.body.code}/confirm`,
    userId: 'did:privy:owner',
  });
  const agentId: string = confirmed.body.agent.id;

  // Agent asks for $3.00 USDC
  const asked = await request({
    method: 'POST',
    url: '/agent/payment-requests',
    rawBody: JSON.stringify({ to: AGENT_WALLET, amount: '3.00', note: 'Inference credits' }),
    headers: PROOF_HEADERS,
  });
  assert.equal(asked.status, 201);
  const requestId: string = asked.body.requestIds[0];

  // Configure paused policy -> prepare fails closed with 403
  await request({
    method: 'PUT',
    url: '/mobile/spend-policies',
    userId: 'did:privy:owner',
    body: {
      subjectId: agentId,
      subjectName: 'Muse',
      subjectKind: 'agent',
      dailyAutoApproveLimitMicroUSDC: 5_000_000,
      faceIdThresholdMicroUSDC: 5_000_000,
      isPaused: true,
    },
  });
  const blocked = await request({
    method: 'POST',
    url: `/mobile/payment-requests/${requestId}/prepare`,
    userId: 'did:privy:owner',
    body: { walletAddress: PHONE_WALLET },
  });
  assert.equal(blocked.status, 403);
  assert.equal(blocked.body.error.code, 'SpendPolicyDenied');

  // Unpause policy -> prepare succeeds with auto_approve evaluation
  await request({
    method: 'PUT',
    url: '/mobile/spend-policies',
    userId: 'did:privy:owner',
    body: {
      subjectId: agentId,
      subjectName: 'Muse',
      subjectKind: 'agent',
      dailyAutoApproveLimitMicroUSDC: 5_000_000,
      faceIdThresholdMicroUSDC: 5_000_000,
      isPaused: false,
    },
  });
  const prepared = await request({
    method: 'POST',
    url: `/mobile/payment-requests/${requestId}/prepare`,
    userId: 'did:privy:owner',
    body: { walletAddress: PHONE_WALLET },
  });
  assert.equal(prepared.status, 200);
  assert.equal(prepared.body.policyEvaluation.decision, 'auto_approve');
  assert.equal(prepared.body.policyEvaluation.remainingDailyAutoApproveMicroUSDC, 2_000_000);

  // Confirm paid -> records $3.00 spend today, once per transaction however often it is confirmed
  const markPaid = (txHash: string) =>
    request({
      method: 'POST',
      url: `/mobile/payment-requests/${requestId}/paid`,
      userId: 'did:privy:owner',
      body: { txHash, walletAccessToken: `did:privy:owner|${PHONE_WALLET}` },
    });
  const spentToday = async () =>
    (await request({ method: 'GET', url: '/mobile/spend-policies', userId: 'did:privy:owner' })).body.policies[0].spentTodayMicroUSDC;
  assert.equal((await markPaid(TX_HASH)).status, 200);
  assert.equal((await markPaid(TX_HASH)).status, 200);
  assert.equal(await spentToday(), 3_000_000);

  // Paying the same request again with another transaction is a second spend
  assert.equal((await markPaid(`0x${'d4'.repeat(32)}`)).status, 200);
  assert.equal(await spentToday(), 6_000_000);

  // Second $3.00 ask exceeds remaining $2.00 daily limit -> require_face_id
  const asked2 = await request({
    method: 'POST',
    url: '/agent/payment-requests',
    rawBody: JSON.stringify({ to: AGENT_WALLET, amount: '3.00', note: 'Second batch' }),
    headers: PROOF_HEADERS,
  });
  const prepared2 = await request({
    method: 'POST',
    url: `/mobile/payment-requests/${asked2.body.requestIds[0]}/prepare`,
    userId: 'did:privy:owner',
    body: { walletAddress: PHONE_WALLET },
  });
  assert.equal(prepared2.status, 200);
  assert.equal(prepared2.body.policyEvaluation.decision, 'require_face_id');
  assert.equal(prepared2.body.policyEvaluation.reason, 'exceeds_daily_limit');
});

test('spendPolicies.recordSpend is atomic under concurrent Redis CAS writes', async () => {
  const redisData = new Map<string, string>();
  const fakeRedis = {
    async get(key: string) {
      return redisData.get(key) ?? null;
    },
    async set(key: string, value: string) {
      redisData.set(key, value);
      return 'OK';
    },
    async eval(_script: string, options: { keys: string[]; arguments: string[] }) {
      const key = options.keys[0]!;
      const expected = options.arguments[0]!;
      const next = options.arguments[1]!;
      if ((redisData.get(key) ?? '') !== expected) return 0;
      redisData.set(key, next);
      return 1;
    },
  };

  const nowMs = Date.parse('2026-12-07T12:00:00.000Z');
  const store = createSpendPolicyStore({ redis: fakeRedis, now: () => nowMs });
  await store.upsert('did:privy:alice', {
    subjectId: 'agent-1',
    subjectName: 'Muse',
    subjectKind: 'agent',
    dailyAutoApproveLimitMicroUSDC: 100_000_000,
    faceIdThresholdMicroUSDC: 50_000_000,
    isPaused: false,
  });

  await Promise.all([
    store.recordSpend('did:privy:alice', 'agent-1', 1_000_000),
    store.recordSpend('did:privy:alice', 'agent-1', 2_000_000),
    store.recordSpend('did:privy:alice', 'agent-1', 3_000_000),
    store.recordSpend('did:privy:alice', 'agent-1', 4_000_000),
  ]);

  const finalPolicy = await store.get('did:privy:alice', 'agent-1');
  assert.equal(finalPolicy?.spentTodayMicroUSDC, 10_000_000);
});

test('POST /mobile/payment-requests/:id/paid counts spend exactly once under concurrent races and transient recordSpend failure', async () => {
  const nowMs = Date.parse('2026-12-07T18:00:00.000Z');
  const entries = memoryEntriesStore();
  const kv = localMobileAgentsKv(entries, () => nowMs);
  const backingSpendPolicies = createSpendPolicyStore({ fileStore: memoryPolicyFileStore(), now: () => nowMs });
  let failNextRecordSpend = true;
  let recordSpendCalls = 0;

  const flakySpendPolicies = {
    list: backingSpendPolicies.list.bind(backingSpendPolicies),
    get: backingSpendPolicies.get.bind(backingSpendPolicies),
    upsert: backingSpendPolicies.upsert.bind(backingSpendPolicies),
    evaluate: backingSpendPolicies.evaluate.bind(backingSpendPolicies),
    async recordSpend(userId: string, subjectId: string, amountMicroUSDC: number | bigint) {
      recordSpendCalls += 1;
      await new Promise((resolve) => setTimeout(resolve, 20));
      if (failNextRecordSpend) {
        failNextRecordSpend = false;
        throw new Error('transient Redis CAS timeout');
      }
      return backingSpendPolicies.recordSpend(userId, subjectId, amountMicroUSDC);
    },
  };

  const verifySignedRequest = async () => ({ kind: 'verified' as const, walletAddress: AGENT_WALLET });
  const request = routeRequester(
    createMobileAgentRoutes({
      kv,
      now: () => nowMs,
      readUsdcBalances: async () => ({ kind: 'ok', balances: {} }),
      verifySignedRequest,
    }),
    createSpendPolicyRoutes({ store: flakySpendPolicies }),
    createPaymentRequestRoutes({
      kv,
      now: () => nowMs,
      spendPolicies: flakySpendPolicies,
      verifySignedRequest,
      readReceipt: async () => ({
        kind: 'ok',
        receipt: { status: 'success', logs: [transferLog(PHONE_WALLET, AGENT_WALLET, 3_000_000n)] },
      }),
      validateWalletToken: async (token) => {
        const [sub, wallet] = token.split('|');
        return { authenticationMethods: [{ type: 'jwt', kid: 'regents', sub: sub! }], evmSmartAccounts: [wallet!] };
      },
      notifyUser: async () => undefined,
    }),
  );

  // Pair agent and create policy + payment request.
  const issued = await request({
    method: 'POST',
    url: '/mobile/agents/pairing-codes',
    userId: 'did:privy:owner',
    body: { name: 'Muse', kind: 'muse' },
  });
  await request({
    method: 'POST',
    url: '/agent/pair',
    rawBody: JSON.stringify({ code: issued.body.code }),
    headers: PROOF_HEADERS,
  });
  const confirmed = await request({
    method: 'POST',
    url: `/mobile/agents/pairing-codes/${issued.body.code}/confirm`,
    userId: 'did:privy:owner',
  });
  const agentId: string = confirmed.body.agent.id;

  await request({
    method: 'PUT',
    url: '/mobile/spend-policies',
    userId: 'did:privy:owner',
    body: {
      subjectId: agentId,
      subjectName: 'Muse',
      subjectKind: 'agent',
      dailyAutoApproveLimitMicroUSDC: 10_000_000,
      faceIdThresholdMicroUSDC: 5_000_000,
      isPaused: false,
    },
  });

  const asked = await request({
    method: 'POST',
    url: '/agent/payment-requests',
    rawBody: JSON.stringify({ to: AGENT_WALLET, amount: '3.00', note: 'Retry safety' }),
    headers: PROOF_HEADERS,
  });
  const requestId: string = asked.body.requestIds[0];

  const callPaid = (txHash: string) =>
    request({
      method: 'POST',
      url: `/mobile/payment-requests/${requestId}/paid`,
      userId: 'did:privy:owner',
      body: { txHash, walletAccessToken: `did:privy:owner|${PHONE_WALLET}` },
    });

  // 1. First call fails transiently inside recordSpend -> rejects to error middleware, spend NOT yet recorded, lock cleaned up.
  await assert.rejects(() => callPaid(TX_HASH), /transient Redis CAS timeout/);
  assert.equal((await backingSpendPolicies.get('did:privy:owner', agentId))?.spentTodayMicroUSDC, 0);
  assert.equal(entries.state.entries[`regents:payment-requests:v1:tx-spend:${TX_HASH.toLowerCase()}`], undefined);
  assert.equal(entries.state.entries[`regents:payment-requests:v1:tx-spend-lock:${TX_HASH.toLowerCase()}`], undefined);

  // 2. Five concurrent retries with mixed-case txHash -> ALL succeed, spend recorded EXACTLY ONCE!
  const upperTx = TX_HASH.toUpperCase().replace('0X', '0x');
  const concurrent = await Promise.all([
    callPaid(TX_HASH),
    callPaid(upperTx),
    callPaid(TX_HASH),
    callPaid(upperTx),
    callPaid(TX_HASH),
  ]);
  for (const res of concurrent) {
    assert.equal(res.status, 200);
  }
  assert.equal((await backingSpendPolicies.get('did:privy:owner', agentId))?.spentTodayMicroUSDC, 3_000_000);
  assert.equal(recordSpendCalls, 2); // 1 transient failure + 1 successful recording
  // Done marker is permanent (no TTL) and lock key is cleaned up.
  const doneEntry = entries.state.entries[`regents:payment-requests:v1:tx-spend:${TX_HASH.toLowerCase()}`];
  assert.equal(doneEntry?.value, '1');
  assert.equal(doneEntry?.expiresAt, null);
  assert.equal(entries.state.entries[`regents:payment-requests:v1:tx-spend-lock:${TX_HASH.toLowerCase()}`], undefined);
});
