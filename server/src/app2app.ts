import { randomUUID } from 'node:crypto';
import { generateJwt } from '@coinbase/cdp-sdk/auth';
import { z } from 'zod';
import { requireCoinbaseApiCredentials } from './security.js';
import { buyPaymentMethod } from './rampProvider.js';
import { RampError, type Ramp, type RampStore } from './rampStore.js';

const bundleId = 'com.regentslabs.mobile';
export const appAttestId = '367G3Z7G3J.' + bundleId;
type JSONBody = Record<string, unknown>;
type Endpoint = 'attestation/challenges' | 'attestation/registrations' | 'sessions/challenges' | 'sessions';
export type MobileProvider = (endpoint: Endpoint, body?: JSONBody) => Promise<unknown>;

export const coinbaseMobileRequest: MobileProvider = async (endpoint, body) => {
  const url = new URL('https://api.cdp.coinbase.com/platform/v2/onramp/mobile/' + endpoint);
  const headers: Record<string, string> = { 'Content-Type': 'application/json' };
  if (endpoint.endsWith('/challenges')) {
    const token = await generateJwt({
      ...requireCoinbaseApiCredentials(process.env),
      requestMethod: 'POST',
      requestHost: url.host,
      requestPath: url.pathname,
      expiresIn: 120,
    });
    headers.Authorization = 'Bearer ' + token;
    if (endpoint === 'sessions/challenges') headers['Idempotency-Key'] = randomUUID();
  }
  const response = await fetch(url, {
    method: 'POST',
    headers,
    redirect: 'error',
    signal: AbortSignal.timeout(12000),
    ...(body ? { body: JSON.stringify(body) } : {}),
  });
  if (!response.ok) {
    // Map CDP errors to recovery actions without returning raw provider text or credentials.
    const detail = await response.json().catch(() => ({}));
    const message = [detail?.errorType, detail?.errorCode, detail?.errorMessage, detail?.message].join(' ');
    if (
      endpoint === 'sessions' &&
      /invalid[_ ]key|key not found|assertion could not be verified/i.test(message)
    )
      throw new RampError(409, 'Register this device with Coinbase again.', 'AppAttestKeyInvalid');
    if (/stale[_ ]attestation|challenge.*expired/i.test(message)) throw expiredChallenge();
    throw new RampError(
      response.status === 429 ? 429 : 502,
      'Coinbase app checkout is unavailable. Continue in the browser.',
    );
  }
  return response.json();
};

const challenge = z
  .string()
  .min(1)
  .max(4096)
  .regex(/^[a-zA-Z0-9_-]+$/);
const appleBase64 = z
  .string()
  .min(1)
  .max(96_000)
  .regex(/^[a-zA-Z0-9+/]+={0,2}$/);
const keyId = appleBase64.max(256);
export const registrationInput = z.object({ challenge, keyId, attestation: appleBase64 }).strict();
export const purchaseInput = z.object({ keyId }).strict();
export const sessionInput = z.object({ challenge, keyId, assertion: appleBase64 }).strict();
const providerChallenge = z.object({ challenge, expiresAt: z.iso.datetime({ offset: true }) });
const expiredChallenge = () =>
  new RampError(409, 'Request a fresh Coinbase challenge.', 'AppAttestChallengeExpired');
const incomplete = () =>
  new RampError(502, 'Coinbase did not return a valid app handoff. Continue in the browser.');

function currentBuy(row: Ramp | undefined, owner: string, retryIssued = false): Ramp {
  if (!row || row.owner !== owner) throw new RampError(404, 'This payment could not be found.');
  const pendingRetry = retryIssued && row.status === 'pending' && row.app2app?.purchase?.issued === true;
  if (
    row.direction !== 'buy' ||
    row.method !== 'coinbase' ||
    row.providerId ||
    (!pendingRetry && row.status !== 'awaitingCheckout') ||
    !row.quote ||
    Date.parse(row.quote.expiresAt) <= Date.now()
  )
    throw new RampError(409, 'Refresh and review this purchase before continuing.');
  return row;
}

function parseChallenge(value: unknown) {
  const parsed = providerChallenge.safeParse(value);
  if (!parsed.success) throw incomplete();
  if (Date.parse(parsed.data.expiresAt) <= Date.now()) throw expiredChallenge();
  return parsed.data;
}

function requireChallenge(value: { challenge: string; expiresAt: string } | undefined, expected: string) {
  if (!value || value.challenge !== expected || Date.parse(value.expiresAt) <= Date.now())
    throw expiredChallenge();
}

function handoffURL(result: unknown) {
  const parsed = z.object({ session: z.object({ onrampUrl: z.string() }) }).safeParse(result);
  if (!parsed.success || !URL.canParse(parsed.data.session.onrampUrl)) throw incomplete();
  const url = new URL(parsed.data.session.onrampUrl);
  if (
    url.protocol !== 'https:' ||
    !['coinbase.com', 'www.coinbase.com'].includes(url.hostname) ||
    !['/onramp', '/onramp/'].includes(url.pathname) ||
    url.username ||
    url.password ||
    url.port ||
    url.hash ||
    url.searchParams.getAll('sessionToken').length !== 1 ||
    !url.searchParams.get('sessionToken')
  )
    throw incomplete();
  return url.href;
}

export function app2appFlow(store: RampStore, provider: MobileProvider) {
  async function issue(r: Ramp, deviceKey?: string) {
    currentBuy(r, r.owner);
    const paymentMethod = r.paymentMethod && buyPaymentMethod(r.paymentMethod);
    if (!paymentMethod || !['CARD', 'ACH', 'APPLE_PAY', 'GOOGLE_PAY', 'FIAT_WALLET'].includes(paymentMethod))
      throw new RampError(422, 'This payment method is available in hosted checkout.');
    const value =
      deviceKey === undefined
        ? await provider('attestation/challenges')
        : await provider('sessions/challenges', {
            destinationAddress: r.walletAddress,
            destinationNetwork: 'base',
            purchaseCurrency: 'USDC',
            paymentCurrency: r.currency,
            ...(r.amountSide === 'fiat' ? { paymentAmount: r.amount } : { purchaseAmount: r.amount }),
            paymentMethod,
            country: r.country,
            ...(r.subdivision ? { subdivision: r.subdivision } : {}),
            partnerUserRef: r.id,
            redirectUrl: 'https://regents-mobile-server.fly.dev/onramp-return?rampId=' + r.id,
          });
    const issued = parseChallenge(value);
    await store.update(r.id, (prior) => {
      const current = currentBuy(prior, r.owner);
      const phase =
        deviceKey === undefined ? { registration: issued } : { purchase: { ...issued, keyId: deviceKey } };
      return { ...current, app2app: { ...current.app2app, ...phase } };
    });
    return issued;
  }

  async function register(r: Ramp, input: z.infer<typeof registrationInput>) {
    currentBuy(r, r.owner);
    requireChallenge(r.app2app?.registration, input.challenge);
    const value = await provider('attestation/registrations', {
      challenge: input.challenge,
      ios: { keyId: input.keyId, attestation: input.attestation, bundleId },
    });
    const check = z
      .object({ keyId: z.literal(input.keyId), platform: z.literal('ios'), appId: z.literal(appAttestId) })
      .safeParse(value);
    if (!check.success) throw incomplete();
    // Leave the short-lived challenge bound to this receipt so a lost HTTP response can be retried.
    return { keyId: input.keyId };
  }

  async function start(r: Ramp, input: z.infer<typeof sessionInput>) {
    const validate = (row: Ramp | undefined) => {
      const current = currentBuy(row, r.owner, true);
      const purchase = current.app2app?.purchase;
      if (!purchase || purchase.keyId !== input.keyId) throw expiredChallenge();
      requireChallenge(purchase, input.challenge);
      return { current, purchase };
    };
    validate(r);
    const value = await provider('sessions', {
      challenge: input.challenge,
      ios: { keyId: input.keyId, assertion: input.assertion },
    });
    const onrampUrl = handoffURL(value);
    await store.update(r.id, (prior) => {
      const { current, purchase } = validate(prior);
      return {
        ...current,
        status: 'pending',
        updatedAt: new Date().toISOString(),
        app2app: { purchase: { ...purchase, issued: true } },
      };
    });
    return { onrampUrl };
  }
  return { issue, register, start };
}
