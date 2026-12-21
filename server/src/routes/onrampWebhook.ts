import { Router, type RequestHandler } from 'express';
import { z } from 'zod';

import { sendError } from '../httpResponses.js';
import { recordTransactionWebhookOutcome } from '../metrics.js';
import {
  claimTransactionWebhookEvent,
  markTransactionWebhookEventProcessed,
  parseCanonicalTransactionWebhook,
  releaseTransactionWebhookEventClaim,
  TRANSACTION_WEBHOOK_PROCESSING_LEASE_SECONDS,
} from '../onrampWebhook.js';
import { sendPushToUserDevices } from '../pushDelivery.js';
import type { PushTokenStore } from '../pushTokens.js';
import { applyTransaction, cdpRequest, fetchRampTransaction, guestPartnerRef, type ProviderRequest } from '../rampProvider.js';
import type { RampStore } from '../rampStore.js';
import { requireWebhookSecret, summarizeErrorLog, summarizeWebhookLog } from '../security.js';
import { verifyWebhookSignature } from '../verifyWebhookSignature.js';

export function createOnrampWebhookRoutes(input: {
  webhookRateLimiter: RequestHandler;
  rampStore: RampStore;
  pushTokenStore: PushTokenStore;
  redis: any;
  apnProvider: any;
  fcmProvider: any;
  providerRequest?: ProviderRequest;
}) {
  const router = Router();
  const providerRequest = input.providerRequest ?? cdpRequest;

  router.post('/webhooks/onramp', input.webhookRateLimiter, async (req, res) => {
    const rawBody = Buffer.isBuffer(req.body) ? req.body.toString('utf8') : JSON.stringify(req.body ?? {});

    try {
      const webhookSecret = requireWebhookSecret(process.env.WEBHOOK_SECRET);
      const hook0Signature = req.headers['x-webhook-signature'] ?? req.headers['x-hook0-signature'];

      if (typeof hook0Signature !== 'string' || !hook0Signature.trim()) {
        return sendError(res, 401, 'MissingSignature', 'Webhook signature is required.');
      }

      if (!verifyWebhookSignature(hook0Signature, req.headers, rawBody, webhookSecret)) {
        return sendError(res, 401, 'InvalidSignature', 'Webhook signature is invalid.');
      }
    } catch (error) {
      console.error('❌ [WEBHOOK] Webhook verification is not configured:', summarizeErrorLog(error));
      return sendError(res, 500, 'WebhookVerificationUnavailable', 'Webhook verification is not configured.');
    }

    const parsed = parseCanonicalTransactionWebhook(rawBody);
    if (parsed.kind !== 'ok') {
      return sendError(res, 400, 'BadRequest', 'Webhook body does not match the current onramp webhook contract.');
    }

    const webhook = parsed.webhook;
    console.log('🔔 [WEBHOOK] Received:', summarizeWebhookLog(webhook));

    const webhookClaim = await claimTransactionWebhookEvent(webhook, input.redis);
    if (webhookClaim === 'processed') {
      return res.status(200).json({ received: true, duplicate: true });
    }
    if (webhookClaim === 'processing') {
      res.setHeader('Retry-After', String(TRANSACTION_WEBHOOK_PROCESSING_LEASE_SECONDS));
      return sendError(res, 409, 'WebhookInProgress', 'This webhook event is already being processed. Please retry shortly.');
    }

    try {
      const record = webhook.orderId
        ? await input.rampStore.readOrder(webhook.orderId)
        : webhook.partnerUserRef && z.uuid().safeParse(webhook.partnerUserRef).success
          ? await input.rampStore.read(webhook.partnerUserRef.toLowerCase())
          : undefined;
      if (webhook.orderId && !record && webhook.partnerUserRef?.startsWith('rg-')) {
        throw new Error('Waiting for the corresponding embedded order');
      }
      const terminal = webhook.eventType.endsWith('.success') || webhook.eventType.endsWith('.failed');
      let notifiedStatus: string | undefined;
      if (record) {
        const direction = webhook.eventType.startsWith('onramp.') ? 'buy' : 'sell';
        if (
          record.direction !== direction ||
          (record.providerId && record.providerId !== webhook.transactionId) ||
          (webhook.orderId && webhook.partnerUserRef !== guestPartnerRef(record.owner))
        ) {
          throw new Error('Coinbase transaction does not match this payment');
        }
        const tx = await fetchRampTransaction(providerRequest, record);
        if (!tx || (tx.transaction_id ?? tx.id ?? tx.transactionId ?? tx.orderId) !== webhook.transactionId) {
          throw new Error('Waiting for Coinbase transaction status');
        }
        const next = await input.rampStore.update(record.id, (current) => {
          if (!current) throw new Error('Missing ramp');
          return applyTransaction(current, tx);
        });
        notifiedStatus = next.status;
        if (terminal && !['complete', 'failed', 'expired'].includes(next.status)) {
          throw new Error('Waiting for Coinbase payout status');
        }
      }

      const sendUserPush = async (
        partnerUserRef: string,
        notification: { title: string; body: string; type: string },
      ) => {
        const userTokens = await input.pushTokenStore.readForUser(record?.owner ?? partnerUserRef);
        if (userTokens.length === 0) {
          return;
        }

        await sendPushToUserDevices(
          userTokens,
          {
            title: notification.title,
            body: notification.body,
            ...(record ? { collapseId: record.id } : {}),
            data: {
              transactionId: webhook.transactionId,
              type: notification.type,
              ...(record ? { rampId: record.id } : {}),
            },
          },
          { apnProvider: input.apnProvider, fcmProvider: input.fcmProvider },
        );
      };

      if (terminal && webhook.partnerUserRef && (record || webhook.partnerUserRef.startsWith('did:privy:'))) {
        const sell = webhook.eventType.startsWith('offramp.');
        const success = webhook.eventType.endsWith('.success');
        if (!notifiedStatus || notifiedStatus === (success ? 'complete' : 'failed')) {
          const title = (sell ? 'Cash out' : 'Purchase') + (success ? ' complete' : ' unsuccessful');
          await sendUserPush(webhook.partnerUserRef, {
            title,
            body: 'Open your wallet to see the details.',
            type: (sell ? 'offramp_' : 'onramp_') + (success ? 'complete' : 'failed'),
          });
        }
      }

      await markTransactionWebhookEventProcessed(webhook, input.redis);
      recordTransactionWebhookOutcome(webhook.eventType);
      return res.status(200).json({ received: true });
    } catch (error) {
      await releaseTransactionWebhookEventClaim(webhook, input.redis).catch(() => undefined);
      console.error('❌ [WEBHOOK] Error processing webhook:', summarizeErrorLog(error));
      return sendError(res, 502, 'WebhookProcessingFailed', 'Unable to process this webhook right now.');
    }
  });

  return router;
}
