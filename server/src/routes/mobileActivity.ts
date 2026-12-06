import { Router, type Request, type Response } from 'express';
import { z } from 'zod';

import { sendError } from '../httpResponses.js';
import {
  listUnifiedActivity,
  serializeActivityCsv,
  type RefillStore,
} from '../mobileActivity.js';
import { MobileAgentsStateError, type MobileAgentsDeps, type MobileAgentsKv } from '../mobileAgents.js';
import type { RampStore } from '../rampStore.js';

const activityQuerySchema = z.object({
  cursor: z.string().trim().min(1).max(512).optional(),
  limit: z.coerce.number().int().min(1).max(100).default(50),
  format: z.enum(['json', 'csv']).default('json'),
});

function currentUserId(req: Request, res: Response) {
  if (req.userId) {
    return req.userId;
  }
  sendError(res, 401, 'Unauthorized', 'Sign in to view your activity.');
  return null;
}

function parseActivityQuery(req: Request) {
  const requestUrl = req.originalUrl || req.url;
  const searchParams = new URL(requestUrl, 'http://localhost').searchParams;

  const rawCursor = typeof req.query.cursor === 'string' ? req.query.cursor : (searchParams.get('cursor') ?? undefined);
  const rawLimit = typeof req.query.limit === 'string' ? req.query.limit : (searchParams.get('limit') ?? undefined);
  const rawFormat = typeof req.query.format === 'string' ? req.query.format : (searchParams.get('format') ?? undefined);

  return activityQuerySchema.safeParse({
    ...(rawCursor !== undefined ? { cursor: rawCursor } : {}),
    ...(rawLimit !== undefined ? { limit: rawLimit } : {}),
    ...(rawFormat !== undefined ? { format: rawFormat } : {}),
  });
}

export function createMobileActivityRoutes(input: {
  rampStore: Pick<RampStore, 'list'>;
  kv: MobileAgentsKv;
  refillStore: Pick<RefillStore, 'list'>;
  now?: () => number;
}) {
  const router = Router();
  const agentsDeps: MobileAgentsDeps = { kv: input.kv, ...(input.now ? { now: input.now } : {}) };

  router.get('/mobile/activity', async (req, res) => {
    res.setHeader('Cache-Control', 'private, no-store');
    const userId = currentUserId(req, res);
    if (!userId) {
      return;
    }

    const parsed = parseActivityQuery(req);
    if (!parsed.success) {
      return sendError(
        res,
        400,
        'BadRequest',
        'Use a valid limit (1 to 100), optional cursor, and format ("json" or "csv").',
      );
    }

    try {
      const result = await listUnifiedActivity({
        userId,
        rampStore: input.rampStore,
        agentsDeps,
        refillStore: input.refillStore,
        cursor: parsed.data.cursor ?? null,
        limit: parsed.data.limit,
      });

      if (result.kind === 'invalid_cursor') {
        return sendError(res, 400, 'InvalidCursor', 'That activity cursor is not valid.');
      }

      if (parsed.data.format === 'csv') {
        res.setHeader('Content-Type', 'text/csv; charset=utf-8');
        res.setHeader('Content-Disposition', 'attachment; filename="regents-activity.csv"');
        res.setHeader('X-Content-Type-Options', 'nosniff');
        return res.status(200).send(serializeActivityCsv(result.page.items));
      }

      return res.json(result.page);
    } catch (error) {
      if (error instanceof MobileAgentsStateError) {
        console.error('❌ [ACTIVITY] Stored state could not be read:', { key: error.key, issues: error.issues });
        return sendError(res, 500, 'ActivityUnavailable', 'Your activity ledger could not be read right now.');
      }
      throw error;
    }
  });

  return router;
}
