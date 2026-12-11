import test from 'node:test';
import assert from 'node:assert/strict';

import express from 'express';

import { errorEnvelope, sendError } from './httpResponses.js';

test('errorEnvelope returns the mobile product error shape', () => {
  assert.deepEqual(
    errorEnvelope(400, '/mobile/regents', 'req_mobile_test', 'BadRequest', 'Choose a Regent first.'),
    {
      error: {
        code: 'BadRequest',
        product: 'ios',
        status: 400,
        path: '/mobile/regents',
        request_id: 'req_mobile_test',
        message: 'Choose a Regent first.',
        next_steps: null,
      },
    }
  );
});

test('sendError reports the full address of a route mounted under a prefix', async () => {
  const app = express();
  app.use('/agent', (_req, res) => {
    sendError(res, 429, 'RateLimited', 'Try again shortly.');
  });
  app.get('/mobile/regents', (_req, res) => {
    sendError(res, 400, 'BadRequest', 'Choose a Regent first.');
  });

  const server = app.listen(0);
  try {
    const address = server.address();
    assert.ok(address && typeof address === 'object');
    const origin = `http://127.0.0.1:${address.port}`;

    const prefixed = await fetch(`${origin}/agent/pair?code=1`);
    assert.equal(prefixed.status, 429);
    assert.equal((await prefixed.json()).error.path, '/agent/pair');

    const direct = await fetch(`${origin}/mobile/regents`);
    assert.equal((await direct.json()).error.path, '/mobile/regents');
  } finally {
    await new Promise((resolve) => server.close(resolve));
  }
});
