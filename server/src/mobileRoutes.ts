import { Router, type Request } from 'express';
import type { Address } from 'viem';
import { z } from 'zod';

import { MAX_PORTFOLIO_WALLETS, readBasePortfolio, type BasePortfolioReader } from './basePortfolio.js';
import { sendError } from './httpResponses.js';

const evmAddressSchema = z.string().regex(/^0x[a-fA-F0-9]{40}$/);

const portfolioQuerySchema = z
  .string()
  .transform((value) => value.split(','))
  .pipe(z.array(evmAddressSchema.transform((value) => value as Address)).min(1).max(MAX_PORTFOLIO_WALLETS));

function queryValue(req: Request, name: string) {
  const rawValue = req.query[name];
  if (typeof rawValue === 'string') {
    return rawValue;
  }

  const requestUrl = req.originalUrl || req.url;
  return new URL(requestUrl, 'http://localhost').searchParams.get(name) || undefined;
}

/**
 * Wallet holdings on Base read via a single Multicall3 eth_call.
 */
export function createMobileRoutes(input?: { readPortfolio?: BasePortfolioReader }) {
  const router = Router();
  const readPortfolio = input?.readPortfolio || readBasePortfolio;

  router.get('/mobile/portfolio', async (req, res) => {
    const parsed = portfolioQuerySchema.safeParse(queryValue(req, 'wallets'));
    if (!parsed.success) {
      return sendError(
        res,
        400,
        'BadRequest',
        `Choose between 1 and ${MAX_PORTFOLIO_WALLETS} valid wallet addresses.`,
      );
    }

    const result = await readPortfolio(parsed.data);
    if (result.kind === 'missing_rpc') {
      console.error(`❌ [PORTFOLIO] ${result.requiredEnv} is not set; balances are unavailable.`);
      return sendError(res, 503, 'BaseRpcMissing', 'Balances are unavailable right now.');
    }
    if (result.kind === 'rpc_error') {
      console.error('❌ [PORTFOLIO] Base read failed:', { name: result.name });
      return sendError(res, 502, 'BaseRpcError', 'Balances could not be read from Base right now.');
    }

    return res.json({ portfolio: result.portfolio });
  });

  return router;
}
