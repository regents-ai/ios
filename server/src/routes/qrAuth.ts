import { Router, type Request, type Response } from 'express';

import { sendError } from '../httpResponses.js';
import {
  approveQrChallengeSchema,
  challengeIdSchema,
  createQrChallengeSchema,
  QrChallengeConflictError,
  type QrAuthStore,
} from '../qrAuth.js';

function currentUserId(req: Request, res: Response) {
  if (req.userId) {
    return req.userId;
  }
  sendError(res, 401, 'Unauthorized', 'Sign in to approve QR authentication challenges.');
  return null;
}

export function createQrAuthRoutes(input: { store: QrAuthStore }) {
  const router = Router();

  router.post('/mobile/qr-auth/challenges', async (req, res) => {
    res.setHeader('Cache-Control', 'private, no-store');
    const userId = currentUserId(req, res);
    if (!userId) {
      return;
    }

    const parsed = createQrChallengeSchema.safeParse(req.body);
    if (!parsed.success) {
      return sendError(res, 400, 'BadRequest', 'Provide a valid QR auth challenge target and origin.');
    }

    // Bind newly initiated challenges to the authenticated owner unless omitted only in trusted code.
    if (parsed.data.ownerUserId && parsed.data.ownerUserId !== userId) {
      return sendError(res, 403, 'Forbidden', 'Cannot create a QR challenge for another user.');
    }

    try {
      const challenge = await input.store.createChallenge({
        ...parsed.data,
        ownerUserId: parsed.data.ownerUserId ?? userId,
      });
      return res.status(201).json({ challenge });
    } catch (error) {
      if (error instanceof QrChallengeConflictError) {
        return sendError(res, 409, 'QrChallengeConflict', 'This QR challenge already exists.');
      }
      throw error;
    }
  });

  router.get('/mobile/qr-auth/:challengeId', async (req, res) => {
    res.setHeader('Cache-Control', 'private, no-store');
    const userId = currentUserId(req, res);
    if (!userId) {
      return;
    }

    const parsedId = challengeIdSchema.safeParse(req.params.challengeId);
    if (!parsedId.success) {
      return sendError(res, 400, 'BadRequest', 'That QR challenge identifier is not valid.');
    }

    const result = await input.store.getChallengeForUser(parsedId.data, userId);
    if (result.kind === 'not_found') {
      return sendError(res, 404, 'QrChallengeNotFound', 'This QR sign-in challenge could not be found.');
    }
    if (result.kind === 'forbidden') {
      return sendError(res, 403, 'Forbidden', 'This QR sign-in challenge belongs to another account.');
    }

    return res.json({ challenge: result.challenge });
  });

  router.post('/mobile/qr-auth/approve', async (req, res) => {
    res.setHeader('Cache-Control', 'private, no-store');
    const userId = currentUserId(req, res);
    if (!userId) {
      return;
    }

    const parsed = approveQrChallengeSchema.safeParse(req.body);
    if (!parsed.success) {
      return sendError(
        res,
        400,
        'BadRequest',
        'Send challengeId, decision ("approve" or "deny"), and biometricVerified.',
      );
    }

    const result = await input.store.decideChallenge(userId, parsed.data);
    switch (result.kind) {
      case 'biometric_required':
        return sendError(
          res,
          403,
          'BiometricVerificationRequired',
          'Confirm with Face ID or Touch ID before approving this sign-in.',
        );
      case 'not_found':
        return sendError(res, 404, 'QrChallengeNotFound', 'This QR sign-in challenge could not be found.');
      case 'forbidden':
        return sendError(res, 403, 'Forbidden', 'This QR sign-in challenge belongs to another account.');
      case 'already_used':
        return sendError(res, 409, 'QrChallengeAlreadyUsed', 'This QR sign-in challenge has already been used.');
      case 'expired':
        return sendError(res, 410, 'QrChallengeExpired', 'This QR sign-in challenge expired. Scan a new QR code.');
      case 'decided':
        return res.json({
          challenge: result.challenge,
          linkedDevice: result.linkedDevice,
        });
    }
  });

  return router;
}
