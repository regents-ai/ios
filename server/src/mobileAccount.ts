import { z } from 'zod';

import { evmAddressSchema, listAgentsForUser, type MobileAgentsDeps } from './mobileAgents.js';
import type { QrAuthStore } from './qrAuth.js';
import { isReleaseRuntime } from './runtime.js';

/**
 * Unified Regents Account identity aggregator.
 *
 * When `REGENTS_BRIDGE_URL` (or `REGENTS_WEB_BASE_URL`) is configured, queries
 * the regents.sh Ash bridge (`GET /api/v1/mobile/account`) using the caller's
 * verified Privy bearer token (+ optional `Privy-Id-Token`) to enrich the
 * unified Regents handle, Keyfleet Key badge, and linked wallets.
 *
 * When the bridge is not configured (local dev/test) or unavailable, falls back
 * gracefully to local server state (Privy user binding, smart account, paired
 * agents, and QR-linked devices) without breaking mobile UX.
 */

export const LINKED_WALLET_KINDS = ['smart_account', 'embedded', 'external', 'agent', 'hardware'] as const;
export type LinkedWalletKind = (typeof LINKED_WALLET_KINDS)[number];

export const PAIRED_DEVICE_KINDS = ['iphone', 'cloak_mac', 'agent', 'web'] as const;
export type PairedDeviceKind = (typeof PAIRED_DEVICE_KINDS)[number];

export type KeyfleetKeyBadge = {
  id: string;
  label: string;
  verified: boolean;
  fingerprint: string | null;
};

export type LinkedWalletSummary = {
  address: string;
  label: string;
  kind: LinkedWalletKind;
  chainId: number | null;
  isPrimary: boolean;
};

export type PairedDeviceSummary = {
  id: string;
  name: string;
  kind: PairedDeviceKind;
  lastSeenAt: string | null;
  pairedAt: string;
};

export type RegentsAccountSummary = {
  handle: string;
  displayName: string | null;
  privyUserId: string;
  keyfleetKey: KeyfleetKeyBadge | null;
  primarySmartAccount: string | null;
  linkedWallets: LinkedWalletSummary[];
  pairedDevices: PairedDeviceSummary[];
  source: 'regents_bridge' | 'local_fallback';
};

const upstreamKeyfleetKeySchema = z
  .object({
    id: z.string().min(1),
    label: z.string().min(1),
    verified: z.boolean(),
    fingerprint: z.string().nullable().optional(),
  })
  .strict();

const upstreamLinkedWalletSchema = z
  .object({
    address: evmAddressSchema,
    label: z.string().min(1),
    kind: z.enum(LINKED_WALLET_KINDS),
    chainId: z.number().int().positive().nullable().optional(),
    isPrimary: z.boolean(),
  })
  .strict();

const upstreamAccountPayloadSchema = z.object({
  account: z.object({
    handle: z.string().trim().min(1),
    displayName: z.string().trim().nullable().optional(),
    privyUserId: z.string().min(1).optional(),
    keyfleetKey: upstreamKeyfleetKeySchema.nullable().optional(),
    primarySmartAccount: evmAddressSchema.nullable().optional(),
    linkedWallets: z.array(upstreamLinkedWalletSchema).optional(),
  }),
});

export type UpstreamBridgeAccount = z.infer<typeof upstreamAccountPayloadSchema>['account'];

export type RegentsBridgeFetcher = (input: {
  bridgeBaseUrl: string;
  authorizationHeader?: string;
  privyIdToken?: string;
  userId: string;
}) => Promise<UpstreamBridgeAccount | null>;

const BRIDGE_TIMEOUT_MS = 3_000;

export function deriveFallbackHandle(userId: string): string {
  const cleaned = userId
    .replace(/^did:privy:/i, '')
    .toLowerCase()
    .replace(/[^a-z0-9]/g, '');
  const suffix = cleaned.slice(-8) || 'account';
  return `@regent-${suffix}`;
}

export async function defaultRegentsBridgeFetcher(input: {
  bridgeBaseUrl: string;
  authorizationHeader?: string;
  privyIdToken?: string;
  userId: string;
}): Promise<UpstreamBridgeAccount | null> {
  let targetUrl: URL;
  try {
    targetUrl = new URL('/api/v1/mobile/account', input.bridgeBaseUrl);
    if (targetUrl.protocol !== 'https:') {
      if (isReleaseRuntime() || targetUrl.protocol !== 'http:') {
        console.warn('⚠️ [ACCOUNT] Refusing non-HTTPS REGENTS_BRIDGE_URL.');
        return null;
      }
    }
  } catch {
    return null;
  }

  const headers: Record<string, string> = {
    Accept: 'application/json',
    'X-Privy-User-Id': input.userId,
  };
  if (input.authorizationHeader) {
    headers.Authorization = input.authorizationHeader;
  }
  if (input.privyIdToken) {
    headers['Privy-Id-Token'] = input.privyIdToken;
  }

  const controller = new AbortController();
  const timeout = setTimeout(() => controller.abort(), BRIDGE_TIMEOUT_MS);
  try {
    const response = await fetch(targetUrl, {
      method: 'GET',
      headers,
      signal: controller.signal,
    });
    if (!response.ok) {
      return null;
    }
    const json = await response.json();
    const parsed = upstreamAccountPayloadSchema.safeParse(json);
    if (!parsed.success) {
      return null;
    }
    if (parsed.data.account.privyUserId && parsed.data.account.privyUserId !== input.userId) {
      return null;
    }
    return parsed.data.account;
  } catch {
    return null;
  } finally {
    clearTimeout(timeout);
  }
}

export type BuildUnifiedAccountInput = {
  userId: string;
  authorizationHeader?: string;
  privyIdToken?: string;
  hintedSmartAccount?: string | null;
  bridgeBaseUrl?: string | null;
  agentsDeps: MobileAgentsDeps;
  qrAuthStore: QrAuthStore;
  fetchBridge?: RegentsBridgeFetcher;
};

export async function buildUnifiedAccountSummary(input: BuildUnifiedAccountInput): Promise<RegentsAccountSummary> {
  const fetchBridge = input.fetchBridge ?? defaultRegentsBridgeFetcher;
  const bridgeUrl = input.bridgeBaseUrl?.trim() || null;

  const [bridgeAccount, agents, qrDevices] = await Promise.all([
    bridgeUrl
      ? fetchBridge({
          bridgeBaseUrl: bridgeUrl,
          ...(input.authorizationHeader ? { authorizationHeader: input.authorizationHeader } : {}),
          ...(input.privyIdToken ? { privyIdToken: input.privyIdToken } : {}),
          userId: input.userId,
        })
      : Promise.resolve(null),
    listAgentsForUser(input.userId, input.agentsDeps),
    input.qrAuthStore.listLinkedDevices(input.userId),
  ]);

  const primarySmartAccount =
    bridgeAccount?.primarySmartAccount ??
    (input.hintedSmartAccount && evmAddressSchema.safeParse(input.hintedSmartAccount).success
      ? input.hintedSmartAccount
      : null);

  const walletMap = new Map<string, LinkedWalletSummary>();

  if (primarySmartAccount) {
    walletMap.set(primarySmartAccount.toLowerCase(), {
      address: primarySmartAccount,
      label: 'Primary Smart Account',
      kind: 'smart_account',
      chainId: 8453,
      isPrimary: true,
    });
  }

  for (const upstreamWallet of bridgeAccount?.linkedWallets ?? []) {
    const key = upstreamWallet.address.toLowerCase();
    if (!walletMap.has(key)) {
      walletMap.set(key, {
        address: upstreamWallet.address,
        label: upstreamWallet.label,
        kind: upstreamWallet.kind,
        chainId: upstreamWallet.chainId ?? 8453,
        isPrimary: primarySmartAccount ? key === primarySmartAccount.toLowerCase() : upstreamWallet.isPrimary,
      });
    }
  }

  for (const agent of agents) {
    const key = agent.walletAddress.toLowerCase();
    if (!walletMap.has(key)) {
      walletMap.set(key, {
        address: agent.walletAddress,
        label: agent.name,
        kind: 'agent',
        chainId: 8453,
        isPrimary: false,
      });
    }
  }

  const pairedDevices: PairedDeviceSummary[] = [
    ...qrDevices.map((device) => ({
      id: device.id,
      name: device.name,
      kind: device.kind as PairedDeviceKind,
      lastSeenAt: device.lastSeenAt,
      pairedAt: device.pairedAt,
    })),
    ...agents
      .filter((agent) => agent.paired)
      .map((agent) => ({
        id: agent.id,
        name: agent.name,
        kind: 'agent' as const,
        lastSeenAt: null,
        pairedAt: agent.createdAt,
      })),
  ].sort((a, b) => b.pairedAt.localeCompare(a.pairedAt) || b.id.localeCompare(a.id));

  const keyfleetKey: KeyfleetKeyBadge | null = bridgeAccount?.keyfleetKey
    ? {
        id: bridgeAccount.keyfleetKey.id,
        label: bridgeAccount.keyfleetKey.label,
        verified: bridgeAccount.keyfleetKey.verified,
        fingerprint: bridgeAccount.keyfleetKey.fingerprint ?? null,
      }
    : null;

  return {
    handle: bridgeAccount?.handle ?? deriveFallbackHandle(input.userId),
    displayName: bridgeAccount?.displayName ?? null,
    privyUserId: input.userId,
    keyfleetKey,
    primarySmartAccount,
    linkedWallets: Array.from(walletMap.values()),
    pairedDevices,
    source: bridgeAccount ? 'regents_bridge' : 'local_fallback',
  };
}
