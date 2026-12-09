import assert from 'node:assert/strict';
import test from 'node:test';

import { localMobileAgentsKv } from './mobileAgents.js';
import type { PushNotificationInput } from './pushDelivery.js';
import { createQrAuthStore, type QrAuthFileState } from './qrAuth.js';
import { createKeyboardPresenceCache, createSpriteStatusCache } from './regentsBridge.js';
import { AGENT_WALLET, memoryEntriesStore, PROOF_HEADERS, routeRequester } from './routeHarness.testing.js';
import { createMobileAccountRoutes } from './routes/mobileAccount.js';
import { createMobileAgentRoutes } from './routes/mobileAgents.js';
import { createMobileDirectoryRoutes } from './routes/mobileDirectory.js';
import { createMobileInboxRoutes } from './routes/mobileInbox.js';
import { createPaymentRequestRoutes } from './routes/paymentRequests.js';
import { createQrAuthRoutes } from './routes/qrAuth.js';

const CDP_SMART_ACCOUNT = '0x4B0897b0513fdC7C541B6d9D7E929C4e5364D2dB';
const ANDROID_EMBEDDED_EOA = '0x2222222222222222222222222222222222222222';
const WEB_EXTERNAL_WALLET = '0x3333333333333333333333333333333333333333';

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

function jsonResponse(status: number, payload: unknown): Response {
  return new Response(JSON.stringify(payload), {
    status,
    headers: { 'content-type': 'application/json' },
  });
}

test('QR auth bridge forwards GET/approve to regents.sh, enforces fail-closed biometric check, and returns 410 on POST /challenges', async () => {
  const store = createQrAuthStore({ fileStore: memoryQrFileStore() });
  const calls: Array<{ url: string; method: string; headers: Record<string, string>; body: any }> = [];

  const fakeFetch: typeof fetch = async (input, init) => {
    const url = typeof input === 'string' ? input : input instanceof URL ? input.toString() : input.url;
    const headers = Object.fromEntries(new Headers(init?.headers).entries());
    const body = typeof init?.body === 'string' ? JSON.parse(init.body) : null;
    calls.push({ url, method: init?.method ?? 'GET', headers, body });

    if (url.endsWith('/api/v1/cloak/device-link/lnk_abc123') && (init?.method ?? 'GET') === 'GET') {
      return jsonResponse(200, {
        challenge: {
          challengeId: 'lnk_abc123',
          linkId: 'lnk_abc123',
          shortCode: 'ABCD-2345',
          target: 'cloak_desktop',
          origin: 'https://regents.sh',
          deviceLabel: "Sean's Mac Studio",
          platform: 'macos',
          tailscaleOrigin: 'https://studio.tail1234.ts.net',
          status: 'pending',
          expiresAt: '2026-12-09T15:05:00.000Z',
          approvedAt: null,
        },
      });
    }

    if (url.endsWith('/api/v1/cloak/device-link/lnk_abc123/decision') && init?.method === 'POST') {
      return jsonResponse(200, {
        challenge: {
          challengeId: 'lnk_abc123',
          linkId: 'lnk_abc123',
          target: 'cloak_desktop',
          origin: 'https://regents.sh',
          deviceLabel: 'Sean Mac Studio',
          status: 'approved',
          expiresAt: '2026-12-09T15:05:00.000Z',
          approvedAt: '2026-12-09T15:01:00.000Z',
        },
        linkedDevice: {
          deviceId: 'dev_cloak_01',
          platform: 'macos',
          label: 'Sean Mac Studio',
          boxPubKeyB64Url: 'box-pub-b64url',
          tailscaleOrigin: 'https://studio.tail1234.ts.net',
          fingerprint: 'a1b2c3d4e5f60718',
          lastSeenAtUnix: 1796828460,
          activeAtKeyboard: true,
        },
      });
    }

    return jsonResponse(404, { error: 'challenge_not_found' });
  };

  const request = routeRequester(
    createQrAuthRoutes({
      store,
      bridgeBaseUrl: 'https://regents.sh',
      fetchImpl: fakeFetch,
    }),
  );

  // Creating challenges locally is retired with 410 Gone when bridge is configured
  const createRes = await request({
    method: 'POST',
    url: '/mobile/qr-auth/challenges',
    userId: 'did:privy:alice',
    body: { target: 'cloak_mac', origin: 'https://regents.sh' },
  });
  assert.equal(createRes.status, 410);
  assert.equal(createRes.body.error.code, 'QrAuthBridgeOwned');
  assert.equal(calls.length, 0);

  // GET forwards Authorization, Privy-Id-Token, and X-Privy-User-Id
  const getRes = await request({
    method: 'GET',
    url: '/mobile/qr-auth/lnk_abc123',
    userId: 'did:privy:alice',
    headers: { authorization: 'Bearer privy-access', 'privy-id-token': 'privy-id-tok' },
  });
  assert.equal(getRes.status, 200);
  assert.equal(getRes.body.challenge.challengeId, 'lnk_abc123');
  assert.equal(getRes.body.challenge.target, 'cloak_mac');
  assert.equal(getRes.body.challenge.deviceName, "Sean's Mac Studio");
  assert.equal(calls[0]?.headers.authorization, 'Bearer privy-access');
  assert.equal(calls[0]?.headers['privy-id-token'], 'privy-id-tok');
  assert.equal(calls[0]?.headers['x-privy-user-id'], 'did:privy:alice');

  // Approve without biometricVerified fails closed 403 BEFORE touching upstream bridge
  const blocked = await request({
    method: 'POST',
    url: '/mobile/qr-auth/approve',
    userId: 'did:privy:alice',
    headers: { authorization: 'Bearer privy-access', 'privy-id-token': 'privy-id-tok' },
    body: { challengeId: 'lnk_abc123', decision: 'approve', biometricVerified: false },
  });
  assert.equal(blocked.status, 403);
  assert.equal(blocked.body.error.code, 'BiometricVerificationRequired');
  assert.equal(calls.length, 1);

  // Approve with biometricVerified: true forwards and maps linkedDevice with Trio fields
  const approved = await request({
    method: 'POST',
    url: '/mobile/qr-auth/approve',
    userId: 'did:privy:alice',
    headers: { authorization: 'Bearer privy-access', 'privy-id-token': 'privy-id-tok' },
    body: {
      challengeId: 'lnk_abc123',
      decision: 'approve',
      deviceName: 'Sean Mac Studio',
      biometricVerified: true,
    },
  });
  assert.equal(approved.status, 200);
  assert.equal(approved.body.challenge.status, 'approved');
  assert.equal(approved.body.linkedDevice.id, 'dev_cloak_01');
  assert.equal(approved.body.linkedDevice.kind, 'cloak_mac');
  assert.equal(approved.body.linkedDevice.platform, 'macos');
  assert.equal(approved.body.linkedDevice.tailscaleOrigin, 'https://studio.tail1234.ts.net');
  assert.equal(approved.body.linkedDevice.fingerprint, 'a1b2c3d4e5f60718');
  assert.equal(approved.body.linkedDevice.boxPubKeyB64Url, 'box-pub-b64url');
  assert.equal(approved.body.linkedDevice.activeAtKeyboard, true);
});

test('POST /mobile/account/wallet + GET /mobile/account persist iOS CDP Smart Account and Android Privy Embedded EOA side-by-side', async () => {
  const nowMs = Date.parse('2026-12-09T15:00:00.000Z');
  const kv = localMobileAgentsKv(memoryEntriesStore(), () => nowMs);
  const qrAuthStore = createQrAuthStore({ fileStore: memoryQrFileStore(), now: () => nowMs });

  const request = routeRequester(
    createMobileAccountRoutes({
      kv,
      qrAuthStore,
      bridgeBaseUrl: 'https://regents.sh',
      now: () => nowMs,
      fetchBridge: async () => ({
        handle: '@sean',
        displayName: 'Sean',
        privyUserId: 'did:privy:sean',
        keyfleetKey: { id: 'kf:1', label: 'Keyfleet #1', verified: true, fingerprint: 'KF-1' },
        primarySmartAccount: null,
        linkedWallets: [
          {
            address: WEB_EXTERNAL_WALLET,
            label: 'External Wallet',
            kind: 'external',
            chainId: 8453,
            isPrimary: false,
          },
        ],
        pairedDevices: [
          {
            id: 'dev_studio',
            deviceId: 'dev_studio',
            name: 'Sean Mac Studio',
            kind: 'cloak_mac',
            platform: 'macos',
            tailscaleOrigin: 'https://studio.tail1234.ts.net',
            fingerprint: 'a1b2c3d4e5f60718',
            activeAtKeyboard: true,
            lastSeenAt: '2026-12-09T14:59:50.000Z',
            pairedAt: '2026-12-01T10:00:00.000Z',
          },
        ],
      }),
    }),
  );

  // Register iOS CDP Smart Account
  const regIos = await request({
    method: 'POST',
    url: '/mobile/account/wallet',
    userId: 'did:privy:sean',
    body: { address: CDP_SMART_ACCOUNT, kind: 'smart_account', platform: 'ios' },
  });
  assert.equal(regIos.status, 200);
  assert.equal(regIos.body.wallet.label, 'iOS Smart Account (CDP)');
  assert.equal(regIos.body.wallet.isPrimary, true);

  // Register Android Privy Embedded EOA under the same Privy user
  const regAndroid = await request({
    method: 'POST',
    url: '/mobile/account/wallet',
    userId: 'did:privy:sean',
    body: { address: ANDROID_EMBEDDED_EOA, kind: 'embedded', platform: 'android' },
  });
  assert.equal(regAndroid.status, 200);
  assert.equal(regAndroid.body.wallet.label, 'Android Embedded Wallet');
  assert.equal(regAndroid.body.linkedWallets.length, 2);

  // Android queries GET /mobile/account with walletKind=embedded -> sees CDP primarySmartAccount, EOA activeSignerAddress, and all 3 wallets deduplicated
  const androidGet = await request({
    method: 'GET',
    url: `/mobile/account?walletAddress=${ANDROID_EMBEDDED_EOA}&walletKind=embedded`,
    userId: 'did:privy:sean',
    headers: { authorization: 'Bearer tok', 'privy-id-token': 'id-tok' },
  });
  assert.equal(androidGet.status, 200);
  const { account } = androidGet.body;
  assert.equal(account.primarySmartAccount, CDP_SMART_ACCOUNT);
  assert.equal(account.activeSignerAddress, ANDROID_EMBEDDED_EOA);
  assert.equal(account.linkedWallets.length, 3);
  assert.ok(
    account.linkedWallets.some((w: any) => w.address === CDP_SMART_ACCOUNT && w.label === 'iOS Smart Account (CDP)' && w.isPrimary),
  );
  assert.ok(
    account.linkedWallets.some((w: any) => w.address === ANDROID_EMBEDDED_EOA && w.label === 'Android Embedded Wallet' && !w.isPrimary),
  );
  assert.ok(
    account.linkedWallets.some((w: any) => w.address === WEB_EXTERNAL_WALLET && w.label === 'Web Wallet'),
  );
  assert.equal(account.pairedDevices[0].tailscaleOrigin, 'https://studio.tail1234.ts.net');
  assert.equal(account.pairedDevices[0].activeAtKeyboard, true);
});

test('GET /mobile/directory merges SIWA agents deduplicated by wallet and POST /pass enforces 409 machine_asleep never-wake', async () => {
  const nowMs = Date.parse('2026-12-09T15:00:00.000Z');
  const kv = localMobileAgentsKv(memoryEntriesStore(), () => nowMs);
  const presenceCache = createKeyboardPresenceCache(() => nowMs);
  const spriteStatusCache = createSpriteStatusCache(() => nowMs);
  const verifySignedRequest = async () => ({ kind: 'verified' as const, walletAddress: AGENT_WALLET });
  let passCalls = 0;

  const fakeFetch: typeof fetch = async (input, init) => {
    const url = typeof input === 'string' ? input : input instanceof URL ? input.toString() : input.url;
    if (url.endsWith('/api/v1/cloak/directory') && (init?.method ?? 'GET') === 'GET') {
      return jsonResponse(200, {
        privyUserId: 'did:privy:sean',
        desktopActiveAtKeyboard: true,
        cloakDesktops: [
          {
            deviceId: 'dev_mac_1',
            platform: 'macos',
            label: 'Sean Mac Studio',
            boxPubKeyB64Url: 'box-key-1',
            tailscaleOrigin: 'https://studio.tail1234.ts.net',
            fingerprint: '0011223344556677',
            lastSeenAtUnix: 1796828400,
            activeAtKeyboard: true,
          },
        ],
        cloudSprites: [
          {
            id: 42,
            spriteName: 'hermes-research-sprite',
            url: 'https://hermes-research-sprite.sprites.dev',
            status: 'sleeping',
            observedAt: '2026-12-09T14:55:00.000Z',
            wakeOnOpenOnly: true,
          },
        ],
        siwaAgents: [
          {
            id: 'regents-agent-1',
            name: 'Hermes Upstream',
            harness: 'hermes',
            wallet: AGENT_WALLET.toLowerCase(),
            lastContactAt: '2026-12-09T14:50:00.000Z',
          },
        ],
      });
    }

    if (url.endsWith('/api/v1/cloak/directory/machines/42/pass') && init?.method === 'POST') {
      passCalls += 1;
      const body = JSON.parse(String(init.body));
      if (body.backgroundPoll) {
        return jsonResponse(409, { error: 'machine_asleep' });
      }
      return jsonResponse(200, {
        passToken: 'signed-pass-token-300s',
        machineId: '42',
        targetKind: 'cloud_sprite',
        endpointUrl: 'https://hermes-research-sprite.sprites.dev',
        status: 'sleeping',
        expiresAtUnix: 1796828700,
        ttlSeconds: 300,
      });
    }

    return jsonResponse(404, { error: 'not_found' });
  };

  const request = routeRequester(
    createMobileAgentRoutes({
      kv,
      now: () => nowMs,
      readUsdcBalances: async () => ({ kind: 'ok', balances: {} }),
      verifySignedRequest,
    }),
    createMobileDirectoryRoutes({
      kv,
      bridgeBaseUrl: 'https://regents.sh',
      fetchImpl: fakeFetch,
      presenceCache,
      spriteStatusCache,
      now: () => nowMs,
    }),
  );

  // Add two local SIWA agents: one duplicate wallet of upstream, one distinct wallet
  await request({
    method: 'POST',
    url: '/mobile/agents',
    userId: 'did:privy:sean',
    body: { name: 'Hermes Local Dup', kind: 'hermes', walletAddress: AGENT_WALLET },
  });
  await request({
    method: 'POST',
    url: '/mobile/agents',
    userId: 'did:privy:sean',
    body: {
      name: 'Muse Local',
      kind: 'muse',
      walletAddress: '0x5555555555555555555555555555555555555555',
    },
  });

  // Read directory -> never wakes sleeping sprite, merges & deduplicates SIWA agents by lowercase wallet
  const dirRes = await request({
    method: 'GET',
    url: '/mobile/directory',
    userId: 'did:privy:sean',
    headers: { authorization: 'Bearer tok', 'privy-id-token': 'id-tok' },
  });
  assert.equal(dirRes.status, 200);
  assert.equal(dirRes.body.desktopActiveAtKeyboard, true);
  assert.equal(dirRes.body.cloakDesktops.length, 1);
  assert.equal(dirRes.body.cloudSprites.length, 1);
  assert.equal(dirRes.body.cloudSprites[0].id, '42');
  assert.equal(dirRes.body.cloudSprites[0].status, 'sleeping');
  assert.equal(dirRes.body.siwaAgents.length, 2);
  assert.equal(presenceCache.isActive('did:privy:sean'), true);

  // Background poll pass request against sleeping sprite is blocked immediately with 409 machine_asleep (0 upstream pass calls!)
  const bgPass = await request({
    method: 'POST',
    url: '/mobile/directory/machines/42/pass',
    userId: 'did:privy:sean',
    headers: { authorization: 'Bearer tok', 'privy-id-token': 'id-tok' },
    body: { targetKind: 'cloud_sprite', backgroundPoll: true },
  });
  assert.equal(bgPass.status, 409);
  assert.equal(bgPass.body.error.code, 'machine_asleep');
  assert.equal(passCalls, 0);

  // Explicit user open (backgroundPoll: false) proxies to regents.sh and mints signed pass
  const openPass = await request({
    method: 'POST',
    url: '/mobile/directory/machines/42/pass',
    userId: 'did:privy:sean',
    headers: { authorization: 'Bearer tok', 'privy-id-token': 'id-tok' },
    body: { targetKind: 'cloud_sprite', backgroundPoll: false },
  });
  assert.equal(openPass.status, 200);
  assert.equal(openPass.body.passToken, 'signed-pass-token-300s');
  assert.equal(openPass.body.ttlSeconds, 300);
  assert.equal(passCalls, 1);
});

test('Unified /mobile/inbox aggregates SIWA + Cloak + routines and suppresses APNs/FCM push when desktop keyboard is active', async () => {
  const nowMs = Date.parse('2026-12-09T15:00:00.000Z');
  const kv = localMobileAgentsKv(memoryEntriesStore(), () => nowMs);
  const presenceCache = createKeyboardPresenceCache(() => nowMs);
  const verifySignedRequest = async () => ({ kind: 'verified' as const, walletAddress: AGENT_WALLET });
  const sentPushes: Array<{ userId: string; notification: PushNotificationInput }> = [];

  const fakeFetch: typeof fetch = async (input, init) => {
    const url = typeof input === 'string' ? input : input instanceof URL ? input.toString() : input.url;
    if (url.includes('/api/v1/cloak/inbox') && (init?.method ?? 'GET') === 'GET') {
      return jsonResponse(200, {
        desktopActiveAtKeyboard: false,
        items: [
          {
            id: 'inbox-routine-1',
            kind: 'keyfleet_routine',
            approvalKind: null,
            externalId: 'kf-run-1',
            machineId: 'dev_mac_1',
            machineName: 'Sean Mac Studio',
            title: 'Keyfleet Morning Digest',
            summary: '3 agent runs completed cleanly.',
            status: 'pending',
            pushSuppressedReason: null,
            expiresAt: null,
            createdAt: '2026-12-09T14:58:00.000Z',
            updatedAt: '2026-12-09T14:58:00.000Z',
          },
          {
            id: 'inbox-perm-1',
            kind: 'cloak_approval',
            approvalKind: 'permission_center',
            externalId: 'perm-req-1',
            machineId: 'dev_mac_1',
            machineName: 'Sean Mac Studio',
            title: 'Permission Center: SSH key read',
            summary: 'Hermes requested read access to ~/.ssh/config.',
            status: 'pending',
            pushSuppressedReason: null,
            expiresAt: '2026-12-09T15:10:00.000Z',
            createdAt: '2026-12-09T14:59:00.000Z',
            updatedAt: '2026-12-09T14:59:00.000Z',
          },
        ],
      });
    }
    if (url.endsWith('/api/v1/cloak/inbox/inbox-routine-1/ack') && init?.method === 'POST') {
      return jsonResponse(200, {
        item: {
          id: 'inbox-routine-1',
          kind: 'keyfleet_routine',
          approvalKind: null,
          externalId: 'kf-run-1',
          machineId: 'dev_mac_1',
          machineName: 'Sean Mac Studio',
          title: 'Keyfleet Morning Digest',
          summary: '3 agent runs completed cleanly.',
          status: 'acknowledged',
          pushSuppressedReason: null,
          expiresAt: null,
          createdAt: '2026-12-09T14:58:00.000Z',
          updatedAt: '2026-12-09T15:00:00.000Z',
        },
      });
    }
    return jsonResponse(404, { error: 'inbox_item_not_found' });
  };

  const request = routeRequester(
    createMobileAgentRoutes({
      kv,
      now: () => nowMs,
      readUsdcBalances: async () => ({ kind: 'ok', balances: {} }),
      verifySignedRequest,
    }),
    createPaymentRequestRoutes({
      kv,
      now: () => nowMs,
      verifySignedRequest,
      isDesktopActiveAtKeyboard: (uid) => presenceCache.isActive(uid) === true,
      notifyUser: async (userId, notification) => {
        sentPushes.push({ userId, notification });
      },
    }),
    createMobileInboxRoutes({
      kv,
      bridgeBaseUrl: 'https://regents.sh',
      fetchImpl: fakeFetch,
      presenceCache,
      now: () => nowMs,
      notifyUser: async (userId, notification) => {
        sentPushes.push({ userId, notification });
      },
    }),
  );

  // Pair an agent so we can create a SIWA payment request
  const codeRes = await request({
    method: 'POST',
    url: '/mobile/agents/pairing-codes',
    userId: 'did:privy:sean',
    body: { name: 'Hermes', kind: 'hermes' },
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
    userId: 'did:privy:sean',
  });

  // 1. Cloak approval while desktop keyboard is ACTIVE -> push suppressed!
  const suppressedApproval = await request({
    method: 'POST',
    url: '/mobile/inbox/cloak-approval',
    userId: 'did:privy:sean',
    body: {
      approvalId: 'appr-tripwire-1',
      machineId: 'dev_mac_1',
      machineName: 'Sean Mac Studio',
      approvalKind: 'secret_tripwire',
      title: 'Secret Tripwire Triggered',
      summary: 'Blocked outbound API key in CloakDoor.',
      desktopActiveAtKeyboard: true,
    },
  });
  assert.equal(suppressedApproval.status, 201);
  assert.equal(suppressedApproval.body.queued, true);
  assert.equal(suppressedApproval.body.pushSuppressed, true);
  assert.equal(suppressedApproval.body.pushSuppressedReason, 'desktop_keyboard_active');
  assert.equal(sentPushes.length, 0);

  // 2. Payment request while desktop keyboard is STILL cached active -> persisted 201, push suppressed!
  const suppressedPr = await request({
    method: 'POST',
    url: '/agent/payment-requests',
    rawBody: JSON.stringify({ to: CDP_SMART_ACCOUNT, amount: '5.00', note: 'Inference credits' }),
    headers: PROOF_HEADERS,
  });
  assert.equal(suppressedPr.status, 201);
  assert.equal(suppressedPr.body.requestIds.length, 1);
  assert.equal(sentPushes.length, 0);

  // 3. Cloak approval while desktop keyboard is AWAY -> APNs/FCM push IS sent!
  const pushedApproval = await request({
    method: 'POST',
    url: '/mobile/inbox/cloak-approval',
    userId: 'did:privy:sean',
    body: {
      approvalId: 'appr-perm-2',
      machineId: 'dev_mac_1',
      machineName: 'Sean Mac Studio',
      approvalKind: 'permission_center',
      title: 'Permission Center Approval',
      summary: 'Allow file write to workspace.',
      desktopActiveAtKeyboard: false,
    },
  });
  assert.equal(pushedApproval.status, 201);
  assert.equal(pushedApproval.body.pushSuppressed, false);
  assert.equal(pushedApproval.body.pushSuppressedReason, null);
  assert.equal(sentPushes.length, 1);
  assert.equal(sentPushes[0]?.notification.category, 'cloak_approval');
  assert.equal(sentPushes[0]?.notification.data.approvalKind, 'permission_center');

  // 4. GET /mobile/inbox returns merged SIWA payment request + Cloak approvals + Keyfleet routine
  const inboxRes = await request({
    method: 'GET',
    url: '/mobile/inbox',
    userId: 'did:privy:sean',
    headers: { authorization: 'Bearer tok', 'privy-id-token': 'id-tok' },
  });
  assert.equal(inboxRes.status, 200);
  assert.equal(inboxRes.body.desktopActiveAtKeyboard, false);
  assert.equal(inboxRes.body.items.length, 5);
  assert.equal(inboxRes.body.unreadCount, 5);
  assert.ok(inboxRes.body.items.some((i: any) => i.kind === 'siwa_payment_request'));
  assert.ok(inboxRes.body.items.some((i: any) => i.kind === 'keyfleet_routine'));
  assert.ok(inboxRes.body.items.some((i: any) => i.approvalKind === 'secret_tripwire'));
  assert.ok(inboxRes.body.items.some((i: any) => i.approvalKind === 'permission_center'));

  // 5. POST /mobile/inbox/:id/ack proxies to regents.sh
  const ackRes = await request({
    method: 'POST',
    url: '/mobile/inbox/inbox-routine-1/ack',
    userId: 'did:privy:sean',
    headers: { authorization: 'Bearer tok', 'privy-id-token': 'id-tok' },
    body: { status: 'acknowledged' },
  });
  assert.equal(ackRes.status, 200);
  assert.equal(ackRes.body.item.status, 'acknowledged');

  // 6. Local cloak item ack succeeds once and rejects replay with 409
  const localAck = await request({
    method: 'POST',
    url: '/mobile/inbox/cloak:appr-tripwire-1/ack',
    userId: 'did:privy:sean',
    body: { status: 'approved' },
  });
  assert.equal(localAck.status, 200);
  assert.equal(localAck.body.item.status, 'approved');

  const localReplay = await request({
    method: 'POST',
    url: '/mobile/inbox/cloak:appr-tripwire-1/ack',
    userId: 'did:privy:sean',
    body: { status: 'rejected' },
  });
  assert.equal(localReplay.status, 409);
  assert.equal(localReplay.body.error.code, 'InboxItemAlreadyDecided');
});
