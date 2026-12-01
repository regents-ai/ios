import type { NextFunction, Request, Response } from 'express';

import { sendError } from './httpResponses.js';
import { verifyPrivyAccessToken } from './identity.js';
import { summarizeErrorLog } from './security.js';

const tokenCache = new Map<string, { userId: string; sessionId: string; expiresAt: number }>();
const MAX_CACHE_TTL_MS = 5 * 60 * 1000;
const MAX_CACHE_ENTRIES = 10_000;

function cacheExpirationMs(verified: { expiration?: number }, now: number): number {
  const defaultExpiry = now + MAX_CACHE_TTL_MS;
  if (typeof verified.expiration === 'number' && Number.isFinite(verified.expiration) && verified.expiration > 0) {
    return Math.min(defaultExpiry, verified.expiration * 1000);
  }
  return defaultExpiry;
}

function storeCachedToken(token: string, entry: { userId: string; sessionId: string; expiresAt: number }) {
  if (tokenCache.size >= MAX_CACHE_ENTRIES) {
    const oldestKey = tokenCache.keys().next().value;
    if (oldestKey !== undefined) {
      tokenCache.delete(oldestKey);
    }
  }
  tokenCache.set(token, entry);
}

export async function validateAccessToken(
  req: Request,
  res: Response,
  next: NextFunction,
) {
  try {
    const authHeader = req.headers.authorization;
    const token = authHeader?.replace('Bearer ', '');

    if (!authHeader || !authHeader.startsWith('Bearer ') || !token) {
      return sendError(res, 401, 'Unauthorized', 'Authentication required. Please sign in to continue.');
    }

    const now = Date.now();
    const cached = tokenCache.get(token);
    if (cached && cached.expiresAt > now) {
      req.userId = cached.userId;
      req.userData = {
        id: cached.userId,
        sessionId: cached.sessionId,
      };
      return next();
    }

    const verified = await verifyPrivyAccessToken(token);
    const expiresAt = cacheExpirationMs(verified, now);

    if (expiresAt > now) {
      storeCachedToken(token, {
        userId: verified.user_id,
        sessionId: verified.session_id,
        expiresAt,
      });
    }

    req.userId = verified.user_id;
    req.userData = {
      id: verified.user_id,
      sessionId: verified.session_id,
    };

    next();
  } catch (error) {
    console.error('❌ [AUTH] Token validation error:', summarizeErrorLog(error));
    return sendError(res, 401, 'Unauthorized', 'Your session is no longer valid. Please sign in again.');
  }
}

setInterval(() => {
  const now = Date.now();
  for (const [token, data] of tokenCache.entries()) {
    if (data.expiresAt <= now) {
      tokenCache.delete(token);
    }
  }
}, 10 * 60 * 1000).unref();
