import { Router } from 'express';
import { z } from 'zod';

import { sendError } from '../httpResponses.js';
import { mobilePushRegistrationsTotal } from '../metrics.js';
import { isValidNativePushToken, type PushTokenRecord } from '../pushDelivery.js';
import type { PushTokenStore } from '../pushTokens.js';
import {
  summarizeErrorLog,
  summarizePushTokenRegistrationLog,
  summarizePushTokenUserLog,
} from '../security.js';

const pushTokenRequestSchema = z
  .object({
    userId: z.string().min(1).max(200),
    pushToken: z.string().trim().min(1).max(4096),
    platform: z.enum(['ios', 'android']),
    tokenType: z.literal('native'),
  })
  .strict()
  .superRefine((data, ctx) => {
    if (!isValidNativePushToken(data.platform, data.pushToken)) {
      ctx.addIssue({
        code: 'custom',
        path: ['pushToken'],
        message: 'Invalid native push token format for platform.',
      });
    }
  });

export function createPushTokenRoutes(input: {
  store: PushTokenStore;
  storageKind?: 'redis' | 'memory';
}) {
  const router = Router();
  const storageKind = input.storageKind ?? 'memory';

  router.post('/push-tokens', async (req, res) => {
    try {
      const parsedBody = pushTokenRequestSchema.safeParse(req.body);
      if (!parsedBody.success) {
        return sendError(res, 400, 'BadRequest', 'A valid native iOS or Android push token registration is required.');
      }

      const { userId, pushToken, platform, tokenType } = parsedBody.data;
      if (req.userId !== userId) {
        return sendError(res, 403, 'Forbidden', 'Cannot register a push token for another user.');
      }

      const tokenData: PushTokenRecord = {
        token: pushToken,
        platform,
        tokenType,
        updatedAt: Date.now(),
      };

      await input.store.upsertForUser(userId, tokenData);
      console.log(
        `✅ [PUSH] Token stored in ${storageKind === 'redis' ? 'database' : 'memory'} for user:`,
        summarizePushTokenUserLog(userId),
      );
      console.log('✅ [PUSH] Token registered:', summarizePushTokenRegistrationLog({
        currentUserId: req.userId,
        platform: tokenData.platform,
        pushToken: tokenData.token,
        requestedUserId: userId,
        tokenType: tokenData.tokenType,
      }));

      mobilePushRegistrationsTotal.inc();
      return res.json({ success: true });
    } catch (error) {
      console.error('❌ [PUSH] Error:', summarizeErrorLog(error));
      return sendError(res, 500, 'PushTokenStoreFailed', 'Unable to register this device for notifications right now.');
    }
  });

  return router;
}
