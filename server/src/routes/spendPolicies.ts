import { Router, type Request, type Response } from 'express';

import { sendError } from '../httpResponses.js';
import {
  SpendPolicyLimitError,
  spendPolicyUpsertSchema,
  type SpendPolicyStore,
} from '../spendPolicies.js';

function currentUserId(req: Request, res: Response) {
  if (req.userId) {
    return req.userId;
  }
  sendError(res, 401, 'Unauthorized', 'Sign in to manage your spend policies.');
  return null;
}

export function createSpendPolicyRoutes(input: { store: SpendPolicyStore }) {
  const router = Router();

  router.get('/mobile/spend-policies', async (req, res) => {
    res.setHeader('Cache-Control', 'private, no-store');
    const userId = currentUserId(req, res);
    if (!userId) {
      return;
    }

    const policies = await input.store.list(userId);
    return res.json({ policies });
  });

  router.put('/mobile/spend-policies', async (req, res) => {
    res.setHeader('Cache-Control', 'private, no-store');
    const userId = currentUserId(req, res);
    if (!userId) {
      return;
    }

    const parsed = spendPolicyUpsertSchema.safeParse(req.body);
    if (!parsed.success) {
      return sendError(
        res,
        400,
        'BadRequest',
        'Provide a valid subjectId, subjectName, subjectKind ("agent" or "cloak_mac"), micro-USDC limits, and isPaused flag.',
      );
    }

    try {
      const policy = await input.store.upsert(userId, parsed.data);
      return res.json({ policy });
    } catch (error) {
      if (error instanceof SpendPolicyLimitError) {
        return sendError(res, 409, 'SpendPolicyLimitReached', error.message);
      }
      throw error;
    }
  });

  return router;
}
