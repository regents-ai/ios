import { Router, type Request, type Response } from 'express';

import { sendError } from '../httpResponses.js';
import {
  buildUnifiedAccountSummary,
  type RegentsBridgeFetcher,
} from '../mobileAccount.js';
import { evmAddressSchema, MobileAgentsStateError, type MobileAgentsDeps, type MobileAgentsKv } from '../mobileAgents.js';
import type { QrAuthStore } from '../qrAuth.js';

function currentUserId(req: Request, res: Response) {
  if (req.userId) {
    return req.userId;
  }
  sendError(res, 401, 'Unauthorized', 'Sign in to view your Regents Account.');
  return null;
}

function queryValue(req: Request, name: string): string | undefined {
  const raw = req.query[name];
  if (typeof raw === 'string') {
    return raw;
  }
  const requestUrl = req.originalUrl || req.url;
  return new URL(requestUrl, 'http://localhost').searchParams.get(name) || undefined;
}

function headerValue(req: Request, name: string): string | undefined {
  const value = req.headers[name.toLowerCase()];
  if (typeof value === 'string' && value.trim()) {
    return value.trim();
  }
  if (Array.isArray(value) && typeof value[0] === 'string' && value[0].trim()) {
    return value[0].trim();
  }
  return undefined;
}

export function createMobileAccountRoutes(input: {
  kv: MobileAgentsKv;
  qrAuthStore: QrAuthStore;
  bridgeBaseUrl?: string | null;
  fetchBridge?: RegentsBridgeFetcher;
  now?: () => number;
}) {
  const router = Router();
  const agentsDeps: MobileAgentsDeps = { kv: input.kv, ...(input.now ? { now: input.now } : {}) };

  router.get('/mobile/account', async (req, res) => {
    res.setHeader('Cache-Control', 'private, no-store');
    const userId = currentUserId(req, res);
    if (!userId) {
      return;
    }

    const queryWallet = queryValue(req, 'walletAddress');
    const headerWallet = headerValue(req, 'x-smart-account-address');
    const rawWalletHint = queryWallet ?? headerWallet;

    if (rawWalletHint !== undefined && !evmAddressSchema.safeParse(rawWalletHint).success) {
      return sendError(res, 400, 'BadRequest', 'Enter a valid Base wallet address.');
    }

    try {
      const bridgeBaseUrl =
        input.bridgeBaseUrl !== undefined
          ? input.bridgeBaseUrl
          : (process.env.REGENTS_BRIDGE_URL ?? process.env.REGENTS_WEB_BASE_URL ?? null);

      const authorizationHeader = headerValue(req, 'authorization');
      const privyIdToken = headerValue(req, 'privy-id-token') ?? headerValue(req, 'x-privy-id-token');

      const account = await buildUnifiedAccountSummary({
        userId,
        ...(authorizationHeader ? { authorizationHeader } : {}),
        ...(privyIdToken ? { privyIdToken } : {}),
        hintedSmartAccount: rawWalletHint ?? null,
        bridgeBaseUrl,
        agentsDeps,
        qrAuthStore: input.qrAuthStore,
        ...(input.fetchBridge ? { fetchBridge: input.fetchBridge } : {}),
      });

      return res.json({ account });
    } catch (error) {
      if (error instanceof MobileAgentsStateError) {
        console.error('❌ [ACCOUNT] Stored state could not be read:', { key: error.key, issues: error.issues });
        return sendError(res, 500, 'AccountUnavailable', 'Your account summary could not be read right now.');
      }
      throw error;
    }
  });

  return router;
}
