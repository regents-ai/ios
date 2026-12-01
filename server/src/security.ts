import { createHash } from 'node:crypto';

export const COINBASE_PROXY_OPERATIONS = ['onramp_session'] as const;

export type CoinbaseProxyOperation = (typeof COINBASE_PROXY_OPERATIONS)[number];

type ProxyParams = Record<string, string | number | boolean>;

export type CoinbaseProxyBuildInput = {
  operation: CoinbaseProxyOperation;
  body?: Record<string, unknown> | undefined;
  clientIp?: string | undefined;
  currentUserId?: string | undefined;
  params?: ProxyParams | undefined;
  partnerUserRef?: string | undefined;
};

export type BuiltCoinbaseProxyRequest = {
  body?: Record<string, unknown> | undefined;
  idempotencyRequired: boolean;
  method: 'POST';
  operation: CoinbaseProxyOperation;
  url: URL;
};

const CDP_HOST = 'api.cdp.coinbase.com';
const SAFE_SPOT_SYMBOL = /^[A-Z0-9]{1,12}$/;

export class CoinbaseConfigurationError extends Error {
  statusCode = 503;
  code = 'CoinbaseProxyUnavailable';

  constructor() {
    super('Adding cash is not available for this build yet.');
  }
}

export function requireCoinbaseApiCredentials(env: Record<string, string | undefined>) {
  const apiKeyId = env.CDP_API_KEY_ID?.trim();
  const apiKeySecret = env.CDP_API_KEY_SECRET?.trim();

  if (!apiKeyId || !apiKeySecret) {
    throw new CoinbaseConfigurationError();
  }

  return { apiKeyId, apiKeySecret };
}

/**
 * Allowlists token symbols before interpolating into Coinbase spot-price URLs
 * so malicious ERC-20 symbols containing '/', '?', or '#' cannot alter the path.
 */
export function sanitizeSpotPriceSymbol(rawSymbol: unknown): string | null {
  if (typeof rawSymbol !== 'string') {
    return null;
  }
  const normalized = rawSymbol.trim().toUpperCase();
  if (!normalized || normalized === 'UNKNOWN' || !SAFE_SPOT_SYMBOL.test(normalized)) {
    return null;
  }
  return normalized;
}

function requireCurrentUser(currentUserId: string | undefined) {
  if (!currentUserId?.trim()) {
    throw new Error('Authenticated user is required for this Coinbase request.');
  }

  return currentUserId.trim();
}

function requireMatchingPartnerUserRef(input: {
  currentUserId?: string | undefined;
  partnerUserRef?: string | undefined;
}) {
  const currentUserId = requireCurrentUser(input.currentUserId);
  const partnerUserRef = input.partnerUserRef?.trim();

  if (!partnerUserRef) {
    throw new Error('A partner user reference is required for this Coinbase request.');
  }

  if (partnerUserRef !== currentUserId) {
    throw new Error('You can only access your own Coinbase records.');
  }

  return currentUserId;
}

function assertBodyUserRefMatchesCurrentUser(body: Record<string, unknown> | undefined, currentUserId: string) {
  const bodyUserRef = body?.partnerUserRef;
  if (bodyUserRef !== undefined && bodyUserRef !== currentUserId) {
    throw new Error('You can only create Coinbase requests for your own account.');
  }
}

function postBody(body: Record<string, unknown> | undefined, clientIp: string | undefined) {
  return {
    ...(body || {}),
    ...(clientIp ? { clientIp } : {}),
  };
}

export function buildCoinbaseProxyRequest(input: CoinbaseProxyBuildInput): BuiltCoinbaseProxyRequest {
  switch (input.operation) {
    case 'onramp_session': {
      const currentUserId = requireMatchingPartnerUserRef(input);
      assertBodyUserRefMatchesCurrentUser(input.body, currentUserId);
      return {
        body: postBody({ ...(input.body || {}), partnerUserRef: currentUserId }, input.clientIp),
        idempotencyRequired: true,
        method: 'POST',
        operation: input.operation,
        url: new URL(`https://${CDP_HOST}/platform/v2/onramp/sessions`),
      };
    }
  }

  const operation: never = input.operation;
  throw new Error(`Coinbase proxy operation is not allowed: ${operation}`);
}

export function validateBuiltProxyTarget(input: BuiltCoinbaseProxyRequest) {
  if (input.url.protocol !== 'https:') {
    throw new Error('Only HTTPS proxy targets are allowed.');
  }

  if (input.url.hostname !== CDP_HOST) {
    throw new Error(`Proxy target host is not allowed: ${input.url.hostname}`);
  }

  return input.url;
}

function summarizeBody(value: unknown) {
  if (!value || typeof value !== 'object' || Array.isArray(value)) {
    return undefined;
  }

  const keys = Object.keys(value as Record<string, unknown>).sort();
  return {
    keyCount: keys.length,
    keys,
  };
}

export function summarizeProxyRequestLog(input: BuiltCoinbaseProxyRequest) {
  return {
    operation: input.operation,
    host: input.url.host,
    path: input.url.pathname,
    method: input.method,
    body: summarizeBody(input.body),
  };
}

export function requiresCoinbaseProxyIdempotency(operation: CoinbaseProxyOperation) {
  return operation === 'onramp_session';
}

export function summarizeProxyResponseLog(data: unknown) {
  if (Array.isArray(data)) {
    return {
      kind: 'array',
      itemCount: data.length,
    };
  }

  if (!data || typeof data !== 'object') {
    return {
      kind: typeof data,
    };
  }

  const record = data as Record<string, unknown>;
  const keys = Object.keys(record).sort();
  return {
    kind: 'object',
    keyCount: keys.length,
    keys,
  };
}

export function summarizeCoinbaseErrorResponse(input: {
  bodyText: string;
  contentType: string | null;
  status: number;
  statusText: string;
}) {
  const summary: Record<string, unknown> = {
    status: input.status,
    statusText: input.statusText,
    contentType: input.contentType || 'unknown',
    bodyLength: input.bodyText.length,
  };

  if (input.contentType?.includes('application/json')) {
    try {
      const parsed = JSON.parse(input.bodyText) as unknown;
      if (parsed && typeof parsed === 'object' && !Array.isArray(parsed)) {
        const keys = Object.keys(parsed as Record<string, unknown>).sort();
        summary.body = {
          kind: 'object',
          keyCount: keys.length,
          keys,
        };
      } else if (Array.isArray(parsed)) {
        summary.body = {
          kind: 'array',
          itemCount: parsed.length,
        };
      } else {
        summary.body = {
          kind: typeof parsed,
        };
      }
    } catch {
      summary.body = {
        kind: 'unreadable-json',
      };
    }
  }

  return summary;
}

export function requireWebhookSecret(secret: string | undefined) {
  if (!secret?.trim()) {
    throw new Error('WEBHOOK_SECRET is required for webhook verification.');
  }

  return secret;
}

export function summarizeWebhookLog(data: Record<string, unknown>) {
  const keys = Object.keys(data).sort();

  return {
    eventType: typeof data.eventType === 'string' ? data.eventType : 'unknown',
    transactionIdHash: typeof data.transactionId === 'string' ? hashLogIdentifier(data.transactionId) : null,
    partnerUserRefHash: typeof data.partnerUserRef === 'string' ? hashLogIdentifier(data.partnerUserRef) : null,
    keyCount: keys.length,
    keys,
  };
}

export function summarizePushTokenUserLog(userId: string | undefined) {
  return {
    userIdHash: typeof userId === 'string' && userId.length > 0 ? hashLogIdentifier(userId) : null,
  };
}

export function summarizePushTokenRegistrationLog(input: {
  currentUserId?: string | undefined;
  platform?: string | undefined;
  pushToken?: string | undefined;
  requestedUserId?: string | undefined;
  tokenType?: string | undefined;
}) {
  return {
    currentUserIdHash: summarizePushTokenUserLog(input.currentUserId).userIdHash,
    requestedUserIdHash: summarizePushTokenUserLog(input.requestedUserId).userIdHash,
    sameUser: !!input.currentUserId && !!input.requestedUserId && input.currentUserId === input.requestedUserId,
    platform: input.platform,
    tokenType: input.tokenType,
    hasToken: typeof input.pushToken === 'string' && input.pushToken.length > 0,
    tokenLength: input.pushToken?.length || 0,
  };
}

export function summarizeErrorLog(error: unknown) {
  if (error instanceof Error) {
    return {
      name: error.name || 'Error',
    };
  }

  return {
    name: typeof error,
  };
}

function hashLogIdentifier(value: string) {
  return createHash('sha256').update(value).digest('hex').slice(0, 16);
}
