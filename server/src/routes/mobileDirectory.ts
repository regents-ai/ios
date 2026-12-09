import { Router, type Request, type Response } from 'express';
import { z } from 'zod';

import { sendError } from '../httpResponses.js';
import {
  listAgentsForUser,
  MobileAgentsStateError,
  type MobileAgentsDeps,
  type MobileAgentsKv,
} from '../mobileAgents.js';
import type { QrAuthStore } from '../qrAuth.js';
import {
  createSpriteStatusCache,
  extractBridgeErrorCode,
  extractPrivyForwardHeaders,
  fetchBridgeJson,
  isCloudSpriteAwakeStatus,
  resolveBridgeBaseUrl,
  type KeyboardPresenceCache,
  type SpriteStatusCache,
} from '../regentsBridge.js';

export type CloakDirectoryDesktop = {
  deviceId: string;
  platform: string;
  label: string;
  boxPubKeyB64Url: string | null;
  tailscaleOrigin: string | null;
  fingerprint: string | null;
  lastSeenAtUnix: number;
  activeAtKeyboard: boolean;
};

export type CloudSpriteMachine = {
  id: string;
  spriteName: string;
  url: string | null;
  status: string;
  observedAt: string | null;
  wakeOnOpenOnly: boolean;
};

export type DirectorySiwaAgent = {
  id: string;
  name: string;
  harness: string;
  wallet: string;
  lastContactAt: string | null;
};

export type MobileMachineDirectory = {
  privyUserId: string;
  desktopActiveAtKeyboard: boolean;
  cloakDesktops: CloakDirectoryDesktop[];
  cloudSprites: CloudSpriteMachine[];
  siwaAgents: DirectorySiwaAgent[];
};

const machineIdParamsSchema = z.object({
  machineId: z.string().trim().min(1).max(128),
});

const machinePassRequestSchema = z
  .object({
    targetKind: z.enum(['cloak_desktop', 'cloud_sprite']),
    backgroundPoll: z.boolean().optional().default(false),
  })
  .strict();

function currentUserId(req: Request, res: Response) {
  if (req.userId) {
    return req.userId;
  }
  sendError(res, 401, 'Unauthorized', 'Sign in to view your Regents machines and agents.');
  return null;
}

function normalizeDesktop(raw: any): CloakDirectoryDesktop | null {
  if (!raw || typeof raw !== 'object') return null;
  const deviceId = typeof raw.deviceId === 'string' && raw.deviceId.trim() ? raw.deviceId.trim() : null;
  if (!deviceId) return null;
  return {
    deviceId,
    platform: typeof raw.platform === 'string' && raw.platform.trim() ? raw.platform.trim() : 'unknown',
    label: typeof raw.label === 'string' && raw.label.trim() ? raw.label.trim() : 'Cloak Desktop',
    boxPubKeyB64Url: typeof raw.boxPubKeyB64Url === 'string' ? raw.boxPubKeyB64Url : null,
    tailscaleOrigin: typeof raw.tailscaleOrigin === 'string' ? raw.tailscaleOrigin : null,
    fingerprint: typeof raw.fingerprint === 'string' ? raw.fingerprint : null,
    lastSeenAtUnix: typeof raw.lastSeenAtUnix === 'number' && Number.isFinite(raw.lastSeenAtUnix) ? raw.lastSeenAtUnix : 0,
    activeAtKeyboard: raw.activeAtKeyboard === true,
  };
}

function normalizeSprite(raw: any): CloudSpriteMachine | null {
  if (!raw || typeof raw !== 'object') return null;
  const id = raw.id !== undefined && raw.id !== null ? String(raw.id).trim() : '';
  if (!id) return null;
  return {
    id,
    spriteName: typeof raw.spriteName === 'string' ? raw.spriteName : '',
    url: typeof raw.url === 'string' ? raw.url : null,
    status: typeof raw.status === 'string' && raw.status.trim() ? raw.status.trim() : 'stopped',
    observedAt: typeof raw.observedAt === 'string' ? raw.observedAt : null,
    wakeOnOpenOnly: raw.wakeOnOpenOnly !== false,
  };
}

function normalizeUpstreamAgent(raw: any): DirectorySiwaAgent | null {
  if (!raw || typeof raw !== 'object') return null;
  const id = raw.id !== undefined && raw.id !== null ? String(raw.id).trim() : '';
  const wallet = typeof raw.wallet === 'string' ? raw.wallet.trim() : '';
  if (!id || !wallet) return null;
  return {
    id,
    name: typeof raw.name === 'string' && raw.name.trim() ? raw.name.trim() : 'Agent',
    harness: typeof raw.harness === 'string' && raw.harness.trim() ? raw.harness.trim() : 'other',
    wallet,
    lastContactAt: typeof raw.lastContactAt === 'string' ? raw.lastContactAt : null,
  };
}

export function createMobileDirectoryRoutes(input: {
  kv: MobileAgentsKv;
  qrAuthStore?: Pick<QrAuthStore, 'listLinkedDevices'>;
  bridgeBaseUrl?: string | null;
  fetchImpl?: typeof fetch;
  presenceCache?: KeyboardPresenceCache;
  spriteStatusCache?: SpriteStatusCache;
  now?: () => number;
}) {
  const router = Router();
  const agentsDeps: MobileAgentsDeps = { kv: input.kv, ...(input.now ? { now: input.now } : {}) };
  const spriteStatusCache = input.spriteStatusCache ?? createSpriteStatusCache(input.now);

  router.get('/mobile/directory', async (req, res) => {
    res.setHeader('Cache-Control', 'private, no-store');
    const userId = currentUserId(req, res);
    if (!userId) {
      return;
    }

    try {
      const bridgeBaseUrl = resolveBridgeBaseUrl(input.bridgeBaseUrl);
      const forwardHeaders = extractPrivyForwardHeaders(req, userId);

      const [bridgeRes, localAgents, localQrDevices] = await Promise.all([
        bridgeBaseUrl
          ? fetchBridgeJson({
              bridgeBaseUrl,
              path: '/api/v1/cloak/directory',
              method: 'GET',
              headers: forwardHeaders,
              ...(input.fetchImpl ? { fetchImpl: input.fetchImpl } : {}),
            })
          : Promise.resolve(null),
        listAgentsForUser(userId, agentsDeps),
        input.qrAuthStore ? input.qrAuthStore.listLinkedDevices(userId) : Promise.resolve([]),
      ]);

      let desktopActiveAtKeyboard = input.presenceCache?.isActive(userId) ?? false;
      const cloakDesktops: CloakDirectoryDesktop[] = [];
      const cloudSprites: CloudSpriteMachine[] = [];
      const seenDesktopIds = new Set<string>();
      const agentsByWallet = new Map<string, DirectorySiwaAgent>();

      if (bridgeRes?.ok && bridgeRes.body && typeof bridgeRes.body === 'object') {
        const body = bridgeRes.body;
        if (typeof body.desktopActiveAtKeyboard === 'boolean') {
          desktopActiveAtKeyboard = body.desktopActiveAtKeyboard;
          input.presenceCache?.record(userId, desktopActiveAtKeyboard);
        }

        if (Array.isArray(body.cloakDesktops)) {
          for (const rawDesktop of body.cloakDesktops) {
            const desktop = normalizeDesktop(rawDesktop);
            if (desktop && !seenDesktopIds.has(desktop.deviceId)) {
              seenDesktopIds.add(desktop.deviceId);
              cloakDesktops.push(desktop);
            }
          }
        }

        if (Array.isArray(body.cloudSprites)) {
          for (const rawSprite of body.cloudSprites) {
            const sprite = normalizeSprite(rawSprite);
            if (sprite) {
              cloudSprites.push(sprite);
              spriteStatusCache.record(userId, sprite.id, sprite.status);
              if (sprite.spriteName) {
                spriteStatusCache.record(userId, sprite.spriteName, sprite.status);
              }
            }
          }
        }

        if (Array.isArray(body.siwaAgents)) {
          for (const rawAgent of body.siwaAgents) {
            const agent = normalizeUpstreamAgent(rawAgent);
            if (agent) {
              agentsByWallet.set(agent.wallet.toLowerCase(), agent);
            }
          }
        }
      } else {
        // Local dev fallback when bridge is unset or unreachable.
        for (const device of localQrDevices) {
          if (device.kind !== 'cloak_mac' || seenDesktopIds.has(device.id)) continue;
          seenDesktopIds.add(device.id);
          const parsedSeen = device.lastSeenAt ? Date.parse(device.lastSeenAt) : Number.NaN;
          cloakDesktops.push({
            deviceId: device.id,
            platform: 'macos',
            label: device.name,
            boxPubKeyB64Url: null,
            tailscaleOrigin: null,
            fingerprint: null,
            lastSeenAtUnix: Number.isFinite(parsedSeen) ? Math.floor(parsedSeen / 1000) : 0,
            activeAtKeyboard: false,
          });
        }
      }

      // Merge mobileAgentsKv SIWA agents, deduplicated by lowercase wallet address.
      for (const localAgent of localAgents) {
        const key = localAgent.walletAddress.toLowerCase();
        if (!agentsByWallet.has(key)) {
          agentsByWallet.set(key, {
            id: localAgent.id,
            name: localAgent.name,
            harness: localAgent.kind,
            wallet: localAgent.walletAddress,
            lastContactAt: localAgent.createdAt,
          });
        }
      }

      const payload: MobileMachineDirectory = {
        privyUserId: userId,
        desktopActiveAtKeyboard,
        cloakDesktops,
        cloudSprites,
        siwaAgents: Array.from(agentsByWallet.values()),
      };
      return res.json(payload);
    } catch (error) {
      if (error instanceof MobileAgentsStateError) {
        console.error('❌ [DIRECTORY] Stored state could not be read:', { key: error.key, issues: error.issues });
        return sendError(res, 500, 'DirectoryUnavailable', 'Your machine directory could not be read right now.');
      }
      throw error;
    }
  });

  router.post('/mobile/directory/machines/:machineId/pass', async (req, res) => {
    res.setHeader('Cache-Control', 'private, no-store');
    const userId = currentUserId(req, res);
    if (!userId) {
      return;
    }

    const parsedParams = machineIdParamsSchema.safeParse(req.params);
    if (!parsedParams.success) {
      return sendError(res, 400, 'BadRequest', 'Provide a valid machine identifier.');
    }

    const parsedBody = machinePassRequestSchema.safeParse(req.body);
    if (!parsedBody.success) {
      return sendError(
        res,
        400,
        'BadRequest',
        'Provide targetKind ("cloak_desktop" or "cloud_sprite") and optional backgroundPoll boolean.',
      );
    }

    const { machineId } = parsedParams.data;
    const { targetKind, backgroundPoll } = parsedBody.data;

    // Never-wake guard: background polls MUST NEVER wake a sleeping cloud sprite.
    if (targetKind === 'cloud_sprite' && backgroundPoll === true) {
      const cachedStatus = spriteStatusCache.getStatus(userId, machineId);
      if (cachedStatus !== null && !isCloudSpriteAwakeStatus(cachedStatus)) {
        return sendError(
          res,
          409,
          'machine_asleep',
          'Sleeping cloud machine is not woken by background polls.',
        );
      }
    }

    const bridgeBaseUrl = resolveBridgeBaseUrl(input.bridgeBaseUrl);
    if (!bridgeBaseUrl) {
      if (targetKind === 'cloud_sprite' && backgroundPoll === true) {
        return sendError(
          res,
          409,
          'machine_asleep',
          'Sleeping cloud machine is not woken by background polls.',
        );
      }
      return sendError(
        res,
        503,
        'DirectoryBridgeUnconfigured',
        'Machine pass issuance requires REGENTS_BRIDGE_URL.',
      );
    }

    const forwardHeaders = extractPrivyForwardHeaders(req, userId);
    const upstream = await fetchBridgeJson({
      bridgeBaseUrl,
      path: `/api/v1/cloak/directory/machines/${encodeURIComponent(machineId)}/pass`,
      method: 'POST',
      headers: forwardHeaders,
      body: { targetKind, backgroundPoll },
      ...(input.fetchImpl ? { fetchImpl: input.fetchImpl } : {}),
    });

    if (!upstream) {
      return sendError(res, 502, 'DirectoryBridgeUnavailable', 'Unable to reach regents.sh to mint a machine pass.');
    }

    if (upstream.ok && upstream.body && typeof upstream.body === 'object') {
      if (targetKind === 'cloud_sprite' && typeof upstream.body.status === 'string') {
        spriteStatusCache.record(userId, machineId, upstream.body.status);
      }
      return res.status(200).json(upstream.body);
    }

    const upstreamCode = extractBridgeErrorCode(upstream.body);
    if (upstream.status === 409 && upstreamCode === 'machine_asleep') {
      spriteStatusCache.record(userId, machineId, 'sleeping');
      return sendError(
        res,
        409,
        'machine_asleep',
        'Sleeping cloud machine is not woken by background polls.',
      );
    }
    if (upstream.status === 404) {
      return sendError(res, 404, 'MachineNotFound', 'Machine was not found for this account.');
    }
    if (upstream.status === 401) {
      return sendError(res, 401, 'Unauthorized', 'Sign in to mint a machine pass.');
    }
    if (upstream.status === 403) {
      return sendError(res, 403, 'Forbidden', 'You cannot access this machine.');
    }
    if (upstream.status === 400 || upstream.status === 422) {
      return sendError(res, 400, 'BadRequest', 'Provide a valid machine pass request.');
    }

    return sendError(res, 502, 'DirectoryBridgeUnavailable', 'Unable to mint a machine pass right now.');
  });

  return router;
}
