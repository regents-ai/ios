import assert from 'node:assert/strict';
import test from 'node:test';

import {
  buildCoinbaseProxyRequest,
  CoinbaseConfigurationError,
  requireCoinbaseApiCredentials,
  requiresCoinbaseProxyIdempotency,
  requireWebhookSecret,
  sanitizeSpotPriceSymbol,
  summarizeCoinbaseErrorResponse,
  summarizeErrorLog,
  summarizePushTokenRegistrationLog,
  summarizePushTokenUserLog,
  summarizeProxyRequestLog,
  summarizeProxyResponseLog,
  summarizeWebhookLog,
  validateBuiltProxyTarget,
} from './security.js';

test('proxy builds only the hosted Coinbase onramp_session operation', () => {
  const session = buildCoinbaseProxyRequest({
    operation: 'onramp_session',
    currentUserId: 'user-1',
    partnerUserRef: 'user-1',
    clientIp: '203.0.113.10',
    body: {
      destinationAddress: '0xabc',
    },
  });

  assert.equal(session.method, 'POST');
  assert.equal(session.url.toString(), 'https://api.cdp.coinbase.com/platform/v2/onramp/sessions');
  assert.deepEqual(session.body, {
    destinationAddress: '0xabc',
    partnerUserRef: 'user-1',
    clientIp: '203.0.113.10',
  });
  assert.equal(validateBuiltProxyTarget(session).hostname, 'api.cdp.coinbase.com');
  assert.equal(requiresCoinbaseProxyIdempotency('onramp_session'), true);
});

test('proxy rejects mismatched partnerUserRef and undeclared operations', () => {
  assert.throws(
    () => buildCoinbaseProxyRequest({
      operation: 'onramp_session',
      currentUserId: 'user-1',
      partnerUserRef: 'user-1',
      body: { partnerUserRef: 'user-2' },
    }),
    /only create Coinbase requests for your own account/,
  );

  assert.throws(
    () => buildCoinbaseProxyRequest({
      operation: 'onramp_session',
      currentUserId: 'user-1',
      partnerUserRef: 'user-2',
      body: { destinationAddress: '0xabc' },
    }),
    /only access your own Coinbase records/,
  );

  for (const removed of ['onramp_order', 'onramp_limits', 'offramp_token', 'buy_config'] as const) {
    assert.throws(
      () => buildCoinbaseProxyRequest({ operation: removed as any, currentUserId: 'user-1' }),
      /operation is not allowed/,
    );
  }
});

test('spot price symbol sanitizer blocks path traversal and query injection', () => {
  assert.equal(sanitizeSpotPriceSymbol('usdc'), 'USDC');
  assert.equal(sanitizeSpotPriceSymbol('ETH'), 'ETH');
  assert.equal(sanitizeSpotPriceSymbol('UNKNOWN'), null);
  assert.equal(sanitizeSpotPriceSymbol('ETH/../../admin'), null);
  assert.equal(sanitizeSpotPriceSymbol('USDC?foo=bar'), null);
  assert.equal(sanitizeSpotPriceSymbol('ETH#frag'), null);
  assert.equal(sanitizeSpotPriceSymbol('TOOLONGSYMBOLNAME'), null);
  assert.equal(sanitizeSpotPriceSymbol(null), null);
});

test('proxy and error log summaries omit raw personal data and secrets', () => {
  const requestSummary = summarizeProxyRequestLog({
    body: { destinationAddress: '0xabc', partnerUserRef: 'user-1' },
    idempotencyRequired: true,
    method: 'POST',
    operation: 'onramp_session',
    url: new URL('https://api.cdp.coinbase.com/platform/v2/onramp/sessions'),
  });
  assert.deepEqual(requestSummary, {
    operation: 'onramp_session',
    host: 'api.cdp.coinbase.com',
    path: '/platform/v2/onramp/sessions',
    method: 'POST',
    body: { keyCount: 2, keys: ['destinationAddress', 'partnerUserRef'] },
  });

  const responseSummary = summarizeProxyResponseLog({ session: { onrampUrl: 'https://pay.coinbase.com' } });
  assert.deepEqual(responseSummary, { kind: 'object', keyCount: 1, keys: ['session'] });

  const errorSummary = summarizeCoinbaseErrorResponse({
    status: 400,
    statusText: 'Bad Request',
    contentType: 'application/json',
    bodyText: JSON.stringify({ message: 'wallet 0xabc', token: 'secret-token' }),
  });
  assert.equal(JSON.stringify(errorSummary).includes('secret-token'), false);
  assert.equal(JSON.stringify(summarizeErrorLog(new Error('secret'))).includes('secret'), false);
});

test('credentials, webhook secret, webhook logs, and push logs enforce secret hygiene', () => {
  assert.deepEqual(
    requireCoinbaseApiCredentials({ CDP_API_KEY_ID: ' id ', CDP_API_KEY_SECRET: ' sec ' }),
    { apiKeyId: 'id', apiKeySecret: 'sec' },
  );
  assert.throws(() => requireCoinbaseApiCredentials({}), CoinbaseConfigurationError);
  assert.equal(requireWebhookSecret('secret-value'), 'secret-value');
  assert.throws(() => requireWebhookSecret('  '), /WEBHOOK_SECRET is required/);

  const webhookSummary = summarizeWebhookLog({
    eventType: 'onramp.transaction.success',
    transactionId: 'tx-123',
    partnerUserRef: 'user-1',
  });
  assert.equal(JSON.stringify(webhookSummary).includes('tx-123'), false);
  assert.equal(JSON.stringify(webhookSummary).includes('user-1'), false);

  const pushSummary = summarizePushTokenRegistrationLog({
    currentUserId: 'user-1',
    requestedUserId: 'user-1',
    platform: 'ios',
    tokenType: 'native',
    pushToken: 'native-push-token-secret',
  });
  assert.equal(pushSummary.sameUser, true);
  assert.equal(pushSummary.currentUserIdHash, summarizePushTokenUserLog('user-1').userIdHash);
  assert.equal(JSON.stringify(pushSummary).includes('native-push-token-secret'), false);
});
