import type { Request } from 'express';

import { isReleaseRuntime } from './runtime.js';

export const DEFAULT_PRODUCTION_BRIDGE_URL = 'https://regents.sh';
export const DEFAULT_BRIDGE_TIMEOUT_MS = 3_500;
export const KEYBOARD_PRESENCE_TTL_MS = 45_000;
export const SPRITE_STATUS_CACHE_TTL_MS = 120_000;

export function resolveBridgeBaseUrl(override?: string | null): string | null {
  if (override !== undefined) {
    return override?.trim() || null;
  }
  const configured = process.env.REGENTS_BRIDGE_URL?.trim() || process.env.REGENTS_WEB_BASE_URL?.trim();
  if (configured) {
    return configured;
  }
  return isReleaseRuntime() ? DEFAULT_PRODUCTION_BRIDGE_URL : null;
}

export function extractHeaderValue(req: Request, name: string): string | undefined {
  const value = req.headers[name.toLowerCase()];
  if (typeof value === 'string' && value.trim()) {
    return value.trim();
  }
  if (Array.isArray(value) && typeof value[0] === 'string' && value[0].trim()) {
    return value[0].trim();
  }
  return undefined;
}

export function extractPrivyForwardHeaders(req: Request, userId: string): Record<string, string> {
  const headers: Record<string, string> = {
    Accept: 'application/json',
    'X-Privy-User-Id': userId,
  };
  const authorization = extractHeaderValue(req, 'authorization');
  if (authorization) {
    headers.Authorization = authorization;
  }
  const privyIdToken = extractHeaderValue(req, 'privy-id-token') ?? extractHeaderValue(req, 'x-privy-id-token');
  if (privyIdToken) {
    headers['Privy-Id-Token'] = privyIdToken;
  }
  return headers;
}

export function buildValidatedBridgeUrl(bridgeBaseUrl: string, pathAndQuery: string): URL | null {
  try {
    const targetUrl = new URL(pathAndQuery, bridgeBaseUrl);
    if (targetUrl.protocol !== 'https:') {
      if (isReleaseRuntime() || targetUrl.protocol !== 'http:') {
        console.warn('⚠️ [BRIDGE] Refusing non-HTTPS REGENTS_BRIDGE_URL.');
        return null;
      }
    }
    return targetUrl;
  } catch {
    return null;
  }
}

export type BridgeJsonResult = {
  status: number;
  ok: boolean;
  body: any;
};

export async function fetchBridgeJson(input: {
  bridgeBaseUrl: string;
  path: string;
  method: 'GET' | 'POST';
  headers: Record<string, string>;
  body?: unknown;
  fetchImpl?: typeof fetch;
  timeoutMs?: number;
}): Promise<BridgeJsonResult | null> {
  const targetUrl = buildValidatedBridgeUrl(input.bridgeBaseUrl, input.path);
  if (!targetUrl) {
    return null;
  }

  const fetchImpl = input.fetchImpl ?? fetch;
  const controller = new AbortController();
  const timeout = setTimeout(() => controller.abort(), input.timeoutMs ?? DEFAULT_BRIDGE_TIMEOUT_MS);

  const requestHeaders: Record<string, string> = { ...input.headers };
  let encodedBody: string | undefined;
  if (input.body !== undefined) {
    requestHeaders['Content-Type'] = 'application/json';
    encodedBody = JSON.stringify(input.body);
  }

  try {
    const response = await fetchImpl(targetUrl, {
      method: input.method,
      headers: requestHeaders,
      ...(encodedBody !== undefined ? { body: encodedBody } : {}),
      signal: controller.signal,
    });
    const text = await response.text();
    let parsed: any = null;
    if (text.trim()) {
      try {
        parsed = JSON.parse(text);
      } catch {
        parsed = null;
      }
    }
    return {
      status: response.status,
      ok: response.ok,
      body: parsed,
    };
  } catch {
    return null;
  } finally {
    clearTimeout(timeout);
  }
}

export function extractBridgeErrorCode(body: any): string | null {
  if (!body || typeof body !== 'object') {
    return null;
  }
  if (typeof body.error === 'string' && body.error.trim()) {
    return body.error.trim();
  }
  if (body.error && typeof body.error === 'object' && typeof body.error.code === 'string' && body.error.code.trim()) {
    return body.error.code.trim();
  }
  return null;
}

export type KeyboardPresenceCache = {
  record(userId: string, activeAtKeyboard: boolean): void;
  isActive(userId: string): boolean | null;
};

/**
 * Lightweight 45-second TTL presence cache tracking whether a user's linked
 * Cloak Desktop is actively being used at the keyboard.
 */
export function createKeyboardPresenceCache(now: () => number = Date.now): KeyboardPresenceCache {
  const entries = new Map<string, { active: boolean; expiresAtMs: number }>();

  return {
    record(userId: string, activeAtKeyboard: boolean) {
      entries.set(userId, { active: activeAtKeyboard, expiresAtMs: now() + KEYBOARD_PRESENCE_TTL_MS });
    },
    isActive(userId: string): boolean | null {
      const entry = entries.get(userId);
      if (!entry) {
        return null;
      }
      if (entry.expiresAtMs <= now()) {
        entries.delete(userId);
        return null;
      }
      return entry.active;
    },
  };
}

export type SpriteStatusCache = {
  record(userId: string, machineId: string, status: string): void;
  getStatus(userId: string, machineId: string): string | null;
};

export function isCloudSpriteAwakeStatus(status: string | null | undefined): boolean {
  const normalized = status?.trim().toLowerCase() ?? '';
  return normalized === 'running' || normalized === 'started';
}

export function createSpriteStatusCache(now: () => number = Date.now): SpriteStatusCache {
  const entries = new Map<string, { status: string; expiresAtMs: number }>();
  const keyFor = (userId: string, machineId: string) => `${userId}::${machineId}`;

  return {
    record(userId: string, machineId: string, status: string) {
      entries.set(keyFor(userId, machineId), {
        status,
        expiresAtMs: now() + SPRITE_STATUS_CACHE_TTL_MS,
      });
    },
    getStatus(userId: string, machineId: string): string | null {
      const key = keyFor(userId, machineId);
      const entry = entries.get(key);
      if (!entry) {
        return null;
      }
      if (entry.expiresAtMs <= now()) {
        entries.delete(key);
        return null;
      }
      return entry.status;
    },
  };
}
