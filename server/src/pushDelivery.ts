import { importPKCS8, SignJWT } from 'jose';

export type PushPlatform = 'ios' | 'android';

export const MAX_PUSH_TOKENS_PER_USER = 10;

export type PushTokenRecord = {
  token: string;
  platform: PushPlatform | string;
  tokenType: 'native';
  updatedAt: number;
};

export function isValidNativePushToken(platform: PushPlatform, token: string): boolean {
  if (platform === 'ios') {
    return /^[a-fA-F0-9]{64,200}$/.test(token);
  }
  return token.length >= 20 && token.length <= 4096 && /^[A-Za-z0-9:_-]+$/.test(token);
}

export function parseStoredPushTokens(raw: string): PushTokenRecord[] {
  const parsed = JSON.parse(raw) as PushTokenRecord | PushTokenRecord[];
  if (Array.isArray(parsed)) {
    return parsed.filter((item) => item && typeof item.token === 'string' && item.token.length > 0);
  }
  if (parsed && typeof parsed.token === 'string' && parsed.token.length > 0) {
    return [parsed];
  }
  return [];
}

export function upsertPushTokenRecord(
  existing: PushTokenRecord[],
  record: PushTokenRecord,
  maxTokens: number = MAX_PUSH_TOKENS_PER_USER,
): PushTokenRecord[] {
  const filtered = existing.filter(
    (item) => !(item.platform === record.platform && item.token === record.token),
  );
  filtered.unshift(record);
  return filtered.slice(0, maxTokens);
}

export type ApnsProvider = {
  send(notification: unknown, token: string): Promise<{ sent?: unknown[]; failed?: unknown[] }>;
  shutdown?(): void;
};

export type FcmProvider = {
  send(input: PushNotificationInput, token: string): Promise<void>;
  shutdown?(): void;
};

export type PushNotificationInput = {
  title: string;
  body: string;
  data: Record<string, string | undefined>;
  category?: string;
  collapseId?: string;
};

type PushDeliveryDeps = {
  apnProvider?: ApnsProvider | null | undefined;
  fcmProvider?: FcmProvider | null | undefined;
  createApnsNotification?: ((input: PushNotificationInput) => unknown) | undefined;
};

export class PushDeliveryConfigurationError extends Error {
  constructor(message: string) {
    super(message);
    this.name = 'PushDeliveryConfigurationError';
  }
}

function hasApnsConfig(env: Record<string, string | undefined>) {
  return !!(env.APNS_KEY_ID?.trim() && env.APNS_TEAM_ID?.trim() && env.APNS_KEY?.trim());
}

function hasPartialApnsConfig(env: Record<string, string | undefined>) {
  return !!(env.APNS_KEY_ID?.trim() || env.APNS_TEAM_ID?.trim() || env.APNS_KEY?.trim());
}

function hasFcmConfig(env: Record<string, string | undefined>) {
  return !!(env.FCM_PROJECT_ID?.trim() && env.FCM_CLIENT_EMAIL?.trim() && env.FCM_PRIVATE_KEY?.trim());
}

function hasPartialFcmConfig(env: Record<string, string | undefined>) {
  return !!(env.FCM_PROJECT_ID?.trim() || env.FCM_CLIENT_EMAIL?.trim() || env.FCM_PRIVATE_KEY?.trim());
}

export function resolveApnsProductionMode(
  env: Record<string, string | undefined>,
  releaseRuntime: boolean,
): boolean {
  const override = env.APNS_PRODUCTION?.trim().toLowerCase();
  if (override === 'true' || override === '1') {
    return true;
  }
  if (override === 'false' || override === '0') {
    return false;
  }
  return releaseRuntime;
}

export async function createApnsProviderFromEnv(
  env: Record<string, string | undefined>,
  releaseRuntime: boolean,
): Promise<ApnsProvider | null> {
  if (!hasApnsConfig(env)) {
    if (releaseRuntime || hasPartialApnsConfig(env)) {
      throw new PushDeliveryConfigurationError('APNS_KEY_ID, APNS_TEAM_ID, and APNS_KEY are required for native iOS push.');
    }

    console.log('ℹ️ APNs is not configured in local dev.');
    return null;
  }

  try {
    const apn = await import('@parse/node-apn');
    const apnsKey = env.APNS_KEY!.replace(/\\n/g, '\n');
    const production = resolveApnsProductionMode(env, releaseRuntime);

    const provider = new apn.Provider({
      token: {
        key: apnsKey,
        keyId: env.APNS_KEY_ID!,
        teamId: env.APNS_TEAM_ID!,
      },
      production,
    });

    console.log(`✅ Direct APNs delivery configured (${production ? 'production' : 'sandbox'}).`);
    return provider;
  } catch (error) {
    const message = error instanceof Error ? error.message : 'APNs provider could not be initialized.';
    throw new PushDeliveryConfigurationError(`APNs provider could not be initialized: ${message}`);
  }
}

const FCM_OAUTH_SCOPE = 'https://www.googleapis.com/auth/firebase.messaging';
const DEFAULT_OAUTH_TOKEN_URL = 'https://oauth2.googleapis.com/token';

export type FcmHttpClientOptions = {
  projectId: string;
  clientEmail: string;
  privateKeyPem: string;
  fetchImpl?: typeof fetch;
  tokenUrl?: string;
  fcmBaseUrl?: string;
  nowMs?: () => number;
};

/**
 * Direct zero-SDK FCM HTTP v1 provider using `jose` RS256 service-account JWTs
 * and standard HTTPS `fetch` — no `firebase-admin` dependency required.
 */
export async function createFcmHttpV1Provider(options: FcmHttpClientOptions): Promise<FcmProvider> {
  const fetchImpl = options.fetchImpl ?? fetch;
  const tokenUrl = options.tokenUrl ?? DEFAULT_OAUTH_TOKEN_URL;
  const fcmBaseUrl = (options.fcmBaseUrl ?? 'https://fcm.googleapis.com').replace(/\/+$/, '');
  const nowMs = options.nowMs ?? (() => Date.now());
  const normalizedPem = options.privateKeyPem.replace(/\\n/g, '\n').trim();
  const signingKey = await importPKCS8(normalizedPem, 'RS256');

  let cachedAccessToken: { token: string; expiresAtMs: number } | null = null;

  async function getAccessToken(): Promise<string> {
    const now = nowMs();
    if (cachedAccessToken && cachedAccessToken.expiresAtMs - 60_000 > now) {
      return cachedAccessToken.token;
    }

    const iat = Math.floor(now / 1000);
    const assertion = await new SignJWT({ scope: FCM_OAUTH_SCOPE })
      .setProtectedHeader({ alg: 'RS256', typ: 'JWT' })
      .setIssuer(options.clientEmail)
      .setSubject(options.clientEmail)
      .setAudience(tokenUrl)
      .setIssuedAt(iat)
      .setExpirationTime(iat + 3600)
      .sign(signingKey);

    const tokenResp = await fetchImpl(tokenUrl, {
      method: 'POST',
      headers: { 'content-type': 'application/x-www-form-urlencoded' },
      body: new URLSearchParams({
        grant_type: 'urn:ietf:params:oauth:grant-type:jwt-bearer',
        assertion,
      }).toString(),
    });

    if (!tokenResp.ok) {
      throw new Error(`FCM OAuth token exchange failed (${tokenResp.status}).`);
    }

    const body = (await tokenResp.json()) as { access_token?: string; expires_in?: number };
    if (!body.access_token) {
      throw new Error('FCM OAuth response did not include access_token.');
    }

    const expiresInSec = typeof body.expires_in === 'number' && body.expires_in > 60 ? body.expires_in : 3600;
    cachedAccessToken = {
      token: body.access_token,
      expiresAtMs: now + expiresInSec * 1000,
    };
    return body.access_token;
  }

  return {
    async send(input: PushNotificationInput, token: string): Promise<void> {
      const accessToken = await getAccessToken();
      const stringData: Record<string, string> = {};
      for (const [k, v] of Object.entries(input.data)) {
        if (typeof v === 'string') {
          stringData[k] = v;
        }
      }
      if (input.category) {
        stringData.category = input.category;
      }

      const channelId = input.category === 'payment_request' ? 'regents_approvals' : 'regents_live_activity';
      const payload = {
        message: {
          token,
          notification: {
            title: input.title,
            body: input.body,
          },
          data: stringData,
          android: {
            priority: 'HIGH',
            ...(input.collapseId ? { collapse_key: input.collapseId } : {}),
            notification: {
              channel_id: channelId,
              sound: 'default',
            },
          },
        },
      };

      const endpoint = `${fcmBaseUrl}/v1/projects/${encodeURIComponent(options.projectId)}/messages:send`;
      const response = await fetchImpl(endpoint, {
        method: 'POST',
        headers: {
          authorization: `Bearer ${accessToken}`,
          'content-type': 'application/json',
        },
        body: JSON.stringify(payload),
      });

      if (!response.ok) {
        throw new Error(`FCM rejected the notification (${response.status}).`);
      }
    },
  };
}

/**
 * Initializes direct FCM HTTP v1 delivery when `FCM_PROJECT_ID`, `FCM_CLIENT_EMAIL`,
 * and `FCM_PRIVATE_KEY` are set. Unlike APNs, Android push is optional in existing
 * iOS-only deployments until FCM credentials are provisioned, but fails closed on
 * partial configuration.
 */
export async function createFcmProviderFromEnv(
  env: Record<string, string | undefined>,
): Promise<FcmProvider | null> {
  if (!hasFcmConfig(env)) {
    if (hasPartialFcmConfig(env)) {
      throw new PushDeliveryConfigurationError(
        'FCM_PROJECT_ID, FCM_CLIENT_EMAIL, and FCM_PRIVATE_KEY are all required for native Android push.',
      );
    }

    console.log('ℹ️ FCM HTTP v1 is not configured; Android native push delivery is disabled.');
    return null;
  }

  try {
    const provider = await createFcmHttpV1Provider({
      projectId: env.FCM_PROJECT_ID!.trim(),
      clientEmail: env.FCM_CLIENT_EMAIL!.trim(),
      privateKeyPem: env.FCM_PRIVATE_KEY!,
    });
    console.log('✅ Direct FCM HTTP v1 Android push delivery configured.');
    return provider;
  } catch (error) {
    const message = error instanceof Error ? error.message : 'FCM provider could not be initialized.';
    throw new PushDeliveryConfigurationError(`FCM provider could not be initialized: ${message}`);
  }
}

async function createDefaultApnsNotification(input: PushNotificationInput) {
  const apn = await import('@parse/node-apn');
  return new apn.Notification({
    alert: { title: input.title, body: input.body },
    topic: 'com.regentslabs.mobile',
    sound: 'default',
    payload: { body: input.data },
    category: input.category,
    ...(input.collapseId ? { collapseId: input.collapseId } : {}),
  });
}

export async function sendPushNotification(
  tokenData: PushTokenRecord,
  input: PushNotificationInput,
  deps: PushDeliveryDeps = {},
) {
  if (tokenData.tokenType !== 'native' || (tokenData.platform !== 'ios' && tokenData.platform !== 'android')) {
    throw new PushDeliveryConfigurationError(
      'Native push delivery is only configured for native iOS (APNs) and Android (FCM) tokens.',
    );
  }

  if (tokenData.platform === 'android') {
    if (!deps.fcmProvider) {
      throw new PushDeliveryConfigurationError('FCM HTTP v1 is required before native Android push tokens can be delivered.');
    }
    await deps.fcmProvider.send(input, tokenData.token);
    return;
  }

  if (!deps.apnProvider) {
    throw new PushDeliveryConfigurationError('APNs is required before native iOS push tokens can be delivered.');
  }

  const notification = deps.createApnsNotification
    ? deps.createApnsNotification(input)
    : await createDefaultApnsNotification(input);
  const result = await deps.apnProvider.send(notification, tokenData.token);

  if (result.failed && result.failed.length > 0) {
    throw new Error('APNs rejected the notification.');
  }
}

export async function sendPushToUserDevices(
  tokens: PushTokenRecord[],
  input: PushNotificationInput,
  deps: PushDeliveryDeps = {},
): Promise<{ delivered: number; failed: number }> {
  const results = await Promise.allSettled(
    tokens.map((record) => sendPushNotification(record, input, deps)),
  );
  let delivered = 0;
  let failed = 0;
  for (const outcome of results) {
    if (outcome.status === 'fulfilled') delivered += 1;
    else failed += 1;
  }
  return { delivered, failed };
}
