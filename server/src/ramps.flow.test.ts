import assert from 'node:assert/strict';
import { randomUUID } from 'node:crypto';
import { mkdtempSync, rmSync } from 'node:fs';
import { tmpdir } from 'node:os';
import { join } from 'node:path';
import test from 'node:test';
import { routeRequester } from './routeHarness.testing.js';
import { createRampStore } from './rampStore.js';
import { createRampRoutes } from './routes/ramps.js';
import type { ProviderRequest } from './rampProvider.js';

test('two cash-outs remain isolated through checkout, relaunch, transfer, retries and payout', async () => {
  const directory = mkdtempSync(join(tmpdir(), 'regent-ramp-flow-'));
  process.env.REGENTS_MOBILE_STATE_DIR = directory;
  const wallet = '0x3333333333333333333333333333333333333333';
  const deposit = '0x2222222222222222222222222222222222222222';
  const amount = '1.50';
  const records = new Map<string, Record<string, unknown>[]>();
  const provider: ProviderRequest = async (url, body) => {
    if (url.pathname.endsWith('/options'))
      return {
        data: {
          cashout_currencies: [{ id: 'USD', limits: [{ id: 'FIAT_WALLET', min: '1', max: '500' }] }],
          sell_currencies: [{ symbol: 'USDC', networks: [{ chain_id: '8453' }] }],
        },
      };
    if (url.pathname.endsWith('/quote')) {
      assert.equal(body?.sourceAddress, wallet);
      assert.equal(body?.sellNetwork, 'base');
      assert.ok(String(body?.redirectUrl).includes(String(body?.partnerUserId)));
      assert.equal(body?.clientIp, '203.0.113.1');
      return {
        data: {
          cashout_total: { value: '1.40', currency: 'USD' },
          sell_amount: { value: amount, currency: 'USDC' },
          coinbase_fee: { value: '0.10', currency: 'USD' },
          offramp_url: 'https://pay.coinbase.com/v3/sell/input?sessionToken=test',
        },
      };
    }
    const ref = url.pathname.split('/').at(-2)!;
    return { transactions: records.get(ref) ?? [] };
  };
  const issue = () =>
    routeRequester(
      createRampRoutes({
        store: createRampStore(),
        provider,
        wallet: async () => ({ kind: 'wallet', walletAddress: wallet }),
        ip: async () => '203.0.113.1',
      }),
    );
  let call = issue();
  const id = randomUUID();
  const other = randomUUID();
  const create = (key: string) =>
    call({
      method: 'POST',
      url: '/mobile/ramps',
      userId: 'alice',
      body: {
        id: key,
        direction: 'sell',
        method: 'coinbase',
        amount,
        amountSide: 'crypto',
        currency: 'USD',
        country: 'US',
        subdivision: 'CA',
        paymentMethod: 'FIAT_WALLET',
        walletAccessToken: 'test',
      },
    });
  const detail = (key: string, owner = 'alice') =>
    call({ method: 'GET', url: '/mobile/ramps/' + key, userId: owner });
  try {
    for (const key of [id, other]) {
      assert.equal((await create(key)).body.quote.fiatAmount, '1.40');
      assert.match(
        (await call({ method: 'POST', url: '/mobile/ramps/' + key + '/checkout', userId: 'alice', body: {} }))
          .body.checkoutUrl,
        /^https:\/\/pay\.coinbase\.com\//,
      );
    }
    assert.equal((await detail(id, 'bob')).status, 404);
    assert.equal((await detail(other)).body.transfer, undefined);
    const transaction = {
      id: 'sale1',
      asset: 'USDC',
      network: 'base',
      sell_amount: { value: '1.500000', currency: 'USDC' },
      from_address: wallet,
      to_address: deposit,
      created_at: new Date().toISOString(),
      status: 'TRANSACTION_STATUS_STARTED',
    };
    records.set(id, [{ ...transaction, sell_amount: { currency: 'USDC', value: '150' } }]);
    assert.equal((await detail(id)).body.transfer, undefined);
    records.set(id, [transaction, { ...transaction, id: 'ambiguous' }]);
    assert.equal((await detail(id)).body.transfer, undefined);
    records.set(id, [transaction]);
    assert.equal((await detail(id)).body.transfer.address, deposit);
    const hash = '0x' + 'ab'.repeat(32);
    const submit = () =>
      call({
        method: 'POST',
        url: '/mobile/ramps/' + id + '/submission',
        userId: 'alice',
        body: { userOperationHash: hash },
      });
    assert.equal((await submit()).body.status, 'submitted');
    assert.equal((await submit()).body.userOperationHash, hash);
    call = issue();
    assert.equal((await detail(id)).body.status, 'submitted');
    assert.equal((await detail(other)).body.transfer, undefined);
    records.set(id, [{ ...transaction, status: 'TRANSACTION_STATUS_SUCCESS' }]);
    assert.equal((await detail(id)).body.status, 'complete');
    assert.equal(
      (await call({ method: 'GET', url: '/mobile/ramps', userId: 'alice' })).body.transactions.length,
      2,
    );
  } finally {
    delete process.env.REGENTS_MOBILE_STATE_DIR;
    rmSync(directory, { recursive: true, force: true });
  }
});
