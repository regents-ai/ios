import cors from 'cors';
import express from 'express';
import { z } from 'zod';

import { generateJwt } from '@coinbase/cdp-sdk/auth';
import { CorsOriginError, createErrorHandler } from './errorHandling.js';
import { checkReadiness } from './health.js';
import { sendError } from './httpResponses.js';
import { createCdpCustomAuthToken, getCdpJwks } from './identity.js';
import { appAttestId } from './app2app.js';
import { createRampStore, RampError } from './rampStore.js';
import { createRampRoutes } from './routes/ramps.js';
import { checkoutLink, cdpRequest, fetchRampTransaction, applyTransaction, guestPartnerRef } from './rampProvider.js';
import { legacyPhoneWallet, listUserPhoneWallets } from './phoneWallet.js';
import { resolveClientIp } from './ip.js';
import {
  createHttpMetricsMiddleware,
  mobilePushRegistrationsTotal,
  mobileWalletOpenedTotal,
  recordTransactionWebhookOutcome,
} from './metrics.js';
import { isReleaseRuntime } from './runtime.js';
import { createMobileRoutes } from './mobileRoutes.js';
import { fileMobileAgentsKv, listAgentsForUser, redisMobileAgentsKv } from './mobileAgents.js';
import { createMobileAgentRoutes } from './routes/mobileAgents.js';
import { createMobileAccountRoutes } from './routes/mobileAccount.js';
import { createMobileActivityRoutes } from './routes/mobileActivity.js';
import { createMobileDirectoryRoutes } from './routes/mobileDirectory.js';
import { createMobileInboxRoutes } from './routes/mobileInbox.js';
import { createPaymentRequestRoutes } from './routes/paymentRequests.js';
import { createQrAuthRoutes } from './routes/qrAuth.js';
import { createSpendPolicyRoutes } from './routes/spendPolicies.js';
import { listRegisteredWalletsForUser } from './mobileAccount.js';
import { createRefillStore } from './mobileActivity.js';
import { createQrAuthStore } from './qrAuth.js';
import { createKeyboardPresenceCache, createSpriteStatusCache, resolveBridgeBaseUrl } from './regentsBridge.js';
import { createSpendPolicyStore } from './spendPolicies.js';
import {
  createApnsProviderFromEnv,
  createFcmProviderFromEnv,
  isValidNativePushToken,
  parseStoredPushTokens,
  sendPushToUserDevices,
  upsertPushTokenRecord,
  type PushTokenRecord,
} from './pushDelivery.js';
import {
  claimTransactionWebhookEvent,
  markTransactionWebhookEventProcessed,
  parseCanonicalTransactionWebhook,
  releaseTransactionWebhookEventClaim,
  TRANSACTION_WEBHOOK_PROCESSING_LEASE_SECONDS,
} from './onrampWebhook.js';
import {
  buildCoinbaseProxyRequest,
  COINBASE_PROXY_OPERATIONS,
  CoinbaseConfigurationError,
  requireCoinbaseApiCredentials,
  requireWebhookSecret,
  sanitizeSpotPriceSymbol,
  summarizeCoinbaseErrorResponse,
  summarizeErrorLog,
  summarizeProxyRequestLog,
  summarizePushTokenRegistrationLog,
  summarizePushTokenUserLog,
  summarizeWebhookLog,
  validateBuiltProxyTarget,
  type BuiltCoinbaseProxyRequest,
} from './security.js';
import { validateAccessToken } from './validateToken.js';
import { verifyWebhookSignature } from './verifyWebhookSignature.js';
import {
  createAuthenticatedApiRateLimiter,
  createPublicReadRateLimiter,
  createPublicWriteRateLimiter,
  createWebhookRateLimiter,
} from './rateLimits.js';

let database: any = null;
const databaseUrl = process.env.REDIS_URL;
const useDatabase = !!databaseUrl;

const REDIS_CONNECT_ATTEMPTS = 5;
const REDIS_CONNECT_BASE_DELAY_MS = 500;
const MAX_SPOT_PRICE_LOOKUPS = 12;

async function connectRedisWithRetry(client: { connect(): Promise<unknown> }) {
  for (let attempt = 1; attempt <= REDIS_CONNECT_ATTEMPTS; attempt += 1) {
    try {
      await client.connect();
      return;
    } catch (error) {
      console.error(`❌ [REDIS] Connect attempt ${attempt}/${REDIS_CONNECT_ATTEMPTS} failed:`, summarizeErrorLog(error));
      if (attempt === REDIS_CONNECT_ATTEMPTS) {
        throw error;
      }
      const delayMs = REDIS_CONNECT_BASE_DELAY_MS * 2 ** (attempt - 1);
      await new Promise((resolveDelay) => setTimeout(resolveDelay, delayMs));
    }
  }
}

if (useDatabase) {
  const { createClient } = await import('redis');
  const redisClient = createClient({
    url: databaseUrl!,
    socket: {
      reconnectStrategy: (retries: number) => Math.min(retries * 250, 5000),
    },
  });
  redisClient.on('error', (error: unknown) => {
    console.error('❌ [REDIS] Client error:', summarizeErrorLog(error));
  });
  await connectRedisWithRetry(redisClient);
  database = redisClient;
  console.log('✅ Using Redis for server state storage (production)');
} else if (isReleaseRuntime()) {
  throw new Error('REDIS_URL is required for release server state storage.');
} else {
  console.log('ℹ️ Using in-memory server state storage (local dev)');
}

const apnProvider = await createApnsProviderFromEnv(process.env, isReleaseRuntime());
const fcmProvider = await createFcmProviderFromEnv(process.env);

export async function closeAppResources() {
  if (apnProvider?.shutdown) {
    try {
      apnProvider.shutdown();
    } catch (error) {
      console.error('❌ [APNS] Error shutting down provider:', summarizeErrorLog(error));
    }
  }
  if (database) {
    try {
      await database.close();
    } catch (error) {
      console.error('❌ [REDIS] Error closing client during shutdown:', summarizeErrorLog(error));
    }
  }
}

const app = express();
app.disable('x-powered-by');

// On Fly.io there is exactly one trusted proxy hop (fly-proxy) in front of the
// app, so trust exactly 1 hop. The authoritative client IP on Fly is Fly-Client-IP.
app.set('trust proxy', 1);

// Baseline HTTP hardening headers on every public response.
app.use((req, res, next) => {
  res.setHeader('Content-Security-Policy', "default-src 'none'; frame-ancestors 'none'");
  res.setHeader('X-Content-Type-Options', 'nosniff');
  res.setHeader('X-Frame-Options', 'DENY');
  res.setHeader('Referrer-Policy', 'no-referrer');
  if (req.secure || req.get('x-forwarded-proto') === 'https') {
    res.setHeader('Strict-Transport-Security', 'max-age=31536000');
  }
  next();
});

// Request timing for every response, served on the private metrics port (`metricsApp`).
app.use(createHttpMetricsMiddleware());

const webhookRateLimiter = createWebhookRateLimiter();
const publicReadRateLimiter = createPublicReadRateLimiter();
const publicWriteRateLimiter = createPublicWriteRateLimiter();
const authenticatedApiRateLimiter = createAuthenticatedApiRateLimiter();

const allowedOrigins = process.env.ALLOWED_ORIGINS ? process.env.ALLOWED_ORIGINS.split(',').filter(Boolean) : [];

app.use(cors({
  origin: (origin, callback) => {
    if (!origin || allowedOrigins.includes(origin)) {
      return callback(null, true);
    }
    console.warn('⚠️ [CORS] Blocked request from unauthorized origin:', origin);
    callback(new CorsOriginError());
  },
  credentials: true,
  methods: ['GET', 'POST', 'PUT', 'PATCH', 'DELETE', 'OPTIONS'],
  allowedHeaders: ['Content-Type', 'Authorization', 'Idempotency-Key', 'Privy-Id-Token', 'X-Smart-Account-Address'],
}));

app.use('/webhooks/onramp', express.raw({ type: 'application/json' }));
app.use('/agent', express.raw({ type: () => true, limit: 4096 }));
app.use(express.json());
app.use(express.urlencoded({ extended: true }));

app.get('/.well-known/apple-app-site-association', (_req, res) => {
  res.json({ applinks: { details: [{ appIDs: [appAttestId], components: [{ '/': '/onramp-return' }] }] } });
});

app.get('/onramp-return', (req, res) => {
  const ref = z.uuid().safeParse(req.query.rampId ?? req.query.partnerUserRef);
  const path = ref.success ? '?rampId=' + ref.data.toLowerCase() : '';
  res.setHeader('Cache-Control', 'no-store');
  res.type('html').send('<!doctype html><html lang="en"><meta name="viewport" content="width=device-width,initial-scale=1"><title>Return to Regents</title><main><h1>Return to Regents</h1><p>Open Wallet to check your purchase.</p><a href="regentsmobile://onramp-return' + path + '">Open Regents</a></main></html>');
});

app.get('/healthz', (_req, res) => {
  res.json({ ok: true, message: 'Server is running' });
});

app.get('/readyz', async (_req, res) => {
  const readiness = await checkReadiness({
    redisPing: database ? () => database.ping() : null,
  });

  res.status(readiness.ok ? 200 : 503).json(readiness);
});

app.get('/.well-known/jwks.json', publicReadRateLimiter, (_req, res) => {
  try {
    res.json(getCdpJwks());
  } catch (error) {
    console.error('❌ [AUTH] JWKS is not configured:', summarizeErrorLog(error));
    return sendError(res, 500, 'ConfigurationError', 'Sign-in keys are not configured for this build.');
  }
});

app.use((req, res, next) => {
  if (
    req.path === '/healthz' ||
    req.path === '/readyz' ||
    req.path === '/.well-known/jwks.json' ||
    req.path.startsWith('/webhooks') ||
    req.path.startsWith('/agent/')
  ) {
    return next();
  }

  return validateAccessToken(req, res, next);
});

app.use(authenticatedApiRateLimiter);

app.post('/auth/cdp-token', async (req, res) => {
  try {
    if (!req.userId) {
      return sendError(res, 401, 'Unauthorized', 'Sign in before opening your wallet.');
    }

    const token = await createCdpCustomAuthToken(req.userId);
    mobileWalletOpenedTotal.inc();
    return res.json({ token });
  } catch (error) {
    console.error('❌ [AUTH] Unable to create Coinbase custom sign-in token:', summarizeErrorLog(error));
    return sendError(res, 500, 'ConfigurationError', 'Unable to open the wallet right now.');
  }
});

const rampStore = createRampStore(database);
app.use(createRampRoutes({store:rampStore}));
app.use(createMobileRoutes());
app.use('/agent', (req, res, next) =>
  (req.method === 'GET' ? publicReadRateLimiter : publicWriteRateLimiter)(req, res, next),
);

const mobileAgentsKv = useDatabase ? redisMobileAgentsKv(database) : fileMobileAgentsKv();
const spendPolicyStore = createSpendPolicyStore({ redis: useDatabase ? database : null });
const qrAuthStore = createQrAuthStore({ redis: useDatabase ? database : null });
const refillStore = createRefillStore({ redis: useDatabase ? database : null });
const keyboardPresenceCache = createKeyboardPresenceCache();
const spriteStatusCache = createSpriteStatusCache();
const regentsBridgeUrl = resolveBridgeBaseUrl();

async function notifyUserDevices(
  userId: string,
  notification: Parameters<typeof sendPushToUserDevices>[1],
  contextLabel: string,
) {
  const tokens = await readPushTokensForUser(userId);
  if (tokens.length === 0) {
    console.log(`⚠️ [${contextLabel}] No push token registered for this user.`);
    return;
  }
  const { delivered, failed } = await sendPushToUserDevices(tokens, notification, { apnProvider, fcmProvider });
  if (delivered === 0 && failed > 0) {
    throw new Error('Failed to deliver push notification to any registered device.');
  }
}

app.use(createMobileAgentRoutes({ kv: mobileAgentsKv }));
app.use(createSpendPolicyRoutes({ store: spendPolicyStore }));
app.use(createQrAuthRoutes({ store: qrAuthStore, bridgeBaseUrl: regentsBridgeUrl }));
app.use(createMobileAccountRoutes({ kv: mobileAgentsKv, qrAuthStore, bridgeBaseUrl: regentsBridgeUrl }));
app.use(createMobileActivityRoutes({ rampStore, kv: mobileAgentsKv, refillStore }));
app.use(createMobileDirectoryRoutes({
  kv: mobileAgentsKv,
  qrAuthStore,
  bridgeBaseUrl: regentsBridgeUrl,
  presenceCache: keyboardPresenceCache,
  spriteStatusCache,
}));
app.use(createMobileInboxRoutes({
  kv: mobileAgentsKv,
  bridgeBaseUrl: regentsBridgeUrl,
  presenceCache: keyboardPresenceCache,
  notifyUser: (userId, notification) => notifyUserDevices(userId, notification, 'INBOX'),
}));
app.use(createPaymentRequestRoutes({
  kv: mobileAgentsKv,
  spendPolicies: spendPolicyStore,
  isDesktopActiveAtKeyboard: (userId) => keyboardPresenceCache.isActive(userId) === true,
  notifyUser: (userId, notification) => notifyUserDevices(userId, notification, 'PAYMENT REQUESTS'),
}));

/**
 * Coinbase proxy for hosted Coinbase Onramp session creation.
 */
app.post('/server/api', async (req, res) => {
  try {
    const requestSchema = z
      .object({
        operation: z.enum(COINBASE_PROXY_OPERATIONS),
        partnerUserRef: z.string().min(1).optional(),
        params: z.record(z.string(), z.union([z.string(), z.number(), z.boolean()])).optional(),
        body: z.record(z.string(), z.unknown()).optional(),
        idempotencyKey: z.string().min(1).optional(),
      })
      .strict();

    const parsed = requestSchema.safeParse(req.body);
    if (!parsed.success) {
      return sendError(res, 400, 'BadRequest', 'A valid Coinbase proxy request is required.');
    }

    const { idempotencyKey, operation } = parsed.data;
    if (
      !req.userId ||
      parsed.data.partnerUserRef !== req.userId ||
      (parsed.data.body?.partnerUserRef && parsed.data.body.partnerUserRef !== req.userId)
    ) {
      return sendError(res, 403, 'Forbidden', 'This payment belongs to a different account.');
    }
    if (!idempotencyKey) return sendError(res, 400, 'BadRequest', 'A payment reference is required.');
    const destination = await legacyPhoneWallet(req.userId);
    if (
      !destination ||
      destination.toLowerCase() !== String(parsed.data.body?.destinationAddress).toLowerCase()
    ) {
      return sendError(res, 403, 'Forbidden', 'Reopen your wallet to verify the payment destination.');
    }
    const clientIp = await resolveClientIp(req);
    let proxyRequest: BuiltCoinbaseProxyRequest;
    let validatedTargetUrl: URL;
    try {
      proxyRequest = buildCoinbaseProxyRequest({
        operation,
        body: {
          destinationAddress: destination,
          destinationNetwork: 'base',
          purchaseCurrency: 'USDC',
          redirectUrl: 'regentsmobile://onramp-return',
        },
        clientIp,
        currentUserId: req.userId,
        params: parsed.data.params,
        partnerUserRef: parsed.data.partnerUserRef,
      });
      validatedTargetUrl = validateBuiltProxyTarget(proxyRequest);
    } catch (error) {
      return sendError(
        res,
        400,
        'BadRequest',
        error instanceof Error ? error.message : 'A valid Coinbase proxy request is required.',
      );
    }

    console.log('📤 [SERVER] Outgoing request:', summarizeProxyRequestLog(proxyRequest));
    const data = await cdpRequest(validatedTargetUrl, proxyRequest.body, idempotencyKey);
    const session = z.object({ session: z.object({ onrampUrl: z.string() }) }).parse(data);
    return res.json({ session: { onrampUrl: checkoutLink(session.session.onrampUrl) } });
  } catch (error) {
    if (error instanceof RampError) return sendError(res, error.status, 'RampUnavailable', error.message);
    if (error instanceof CoinbaseConfigurationError) {
      return sendError(res, error.statusCode, error.code, error.message);
    }

    console.error('Proxy error:', summarizeErrorLog(error));
    return sendError(res, 500, 'ProxyRequestFailed', 'Unable to reach Coinbase right now.');
  }
});

const evmBalanceQuerySchema = z.object({
  address: z.string().regex(/^0x[a-fA-F0-9]{40}$/, 'Invalid EVM address format'),
  network: z.enum(['base', 'base-sepolia']).default('base'),
});

export async function isWalletOwnedByUser(
  userId: string,
  address: string,
  deps: {
    listPhoneWallets: (userId: string) => Promise<string[]>;
    listAgents: (userId: string) => Promise<Array<{ walletAddress: string }>>;
    listRegisteredWallets?: (userId: string) => Promise<Array<{ address: string }>>;
  },
): Promise<boolean> {
  const target = address.toLowerCase();
  const [phoneWallets, agents, registeredWallets] = await Promise.all([
    deps.listPhoneWallets(userId),
    deps.listAgents(userId),
    deps.listRegisteredWallets ? deps.listRegisteredWallets(userId) : Promise.resolve([]),
  ]);
  if (phoneWallets.some((w) => w.toLowerCase() === target)) {
    return true;
  }
  if (registeredWallets.some((w) => w.address.toLowerCase() === target)) {
    return true;
  }
  return agents.some((agent) => agent.walletAddress.toLowerCase() === target);
}

app.get('/balances/evm', async (req, res) => {
  try {
    if (!req.userId) {
      return sendError(res, 401, 'Unauthorized', 'Sign in to view wallet balances.');
    }

    const validationResult = evmBalanceQuerySchema.safeParse(req.query);
    if (!validationResult.success) {
      return sendError(res, 400, 'BadRequest', 'Enter a valid Base address and supported network.');
    }

    const { address, network } = validationResult.data;
    const ownsWallet = await isWalletOwnedByUser(req.userId, address, {
      listPhoneWallets: listUserPhoneWallets,
      listAgents: (uid) => listAgentsForUser(uid, { kv: mobileAgentsKv }),
      listRegisteredWallets: (uid) => listRegisteredWalletsForUser(uid, mobileAgentsKv),
    });
    if (!ownsWallet) {
      return sendError(res, 403, 'WalletNotYours', 'You can only view balances for wallets linked to your account.');
    }

    const balancesPath = `/platform/v2/evm/token-balances/${network}/${address}`;
    const balancesUrl = `https://api.cdp.coinbase.com${balancesPath}`;

    const coinbaseCredentials = requireCoinbaseApiCredentials(process.env);
    const authToken = await generateJwt({
      apiKeyId: coinbaseCredentials.apiKeyId,
      apiKeySecret: coinbaseCredentials.apiKeySecret,
      requestMethod: 'GET',
      requestHost: 'api.cdp.coinbase.com',
      requestPath: balancesPath,
      expiresIn: 120,
    });

    const balancesResponse = await fetch(balancesUrl, {
      method: 'GET',
      headers: { Authorization: `Bearer ${authToken}` },
    });

    if (!balancesResponse.ok) {
      const errorText = await balancesResponse.text();
      console.error('❌ [BALANCES] CDP API error details:', summarizeCoinbaseErrorResponse({
        bodyText: errorText,
        contentType: balancesResponse.headers.get('content-type'),
        status: balancesResponse.status,
        statusText: balancesResponse.statusText,
      }));
      return sendError(res, balancesResponse.status, 'CoinbaseBalanceUnavailable', 'Unable to refresh wallet balances right now.');
    }

    const balancesData = await balancesResponse.json();
    const nonZeroBalances = (balancesData.balances || []).filter((b: any) => parseFloat(b.amount?.amount || '0') > 0);
    let priceLookups = 0;

    const enrichedBalances = await Promise.all(
      nonZeroBalances.map(async (balance: any) => {
        const safeSymbol = sanitizeSpotPriceSymbol(balance.token?.symbol);
        let usdPrice: number | null = null;
        let usdValue: number | null = null;

        if (safeSymbol && priceLookups < MAX_SPOT_PRICE_LOOKUPS) {
          priceLookups += 1;
          try {
            const priceUrl = `https://api.coinbase.com/v2/prices/${encodeURIComponent(safeSymbol)}-USD/spot`;
            const priceResponse = await fetch(priceUrl);
            if (priceResponse.ok) {
              const priceData = await priceResponse.json();
              const parsedPrice = Number.parseFloat(priceData.data?.amount || '0');
              if (Number.isFinite(parsedPrice)) {
                usdPrice = parsedPrice;
                const tokenAmount = Number.parseFloat(balance.amount?.amount || '0');
                const decimals = Number.parseInt(balance.amount?.decimals || '0', 10);
                if (Number.isFinite(tokenAmount) && Number.isFinite(decimals)) {
                  usdValue = (tokenAmount / Math.pow(10, decimals)) * usdPrice;
                }
              }
            }
          } catch (error) {
            console.warn('⚠️ [PRICE] Spot price fetch failed:', summarizeErrorLog(error));
          }
        }

        return {
          token: balance.token,
          amount: balance.amount,
          usdPrice,
          usdValue,
        };
      }),
    );

    return res.json({
      address,
      network,
      balances: enrichedBalances,
      totalBalances: enrichedBalances.length,
    });
  } catch (error) {
    if (error instanceof CoinbaseConfigurationError) {
      return sendError(res, error.statusCode, error.code, 'Wallet balances are not available for this build yet.');
    }

    console.error('❌ [BALANCES] Error:', summarizeErrorLog(error));
    return sendError(res, 500, 'BalanceRefreshFailed', 'Unable to refresh wallet balances right now.');
  }
});

const pushTokenStore = new Map<string, PushTokenRecord[]>();

const pushTokenRequestSchema = z
  .object({
    userId: z.string().min(1).max(200),
    pushToken: z.string().trim().min(1).max(4096),
    platform: z.enum(['ios', 'android']),
    tokenType: z.literal('native'),
  })
  .strict()
  .superRefine((data, ctx) => {
    if (!isValidNativePushToken(data.platform, data.pushToken)) {
      ctx.addIssue({
        code: 'custom',
        path: ['pushToken'],
        message: 'Invalid native push token format for platform.',
      });
    }
  });

async function readPushTokensForUser(userId: string): Promise<PushTokenRecord[]> {
  if (useDatabase && database) {
    const data = await database.get(`pushtoken:${userId}`);
    return data ? parseStoredPushTokens(data) : [];
  }

  return pushTokenStore.get(userId) ?? [];
}

async function writePushTokenForUser(userId: string, tokenData: PushTokenRecord) {
  const existing = await readPushTokensForUser(userId);
  const next = upsertPushTokenRecord(existing, tokenData);

  if (useDatabase && database) {
    await database.set(`pushtoken:${userId}`, JSON.stringify(next));
    console.log('✅ [PUSH] Token stored in database for user:', summarizePushTokenUserLog(userId));
    return;
  }

  pushTokenStore.set(userId, next);
  console.log('✅ [PUSH] Token stored in memory for user:', summarizePushTokenUserLog(userId));
}

app.post('/push-tokens', async (req, res) => {
  try {
    const parsedBody = pushTokenRequestSchema.safeParse(req.body);
    if (!parsedBody.success) {
      return sendError(res, 400, 'BadRequest', 'A valid native iOS or Android push token registration is required.');
    }

    const { userId, pushToken, platform, tokenType } = parsedBody.data;
    if (req.userId !== userId) {
      return sendError(res, 403, 'Forbidden', 'Cannot register a push token for another user.');
    }

    const tokenData: PushTokenRecord = {
      token: pushToken,
      platform,
      tokenType,
      updatedAt: Date.now(),
    };

    await writePushTokenForUser(userId, tokenData);
    console.log('✅ [PUSH] Token registered:', summarizePushTokenRegistrationLog({
      currentUserId: req.userId,
      platform: tokenData.platform,
      pushToken: tokenData.token,
      requestedUserId: userId,
      tokenType: tokenData.tokenType,
    }));

    mobilePushRegistrationsTotal.inc();
    return res.json({ success: true });
  } catch (error) {
    console.error('❌ [PUSH] Error:', summarizeErrorLog(error));
    return sendError(res, 500, 'PushTokenStoreFailed', 'Unable to register this device for notifications right now.');
  }
});

app.post('/webhooks/onramp', webhookRateLimiter, async (req, res) => {
  const rawBody = Buffer.isBuffer(req.body) ? req.body.toString('utf8') : JSON.stringify(req.body ?? {});

  try {
    const webhookSecret = requireWebhookSecret(process.env.WEBHOOK_SECRET);
    const hook0Signature = req.headers['x-webhook-signature'] ?? req.headers['x-hook0-signature'];

    if (typeof hook0Signature !== 'string' || !hook0Signature.trim()) {
      return sendError(res, 401, 'MissingSignature', 'Webhook signature is required.');
    }

    if (!verifyWebhookSignature(hook0Signature, req.headers, rawBody, webhookSecret)) {
      return sendError(res, 401, 'InvalidSignature', 'Webhook signature is invalid.');
    }
  } catch (error) {
    console.error('❌ [WEBHOOK] Webhook verification is not configured:', summarizeErrorLog(error));
    return sendError(res, 500, 'WebhookVerificationUnavailable', 'Webhook verification is not configured.');
  }

  const parsed = parseCanonicalTransactionWebhook(rawBody);
  if (parsed.kind !== 'ok') {
    return sendError(res, 400, 'BadRequest', 'Webhook body does not match the current onramp webhook contract.');
  }

  const webhook = parsed.webhook;
  console.log('🔔 [WEBHOOK] Received:', summarizeWebhookLog(webhook));

  const webhookClaim = await claimTransactionWebhookEvent(webhook, useDatabase ? database : null);
  if (webhookClaim === 'processed') {
    return res.status(200).json({ received: true, duplicate: true });
  }
  if (webhookClaim === 'processing') {
    res.setHeader('Retry-After', String(TRANSACTION_WEBHOOK_PROCESSING_LEASE_SECONDS));
    return sendError(res, 409, 'WebhookInProgress', 'This webhook event is already being processed. Please retry shortly.');
  }

  try {
    // Embedded orders identify the person by a stable partner reference. The
    // order index distinguishes their simultaneous checkouts and survives restart.
    const record = webhook.orderId
      ? await rampStore.readOrder(webhook.orderId)
      : webhook.partnerUserRef && z.uuid().safeParse(webhook.partnerUserRef).success
        ? await rampStore.read(webhook.partnerUserRef.toLowerCase())
        : undefined;
    if (webhook.orderId && !record && webhook.partnerUserRef?.startsWith('rg-')) {
      throw new Error('Waiting for the corresponding embedded order');
    }
    const terminal = webhook.eventType.endsWith('.success') || webhook.eventType.endsWith('.failed');
    let notifiedStatus: string | undefined;
    if (record) {
      const direction = webhook.eventType.startsWith('onramp.') ? 'buy' : 'sell';
      if (
        record.direction !== direction ||
        (record.providerId && record.providerId !== webhook.transactionId) ||
        (webhook.orderId && webhook.partnerUserRef !== guestPartnerRef(record.owner))
      ) {
        throw new Error('Coinbase transaction does not match this payment');
      }
      const tx = await fetchRampTransaction(cdpRequest, record);
      if (!tx || (tx.transaction_id ?? tx.id ?? tx.transactionId ?? tx.orderId) !== webhook.transactionId) {
        throw new Error('Waiting for Coinbase transaction status');
      }
      const next = await rampStore.update(record.id, (current) => {
        if (!current) throw new Error('Missing ramp');
        return applyTransaction(current, tx);
      });
      notifiedStatus = next.status;
      if (terminal && !['complete', 'failed', 'expired'].includes(next.status))
        throw new Error('Waiting for Coinbase payout status');
    }
    const sendUserPush = async (
      partnerUserRef: string,
      notification: { title: string; body: string; type: string },
    ) => {
      const userTokens = await readPushTokensForUser(record?.owner ?? partnerUserRef);
      if (userTokens.length === 0) {
        return;
      }

      await sendPushToUserDevices(
        userTokens,
        {
          title: notification.title,
          body: notification.body,
          ...(record ? { collapseId: record.id } : {}),
          data: {
            transactionId: webhook.transactionId,
            type: notification.type,
            ...(record ? { rampId: record.id } : {}),
          },
        },
        { apnProvider, fcmProvider },
      );
    };

    if (terminal && webhook.partnerUserRef && (record || webhook.partnerUserRef.startsWith('did:privy:'))) {
      const sell = webhook.eventType.startsWith('offramp.');
      const success = webhook.eventType.endsWith('.success');
      if (!notifiedStatus || notifiedStatus === (success ? 'complete' : 'failed')) {
        const title = (sell ? 'Cash out' : 'Purchase') + (success ? ' complete' : ' unsuccessful');
        await sendUserPush(webhook.partnerUserRef, {
          title,
          body: 'Open your wallet to see the details.',
          type: (sell ? 'offramp_' : 'onramp_') + (success ? 'complete' : 'failed'),
        });
      }
    }

    await markTransactionWebhookEventProcessed(webhook, useDatabase ? database : null);
    recordTransactionWebhookOutcome(webhook.eventType);
    return res.status(200).json({ received: true });
  } catch (error) {
    await releaseTransactionWebhookEventClaim(webhook, useDatabase ? database : null).catch(() => undefined);
    console.error('❌ [WEBHOOK] Error processing webhook:', summarizeErrorLog(error));
    return sendError(res, 502, 'WebhookProcessingFailed', 'Unable to process this webhook right now.');
  }
});

app.use(createErrorHandler());

export default app;
