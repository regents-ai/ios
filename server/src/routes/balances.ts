import { Router } from 'express';
import { generateJwt } from '@coinbase/cdp-sdk/auth';
import { z } from 'zod';

import { sendError } from '../httpResponses.js';
import {
  CoinbaseConfigurationError,
  requireCoinbaseApiCredentials,
  sanitizeSpotPriceSymbol,
  summarizeCoinbaseErrorResponse,
  summarizeErrorLog,
} from '../security.js';

const MAX_SPOT_PRICE_LOOKUPS = 12;
const UPSTREAM_TIMEOUT_MS = 8_000;
const SPOT_PRICE_CACHE_TTL_MS = 60_000;
const MAX_SPOT_PRICE_CACHE_ENTRIES = 200;

const evmBalanceQuerySchema = z.object({
  address: z.string().regex(/^0x[a-fA-F0-9]{40}$/, 'Invalid EVM address format'),
  network: z.enum(['base', 'base-sepolia']).default('base'),
});

type SpotPriceEntry = {
  price: number;
  expiresAt: number;
};

/**
 * Checks whether `address` belongs to `userId`. Inspects paired agents first
 * (single Redis key lookup) before consulting the CDP phone-wallet directory
 * so agent-balance lookups avoid unnecessary upstream directory scans.
 */
export async function isWalletOwnedByUser(
  userId: string,
  address: string,
  deps: {
    listPhoneWallets: (userId: string) => Promise<string[]>;
    listAgents: (userId: string) => Promise<Array<{ walletAddress: string }>>;
  },
): Promise<boolean> {
  const target = address.toLowerCase();
  const agents = await deps.listAgents(userId);
  if (agents.some((agent) => agent.walletAddress.toLowerCase() === target)) {
    return true;
  }
  const phoneWallets = await deps.listPhoneWallets(userId);
  return phoneWallets.some((w) => w.toLowerCase() === target);
}

export function createBalanceRoutes(input: {
  listPhoneWallets: (userId: string) => Promise<string[]>;
  listAgents: (userId: string) => Promise<Array<{ walletAddress: string }>>;
  fetchImpl?: typeof fetch;
  now?: () => number;
  spotPriceTtlMs?: number;
}) {
  const router = Router();
  const fetchImpl = input.fetchImpl ?? fetch;
  const now = input.now ?? Date.now;
  const spotPriceTtlMs = input.spotPriceTtlMs ?? SPOT_PRICE_CACHE_TTL_MS;
  const spotPriceCache = new Map<string, SpotPriceEntry>();

  function readCachedSpotPrice(symbol: string): number | null {
    const entry = spotPriceCache.get(symbol);
    if (!entry) return null;
    if (entry.expiresAt <= now()) {
      spotPriceCache.delete(symbol);
      return null;
    }
    return entry.price;
  }

  function writeCachedSpotPrice(symbol: string, price: number) {
    if (spotPriceCache.has(symbol)) {
      spotPriceCache.delete(symbol);
    } else if (spotPriceCache.size >= MAX_SPOT_PRICE_CACHE_ENTRIES) {
      const oldest = spotPriceCache.keys().next().value;
      if (oldest !== undefined) spotPriceCache.delete(oldest);
    }
    spotPriceCache.set(symbol, { price, expiresAt: now() + spotPriceTtlMs });
  }

  async function fetchSpotPrice(symbol: string): Promise<number | null> {
    const cached = readCachedSpotPrice(symbol);
    if (cached !== null) return cached;
    try {
      const priceUrl = `https://api.coinbase.com/v2/prices/${encodeURIComponent(symbol)}-USD/spot`;
      const priceResponse = await fetchImpl(priceUrl, {
        signal: AbortSignal.timeout(UPSTREAM_TIMEOUT_MS),
      });
      if (!priceResponse.ok) return null;
      const priceData = (await priceResponse.json()) as { data?: { amount?: string } };
      const parsedPrice = Number.parseFloat(priceData.data?.amount || '0');
      if (!Number.isFinite(parsedPrice) || parsedPrice <= 0) return null;
      writeCachedSpotPrice(symbol, parsedPrice);
      return parsedPrice;
    } catch (error) {
      console.warn('⚠️ [PRICE] Spot price fetch failed:', summarizeErrorLog(error));
      return null;
    }
  }

  router.get('/balances/evm', async (req, res) => {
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
        listPhoneWallets: input.listPhoneWallets,
        listAgents: input.listAgents,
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

      const balancesResponse = await fetchImpl(balancesUrl, {
        method: 'GET',
        headers: { Authorization: `Bearer ${authToken}` },
        signal: AbortSignal.timeout(UPSTREAM_TIMEOUT_MS),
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

      const balancesData = (await balancesResponse.json()) as { balances?: Array<any> };
      const nonZeroBalances = (balancesData.balances || []).filter((b: any) => parseFloat(b.amount?.amount || '0') > 0);

      // Deduplicate symbols per request and cap uncached lookups to MAX_SPOT_PRICE_LOOKUPS.
      const uniqueSymbols: string[] = [];
      const seenSymbols = new Set<string>();
      for (const balance of nonZeroBalances) {
        const safeSymbol = sanitizeSpotPriceSymbol(balance.token?.symbol);
        if (safeSymbol && !seenSymbols.has(safeSymbol) && uniqueSymbols.length < MAX_SPOT_PRICE_LOOKUPS) {
          seenSymbols.add(safeSymbol);
          uniqueSymbols.push(safeSymbol);
        }
      }

      const resolvedPrices = new Map<string, number | null>();
      await Promise.all(
        uniqueSymbols.map(async (symbol) => {
          resolvedPrices.set(symbol, await fetchSpotPrice(symbol));
        }),
      );

      const enrichedBalances = nonZeroBalances.map((balance: any) => {
        const safeSymbol = sanitizeSpotPriceSymbol(balance.token?.symbol);
        const usdPrice = safeSymbol ? (resolvedPrices.get(safeSymbol) ?? null) : null;
        let usdValue: number | null = null;
        if (usdPrice !== null) {
          const tokenAmount = Number.parseFloat(balance.amount?.amount || '0');
          const decimals = Number.parseInt(balance.amount?.decimals || '0', 10);
          if (Number.isFinite(tokenAmount) && Number.isFinite(decimals)) {
            usdValue = (tokenAmount / Math.pow(10, decimals)) * usdPrice;
          }
        }
        return {
          token: balance.token,
          amount: balance.amount,
          usdPrice,
          usdValue,
        };
      });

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

  return router;
}
