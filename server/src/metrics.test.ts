import assert from 'node:assert/strict';
import { EventEmitter } from 'node:events';
import test, { beforeEach } from 'node:test';
import type { NextFunction, Request, Response } from 'express';

import {
  createHttpMetricsMiddleware,
  metricsRegistry,
  mobilePushRegistrationsTotal,
  mobileWalletOpenedTotal,
  recordTransactionWebhookOutcome,
  resetMetricsForTests,
  statusClass,
} from './metrics.js';

beforeEach(() => {
  resetMetricsForTests();
});

function runMiddleware(req: Partial<Request>, statusCode: number) {
  const res = new EventEmitter() as EventEmitter & { statusCode: number };
  res.statusCode = statusCode;
  let nextCalled = false;
  const next: NextFunction = () => { nextCalled = true; };

  createHttpMetricsMiddleware()(req as Request, res as unknown as Response, next);
  res.emit('finish');
  assert.equal(nextCalled, true);
}

test('status classes and route labels stay bounded', async () => {
  assert.equal(statusClass(200), '2xx');
  assert.equal(statusClass(404), '4xx');
  assert.equal(statusClass(503), '5xx');

  runMiddleware({ method: 'GET', baseUrl: '', route: { path: '/mobile/agents/:agent_id' } } as Partial<Request>, 200);
  runMiddleware({ method: 'GET', baseUrl: '', route: undefined } as Partial<Request>, 404);

  const text = await metricsRegistry.metrics();
  assert.match(text, /http_request_duration_seconds_count\{method="GET",route="\/mobile\/agents\/:agent_id",status_code="2xx"\} 1/);
  assert.match(text, /http_request_duration_seconds_count\{method="GET",route="unmatched",status_code="4xx"\} 1/);
});

test('counters record wallet open, push registrations, and onramp settlements', async () => {
  mobileWalletOpenedTotal.inc();
  mobilePushRegistrationsTotal.inc();
  recordTransactionWebhookOutcome('onramp.transaction.success');
  recordTransactionWebhookOutcome('onramp.transaction.failed');
  recordTransactionWebhookOutcome('onramp.transaction.created');

  const text = await metricsRegistry.metrics();
  assert.match(text, /mobile_wallet_opened_total 1/);
  assert.match(text, /mobile_push_registrations_total 1/);
  assert.match(text, /mobile_buy_total\{result="ok"\} 1/);
  assert.match(text, /mobile_buy_total\{result="failed"\} 1/);
});
