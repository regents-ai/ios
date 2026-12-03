import { Router, type Request, type Response } from 'express';
import { z } from 'zod';
import {
  app2appFlow,
  coinbaseMobileRequest,
  registrationInput,
  purchaseInput,
  sessionInput,
  type MobileProvider,
} from '../app2app.js';
import { sendError } from '../httpResponses.js';
import { resolveClientIp } from '../ip.js';
import { readPhoneWallet, validateWalletAccessToken, type PhoneWalletRead } from '../phoneWallet.js';
import {
  applyTransaction,
  buyPaymentMethod,
  cdpRequest,
  fetchRampTransaction,
  prepareCheckout,
  rampOptions,
  type ProviderRequest,
} from '../rampProvider.js';
import { RampError, receipt, type Ramp, type RampStore } from '../rampStore.js';

const location = z.object({
  country: z.string().regex(/^[A-Z]{2}$/),
  subdivision: z
    .string()
    .regex(/^[A-Z0-9]{1,3}$/)
    .optional(),
});
const optionsInput = location.extend({ direction: z.enum(['buy', 'sell']) });
const id = z.uuid().transform((v) => v.toLowerCase());
const input = optionsInput
  .extend({
    id,
    method: z.enum(['coinbase', 'applePay']),
    amount: z
      .string()
      .regex(/^(0|[1-9]\d{0,12})(\.\d{1,6})?$/)
      .refine((v) => /[1-9]/.test(v)),
    amountSide: z.enum(['fiat', 'crypto']),
    currency: z.string().regex(/^[A-Z]{3}$/),
    paymentMethod: z
      .string()
      .regex(/^[A-Z0-9_]{1,50}$/)
      .optional(),
    walletAccessToken: z.string().min(1).max(8192),
  })
  .strict();
const sameDecimal = (a: string | undefined, b: string | undefined) =>
  a === b ||
  (a !== undefined &&
    b !== undefined &&
    a.replace(/(\.\d*?[1-9])0+$/, '$1').replace(/\.0+$/, '') ===
      b.replace(/(\.\d*?[1-9])0+$/, '$1').replace(/\.0+$/, ''));
const operationHash = z
  .string()
  .regex(/^0x[0-9a-f]{64}$/i)
  .transform((s) => s.toLowerCase());
const hashes = z
  .object({ userOperationHash: operationHash.optional(), transactionHash: operationHash.optional() })
  .strict()
  .refine((v) => v.userOperationHash || v.transactionHash);
const owned = (r: Ramp | undefined, user: string): Ramp => {
  if (!r || r.owner !== user) throw new RampError(404, 'This payment could not be found.');
  return r;
};
function handle(action: (req: Request, user: string) => Promise<unknown>) {
  return async (req: Request, res: Response) => {
    res.setHeader('Cache-Control', 'private, no-store');
    try {
      if (!req.userId) throw new RampError(401, 'Sign in to view payments.');
      return res.json(await action(req, req.userId));
    } catch (error) {
      if (error instanceof z.ZodError)
        return sendError(res, 400, 'BadRequest', 'Check the payment details and try again.');
      if (error instanceof RampError) return sendError(res, error.status, error.code, error.message);
      return sendError(res, 503, 'RampUnavailable', 'The payment service is unavailable. Try again.');
    }
  };
}

export function createRampRoutes(deps: {
  store: RampStore;
  provider?: ProviderRequest;
  app2app?: MobileProvider;
  wallet?: (user: string, token: string) => Promise<PhoneWalletRead>;
  ip?: (req: Request) => Promise<string>;
}) {
  const router = Router(),
    store = deps.store,
    provider = deps.provider ?? cdpRequest,
    resolveIp = deps.ip ?? resolveClientIp;
  const mobile = app2appFlow(store, deps.app2app ?? coinbaseMobileRequest);
  const wallet = deps.wallet ?? ((user, token) => readPhoneWallet(user, token, validateWalletAccessToken));
  const attempt = async (req: Request, user: string) =>
    owned(await store.read(id.parse(req.params.id)), user);
  router.get(
    '/mobile/ramps/options',
    handle(async (req) => {
      const request = optionsInput.parse(req.query);
      if (request.country === 'US' && !request.subdivision)
        throw new RampError(400, 'Choose your state to check availability.');
      return rampOptions(provider, request.direction, request.country, request.subdivision);
    }),
  );
  router.get(
    '/mobile/ramps',
    handle(async (_req, user) => ({ transactions: (await store.list(user)).map((r) => receipt(r)) })),
  );
  router.post(
    '/mobile/ramps',
    handle(async (req, user) => {
      const { walletAccessToken, ...fields } = input.parse(req.body);
      if (
        (fields.country === 'US' && !fields.subdivision) ||
        (fields.direction === 'sell' && (fields.amountSide !== 'crypto' || fields.method !== 'coinbase'))
      )
        throw new RampError(400, 'Choose your region and an amount in the correct currency.');
      const owner = await wallet(user, walletAccessToken);
      if (owner.kind !== 'wallet') {
        if (owner.kind === 'not_yours' || owner.kind === 'sign_in_ended')
          throw new RampError(403, 'Reopen your wallet to verify this payment.');
        throw new RampError(503, 'Your wallet could not be verified. Try again.');
      }
      const now = new Date().toISOString();
      const candidate: Ramp = {
        ...fields,
        owner: user,
        walletAddress: owner.walletAddress,
        status: 'awaitingCheckout',
        createdAt: now,
        updatedAt: now,
      };
      const reserve = (prior: Ramp | undefined) => {
        if (!prior) return candidate;
        owned(prior, user);
        for (const field of [
          'direction',
          'method',
          'amount',
          'amountSide',
          'currency',
          'country',
          'subdivision',
          'paymentMethod',
        ] as const)
          if (prior[field] !== candidate[field])
            throw new RampError(409, 'This payment reference already has different details.');
        if (prior.walletAddress.toLowerCase() !== candidate.walletAddress.toLowerCase())
          throw new RampError(409, 'This payment belongs to a different wallet.');
        return prior;
      };
      const existing = await store.read(fields.id);
      if (existing && reserve(existing).quote) return receipt(existing);
      const options = await rampOptions(provider, fields.direction, fields.country, fields.subdivision);
      const methods = options.paymentMethodsByCurrency[fields.currency] ?? [];
      const selected =
        fields.direction === 'buy' && fields.paymentMethod
          ? buyPaymentMethod(fields.paymentMethod)
          : fields.paymentMethod;
      if (
        fields.method === 'applePay'
          ? !options.guestApplePay || fields.currency !== 'USD'
          : !methods.length || (selected && !methods.includes(selected))
      )
        throw new RampError(422, 'This payment method is unavailable in your region.');
      const saved = await store.update(fields.id, reserve);
      if (saved.quote) return receipt(saved);
      const offer = await prepareCheckout(
        provider,
        { ...saved, paymentMethod: saved.paymentMethod ?? methods[0] },
        await resolveIp(req),
        true,
      );
      const quoted = await store.update(saved.id, (prior) => {
        const current = owned(prior, user);
        return current.quote ? current : { ...current, ...offer, updatedAt: new Date().toISOString() };
      });
      return receipt(quoted);
    }),
  );
  router.post(
    '/mobile/ramps/:id/checkout',
    handle(async (req, user) => {
      let r = await attempt(req, user);
      const available = (current: Ramp) => {
        if (
          !current.quote ||
          !['awaitingCheckout', 'pending'].includes(current.status) ||
          (current.providerId && current.method !== 'applePay')
        )
          throw new RampError(409, 'Refresh this payment to see its current status.');
        if (Date.parse(current.quote.expiresAt) <= Date.now())
          throw new RampError(409, 'This quote expired. Review a new quote.');
        return current;
      };
      available(r);
      if (r.method === 'applePay' && r.providerId) {
        // Payment may already be processing while the app still shows the previous state.
        const order = await fetchRampTransaction(provider, r);
        if (!order)
          throw new RampError(502, 'Coinbase could not verify this order. Refresh before continuing.');
        r = await store.update(r.id, (prior) => applyTransaction(owned(prior, user), order));
        available(r);
      }
      const offer =
        !r.link && r.method === 'applePay'
          ? await prepareCheckout(provider, r, await resolveIp(req), false)
          : {};
      const changed =
        offer.quote &&
        r.quote &&
        (['fiatAmount', 'cryptoAmount', 'fees'] as const).some(
          (field) => !sameDecimal(offer.quote![field], r.quote![field]),
        );
      const saved = await store.update(r.id, (prior) => {
        const current = available(owned(prior, user));
        if (current.link && current.status === 'pending' && !current.app2app) return current;
        const { app2app: _mobileSession, ...hosted } = current;
        return {
          ...hosted,
          ...(current.link ? {} : offer),
          status: changed ? 'awaitingCheckout' : 'pending',
          updatedAt: new Date().toISOString(),
        };
      });
      if (changed)
        throw new RampError(409, 'Coinbase updated this quote. Refresh and review the new amounts.');
      if (!saved.link) throw new RampError(502, 'Coinbase did not return a checkout link.');
      return receipt(saved, true);
    }),
  );
  router.get(
    '/mobile/ramps/:id',
    handle(async (req, user) => {
      const r = await attempt(req, user);
      if (r.status === 'failed' || r.status === 'complete') return receipt(r);
      const tx = await fetchRampTransaction(provider, r);
      const refreshed = await store.update(r.id, (prior) => {
        const current = owned(prior, user);
        if (tx) return applyTransaction(current, tx);
        if (
          current.status === 'transferRequired' &&
          current.transfer &&
          Date.parse(current.transfer.expiresAt) > Date.now()
        ) {
          throw new RampError(502, 'Coinbase could not verify the transfer details. Refresh before sending.');
        }
        if (
          (current.status === 'transferRequired' &&
            current.transfer &&
            Date.parse(current.transfer.expiresAt) <= Date.now()) ||
          (['awaitingCheckout', 'pending'].includes(current.status) &&
            !current.providerId &&
            current.quote &&
            Date.parse(current.quote.expiresAt) <= Date.now())
        )
          return { ...current, status: 'expired', updatedAt: new Date().toISOString() };
        return current;
      });
      return receipt(refreshed);
    }),
  );
  router.post(
    '/mobile/ramps/:id/app2app/attestation-challenge',
    handle(async (req, user) => {
      const r = await attempt(req, user);
      z.object({})
        .strict()
        .parse(req.body ?? {});
      return mobile.issue(r);
    }),
  );
  router.post(
    '/mobile/ramps/:id/app2app/registration',
    handle(async (req, user) => mobile.register(await attempt(req, user), registrationInput.parse(req.body))),
  );
  router.post(
    '/mobile/ramps/:id/app2app/purchase-challenge',
    handle(async (req, user) => mobile.issue(await attempt(req, user), purchaseInput.parse(req.body).keyId)),
  );
  router.post(
    '/mobile/ramps/:id/app2app/session',
    handle(async (req, user) => mobile.start(await attempt(req, user), sessionInput.parse(req.body))),
  );
  router.post(
    '/mobile/ramps/:id/submission',
    handle(async (req, user) => {
      const r = await attempt(req, user),
        submitted = hashes.parse(req.body);
      const saved = await store.update(r.id, (prior) => {
        const current = owned(prior, user);
        if (current.direction !== 'sell' || !current.transfer)
          throw new RampError(409, 'Refresh this sale before recording a transfer.');
        for (const field of ['userOperationHash', 'transactionHash'] as const) {
          if (submitted[field] && current[field] && submitted[field] !== current[field]?.toLowerCase())
            throw new RampError(409, 'A different transfer has already been recorded.');
        }
        // A signed operation may arrive after its deadline or after Coinbase's notification.
        return {
          ...current,
          ...(submitted.userOperationHash ? { userOperationHash: submitted.userOperationHash } : {}),
          ...(submitted.transactionHash ? { transactionHash: submitted.transactionHash } : {}),
          status: ['complete', 'failed'].includes(current.status) ? current.status : 'submitted',
          updatedAt: new Date().toISOString(),
        };
      });
      return receipt(saved);
    }),
  );
  return router;
}
