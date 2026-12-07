import assert from 'node:assert/strict';
import { generateKeyPairSync } from 'node:crypto';
import test from 'node:test';

import {
  createApnsProviderFromEnv,
  createFcmHttpV1Provider,
  createFcmProviderFromEnv,
  isValidNativePushToken,
  parseStoredPushTokens,
  PushDeliveryConfigurationError,
  resolveApnsProductionMode,
  sendPushNotification,
  sendPushToUserDevices,
  upsertPushTokenRecord,
  type PushTokenRecord,
} from './pushDelivery.js';

const nativeToken: PushTokenRecord = {
  token: 'native-token-secret',
  platform: 'ios',
  tokenType: 'native',
  updatedAt: 1,
};

const androidToken: PushTokenRecord = {
  token: 'fcm-device-token-abc123',
  platform: 'android',
  tokenType: 'native',
  updatedAt: 1,
};

const notification = {
  title: 'Purchase complete',
  body: 'Your purchase is complete.',
  data: { type: 'onramp_complete' },
};

test('native iOS push tokens require APNs', async () => {
  await assert.rejects(
    () => sendPushNotification(nativeToken, notification, {}),
    PushDeliveryConfigurationError,
  );
});

test('native Android push tokens require FCM HTTP v1 provider', async () => {
  await assert.rejects(
    () => sendPushNotification(androidToken, notification, {}),
    PushDeliveryConfigurationError,
  );
});

test('native iOS push tokens deliver via APNs with category and data intact', async () => {
  const withCategory = {
    title: 'Muse asks for 5.00 USDC',
    body: 'API credits',
    category: 'payment_request',
    data: { type: 'payment_request', requestId: 'req-1' },
  };

  const apnsPayloads: unknown[] = [];
  await sendPushNotification(nativeToken, withCategory, {
    apnProvider: {
      async send(apnsNotification) {
        apnsPayloads.push(JSON.parse((apnsNotification as { compile(): string }).compile()));
        return { sent: [{}], failed: [] };
      },
    },
  });

  const payload = apnsPayloads[0] as { aps: { category?: string; alert: unknown }; body: unknown };
  assert.equal(payload.aps.category, 'payment_request');
  assert.deepEqual(payload.aps.alert, { title: withCategory.title, body: withCategory.body });
  assert.deepEqual(payload.body, withCategory.data);
});

test('native Android push tokens deliver via direct FCM HTTP v1 with RS256 OAuth token caching', async () => {
  const { privateKey } = generateKeyPairSync('rsa', {
    modulusLength: 2048,
    privateKeyEncoding: { type: 'pkcs8', format: 'pem' },
    publicKeyEncoding: { type: 'spki', format: 'pem' },
  });

  let oauthCalls = 0;
  const fcmRequests: Array<{ url: string; auth: string | null; body: Record<string, unknown> }> = [];
  const fakeFetch: typeof fetch = async (input, init) => {
    const url = String(input);
    if (url.includes('oauth2.googleapis.com')) {
      oauthCalls += 1;
      assert.equal(init?.method, 'POST');
      const formBody = String(init?.body ?? '');
      assert.match(formBody, /grant_type=urn%3Aietf%3Aparams%3Aoauth%3Agrant-type%3Ajwt-bearer/);
      assert.match(formBody, /assertion=eyJ/);
      return new Response(JSON.stringify({ access_token: 'ya29.test-fcm-token', expires_in: 3600 }), {
        status: 200,
        headers: { 'content-type': 'application/json' },
      });
    }
    const headers = new Headers(init?.headers);
    fcmRequests.push({
      url,
      auth: headers.get('authorization'),
      body: JSON.parse(String(init?.body ?? '{}')) as Record<string, unknown>,
    });
    return new Response(JSON.stringify({ name: 'projects/regents-prod/messages/msg-1' }), {
      status: 200,
      headers: { 'content-type': 'application/json' },
    });
  };

  const fcmProvider = await createFcmHttpV1Provider({
    projectId: 'regents-prod',
    clientEmail: 'regents-push@regents-prod.iam.gserviceaccount.com',
    privateKeyPem: privateKey,
    fetchImpl: fakeFetch,
  });

  await sendPushNotification(
    androidToken,
    {
      title: 'Muse asks for 5.00 USDC',
      body: 'API credits',
      category: 'payment_request',
      collapseId: 'req-1',
      data: { type: 'payment_request', requestId: 'req-1', omitted: undefined },
    },
    { fcmProvider },
  );

  // Second send should reuse cached OAuth access token.
  await sendPushNotification(androidToken, notification, { fcmProvider });

  assert.equal(oauthCalls, 1);
  assert.equal(fcmRequests.length, 2);
  const first = fcmRequests[0];
  assert.ok(first);
  assert.equal(first.url, 'https://fcm.googleapis.com/v1/projects/regents-prod/messages:send');
  assert.equal(first.auth, 'Bearer ya29.test-fcm-token');

  const msg = (first.body as {
    message: {
      token: string;
      notification: { title: string; body: string };
      data: Record<string, string>;
      android: { priority: string; collapse_key?: string; notification: { channel_id: string } };
    };
  }).message;
  assert.equal(msg.token, androidToken.token);
  assert.equal(msg.notification.title, 'Muse asks for 5.00 USDC');
  assert.equal(msg.android.priority, 'HIGH');
  assert.equal(msg.android.collapse_key, 'req-1');
  assert.equal(msg.android.notification.channel_id, 'regents_approvals');
  assert.deepEqual(msg.data, { type: 'payment_request', requestId: 'req-1', category: 'payment_request' });
});

test('FCM env loader stays optional when unset and fails closed on partial config', async () => {
  assert.equal(await createFcmProviderFromEnv({}), null);
  await assert.rejects(
    () => createFcmProviderFromEnv({ FCM_PROJECT_ID: 'regents-prod' }),
    /FCM_PROJECT_ID, FCM_CLIENT_EMAIL, and FCM_PRIVATE_KEY/,
  );
});

test('APNs production mode tracks releaseRuntime and honors APNS_PRODUCTION override', () => {
  assert.equal(resolveApnsProductionMode({}, true), true);
  assert.equal(resolveApnsProductionMode({}, false), false);
  assert.equal(resolveApnsProductionMode({ APNS_PRODUCTION: 'true' }, false), true);
  assert.equal(resolveApnsProductionMode({ APNS_PRODUCTION: 'false' }, true), false);
});

test('release runtime requires complete APNs config', async () => {
  await assert.rejects(
    () => createApnsProviderFromEnv({}, true),
    /APNS_KEY_ID, APNS_TEAM_ID, and APNS_KEY are required/,
  );

  await assert.rejects(
    () => createApnsProviderFromEnv({ APNS_KEY_ID: 'key-id' }, false),
    /APNS_KEY_ID, APNS_TEAM_ID, and APNS_KEY are required/,
  );

  assert.equal(await createApnsProviderFromEnv({}, false), null);
});

test('multi-device push token validation, storage, legacy migration, and fan-out delivery', async () => {
  const validIosHex = 'a'.repeat(64);
  const validIosHex2 = 'b'.repeat(64);
  const validAndroidToken = 'fcm_token-device:1234567890_abcdef';

  assert.equal(isValidNativePushToken('ios', validIosHex), true);
  assert.equal(isValidNativePushToken('ios', 'short'), false);
  assert.equal(isValidNativePushToken('ios', 'z'.repeat(64)), false);
  assert.equal(isValidNativePushToken('android', validAndroidToken), true);
  assert.equal(isValidNativePushToken('android', 'short'), false);
  assert.equal(isValidNativePushToken('android', 'bad token with spaces!'), false);

  // Legacy single-object JSON parses into 1-element array
  const legacyRaw = JSON.stringify({ token: validIosHex, platform: 'ios', tokenType: 'native', updatedAt: 1 });
  const migrated = parseStoredPushTokens(legacyRaw);
  assert.equal(migrated.length, 1);

  // Upsert keeps multiple devices and deduplicates same (platform, token)
  let list = upsertPushTokenRecord(migrated, { token: validIosHex2, platform: 'ios', tokenType: 'native', updatedAt: 2 });
  list = upsertPushTokenRecord(list, { token: validAndroidToken, platform: 'android', tokenType: 'native', updatedAt: 3 });
  list = upsertPushTokenRecord(list, { token: validIosHex, platform: 'ios', tokenType: 'native', updatedAt: 4 });
  assert.equal(list.length, 3);
  assert.equal(list[0]!.token, validIosHex);

  const deliveredTokens: string[] = [];
  const summary = await sendPushToUserDevices(list, notification, {
    apnProvider: {
      async send(_n, token) {
        deliveredTokens.push(`ios:${token}`);
        return { sent: [{}], failed: [] };
      },
    },
    fcmProvider: {
      async send(_n, token) {
        deliveredTokens.push(`android:${token}`);
      },
    },
  });
  assert.deepEqual(summary, { delivered: 3, failed: 0 });
  assert.equal(deliveredTokens.length, 3);
});
