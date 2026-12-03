import { createHash } from 'node:crypto';
import { generateJwt } from '@coinbase/cdp-sdk/auth';
import { buildGuestApplePayOrder } from './guestApplePay.js';
import { BASE_USDC_ADDRESS } from './baseConstants.js';
import { requireCoinbaseApiCredentials } from './security.js';
import { RampError, type Ramp } from './rampStore.js';

type JsonObject = Record<string, unknown>;
const object = (v: unknown): JsonObject =>
  v && typeof v === 'object' && !Array.isArray(v) ? (v as JsonObject) : {};
const objects = (v: unknown) => (Array.isArray(v) ? v.map(object) : []);
const decimal = (v: unknown): v is string => typeof v === 'string' && /^\d{1,24}(?:\.\d{1,18})?$/.test(v);
const canonical = (value: string) =>
  value
    .replace(/^0+(?=\d)/, '')
    .replace(/(\.\d*?[1-9])0+$/, '$1')
    .replace(/\.0+$/, '');
export const guestPartnerRef = (owner: string) =>
  'rg-' + createHash('sha256').update(owner).digest('hex').slice(0, 32);
const hash = (v: unknown): v is string => typeof v === 'string' && /^0x[0-9a-f]{64}$/i.test(v);
const address = (v: unknown): v is string =>
  typeof v === 'string' && /^0x[0-9a-f]{40}$/i.test(v) && !/^0x0+$/i.test(v);
const v1 = 'https://api.developer.coinbase.com/onramp/v1/';
const v2 = 'https://api.cdp.coinbase.com/platform/v2/onramp/';
export type ProviderRequest = (url: URL, body?: JsonObject, key?: string) => Promise<JsonObject>;
export const cdpRequest: ProviderRequest = async (url, body, key) => {
  const method = body ? 'POST' : 'GET';
  const token = await generateJwt({
    ...requireCoinbaseApiCredentials(process.env),
    requestMethod: method,
    requestHost: url.host,
    requestPath: url.pathname,
    expiresIn: 120,
  });
  const response = await fetch(url, {
    method,
    redirect: 'error',
    signal: AbortSignal.timeout(12000),
    headers: {
      Authorization: 'Bearer ' + token,
      'Content-Type': 'application/json',
      ...(key ? { 'Idempotency-Key': key } : {}),
    },
    ...(body ? { body: JSON.stringify(body) } : {}),
  });
  if (!response.ok) {
    if (response.status === 429) throw new RampError(429, 'Coinbase is busy. Try again shortly.');
    if (response.status === 400 || response.status === 422)
      throw new RampError(
        422,
        'Coinbase could not offer this payment. Check the amount, region and payment method.',
      );
    throw new RampError(502, 'Coinbase could not load this payment. Try again.');
  }
  return object(await response.json());
};

// Coinbase's V1 options and older receipts use different names for two V2 buy instruments.
export function buyPaymentMethod(value: string): string {
  if (value === 'ACH_BANK_ACCOUNT') return 'ACH';
  if (value === 'DEBIT_CARD') return 'CARD';
  return value;
}

export async function rampOptions(
  provider: ProviderRequest,
  direction: Ramp['direction'],
  country: string,
  subdivision?: string,
) {
  const url = new URL(direction + '/options', v1);
  url.searchParams.set('country', country);
  if (subdivision) url.searchParams.set('subdivision', subdivision);
  const response = await provider(url);
  const data = object(response.data ?? response);
  const assets = objects(direction === 'sell' ? data.sell_currencies : data.purchase_currencies);
  const hasUsdc = assets.some(
    (asset) =>
      asset.symbol === 'USDC' &&
      objects(asset.networks).some(
        (network) =>
          (String(network.chain_id) === '8453' || network.name === 'base') &&
          (!network.contract_address ||
            String(network.contract_address).toLowerCase() === BASE_USDC_ADDRESS.toLowerCase()),
      ),
  );
  const fiat = objects(direction === 'sell' ? data.cashout_currencies : data.payment_currencies);
  const paymentMethodsByCurrency: Record<string, string[]> = {};
  const limitsByCurrency: Record<string, Record<string, { min?: string; max?: string }>> = {};
  for (const item of fiat) {
    if (!hasUsdc || typeof item.id !== 'string') continue;
    const currency = item.id.toUpperCase();
    const limits: Record<string, { min?: string; max?: string }> = {};
    for (const method of objects(item.limits ?? item.payment_method_limits)) {
      if (typeof method.id !== 'string') continue;
      const code = method.id.toUpperCase();
      const name = direction === 'buy' ? buyPaymentMethod(code) : code;
      if (['UNSPECIFIED', 'CRYPTO_ACCOUNT', 'CRYPTO_WALLET'].includes(name) || name.startsWith('GUEST_'))
        continue;
      if (
        direction === 'buy' &&
        !['CARD', 'ACH', 'APPLE_PAY', 'GOOGLE_PAY', 'PAYPAL', 'FIAT_WALLET'].includes(name)
      )
        continue;
      limits[name] = {
        ...(decimal(method.min) ? { min: method.min } : {}),
        ...(decimal(method.max) ? { max: method.max } : {}),
      };
    }
    if (Object.keys(limits).length) {
      limitsByCurrency[currency] = limits;
      paymentMethodsByCurrency[currency] = Object.keys(limits);
    }
  }
  // Embedded Orders is a separate product. Its quote confirms the individual's eligibility.
  const guestApplePay =
    direction === 'buy' &&
    country === 'US' &&
    hasUsdc &&
    fiat.some((item) => item.id === 'USD') &&
    process.env.COINBASE_GUEST_APPLE_PAY_ENABLED === 'true';
  const currencies = [
    ...new Set([...Object.keys(paymentMethodsByCurrency), ...(guestApplePay ? ['USD'] : [])]),
  ];
  return {
    currencies,
    paymentMethods: [...new Set(Object.values(paymentMethodsByCurrency).flat())],
    paymentMethodsByCurrency,
    limitsByCurrency,
    guestApplePay,
  };
}
const incomplete = () => new RampError(502, 'Coinbase returned incomplete payment details. Try again.');
export function checkoutLink(value: unknown) {
  if (typeof value !== 'string') throw incomplete();
  let url: URL;
  try {
    url = new URL(value);
  } catch {
    throw incomplete();
  }
  if (
    url.protocol !== 'https:' ||
    url.hostname !== 'pay.coinbase.com' ||
    url.port ||
    url.username ||
    url.password
  )
    throw incomplete();
  return url.href;
}
function reviewBy(source: unknown): string {
  const supplied = typeof source === 'string' ? Date.parse(source) : NaN;
  const localReviewDeadline = Date.now() + 5 * 60_000;
  return new Date(
    Number.isFinite(supplied) ? Math.min(supplied, localReviewDeadline) : localReviewDeadline,
  ).toISOString();
}
function buyQuote(value: JsonObject, r: Ramp): NonNullable<Ramp['quote']> {
  if (
    !decimal(value.paymentTotal) ||
    !decimal(value.purchaseAmount) ||
    value.paymentCurrency !== r.currency ||
    value.purchaseCurrency !== 'USDC' ||
    value.destinationNetwork !== 'base' ||
    canonical(r.amountSide === 'fiat' ? value.paymentTotal : value.purchaseAmount) !== canonical(r.amount)
  )
    throw incomplete();
  let fee: string | undefined;
  if (decimal(value.paymentSubtotal)) {
    const units = (s: string) => BigInt(s.split('.')[0]! + (s.split('.')[1] ?? '').padEnd(18, '0'));
    const diff = units(value.paymentTotal) - units(value.paymentSubtotal);
    if (diff >= 0n)
      fee = canonical(String(diff / 10n ** 18n) + '.' + String(diff % 10n ** 18n).padStart(18, '0'));
  }
  return {
    fiatAmount: value.paymentTotal,
    cryptoAmount: value.purchaseAmount,
    fiatCurrency: r.currency,
    ...(fee ? { fees: fee } : {}),
    expiresAt: reviewBy(value.expiresAt),
  };
}
// Distinct, stable idempotency keys for a guest preview and its committed order.
function previewKey(id: string) {
  const bytes = createHash('sha256')
    .update('quote:' + id)
    .digest();
  bytes[6] = (bytes[6]! & 15) | 64;
  bytes[8] = (bytes[8]! & 63) | 128;
  const h = bytes.toString('hex').slice(0, 32);
  return [h.slice(0, 8), h.slice(8, 12), h.slice(12, 16), h.slice(16, 20), h.slice(20)].join('-');
}
export async function prepareCheckout(
  provider: ProviderRequest,
  r: Ramp,
  ip: string,
  preview: boolean,
): Promise<Partial<Ramp>> {
  const redirect = new URL('regentsmobile://' + (r.direction === 'buy' ? 'onramp-return' : 'offramp-return'));
  redirect.searchParams.set('rampId', r.id);
  if (r.method === 'applePay') {
    const result = await provider(
      new URL('orders', v2),
      buildGuestApplePayOrder({
        amount: r.amount,
        amountKind: r.amountSide,
        address: r.walletAddress,
        partnerUserRef: guestPartnerRef(r.owner),
        attemptID: r.id,
        clientIp: ip,
        quote: preview,
      }),
      preview ? previewKey(r.id) : r.id,
    );
    const order = object(result.order);
    const quote = buyQuote(order, r);
    if (preview) return { quote };
    if (
      typeof order.orderId !== 'string' ||
      !order.orderId ||
      (order.partnerUserRef && order.partnerUserRef !== guestPartnerRef(r.owner)) ||
      (order.partnerOrderRef && order.partnerOrderRef !== r.id) ||
      !address(order.destinationAddress) ||
      order.destinationAddress.toLowerCase() !== r.walletAddress.toLowerCase()
    )
      throw incomplete();
    return { quote, link: checkoutLink(object(result.paymentLink).url), providerId: order.orderId };
  }
  if (r.direction === 'buy') {
    const body = {
      purchaseCurrency: 'USDC',
      destinationNetwork: 'base',
      destinationAddress: r.walletAddress,
      ...(r.amountSide === 'fiat' ? { paymentAmount: r.amount } : { purchaseAmount: r.amount }),
      paymentCurrency: r.currency,
      paymentMethod: r.paymentMethod && buyPaymentMethod(r.paymentMethod),
      country: r.country,
      subdivision: r.subdivision,
      clientIp: ip,
      partnerUserRef: r.id,
      redirectUrl: redirect.href,
    };
    const result = await provider(new URL('sessions', v2), body, r.id);
    return { quote: buyQuote(object(result.quote), r), link: checkoutLink(object(result.session).onrampUrl) };
  }
  const response = await provider(
    new URL('sell/quote', v1),
    {
      sellCurrency: 'USDC',
      sellNetwork: 'base',
      sellAmount: r.amount,
      cashoutCurrency: r.currency,
      paymentMethod: r.paymentMethod,
      country: r.country,
      subdivision: r.subdivision,
      sourceAddress: r.walletAddress,
      redirectUrl: redirect.href,
      partnerUserId: r.id,
      clientIp: ip,
    },
    r.id,
  );
  const data = object(response.data ?? response);
  const fiat = object(data.cashout_total),
    crypto = object(data.sell_amount),
    fee = object(data.coinbase_fee);
  const fiatValue = fiat.value ?? fiat.amount,
    cryptoValue = crypto.value ?? crypto.amount,
    feeValue = fee.value ?? fee.amount;
  if (
    !decimal(fiatValue) ||
    fiat.currency !== r.currency ||
    !decimal(cryptoValue) ||
    crypto.currency !== 'USDC' ||
    canonical(cryptoValue) !== canonical(r.amount)
  )
    throw incomplete();
  const link = new URL(checkoutLink(data.offramp_url));
  link.searchParams.set('disableEdit', 'true');
  return {
    link: link.href,
    quote: {
      fiatAmount: fiatValue,
      cryptoAmount: cryptoValue,
      fiatCurrency: r.currency,
      ...(fee.currency === r.currency && decimal(feeValue) ? { fees: feeValue } : {}),
      expiresAt: reviewBy(data.expires_at),
    },
  };
}

export async function fetchRampTransaction(
  provider: ProviderRequest,
  r: Ramp,
): Promise<JsonObject | undefined> {
  if (r.method === 'applePay') {
    if (!r.providerId) return undefined;
    const result = await provider(new URL('orders/' + encodeURIComponent(r.providerId), v2));
    const order = object(result.order);
    if (
      order.orderId !== r.providerId ||
      order.partnerUserRef !== guestPartnerRef(r.owner) ||
      (order.partnerOrderRef && order.partnerOrderRef !== r.id)
    )
      throw incomplete();
    return order;
  }
  const url = new URL(r.direction + '/user/' + encodeURIComponent(r.id) + '/transactions', v1);
  url.searchParams.set('pageSize', '2');
  const result = await provider(url);
  const data = object(result.data ?? result);
  if (!Array.isArray(data.transactions)) throw incomplete();
  const rows = objects(data.transactions);
  // This reference was allocated to exactly one attempt. Never infer which sale to send among multiple.
  if (rows.length > 1 || data.next_page_key || Number(data.total_count) > 1)
    throw new RampError(409, 'Coinbase returned more than one transaction for this payment.');
  return rows[0];
}
export function applyTransaction(r: Ramp, tx: JsonObject): Ramp {
  if (r.status === 'complete' || r.status === 'failed') return r;
  const id = tx.transaction_id ?? tx.id ?? tx.orderId ?? tx.transactionId;
  const ref = tx.partner_user_ref ?? tx.partnerUserRef;
  if (
    typeof id !== 'string' ||
    !id ||
    (ref && (r.method === 'applePay' ? guestPartnerRef(r.owner) : r.id) !== ref) ||
    (r.providerId && r.providerId !== id)
  )
    throw incomplete();
  const status = String(tx.status);
  const success = [
    'TRANSACTION_STATUS_SUCCESS',
    'ONRAMP_TRANSACTION_STATUS_SUCCESS',
    'ONRAMP_ORDER_STATUS_COMPLETED',
  ].includes(status);
  const failed = [
    'TRANSACTION_STATUS_FAILED',
    'ONRAMP_TRANSACTION_STATUS_FAILED',
    'ONRAMP_ORDER_STATUS_FAILED',
  ].includes(status);
  const next: Ramp = { ...r, providerId: id, updatedAt: new Date().toISOString() };
  if (r.direction === 'sell') {
    const sold = object(tx.sell_amount ?? tx.sellAmount);
    const source = tx.from_address ?? tx.fromAddress,
      destination = tx.to_address ?? tx.toAddress;
    // A sale may expire or fail before Coinbase assigns a deposit address.
    // Those states can remove an approval prompt, but can never create one.
    if (
      (!source || !destination) &&
      (status === 'TRANSACTION_STATUS_CREATED' || status === 'TRANSACTION_STATUS_EXPIRED' || failed)
    ) {
      if (source && (!address(source) || source.toLowerCase() !== r.walletAddress.toLowerCase()))
        throw incomplete();
      if ((tx.network && tx.network !== 'base') || (tx.asset && tx.asset !== 'USDC')) throw incomplete();
      if (failed) {
        next.status = 'failed';
        const reason = tx.failure_reason ?? tx.failureReason;
        if (typeof reason === 'string') next.failureReason = reason.slice(0, 200);
      } else {
        next.status =
          status === 'TRANSACTION_STATUS_EXPIRED'
            ? 'expired'
            : r.userOperationHash || r.transactionHash
              ? 'submitted'
              : 'pending';
      }
      return next;
    }
    if (
      tx.asset !== 'USDC' ||
      tx.network !== 'base' ||
      sold.currency !== 'USDC' ||
      !decimal(sold.value) ||
      canonical(sold.value) !== canonical(r.amount) ||
      !address(source) ||
      source.toLowerCase() !== r.walletAddress.toLowerCase() ||
      !address(destination) ||
      source.toLowerCase() === destination.toLowerCase() ||
      destination.toLowerCase() === BASE_USDC_ADDRESS.toLowerCase()
    )
      throw incomplete();
    const created = Date.parse(String(tx.created_at ?? tx.createdAt));
    if (!Number.isFinite(created) || created > Date.now() + 60_000) throw incomplete();
    const expiry = new Date(created + 30 * 60_000).toISOString();
    if (
      r.transfer &&
      (r.transfer.address.toLowerCase() !== destination.toLowerCase() || r.transfer.expiresAt !== expiry)
    )
      throw incomplete();
    next.transfer = {
      address: destination,
      amount: r.amount,
      currency: 'USDC',
      network: 'base',
      expiresAt: expiry,
    };
    if (
      status === 'TRANSACTION_STATUS_STARTED' &&
      !r.userOperationHash &&
      !r.transactionHash &&
      !hash(tx.tx_hash)
    ) {
      next.status = Date.parse(expiry) > Date.now() ? 'transferRequired' : 'expired';
    } else if (!success && !failed)
      next.status = r.userOperationHash || r.transactionHash || hash(tx.tx_hash) ? 'submitted' : 'pending';
  } else {
    const currency = tx.purchase_currency ?? tx.purchaseCurrency;
    const network = tx.purchase_network ?? tx.purchaseNetwork ?? tx.destinationNetwork;
    const account = tx.wallet_address ?? tx.walletAddress ?? tx.destinationAddress;
    if (
      currency !== 'USDC' ||
      network !== 'base' ||
      (account && String(account).toLowerCase() !== r.walletAddress.toLowerCase())
    )
      throw incomplete();
    if (r.method !== 'applePay') {
      next.status = 'pending';
    } else if (status === 'ONRAMP_ORDER_STATUS_PROCESSING' || r.status === 'submitted') {
      next.status = 'submitted';
    } else if (!success && !failed) {
      const awaitingPayment = [
        'ONRAMP_ORDER_STATUS_PENDING_AUTH',
        'ONRAMP_ORDER_STATUS_PENDING_VERIFICATION',
        'ONRAMP_ORDER_STATUS_PENDING_PAYMENT',
      ].includes(status);
      if (!awaitingPayment || !r.quote) throw incomplete();
      if (r.status === 'expired' || Date.parse(r.quote.expiresAt) <= Date.now()) next.status = 'expired';
      else next.status = r.status === 'awaitingCheckout' ? 'awaitingCheckout' : 'pending';
    }
  }
  const chainHash = tx.tx_hash ?? tx.txHash;
  if (hash(chainHash)) next.transactionHash = chainHash;
  if (status === 'TRANSACTION_STATUS_EXPIRED') next.status = 'expired';
  if (success) {
    next.status = 'complete';
    const fiat = object(r.direction === 'sell' ? tx.total : tx.payment_total);
    const crypto = object(r.direction === 'sell' ? tx.sell_amount : tx.purchase_amount);
    const fiatAmount = fiat.value ?? tx.paymentTotal;
    const cryptoAmount = crypto.value ?? tx.purchaseAmount;
    const fiatCurrency = fiat.currency ?? tx.paymentCurrency;
    if (typeof fiatCurrency === 'string' && /^[A-Z]{3}$/.test(fiatCurrency)) {
      const fee = object(tx.coinbase_fee);
      const networkFee = object(tx.network_fee);
      const suppliedFees = Array.isArray(tx.fees)
        ? objects(tx.fees).map((f) => ({
            value: f.amount ?? f.feeAmount,
            currency: f.currency ?? f.feeCurrency,
          }))
        : [fee, networkFee].filter((f) => f.value !== undefined);
      const amounts = suppliedFees.map((f) =>
        f.currency === fiatCurrency && decimal(f.value) ? f.value : undefined,
      );
      let fees: string | undefined;
      if (amounts.length && amounts.every((n): n is string => !!n)) {
        const total = amounts.reduce(
          (sum, v) => sum + BigInt(v.split('.')[0]! + (v.split('.')[1] ?? '').padEnd(18, '0')),
          0n,
        );
        fees = canonical(String(total / 10n ** 18n) + '.' + String(total % 10n ** 18n).padStart(18, '0'));
      }
      next.settlement = {
        fiatCurrency,
        ...(decimal(fiatAmount) ? { fiatAmount } : {}),
        ...(decimal(cryptoAmount) ? { cryptoAmount } : {}),
        ...(fees ? { fees } : {}),
      };
    }
  }
  if (failed) {
    next.status = 'failed';
    const reason = tx.failure_reason ?? tx.failureReason;
    if (typeof reason === 'string' && reason.length) next.failureReason = reason.slice(0, 200);
    const returned = tx.refund_address ?? tx.refundAddress;
    if (address(returned)) next.refundAddress = returned;
  }
  return next;
}
