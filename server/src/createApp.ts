import cors from 'cors';
import express from 'express';
import { z } from 'zod';

import { appAttestId } from './app2app.js';
import { CorsOriginError, createErrorHandler } from './errorHandling.js';
import { checkReadiness } from './health.js';
import { sendError } from './httpResponses.js';
import { createCdpCustomAuthToken, getCdpJwks } from './identity.js';
import { resolveClientIp } from './ip.js';
import { createHttpMetricsMiddleware, mobileWalletOpenedTotal } from './metrics.js';
import { createRefillStore } from './mobileActivity.js';
import { fileMobileAgentsKv, listAgentsForUser, redisMobileAgentsKv } from './mobileAgents.js';
import { createMobileRoutes } from './mobileRoutes.js';
import { legacyPhoneWallet, listUserPhoneWallets } from './phoneWallet.js';
import { createPostCommitDispatcher, type PostCommitDispatcher } from './postCommitDispatcher.js';
import { sendPushToUserDevices } from './pushDelivery.js';
import { createPushTokenStore } from './pushTokens.js';
import { createQrAuthStore } from './qrAuth.js';
import { cdpRequest, checkoutLink } from './rampProvider.js';
import { createRampStore, RampError } from './rampStore.js';
import {
  createAuthenticatedApiRateLimiter,
  createAuthenticatedReadRateLimiter,
  createAuthenticatedWriteRateLimiter,
  createPublicReadRateLimiter,
  createPublicWriteRateLimiter,
  createWebhookRateLimiter,
} from './rateLimits.js';
import { createBalanceRoutes } from './routes/balances.js';
import { createMobileAccountRoutes } from './routes/mobileAccount.js';
import { createMobileActivityRoutes } from './routes/mobileActivity.js';
import { createMobileAgentRoutes } from './routes/mobileAgents.js';
import { createOnrampWebhookRoutes } from './routes/onrampWebhook.js';
import { createPaymentRequestRoutes } from './routes/paymentRequests.js';
import { createPushTokenRoutes } from './routes/pushTokens.js';
import { createQrAuthRoutes } from './routes/qrAuth.js';
import { createRampRoutes } from './routes/ramps.js';
import { createSpendPolicyRoutes } from './routes/spendPolicies.js';
import {
  buildCoinbaseProxyRequest,
  COINBASE_PROXY_OPERATIONS,
  CoinbaseConfigurationError,
  summarizeErrorLog,
  summarizeProxyRequestLog,
  validateBuiltProxyTarget,
  type BuiltCoinbaseProxyRequest,
} from './security.js';
import { createSpendPolicyStore } from './spendPolicies.js';
import { validateAccessToken } from './validateToken.js';

export type CreateAppDeps = {
  redis?: any;
  apnProvider?: any;
  fcmProvider?: any;
  postCommitDispatcher?: PostCommitDispatcher;
  allowedOrigins?: string[];
  regentsBridgeUrl?: string;
};

/**
 * Pure Express application builder with zero import-time network or process
 * side effects. All external resources (Redis, APNs/FCM, bounded post-commit
 * dispatcher) are injected explicitly by `app.ts` or tests.
 */
export function createApp(deps: CreateAppDeps = {}) {
  const database = deps.redis ?? null;
  const useDatabase = Boolean(database);
  const apnProvider = deps.apnProvider ?? null;
  const fcmProvider = deps.fcmProvider ?? null;
  const postCommitDispatcher = deps.postCommitDispatcher ?? createPostCommitDispatcher();
  const allowedOrigins =
    deps.allowedOrigins ??
    (process.env.ALLOWED_ORIGINS ? process.env.ALLOWED_ORIGINS.split(',').filter(Boolean) : []);
  const regentsBridgeUrl =
    deps.regentsBridgeUrl ??
    process.env.REGENTS_BRIDGE_URL ??
    process.env.REGENTS_WEB_BASE_URL ??
    'https://regents.sh';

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

  const rateLimitRedis = useDatabase ? database : null;
  const webhookRateLimiter = createWebhookRateLimiter({ redis: rateLimitRedis });
  const publicReadRateLimiter = createPublicReadRateLimiter({ redis: rateLimitRedis });
  const publicWriteRateLimiter = createPublicWriteRateLimiter({ redis: rateLimitRedis });
  const authenticatedApiRateLimiter = createAuthenticatedApiRateLimiter(
    createAuthenticatedReadRateLimiter({ redis: rateLimitRedis }),
    createAuthenticatedWriteRateLimiter({ redis: rateLimitRedis }),
  );

  app.use(
    cors({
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
    }),
  );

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
    res
      .type('html')
      .send(
        '<!doctype html><html lang="en"><meta name="viewport" content="width=device-width,initial-scale=1"><title>Return to Regents</title><main><h1>Return to Regents</h1><p>Open Wallet to check your purchase.</p><a href="regentsmobile://onramp-return' +
          path +
          '">Open Regents</a></main></html>',
      );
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
  const mobileAgentsKv = useDatabase ? redisMobileAgentsKv(database) : fileMobileAgentsKv();
  const spendPolicyStore = createSpendPolicyStore({ redis: useDatabase ? database : null });
  const qrAuthStore = createQrAuthStore({ redis: useDatabase ? database : null });
  const refillStore = createRefillStore({ redis: useDatabase ? database : null });
  const pushTokenStore = createPushTokenStore({ redis: useDatabase ? database : null });

  app.use(createRampRoutes({ store: rampStore }));
  app.use(createMobileRoutes());
  app.use('/agent', (req, res, next) =>
    (req.method === 'GET' ? publicReadRateLimiter : publicWriteRateLimiter)(req, res, next),
  );

  app.use(createMobileAgentRoutes({ kv: mobileAgentsKv }));
  app.use(createSpendPolicyRoutes({ store: spendPolicyStore }));
  app.use(createQrAuthRoutes({ store: qrAuthStore, bridgeBaseUrl: regentsBridgeUrl }));
  app.use(createMobileAccountRoutes({ kv: mobileAgentsKv, qrAuthStore, bridgeBaseUrl: regentsBridgeUrl }));
  app.use(createMobileActivityRoutes({ rampStore, kv: mobileAgentsKv, refillStore }));
  app.use(
    createPaymentRequestRoutes({
      kv: mobileAgentsKv,
      spendPolicies: spendPolicyStore,
      async notifyUser(userId, notification) {
        // Non-blocking post-commit dispatch keeps agent 201 latency decoupled
        // from APNs/FCM upstream latency while draining cleanly on SIGTERM.
        postCommitDispatcher.enqueue(`payment-request-push:${notification.data.requestId}`, async () => {
          const tokens = await pushTokenStore.readForUser(userId);
          if (tokens.length === 0) {
            console.log('⚠️ [PAYMENT REQUESTS] No push token registered for this user.');
            return;
          }
          const { delivered, failed } = await sendPushToUserDevices(tokens, notification, { apnProvider, fcmProvider });
          if (delivered === 0 && failed > 0) {
            throw new Error('Failed to deliver push notification to any registered device.');
          }
        });
      },
    }),
  );

  /**
   * Coinbase proxy for hosted Coinbase Onramp session creation (legacy Build 5 fallback).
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

  app.use(
    createBalanceRoutes({
      listPhoneWallets: listUserPhoneWallets,
      listAgents: (uid) => listAgentsForUser(uid, { kv: mobileAgentsKv }),
    }),
  );
  app.use(
    createPushTokenRoutes({
      store: pushTokenStore,
      storageKind: useDatabase ? 'redis' : 'memory',
    }),
  );
  app.use(
    createOnrampWebhookRoutes({
      webhookRateLimiter,
      rampStore,
      pushTokenStore,
      redis: useDatabase ? database : null,
      apnProvider,
      fcmProvider,
    }),
  );

  app.use(createErrorHandler());
  return app;
}
