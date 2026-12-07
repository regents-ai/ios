import assert from 'node:assert/strict';
import crypto from 'node:crypto';
import { mkdtempSync } from 'node:fs';
import type { Server } from 'node:http';
import { tmpdir } from 'node:os';
import { join } from 'node:path';
import test, { after, before } from 'node:test';

process.env.WEBHOOK_SECRET = 'test-secret';
process.env.REGENTS_MOBILE_STATE_DIR = mkdtempSync(join(tmpdir(), 'regents-mobile-observability-test-'));

const { default: app, isWalletOwnedByUser } = await import('./app.js');
const { metricsApp } = await import('./metrics.js');

let server: Server;
let metricsServer: Server;
let baseUrl: string;
let metricsUrl: string;

async function listen(serve: typeof app) {
  const listening = await new Promise<Server>((resolveListen) => {
    const started = serve.listen(0, () => resolveListen(started));
  });

  const address = listening.address();
  assert.ok(address && typeof address === 'object');
  return { listening, url: `http://127.0.0.1:${address.port}` };
}

before(async () => {
  ({ listening: server, url: baseUrl } = await listen(app));
  ({ listening: metricsServer, url: metricsUrl } = await listen(metricsApp));
});

after(() => {
  // Keep-alive sockets from fetch would otherwise hold the process open.
  for (const open of [server, metricsServer]) {
    open.closeAllConnections();
    open.close();
  }
});

function signedWebhookRequest(payload: Record<string, unknown>) {
  const rawBody = JSON.stringify(payload);
  const timestamp = String(Math.floor(Date.now() / 1000));
  const signedPayload = [timestamp, 'content-type', 'application/json', rawBody].join('.');
  const signature = crypto.createHmac('sha256', 'test-secret').update(signedPayload).digest('hex');

  return {
    body: rawBody,
    headers: {
      'content-type': 'application/json',
      'x-hook0-signature': `t=${timestamp},h=content-type,v1=${signature}`,
    },
  };
}

test('GET /healthz reports liveness without auth and sets baseline security headers', async () => {
  const response = await fetch(`${baseUrl}/healthz`, {
    headers: { 'x-forwarded-proto': 'https' },
  });

  assert.equal(response.status, 200);
  assert.equal(response.headers.get('x-content-type-options'), 'nosniff');
  assert.equal(response.headers.get('x-frame-options'), 'DENY');
  assert.equal(response.headers.get('referrer-policy'), 'no-referrer');
  assert.equal(response.headers.get('content-security-policy'), "default-src 'none'; frame-ancestors 'none'");
  assert.equal(response.headers.get('strict-transport-security'), 'max-age=31536000');
  assert.equal(response.headers.get('x-powered-by'), null);
  assert.deepEqual(await response.json(), { ok: true, message: 'Server is running' });
});

test('GET /metrics stays closed on the public API listener', async () => {
  const response = await fetch(`${baseUrl}/metrics`);
  assert.equal(response.status, 401);
});

test('GET /readyz reports readiness without auth', async () => {
  const response = await fetch(`${baseUrl}/readyz`);

  assert.equal(response.status, 200);
  assert.deepEqual(await response.json(), { ok: true, redis: 'not_configured' });
});

test('a verified buy settlement increments mobile_buy_total and rejects duplicate counting on metrics port', async () => {
  const request = signedWebhookRequest({
    eventType: 'onramp.transaction.success',
    transactionId: 'tx-metrics-1',
    partnerUserRef: 'user-metrics-1',
    purchaseAmount: '25.00',
    purchaseCurrency: 'USDC',
    destinationNetwork: 'base',
  });

  const first = await fetch(`${baseUrl}/webhooks/onramp`, { method: 'POST', headers: request.headers, body: request.body });
  assert.equal(first.status, 200);
  assert.deepEqual(await first.json(), { received: true });

  const duplicate = await fetch(`${baseUrl}/webhooks/onramp`, { method: 'POST', headers: request.headers, body: request.body });
  assert.equal(duplicate.status, 200);
  assert.deepEqual(await duplicate.json(), { received: true, duplicate: true });

  const metricsResponse = await fetch(`${metricsUrl}/metrics`);
  assert.equal(metricsResponse.status, 200);
  const text = await metricsResponse.text();
  assert.match(text, /mobile_buy_total\{result="ok"\} 1/);
  assert.match(text, /http_request_duration_seconds_count\{method="GET",route="\/healthz",status_code="2xx"\} 1/);
});

test('removed routes return 401 or 404 and never mount', async () => {
  const ping = await fetch(`${baseUrl}/push-tokens/ping`, { method: 'POST' });
  assert.equal(ping.status, 401);
});

test('isWalletOwnedByUser enforces ownership for GET /balances/evm', async () => {
  const smartWallet = '0x4B0897b0513fdC7C541B6d9D7E929C4e5364D2dB';
  const agentWallet = '0x1111111111111111111111111111111111111111';
  const strangerWallet = '0x9999999999999999999999999999999999999999';
  const deps = {
    listPhoneWallets: async (uid: string) => (uid === 'did:privy:alice' ? [smartWallet.toLowerCase()] : []),
    listAgents: async (uid: string) => (uid === 'did:privy:alice' ? [{ walletAddress: agentWallet }] : []),
  };

  assert.equal(await isWalletOwnedByUser('did:privy:alice', smartWallet, deps), true);
  assert.equal(await isWalletOwnedByUser('did:privy:alice', agentWallet.toUpperCase().replace('0X', '0x'), deps), true);
  assert.equal(await isWalletOwnedByUser('did:privy:alice', strangerWallet, deps), false);
  assert.equal(await isWalletOwnedByUser('did:privy:bob', smartWallet, deps), false);
});
