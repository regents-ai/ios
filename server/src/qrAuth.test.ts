import assert from 'node:assert/strict';
import test from 'node:test';

import { createQrAuthStore, type QrAuthFileState } from './qrAuth.js';
import { routeRequester } from './routeHarness.testing.js';
import { createQrAuthRoutes } from './routes/qrAuth.js';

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

test('QR auth enforces Face ID biometric check, strict single-use, owner binding, and expiry', async () => {
  let nowMs = Date.parse('2026-12-06T20:00:00.000Z');
  const store = createQrAuthStore({ fileStore: memoryQrFileStore(), now: () => nowMs });
  const request = routeRequester(createQrAuthRoutes({ store }));

  // Create owner-bound challenge for Alice
  const created = await request({
    method: 'POST',
    url: '/mobile/qr-auth/challenges',
    userId: 'did:privy:alice',
    body: {
      target: 'regents_web',
      origin: 'https://regents.sh',
      deviceName: 'Safari on macOS',
      locationHint: 'New York, US',
      ttlSeconds: 120,
    },
  });
  assert.equal(created.status, 201);
  const challengeId: string = created.body.challenge.challengeId;
  assert.equal(created.body.challenge.status, 'pending');

  // Alice can inspect it
  const inspected = await request({
    method: 'GET',
    url: `/mobile/qr-auth/${challengeId}`,
    userId: 'did:privy:alice',
  });
  assert.equal(inspected.status, 200);
  assert.equal(inspected.body.challenge.origin, 'https://regents.sh');

  // Bob cannot inspect or approve Alice's owner-bound challenge
  const bobGet = await request({
    method: 'GET',
    url: `/mobile/qr-auth/${challengeId}`,
    userId: 'did:privy:bob',
  });
  assert.equal(bobGet.status, 403);

  const bobApprove = await request({
    method: 'POST',
    url: '/mobile/qr-auth/approve',
    userId: 'did:privy:bob',
    body: { challengeId, decision: 'approve', biometricVerified: true },
  });
  assert.equal(bobApprove.status, 403);

  // Approving without biometricVerified: true fails closed with 403
  const noFaceId = await request({
    method: 'POST',
    url: '/mobile/qr-auth/approve',
    userId: 'did:privy:alice',
    body: { challengeId, decision: 'approve', biometricVerified: false },
  });
  assert.equal(noFaceId.status, 403);
  assert.equal(noFaceId.body.error.code, 'BiometricVerificationRequired');

  // Approving with Face ID succeeds and creates linkedDevice
  const approved = await request({
    method: 'POST',
    url: '/mobile/qr-auth/approve',
    userId: 'did:privy:alice',
    body: {
      challengeId,
      decision: 'approve',
      deviceName: 'Sean Mac Studio Safari',
      biometricVerified: true,
    },
  });
  assert.equal(approved.status, 200);
  assert.equal(approved.body.challenge.status, 'approved');
  assert.equal(approved.body.challenge.approvedAt, '2026-12-06T20:00:00.000Z');
  assert.equal(approved.body.linkedDevice.kind, 'web');
  assert.equal(approved.body.linkedDevice.name, 'Sean Mac Studio Safari');

  // Replaying approve or deny fails closed with 409 (strict single-use)
  const replay = await request({
    method: 'POST',
    url: '/mobile/qr-auth/approve',
    userId: 'did:privy:alice',
    body: { challengeId, decision: 'approve', biometricVerified: true },
  });
  assert.equal(replay.status, 409);
  assert.equal(replay.body.error.code, 'QrChallengeAlreadyUsed');

  // Strict expiry: challenge past expiresAt reports expired on GET and 410 on approve
  const expiring = await request({
    method: 'POST',
    url: '/mobile/qr-auth/challenges',
    userId: 'did:privy:alice',
    body: {
      target: 'cloak_mac',
      origin: 'https://cloak.local',
      ttlSeconds: 60,
    },
  });
  const expiringId: string = expiring.body.challenge.challengeId;
  nowMs += 61_000;

  const expiredGet = await request({
    method: 'GET',
    url: `/mobile/qr-auth/${expiringId}`,
    userId: 'did:privy:alice',
  });
  assert.equal(expiredGet.status, 200);
  assert.equal(expiredGet.body.challenge.status, 'expired');

  const expiredApprove = await request({
    method: 'POST',
    url: '/mobile/qr-auth/approve',
    userId: 'did:privy:alice',
    body: { challengeId: expiringId, decision: 'approve', biometricVerified: true },
  });
  assert.equal(expiredApprove.status, 410);
  assert.equal(expiredApprove.body.error.code, 'QrChallengeExpired');
});

test('QR auth deny succeeds without biometricVerified and does not create a linked device', async () => {
  const store = createQrAuthStore({ fileStore: memoryQrFileStore() });
  const request = routeRequester(createQrAuthRoutes({ store }));

  const created = await request({
    method: 'POST',
    url: '/mobile/qr-auth/challenges',
    userId: 'did:privy:alice',
    body: { target: 'cloak_mac', origin: 'https://cloak.local' },
  });
  const challengeId: string = created.body.challenge.challengeId;

  const denied = await request({
    method: 'POST',
    url: '/mobile/qr-auth/approve',
    userId: 'did:privy:alice',
    body: { challengeId, decision: 'deny', biometricVerified: false },
  });
  assert.equal(denied.status, 200);
  assert.equal(denied.body.challenge.status, 'denied');
  assert.equal(denied.body.challenge.approvedAt, null);
  assert.equal(denied.body.linkedDevice, null);

  const devices = await store.listLinkedDevices('did:privy:alice');
  assert.equal(devices.length, 0);
});
