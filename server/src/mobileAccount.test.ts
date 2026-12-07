import assert from 'node:assert/strict';
import test from 'node:test';

import { defaultRegentsBridgeFetcher } from './mobileAccount.js';
import { localMobileAgentsKv } from './mobileAgents.js';
import { createQrAuthStore, type QrAuthFileState } from './qrAuth.js';
import { AGENT_WALLET, memoryEntriesStore, PROOF_HEADERS, routeRequester } from './routeHarness.testing.js';
import { createMobileAccountRoutes } from './routes/mobileAccount.js';
import { createMobileAgentRoutes } from './routes/mobileAgents.js';
import { createQrAuthRoutes } from './routes/qrAuth.js';

const SMART_ACCOUNT = '0x4B0897b0513fdC7C541B6d9D7E929C4e5364D2dB';
const LINKED_EOA = '0x1111111111111111111111111111111111111111';

function memoryQrFileStore() {
  let state: QrAuthFileState = { challenges: {}, linkedDevices: {} };
  const clone = (v: QrAuthFileState): QrAuthFileState => JSON.parse(JSON.stringify(v));
  return {
    read: () => clone(state),
    update(mutator: (draft: QrAuthFileState) => void) {
      const next = clone(state);
      mutator(next);
      state = next;
      return clone(next);
    },
  };
}

test('GET /mobile/account falls back gracefully when upstream regents.sh bridge URL is unset', async () => {
  const nowMs = Date.parse('2026-12-06T19:00:00.000Z');
  const kv = localMobileAgentsKv(memoryEntriesStore(), () => nowMs);
  const qrAuthStore = createQrAuthStore({ fileStore: memoryQrFileStore(), now: () => nowMs });
  const verifySignedRequest = async () => ({ kind: 'verified' as const, walletAddress: AGENT_WALLET });

  const request = routeRequester(
    createMobileAgentRoutes({
      kv,
      now: () => nowMs,
      readUsdcBalances: async () => ({ kind: 'ok', balances: {} }),
      verifySignedRequest,
    }),
    createQrAuthRoutes({ store: qrAuthStore }),
    createMobileAccountRoutes({ kv, qrAuthStore, bridgeBaseUrl: null, now: () => nowMs }),
  );

  // Unauthenticated rejected
  assert.equal((await request({ method: 'GET', url: '/mobile/account' })).status, 401);

  // Invalid walletAddress rejected
  const badWallet = await request({
    method: 'GET',
    url: '/mobile/account?walletAddress=not-an-address',
    userId: 'did:privy:clx12345678',
  });
  assert.equal(badWallet.status, 400);

  // Pair an agent & link a Cloak Mac via QR auth
  const codeRes = await request({
    method: 'POST',
    url: '/mobile/agents/pairing-codes',
    userId: 'did:privy:clx12345678',
    body: { name: 'Muse', kind: 'muse' },
  });
  await request({
    method: 'POST',
    url: '/agent/pair',
    rawBody: JSON.stringify({ code: codeRes.body.code }),
    headers: PROOF_HEADERS,
  });
  await request({
    method: 'POST',
    url: `/mobile/agents/pairing-codes/${codeRes.body.code}/confirm`,
    userId: 'did:privy:clx12345678',
  });

  const challenge = await qrAuthStore.createChallenge({
    target: 'cloak_mac',
    origin: 'https://cloak.regents.sh',
    deviceName: 'MacBook Pro',
    ownerUserId: 'did:privy:clx12345678',
  });
  await request({
    method: 'POST',
    url: '/mobile/qr-auth/approve',
    userId: 'did:privy:clx12345678',
    body: { challengeId: challenge.challengeId, decision: 'approve', biometricVerified: true },
  });

  const res = await request({
    method: 'GET',
    url: `/mobile/account?walletAddress=${SMART_ACCOUNT}`,
    userId: 'did:privy:clx12345678',
  });
  assert.equal(res.status, 200);
  const { account } = res.body;
  assert.equal(account.source, 'local_fallback');
  assert.equal(account.privyUserId, 'did:privy:clx12345678');
  assert.equal(account.handle, '@regent-12345678');
  assert.equal(account.keyfleetKey, null);
  assert.equal(account.primarySmartAccount, SMART_ACCOUNT);
  assert.equal(account.linkedWallets.length, 2);
  assert.equal(account.linkedWallets[0].kind, 'smart_account');
  assert.equal(account.linkedWallets[0].isPrimary, true);
  assert.equal(account.linkedWallets[1].kind, 'agent');
  assert.equal(account.pairedDevices.length, 2);
  assert.ok(account.pairedDevices.some((d: any) => d.kind === 'cloak_mac' && d.name === 'MacBook Pro'));
  assert.ok(account.pairedDevices.some((d: any) => d.kind === 'agent' && d.name === 'Muse'));
});

test('GET /mobile/account merges regents.sh bridge identity and Keyfleet Key badge when configured', async () => {
  const nowMs = Date.parse('2026-12-06T19:00:00.000Z');
  const kv = localMobileAgentsKv(memoryEntriesStore(), () => nowMs);
  const qrAuthStore = createQrAuthStore({ fileStore: memoryQrFileStore(), now: () => nowMs });

  const request = routeRequester(
    createMobileAccountRoutes({
      kv,
      qrAuthStore,
      bridgeBaseUrl: 'https://regents.sh',
      now: () => nowMs,
      fetchBridge: async (args) => {
        assert.equal(args.bridgeBaseUrl, 'https://regents.sh');
        assert.equal(args.userId, 'did:privy:sean');
        assert.equal(args.privyIdToken, 'id-tok-123');
        return {
          handle: '@sean.regents.eth',
          displayName: 'Sean',
          privyUserId: 'did:privy:sean',
          keyfleetKey: {
            id: 'kf-key-42',
            label: 'Keyfleet #42',
            verified: true,
            fingerprint: 'KF-42-BASE',
          },
          primarySmartAccount: SMART_ACCOUNT,
          linkedWallets: [
            {
              address: SMART_ACCOUNT,
              label: 'Primary Smart Account',
              kind: 'smart_account',
              chainId: 8453,
              isPrimary: true,
            },
            {
              address: LINKED_EOA,
              label: 'Hardware Vault',
              kind: 'hardware',
              chainId: 8453,
              isPrimary: false,
            },
          ],
        };
      },
    }),
  );

  const res = await request({
    method: 'GET',
    url: '/mobile/account',
    userId: 'did:privy:sean',
    headers: { authorization: 'Bearer access-tok', 'privy-id-token': 'id-tok-123' },
  });

  assert.equal(res.status, 200);
  const { account } = res.body;
  assert.equal(account.source, 'regents_bridge');
  assert.equal(account.handle, '@sean.regents.eth');
  assert.equal(account.displayName, 'Sean');
  assert.deepEqual(account.keyfleetKey, {
    id: 'kf-key-42',
    label: 'Keyfleet #42',
    verified: true,
    fingerprint: 'KF-42-BASE',
  });
  assert.equal(account.primarySmartAccount, SMART_ACCOUNT);
  assert.equal(account.linkedWallets.length, 2);
  assert.equal(account.linkedWallets[1].address, LINKED_EOA);
  assert.equal(account.linkedWallets[1].kind, 'hardware');
});

test('defaultRegentsBridgeFetcher rejects cleartext HTTP REGENTS_BRIDGE_URL in release runtime', async () => {
  const prevRelease = process.env.REGENTS_RELEASE;
  process.env.REGENTS_RELEASE = 'true';
  try {
    const result = await defaultRegentsBridgeFetcher({
      bridgeBaseUrl: 'http://regents.sh',
      authorizationHeader: 'Bearer secret-token',
      userId: 'did:privy:sean',
    });
    assert.equal(result, null);
  } finally {
    if (prevRelease === undefined) {
      delete process.env.REGENTS_RELEASE;
    } else {
      process.env.REGENTS_RELEASE = prevRelease;
    }
  }
});
