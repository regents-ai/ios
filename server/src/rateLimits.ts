import type { NextFunction, Request, Response, RequestHandler } from 'express';
import rateLimit, { ipKeyGenerator, type IncrementResponse, type Options, type Store } from 'express-rate-limit';

import { sendError } from './httpResponses.js';
import { trustedClientIp } from './ip.js';

type RateLimitRequest = Request & {
  rateLimit?: {
    resetTime?: Date;
  };
};

export type RateLimitRedisLike = {
  eval(script: string, options: { keys: string[]; arguments: string[] }): Promise<unknown>;
  del?(key: string): Promise<unknown>;
  decr?(key: string): Promise<unknown>;
};

type RateLimitOptions = {
  windowMs?: number;
  max?: number;
  redis?: RateLimitRedisLike | null;
  prefix?: string;
};

const oneMinute = 60 * 1000;

// Atomic fixed-window counter: increments key, sets expiry on first hit, and
// returns { totalHits, pttlMs } in one Redis round trip.
const REDIS_RATE_LIMIT_INCREMENT_SCRIPT = `
local hits = redis.call('INCR', KEYS[1])
local pttl = redis.call('PTTL', KEYS[1])
if hits == 1 or pttl < 0 then
  redis.call('PEXPIRE', KEYS[1], tonumber(ARGV[1]))
  pttl = tonumber(ARGV[1])
end
return { hits, pttl }
`;

export function createRedisRateLimitStore(redis: RateLimitRedisLike, prefix: string): Store {
  let windowMs = oneMinute;
  const keyPrefix = `regents:rl:v1:${prefix}:`;

  return {
    init(options: Options) {
      windowMs = options.windowMs;
    },
    async increment(key: string): Promise<IncrementResponse> {
      const result = (await redis.eval(REDIS_RATE_LIMIT_INCREMENT_SCRIPT, {
        keys: [`${keyPrefix}${key}`],
        arguments: [String(windowMs)],
      })) as [number | string, number | string];
      const totalHits = Number(result?.[0] ?? 1);
      const pttlMs = Math.max(1, Number(result?.[1] ?? windowMs));
      return {
        totalHits,
        resetTime: new Date(Date.now() + pttlMs),
      };
    },
    async decrement(key: string) {
      await redis.decr?.(`${keyPrefix}${key}`);
    },
    async resetKey(key: string) {
      await redis.del?.(`${keyPrefix}${key}`);
    },
  };
}

export function clientIpKey(req: Request) {
  // On Fly.io the only trustworthy client IP is the Fly-Client-IP header set by
  // fly-proxy. X-Forwarded-For is client-spoofable (fly-proxy appends, keeping
  // the client-supplied leftmost entry), so it must never key rate limits.
  return ipKeyGenerator(trustedClientIp(req) || 'unknown');
}

function retryAfterSeconds(req: RateLimitRequest) {
  const resetTime = req.rateLimit?.resetTime?.getTime();
  if (!resetTime) {
    return '60';
  }

  return String(Math.max(1, Math.ceil((resetTime - Date.now()) / 1000)));
}

function rateLimitHandler(code: string, message: string) {
  return (req: RateLimitRequest, res: Response) => {
    if (!res.hasHeader('Retry-After')) {
      res.setHeader('Retry-After', retryAfterSeconds(req));
    }

    return sendError(res, 429, code, message);
  };
}

function createLimiter(
  options: {
    windowMs: number;
    max: number;
    code: string;
    message: string;
    keyGenerator: (req: Request) => string;
    redis?: RateLimitRedisLike | null;
    prefix: string;
  }
): RequestHandler {
  const store = options.redis ? createRedisRateLimitStore(options.redis, options.prefix) : undefined;
  return rateLimit({
    windowMs: options.windowMs,
    max: options.max,
    standardHeaders: true,
    legacyHeaders: false,
    passOnStoreError: true,
    ...(store ? { store } : {}),
    keyGenerator: options.keyGenerator,
    handler: rateLimitHandler(options.code, options.message),
  });
}

export function createPublicReadRateLimiter(options: RateLimitOptions = {}) {
  return createLimiter({
    windowMs: options.windowMs ?? oneMinute,
    max: options.max ?? 60,
    code: 'TooManyPublicRequests',
    message: 'Too many requests. Please try again shortly.',
    keyGenerator: clientIpKey,
    redis: options.redis ?? null,
    prefix: options.prefix ?? 'public-read',
  });
}

export function createPublicWriteRateLimiter(options: RateLimitOptions = {}) {
  return createLimiter({
    windowMs: options.windowMs ?? oneMinute,
    max: options.max ?? 10,
    code: 'TooManyPublicRequests',
    message: 'Too many requests. Please try again shortly.',
    keyGenerator: clientIpKey,
    redis: options.redis ?? null,
    prefix: options.prefix ?? 'public-write',
  });
}

export function createAuthenticatedReadRateLimiter(options: RateLimitOptions = {}) {
  return createLimiter({
    windowMs: options.windowMs ?? oneMinute,
    max: options.max ?? 300,
    code: 'TooManyAuthenticatedRequests',
    message: 'Too many requests. Please try again shortly.',
    keyGenerator: authenticatedKey,
    redis: options.redis ?? null,
    prefix: options.prefix ?? 'auth-read',
  });
}

export function createAuthenticatedWriteRateLimiter(options: RateLimitOptions = {}) {
  return createLimiter({
    windowMs: options.windowMs ?? oneMinute,
    max: options.max ?? 60,
    code: 'TooManyAuthenticatedRequests',
    message: 'Too many requests. Please try again shortly.',
    keyGenerator: authenticatedKey,
    redis: options.redis ?? null,
    prefix: options.prefix ?? 'auth-write',
  });
}

export function createWebhookRateLimiter(options: RateLimitOptions = {}) {
  return createLimiter({
    windowMs: options.windowMs ?? oneMinute,
    max: options.max ?? 100,
    code: 'TooManyWebhookRequests',
    message: 'Too many webhook requests. Please try again later.',
    keyGenerator: clientIpKey,
    redis: options.redis ?? null,
    prefix: options.prefix ?? 'webhook',
  });
}

export function createAuthenticatedApiRateLimiter(
  readLimiter = createAuthenticatedReadRateLimiter(),
  writeLimiter = createAuthenticatedWriteRateLimiter()
): RequestHandler {
  return (req: Request, res: Response, next: NextFunction) => {
    if (isPublicRoute(req)) {
      return next();
    }

    const limiter = req.method === 'GET' || req.method === 'HEAD' ? readLimiter : writeLimiter;
    return limiter(req, res, next);
  };
}

function authenticatedKey(req: Request) {
  return req.userId ? `user:${req.userId}` : clientIpKey(req);
}

function isPublicRoute(req: Request) {
  return (
    req.path === '/healthz' ||
    req.path === '/readyz' ||
    req.path === '/.well-known/jwks.json' ||
    req.path.startsWith('/webhooks') ||
    req.path.startsWith('/agent/')
  );
}
