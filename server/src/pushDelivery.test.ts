import assert from 'node:assert/strict';
import test from 'node:test';

import {
  createApnsProviderFromEnv,
  PushDeliveryConfigurationError,
  resolveApnsProductionMode,
  sendPushNotification,
  type PushTokenRecord,
} from './pushDelivery.js';

const nativeToken: PushTokenRecord = {
  token: 'native-token-secret',
  platform: 'ios',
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
