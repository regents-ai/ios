export type PushTokenRecord = {
  token: string;
  platform: string;
  tokenType: 'native';
  updatedAt: number;
};

export type ApnsProvider = {
  send(notification: unknown, token: string): Promise<{ sent?: unknown[]; failed?: unknown[] }>;
  shutdown?(): void;
};

type PushNotificationInput = {
  title: string;
  body: string;
  data: Record<string, string | undefined>;
  category?: string;
  collapseId?: string;
};

type PushDeliveryDeps = {
  apnProvider?: ApnsProvider | null | undefined;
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

async function createDefaultApnsNotification(input: PushNotificationInput) {
  const apn = await import('@parse/node-apn');
  return new apn.Notification({
    alert: { title: input.title, body: input.body },
    topic: 'com.regentslabs.mobile',
    sound: 'default',
    payload: { body: input.data },
    category: input.category,
    ...(input.collapseId ? {collapseId:input.collapseId} : {}),
  });
}

export async function sendPushNotification(
  tokenData: PushTokenRecord,
  input: PushNotificationInput,
  deps: PushDeliveryDeps = {},
) {
  if (tokenData.platform !== 'ios' || tokenData.tokenType !== 'native') {
    throw new PushDeliveryConfigurationError('Native push delivery is only configured for native iOS APNs tokens.');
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
