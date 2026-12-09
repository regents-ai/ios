import { Router, type Request, type Response } from 'express';
import { z } from 'zod';

import { sendError } from '../httpResponses.js';
import {
  compareAndSwapUpdate,
  MobileAgentsStateError,
  parseStored,
  type MobileAgentsDeps,
  type MobileAgentsKv,
} from '../mobileAgents.js';
import { formatUsdcAmount, listPaymentRequestsForUser } from '../paymentRequests.js';
import type { PushNotificationInput } from '../pushDelivery.js';
import {
  extractBridgeErrorCode,
  extractPrivyForwardHeaders,
  fetchBridgeJson,
  resolveBridgeBaseUrl,
  type KeyboardPresenceCache,
} from '../regentsBridge.js';

export const CLOAK_APPROVAL_CATEGORY = 'cloak_approval';
const LOCAL_INBOX_KEY_PREFIX = 'regents:mobile-inbox:v1:user:';
const MAX_LOCAL_INBOX_ITEMS = 100;

export const CLOAK_APPROVAL_KINDS = [
  'arc_bridge',
  'shielded_withdrawal',
  'spend_cap_override',
  'wallet_transfer',
  'railgun_shielded',
  'privacy_pools_v2',
  'zkapi_credential',
  'pq_frame_tx',
  'secret_tripwire',
  'permission_center',
] as const;

export const INBOX_ITEM_STATUSES = ['pending', 'approved', 'rejected', 'acknowledged', 'expired'] as const;
export type InboxItemStatus = (typeof INBOX_ITEM_STATUSES)[number];

export type MobileInboxItem = {
  id: string;
  kind: 'cloak_approval' | 'siwa_payment_request' | 'keyfleet_routine' | 'techtree_routine' | string;
  approvalKind: string | null;
  externalId: string | null;
  machineId: string | null;
  machineName: string | null;
  title: string;
  summary: string;
  status: InboxItemStatus;
  pushSuppressedReason: string | null;
  metadata?: Record<string, unknown> | undefined;
  expiresAt: string | null;
  createdAt: string;
  updatedAt: string | null;
};

const storedLocalInboxItemSchema = z
  .object({
    id: z.string().min(1),
    kind: z.string().min(1),
    approvalKind: z.string().nullable(),
    externalId: z.string().nullable(),
    machineId: z.string().nullable(),
    machineName: z.string().nullable(),
    title: z.string().min(1),
    summary: z.string(),
    status: z.enum(INBOX_ITEM_STATUSES),
    pushSuppressedReason: z.string().nullable(),
    metadata: z.record(z.string(), z.unknown()).optional(),
    expiresAt: z.string().nullable(),
    createdAt: z.string().min(1),
    updatedAt: z.string().nullable(),
  })
  .strict();

const storedLocalInboxListSchema = z.array(storedLocalInboxItemSchema);

const inboxQuerySchema = z.object({
  status: z.enum(INBOX_ITEM_STATUSES).optional(),
  limit: z.coerce.number().int().min(1).max(100).default(50),
});

const inboxIdParamsSchema = z.object({
  id: z.string().trim().min(1).max(128),
});

const inboxAckBodySchema = z
  .object({
    status: z.enum(['approved', 'rejected', 'acknowledged']),
  })
  .strict();

const cloakApprovalBodySchema = z
  .object({
    approvalId: z.string().trim().min(1).max(128),
    machineId: z.string().trim().min(1).max(128),
    machineName: z.string().trim().min(1).max(120),
    approvalKind: z.enum(CLOAK_APPROVAL_KINDS),
    title: z.string().trim().min(1).max(200),
    summary: z.string().trim().min(1).max(1000),
    desktopActiveAtKeyboard: z.boolean().optional(),
    expiresAt: z.string().datetime().optional(),
  })
  .strict();

export type NotifyInboxPush = (userId: string, notification: PushNotificationInput) => Promise<void>;

function currentUserId(req: Request, res: Response) {
  if (req.userId) {
    return req.userId;
  }
  sendError(res, 401, 'Unauthorized', 'Sign in to access your Regents inbox.');
  return null;
}

function localInboxKey(userId: string): string {
  return `${LOCAL_INBOX_KEY_PREFIX}${userId}`;
}

function applyEffectiveExpiry(item: MobileInboxItem, nowMs: number): MobileInboxItem {
  if (item.status === 'pending' && item.expiresAt) {
    const exp = Date.parse(item.expiresAt);
    if (Number.isFinite(exp) && exp <= nowMs) {
      return { ...item, status: 'expired' };
    }
  }
  return item;
}

function normalizeUpstreamInboxItem(raw: any, nowMs: number): MobileInboxItem | null {
  if (!raw || typeof raw !== 'object') return null;
  const id = raw.id !== undefined && raw.id !== null ? String(raw.id).trim() : '';
  const title = typeof raw.title === 'string' && raw.title.trim() ? raw.title.trim() : '';
  if (!id || !title) return null;

  const rawStatus = typeof raw.status === 'string' ? raw.status : 'pending';
  const status: InboxItemStatus = (INBOX_ITEM_STATUSES as readonly string[]).includes(rawStatus)
    ? (rawStatus as InboxItemStatus)
    : 'pending';

  return applyEffectiveExpiry(
    {
      id,
      kind: typeof raw.kind === 'string' && raw.kind.trim() ? raw.kind.trim() : 'cloak_approval',
      approvalKind: typeof raw.approvalKind === 'string' ? raw.approvalKind : null,
      externalId: typeof raw.externalId === 'string' ? raw.externalId : null,
      machineId: typeof raw.machineId === 'string' ? raw.machineId : null,
      machineName: typeof raw.machineName === 'string' ? raw.machineName : null,
      title,
      summary: typeof raw.summary === 'string' ? raw.summary : '',
      status,
      pushSuppressedReason: typeof raw.pushSuppressedReason === 'string' ? raw.pushSuppressedReason : null,
      ...(raw.metadata && typeof raw.metadata === 'object' && !Array.isArray(raw.metadata)
        ? { metadata: raw.metadata as Record<string, unknown> }
        : {}),
      expiresAt: typeof raw.expiresAt === 'string' ? raw.expiresAt : null,
      createdAt: typeof raw.createdAt === 'string' && raw.createdAt ? raw.createdAt : new Date(nowMs).toISOString(),
      updatedAt: typeof raw.updatedAt === 'string' ? raw.updatedAt : null,
    },
    nowMs,
  );
}

function parseInboxQuery(req: Request) {
  const requestUrl = req.originalUrl || req.url;
  const searchParams = new URL(requestUrl, 'http://localhost').searchParams;
  const rawStatus = typeof req.query.status === 'string' ? req.query.status : (searchParams.get('status') ?? undefined);
  const rawLimit = typeof req.query.limit === 'string' ? req.query.limit : (searchParams.get('limit') ?? undefined);

  return inboxQuerySchema.safeParse({
    ...(rawStatus !== undefined && rawStatus !== '' ? { status: rawStatus } : {}),
    ...(rawLimit !== undefined && rawLimit !== '' ? { limit: rawLimit } : {}),
  });
}

async function readLocalInboxItems(kv: MobileAgentsKv, userId: string): Promise<MobileInboxItem[]> {
  const key = localInboxKey(userId);
  const raw = await kv.get(key);
  return raw === null ? [] : parseStored(storedLocalInboxListSchema, key, raw);
}

async function upsertLocalInboxItem(kv: MobileAgentsKv, userId: string, item: MobileInboxItem): Promise<MobileInboxItem> {
  const key = localInboxKey(userId);
  return compareAndSwapUpdate<MobileInboxItem[], MobileInboxItem>(
    kv,
    key,
    (raw) => (raw === null ? [] : parseStored(storedLocalInboxListSchema, key, raw)),
    (items) => {
      const idx = items.findIndex(
        (existing) =>
          existing.id === item.id ||
          (item.externalId !== null && existing.externalId !== null && existing.externalId === item.externalId),
      );
      if (idx >= 0) {
        const existing = items[idx]!;
        return { write: false, result: existing };
      }
      items.unshift(item);
      if (items.length > MAX_LOCAL_INBOX_ITEMS) {
        items.length = MAX_LOCAL_INBOX_ITEMS;
      }
      return { write: true, result: item };
    },
  );
}

type AckLocalResult =
  | { kind: 'ok'; item: MobileInboxItem }
  | { kind: 'not_found' }
  | { kind: 'already_decided' }
  | { kind: 'expired' };

async function ackLocalInboxItem(
  kv: MobileAgentsKv,
  userId: string,
  id: string,
  nextStatus: 'approved' | 'rejected' | 'acknowledged',
  nowMs: number,
): Promise<AckLocalResult> {
  const key = localInboxKey(userId);
  return compareAndSwapUpdate<MobileInboxItem[], AckLocalResult>(
    kv,
    key,
    (raw) => (raw === null ? [] : parseStored(storedLocalInboxListSchema, key, raw)),
    (items) => {
      const idx = items.findIndex((candidate) => candidate.id === id || candidate.externalId === id);
      if (idx < 0) {
        return { write: false, result: { kind: 'not_found' as const } };
      }
      const current = applyEffectiveExpiry(items[idx]!, nowMs);
      if (current.status === 'expired') {
        items[idx] = current;
        return { write: true, result: { kind: 'expired' as const } };
      }
      if (current.status !== 'pending') {
        return { write: false, result: { kind: 'already_decided' as const } };
      }
      const updated: MobileInboxItem = {
        ...current,
        status: nextStatus,
        updatedAt: new Date(nowMs).toISOString(),
      };
      items[idx] = updated;
      return { write: true, result: { kind: 'ok' as const, item: updated } };
    },
  );
}

export function createMobileInboxRoutes(input: {
  kv: MobileAgentsKv;
  notifyUser: NotifyInboxPush;
  bridgeBaseUrl?: string | null;
  fetchImpl?: typeof fetch;
  presenceCache?: KeyboardPresenceCache;
  now?: () => number;
}) {
  const router = Router();
  const now = input.now ?? Date.now;
  const agentsDeps: MobileAgentsDeps = { kv: input.kv, ...(input.now ? { now: input.now } : {}) };

  router.get('/mobile/inbox', async (req, res) => {
    res.setHeader('Cache-Control', 'private, no-store');
    const userId = currentUserId(req, res);
    if (!userId) {
      return;
    }

    const parsedQuery = parseInboxQuery(req);
    if (!parsedQuery.success) {
      return sendError(res, 400, 'BadRequest', 'Provide a valid optional status filter and limit (1 to 100).');
    }

    const { status: statusFilter, limit } = parsedQuery.data;
    const nowMs = now();

    try {
      const bridgeBaseUrl = resolveBridgeBaseUrl(input.bridgeBaseUrl);
      const forwardHeaders = extractPrivyForwardHeaders(req, userId);

      const bridgeQuery = new URLSearchParams({ limit: String(limit) });
      if (statusFilter) {
        bridgeQuery.set('status', statusFilter);
      }

      const [paymentRequests, localInbox, bridgeRes] = await Promise.all([
        listPaymentRequestsForUser(userId, agentsDeps),
        readLocalInboxItems(input.kv, userId),
        bridgeBaseUrl
          ? fetchBridgeJson({
              bridgeBaseUrl,
              path: `/api/v1/cloak/inbox?${bridgeQuery.toString()}`,
              method: 'GET',
              headers: forwardHeaders,
              ...(input.fetchImpl ? { fetchImpl: input.fetchImpl } : {}),
            })
          : Promise.resolve(null),
      ]);

      let desktopActiveAtKeyboard = input.presenceCache?.isActive(userId) ?? false;
      const merged: MobileInboxItem[] = [];
      const seenIds = new Set<string>();
      const seenExternalIds = new Set<string>();

      const pushUnique = (item: MobileInboxItem) => {
        if (seenIds.has(item.id)) return;
        if (item.externalId && seenExternalIds.has(item.externalId)) return;
        seenIds.add(item.id);
        if (item.externalId) seenExternalIds.add(item.externalId);
        merged.push(item);
      };

      // 1. Upstream regents.sh Cloak approvals & Keyfleet/Techtree routines
      if (bridgeRes?.ok && bridgeRes.body && typeof bridgeRes.body === 'object') {
        if (typeof bridgeRes.body.desktopActiveAtKeyboard === 'boolean') {
          desktopActiveAtKeyboard = bridgeRes.body.desktopActiveAtKeyboard;
          input.presenceCache?.record(userId, desktopActiveAtKeyboard);
        }
        if (Array.isArray(bridgeRes.body.items)) {
          for (const rawItem of bridgeRes.body.items) {
            const normalized = normalizeUpstreamInboxItem(rawItem, nowMs);
            if (normalized) {
              pushUnique(normalized);
            }
          }
        }
      }

      // 2. Local queued Cloak approvals (e.g. posted via POST /mobile/inbox/cloak-approval)
      for (const localItem of localInbox) {
        pushUnique(applyEffectiveExpiry(localItem, nowMs));
      }

      // 3. Local SIWA payment requests from mobileAgentsKv
      for (const pr of paymentRequests) {
        const mappedStatus: InboxItemStatus =
          pr.status === 'waiting' ? 'pending' : pr.status === 'paid' ? 'approved' : 'rejected';
        const formattedAmount = formatUsdcAmount(pr.amountRaw);
        pushUnique({
          id: `pr:${pr.id}`,
          kind: 'siwa_payment_request',
          approvalKind: null,
          externalId: pr.id,
          machineId: pr.agentId,
          machineName: pr.agentName,
          title: `${pr.agentName} requested $${formattedAmount} USDC`,
          summary: pr.note,
          status: mappedStatus,
          pushSuppressedReason: null,
          metadata: {
            paymentRequestId: pr.id,
            agentId: pr.agentId,
            agentName: pr.agentName,
            agentWallet: pr.agentWallet,
            to: pr.to,
            amount: formattedAmount,
            amountRaw: pr.amountRaw,
            txHash: pr.txHash,
          },
          expiresAt: null,
          createdAt: pr.createdAt,
          updatedAt: pr.createdAt,
        });
      }

      const filtered = statusFilter ? merged.filter((item) => item.status === statusFilter) : merged;
      filtered.sort((a, b) => b.createdAt.localeCompare(a.createdAt) || b.id.localeCompare(a.id));

      const items = filtered.slice(0, limit);
      const unreadCount = merged.filter((item) => item.status === 'pending').length;

      return res.json({
        items,
        unreadCount,
        desktopActiveAtKeyboard,
      });
    } catch (error) {
      if (error instanceof MobileAgentsStateError) {
        console.error('❌ [INBOX] Stored state could not be read:', { key: error.key, issues: error.issues });
        return sendError(res, 500, 'InboxUnavailable', 'Your inbox could not be read right now.');
      }
      throw error;
    }
  });

  router.post('/mobile/inbox/:id/ack', async (req, res) => {
    res.setHeader('Cache-Control', 'private, no-store');
    const userId = currentUserId(req, res);
    if (!userId) {
      return;
    }

    const parsedParams = inboxIdParamsSchema.safeParse(req.params);
    if (!parsedParams.success) {
      return sendError(res, 400, 'BadRequest', 'Provide a valid inbox item identifier.');
    }

    const parsedBody = inboxAckBodySchema.safeParse(req.body);
    if (!parsedBody.success) {
      return sendError(res, 400, 'BadRequest', 'Provide status as "approved", "rejected", or "acknowledged".');
    }

    const { id } = parsedParams.data;
    const { status } = parsedBody.data;

    const bridgeBaseUrl = resolveBridgeBaseUrl(input.bridgeBaseUrl);
    const shouldTryLocalFirst = !bridgeBaseUrl || id.startsWith('cloak:');

    if (shouldTryLocalFirst) {
      const localResult = await ackLocalInboxItem(input.kv, userId, id, status, now());
      if (localResult.kind === 'ok') {
        return res.json({ item: localResult.item });
      }
      if (localResult.kind === 'already_decided') {
        return sendError(res, 409, 'InboxItemAlreadyDecided', 'This inbox item has already been decided.');
      }
      if (localResult.kind === 'expired') {
        return sendError(res, 410, 'InboxItemExpired', 'This inbox item has expired.');
      }
      if (!bridgeBaseUrl) {
        return sendError(res, 404, 'InboxItemNotFound', 'This inbox item could not be found.');
      }
    }

    const forwardHeaders = extractPrivyForwardHeaders(req, userId);
    const upstream = await fetchBridgeJson({
      bridgeBaseUrl: bridgeBaseUrl!,
      path: `/api/v1/cloak/inbox/${encodeURIComponent(id)}/ack`,
      method: 'POST',
      headers: forwardHeaders,
      body: { status },
      ...(input.fetchImpl ? { fetchImpl: input.fetchImpl } : {}),
    });

    if (!upstream) {
      return sendError(res, 502, 'InboxBridgeUnavailable', 'Unable to reach regents.sh to update this inbox item.');
    }

    if (upstream.ok && upstream.body && typeof upstream.body === 'object' && upstream.body.item) {
      const normalized = normalizeUpstreamInboxItem(upstream.body.item, now());
      return res.json({ item: normalized ?? upstream.body.item });
    }

    const upstreamCode = extractBridgeErrorCode(upstream.body);
    if (upstream.status === 404) {
      // Fallback: check local KV store if upstream didn't have this item.
      const localResult = await ackLocalInboxItem(input.kv, userId, id, status, now());
      if (localResult.kind === 'ok') {
        return res.json({ item: localResult.item });
      }
      if (localResult.kind === 'already_decided') {
        return sendError(res, 409, 'InboxItemAlreadyDecided', 'This inbox item has already been decided.');
      }
      if (localResult.kind === 'expired') {
        return sendError(res, 410, 'InboxItemExpired', 'This inbox item has expired.');
      }
      return sendError(res, 404, 'InboxItemNotFound', 'This inbox item could not be found.');
    }
    if (upstream.status === 409 || upstreamCode === 'inbox_item_already_decided') {
      return sendError(res, 409, 'InboxItemAlreadyDecided', 'This inbox item has already been decided.');
    }
    if (upstream.status === 410 || upstreamCode === 'inbox_item_expired') {
      return sendError(res, 410, 'InboxItemExpired', 'This inbox item has expired.');
    }
    if (upstream.status === 401) {
      return sendError(res, 401, 'Unauthorized', 'Sign in to update this inbox item.');
    }
    if (upstream.status === 403) {
      return sendError(res, 403, 'Forbidden', 'This inbox item belongs to another account.');
    }

    return sendError(res, 502, 'InboxBridgeUnavailable', 'Unable to update this inbox item right now.');
  });

  router.post('/mobile/inbox/cloak-approval', async (req, res) => {
    res.setHeader('Cache-Control', 'private, no-store');
    const userId = currentUserId(req, res);
    if (!userId) {
      return;
    }

    const parsed = cloakApprovalBodySchema.safeParse(req.body);
    if (!parsed.success) {
      return sendError(
        res,
        400,
        'BadRequest',
        'Provide approvalId, machineId, machineName, approvalKind, title, and summary.',
      );
    }

    const data = parsed.data;
    const nowMs = now();
    const nowIso = new Date(nowMs).toISOString();

    let desktopActiveAtKeyboard: boolean;
    if (typeof data.desktopActiveAtKeyboard === 'boolean') {
      desktopActiveAtKeyboard = data.desktopActiveAtKeyboard;
      input.presenceCache?.record(userId, desktopActiveAtKeyboard);
    } else {
      const bridgeBaseUrl = resolveBridgeBaseUrl(input.bridgeBaseUrl);
      let bridgePresence: boolean | null = null;
      if (bridgeBaseUrl) {
        const forwardHeaders = extractPrivyForwardHeaders(req, userId);
        const probe = await fetchBridgeJson({
          bridgeBaseUrl,
          path: '/api/v1/cloak/inbox?limit=1',
          method: 'GET',
          headers: forwardHeaders,
          ...(input.fetchImpl ? { fetchImpl: input.fetchImpl } : {}),
          timeoutMs: 2_000,
        });
        if (probe?.ok && typeof probe.body?.desktopActiveAtKeyboard === 'boolean') {
          const active: boolean = probe.body.desktopActiveAtKeyboard;
          bridgePresence = active;
          input.presenceCache?.record(userId, active);
        }
      }
      desktopActiveAtKeyboard = bridgePresence ?? input.presenceCache?.isActive(userId) ?? false;
    }

    const pushSuppressedReason = desktopActiveAtKeyboard ? 'desktop_keyboard_active' : null;
    const item = await upsertLocalInboxItem(input.kv, userId, {
      id: `cloak:${data.approvalId}`,
      kind: 'cloak_approval',
      approvalKind: data.approvalKind,
      externalId: data.approvalId,
      machineId: data.machineId,
      machineName: data.machineName,
      title: data.title,
      summary: data.summary,
      status: 'pending',
      pushSuppressedReason,
      metadata: {
        approvalId: data.approvalId,
        approvalKind: data.approvalKind,
        machineId: data.machineId,
        machineName: data.machineName,
      },
      expiresAt: data.expiresAt ?? null,
      createdAt: nowIso,
      updatedAt: nowIso,
    });

    if (desktopActiveAtKeyboard) {
      return res.status(201).json({
        queued: true,
        item,
        pushSuppressed: true,
        pushSuppressedReason: 'desktop_keyboard_active',
      });
    }

    try {
      await input.notifyUser(userId, {
        title: data.title,
        body: data.summary,
        category: CLOAK_APPROVAL_CATEGORY,
        collapseId: data.approvalId,
        data: {
          type: CLOAK_APPROVAL_CATEGORY,
          approvalId: data.approvalId,
          approvalKind: data.approvalKind,
          machineId: data.machineId,
          machineName: data.machineName,
        },
      });
    } catch (error) {
      console.error('❌ [INBOX] Cloak approval push delivery failed:', {
        approvalId: data.approvalId,
        name: error instanceof Error ? error.name : typeof error,
      });
    }

    return res.status(201).json({
      queued: true,
      item,
      pushSuppressed: false,
      pushSuppressedReason: null,
    });
  });

  return router;
}
