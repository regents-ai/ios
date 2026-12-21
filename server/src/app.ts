import { createApp } from './createApp.js';
import { createPostCommitDispatcher } from './postCommitDispatcher.js';
import { createApnsProviderFromEnv, createFcmProviderFromEnv } from './pushDelivery.js';
import { isWalletOwnedByUser } from './routes/balances.js';
import { isReleaseRuntime } from './runtime.js';
import { summarizeErrorLog } from './security.js';
import { assertSiwaReleaseConfig } from './services/siwaHttpVerifier.js';

export { createApp, isWalletOwnedByUser };

const REDIS_CONNECT_ATTEMPTS = 5;
const REDIS_CONNECT_BASE_DELAY_MS = 500;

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

export async function bootstrapApp(env: Record<string, string | undefined> = process.env) {
  const releaseRuntime = isReleaseRuntime(env);
  assertSiwaReleaseConfig(env, releaseRuntime);

  let database: any = null;
  const databaseUrl = env.REDIS_URL;

  if (databaseUrl) {
    const { createClient } = await import('redis');
    const redisClient = createClient({
      url: databaseUrl,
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
  } else if (releaseRuntime) {
    throw new Error('REDIS_URL is required for release server state storage.');
  } else {
    console.log('ℹ️ Using in-memory server state storage (local dev)');
  }

  const apnProvider = await createApnsProviderFromEnv(env, releaseRuntime);
  const fcmProvider = await createFcmProviderFromEnv(env);
  const postCommitDispatcher = createPostCommitDispatcher();

  const app = createApp({
    redis: database,
    apnProvider,
    fcmProvider,
    postCommitDispatcher,
    ...(env.ALLOWED_ORIGINS ? { allowedOrigins: env.ALLOWED_ORIGINS.split(',').filter(Boolean) } : {}),
    ...(env.REGENTS_BRIDGE_URL || env.REGENTS_WEB_BASE_URL
      ? { regentsBridgeUrl: env.REGENTS_BRIDGE_URL ?? env.REGENTS_WEB_BASE_URL! }
      : {}),
  });

  // Graceful shutdown order: drain post-commit pushes BEFORE closing APNs and Redis.
  async function closeAppResources() {
    const drained = await postCommitDispatcher.drain(8_000);
    if (!drained) {
      console.warn('⚠️ [SHUTDOWN] Post-commit dispatcher drain timed out with tasks still active');
    }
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

  return { app, closeAppResources, postCommitDispatcher };
}

const runtime = await bootstrapApp();
export const closeAppResources = runtime.closeAppResources;
export default runtime.app;
