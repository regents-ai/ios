import assert from 'node:assert/strict';
import crypto from 'node:crypto';
import { mkdtempSync } from 'node:fs';
import type { Server } from 'node:http';
import { tmpdir } from 'node:os';
import { join } from 'node:path';
import test, { after, before } from 'node:test';

process.env.WEBHOOK_SECRET = 'test-secret';
process.env.REGENTS_MOBILE_STATE_DIR = mkdtempSync(join(tmpdir(), 'regents-mobile-observability-test-'));

const { default: app } = await import('./app.js');

let server: Server;
let baseUrl: string;

before(async () => {
  await new Promise<void>((resolveListen) => {
    server = app.listen(0, () => resolveListen());
  });

  const address = server.address();
  assert.ok(address && typeof address === 'object');
  baseUrl = `http://127.0.0.1:${address.port}`;
});

after(() => {
  server.closeAllConnections();
  server.close();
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

test('GET /healthz and /readyz answer without auth', async () => {
  const health = await fetch(`${baseUrl}/healthz`);
  assert.equal(health.status, 200);
  assert.deepEqual(await health.json(), { ok: true, message: 'Server is running' });

  const ready = await fetch(`${baseUrl}/readyz`);
  assert.equal(ready.status, 200);
  assert.deepEqual(await ready.json(), { ok: true, redis: 'not_configured' });
});

test('verified onramp settlement increments mobile_buy_total and rejects duplicate counting', async () => {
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

  const metricsResponse = await fetch(`${baseUrl}/metrics`);
  assert.equal(metricsResponse.status, 200);
  const text = await metricsResponse.text();
  assert.match(text, /mobile_buy_total\{result="ok"\} 1/);
  assert.match(text, /http_request_duration_seconds_count\{method="GET",route="\/healthz",status_code="2xx"\} 1/);
});

test('removed routes return 401 or 404 and never mount', async () => {
  const ping = await fetch(`${baseUrl}/push-tokens/ping`, { method: 'POST' });
  assert.equal(ping.status, 401);
});
