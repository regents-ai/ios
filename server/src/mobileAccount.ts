import { z } from 'zod';

import {
  compareAndSwapUpdate,
  evmAddressSchema,
  listAgentsForUser,
  parseStored,
  type MobileAgentsDeps,
  type MobileAgentsKv,
} from './mobileAgents.js';
import type { QrAuthStore } from './qrAuth.js';
import { isReleaseRuntime } from './runtime.js';

/**
 * Unified Regents Account identity aggregator.
 *
 * When `REGENTS_BRIDGE_URL` (or `REGENTS_WEB_BASE_URL`) is configured, queries
 * the regents.sh Ash bridge (`GET /api/v1/mobile/account`) using the caller's
 * verified Privy bearer token (+ optional `Privy-Id-Token`) to enrich the
 * unified Regents handle, Keyfleet Key badge, linked wallets, and linked Cloak
 * desktops.
 *
 * Persists surface wallets per `privyUserId` in KV so iOS's Coinbase CDP Smart
 * Account AND Android's Privy Embedded EOA coexist side-by-side alongside web
 * and agent wallets under the same Privy identity.
 */

export const LINKED_WALLET_KINDS = ['smart_account', 'embedded', 'external', 'agent', 'hardware'] as const;
export type LinkedWalletKind = (typeof LINKED_WALLET_KINDS)[number];

export const ACCOUNT_WALLET_KINDS = ['smart_account', 'embedded', 'external'] as const;
export type AccountWalletKind = (typeof ACCOUNT_WALLET_KINDS)[number];

export const ACCOUNT_WALLET_PLATFORMS = ['ios', 'android', 'web', 'desktop'] as const;
export type AccountWalletPlatform = (typeof ACCOUNT_WALLET_PLATFORMS)[number];

export const PAIRED_DEVICE_KINDS = ['iphone', 'cloak_mac', 'agent', 'web'] as const;
export type PairedDeviceKind = (typeof PAIRED_DEVICE_KINDS)[number];

const REGISTERED_WALLETS_KEY_PREFIX = 'regents:mobile-wallets:v1:user:';
const MAX_REGISTERED_WALLETS_PER_USER = 20;

export const registerMobileWalletSchema = z
  .object({
    address: evmAddressSchema,
    kind: z.enum(ACCOUNT_WALLET_KINDS),
    label: z.string().trim().min(1).max(80).optional(),
    platform: z.enum(ACCOUNT_WALLET_PLATFORMS).optional(),
    chainId: z.number().int().positive().optional(),
  })
  .strict();

export type RegisterMobileWalletInput = z.infer<typeof registerMobileWalletSchema>;

const storedRegisteredWalletSchema = z
  .object({
    address: evmAddressSchema,
    kind: z.enum(ACCOUNT_WALLET_KINDS),
    label: z.string().min(1).max(80),
    platform: z.enum(ACCOUNT_WALLET_PLATFORMS).nullable().optional(),
    chainId: z.number().int().positive().default(8453),
    updatedAt: z.string().min(1),
  })
  .strict();

const storedRegisteredWalletListSchema = z.array(storedRegisteredWalletSchema);
export type StoredRegisteredWallet = z.infer<typeof storedRegisteredWalletSchema>;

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
  platform?: string | null;
  tailscaleOrigin?: string | null;
  fingerprint?: string | null;
  boxPubKeyB64Url?: string | null;
  activeAtKeyboard?: boolean;
};

export type RegentsAccountSummary = {
  handle: string;
  displayName: string | null;
  privyUserId: string;
  keyfleetKey: KeyfleetKeyBadge | null;
  primarySmartAccount: string | null;
  activeSignerAddress: string | null;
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

const upstreamPairedDeviceSchema = z.object({
  id: z.string().min(1).optional(),
  deviceId: z.string().min(1).optional(),
  name: z.string().min(1).optional(),
  label: z.string().min(1).optional(),
  kind: z.enum(PAIRED_DEVICE_KINDS).optional(),
  platform: z.string().nullable().optional(),
  tailscaleOrigin: z.string().nullable().optional(),
  fingerprint: z.string().nullable().optional(),
  boxPubKeyB64Url: z.string().nullable().optional(),
  activeAtKeyboard: z.boolean().optional(),
  lastSeenAt: z.string().nullable().optional(),
  pairedAt: z.string().optional(),
});

const upstreamAccountPayloadSchema = z.object({
  account: z.object({
    handle: z.string().trim().min(1),
    displayName: z.string().trim().nullable().optional(),
    privyUserId: z.string().min(1).optional(),
    keyfleetKey: upstreamKeyfleetKeySchema.nullable().optional(),
    primarySmartAccount: evmAddressSchema.nullable().optional(),
    linkedWallets: z.array(upstreamLinkedWalletSchema).optional(),
    pairedDevices: z.array(upstreamPairedDeviceSchema).optional(),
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

export function defaultWalletLabelFor(kind: AccountWalletKind, platform?: AccountWalletPlatform | null): string {
  if (kind === 'smart_account') {
    return 'iOS Smart Account (CDP)';
  }
  if (kind === 'embedded') {
    return platform === 'ios' ? 'iOS Embedded Wallet' : 'Android Embedded Wallet';
  }
  return 'Web Wallet';
}

function normalizeWalletLabel(
  rawLabel: string | undefined,
  kind: LinkedWalletKind,
  platform?: AccountWalletPlatform | null,
): string {
  const trimmed = rawLabel?.trim();
  if (trimmed) {
    const lower = trimmed.toLowerCase();
    if (kind === 'smart_account' && (lower === 'primary smart account' || lower === 'smart account')) {
      return 'iOS Smart Account (CDP)';
    }
    if (kind === 'embedded' && lower === 'embedded wallet') {
      return platform === 'ios' ? 'iOS Embedded Wallet' : 'Android Embedded Wallet';
    }
    if (kind === 'external' && (lower === 'external wallet' || lower === 'primary wallet')) {
      return 'Web Wallet';
    }
    return trimmed;
  }
  if (kind === 'smart_account' || kind === 'embedded' || kind === 'external') {
    return defaultWalletLabelFor(kind, platform);
  }
  return kind === 'hardware' ? 'Hardware Key' : 'Agent Wallet';
}

function registeredWalletsKey(userId: string): string {
  return `${REGISTERED_WALLETS_KEY_PREFIX}${userId}`;
}

export async function listRegisteredWalletsForUser(
  userId: string,
  kv: MobileAgentsKv,
): Promise<StoredRegisteredWallet[]> {
  const key = registeredWalletsKey(userId);
  const raw = await kv.get(key);
  return raw === null ? [] : parseStored(storedRegisteredWalletListSchema, key, raw);
}

export async function upsertRegisteredWalletForUser(
  userId: string,
  input: RegisterMobileWalletInput,
  deps: MobileAgentsDeps,
): Promise<{ wallet: LinkedWalletSummary; wallets: StoredRegisteredWallet[] }> {
  const validated = registerMobileWalletSchema.parse(input);
  const now = deps.now ?? Date.now;
  const nowIso = new Date(now()).toISOString();
  const label = validated.label?.trim() || defaultWalletLabelFor(validated.kind, validated.platform ?? null);
  const chainId = validated.chainId ?? 8453;
  const targetLower = validated.address.toLowerCase();
  const key = registeredWalletsKey(userId);

  const wallets = await compareAndSwapUpdate(
    deps.kv,
    key,
    (raw) => (raw === null ? [] : parseStored(storedRegisteredWalletListSchema, key, raw)),
    (existing) => {
      const nextRecord: StoredRegisteredWallet = {
        address: validated.address,
        kind: validated.kind,
        label,
        platform: validated.platform ?? null,
        chainId,
        updatedAt: nowIso,
      };
      const existingIdx = existing.findIndex((entry) => entry.address.toLowerCase() === targetLower);
      if (existingIdx >= 0) {
        existing.splice(existingIdx, 1);
      }
      existing.unshift(nextRecord);
      if (existing.length > MAX_REGISTERED_WALLETS_PER_USER) {
        existing.length = MAX_REGISTERED_WALLETS_PER_USER;
      }
      return { write: true, result: [...existing] };
    },
  );

  const hasSmartAccount = wallets.some((w) => w.kind === 'smart_account');
  const isPrimary = validated.kind === 'smart_account' || !hasSmartAccount;
  return {
    wallet: {
      address: validated.address,
      label,
      kind: validated.kind,
      chainId,
      isPrimary,
    },
    wallets,
  };
}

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
  hintedWalletKind?: AccountWalletKind | null;
  bridgeBaseUrl?: string | null;
  agentsDeps: MobileAgentsDeps;
  qrAuthStore: QrAuthStore;
  fetchBridge?: RegentsBridgeFetcher;
};

export async function buildUnifiedAccountSummary(input: BuildUnifiedAccountInput): Promise<RegentsAccountSummary> {
  const fetchBridge = input.fetchBridge ?? defaultRegentsBridgeFetcher;
  const bridgeUrl = input.bridgeBaseUrl?.trim() || null;

  const [bridgeAccount, agents, qrDevices, registeredWallets] = await Promise.all([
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
    listRegisteredWalletsForUser(input.userId, input.agentsDeps.kv),
  ]);

  const validHintedWallet =
    input.hintedSmartAccount && evmAddressSchema.safeParse(input.hintedSmartAccount).success
      ? input.hintedSmartAccount
      : null;
  const hintedKind: AccountWalletKind = input.hintedWalletKind ?? 'smart_account';

  const registeredSmartAccount = registeredWallets.find((w) => w.kind === 'smart_account')?.address ?? null;
  const bridgeSmartAccount =
    bridgeAccount?.primarySmartAccount ??
    bridgeAccount?.linkedWallets?.find((w) => w.kind === 'smart_account')?.address ??
    null;

  const primarySmartAccount =
    bridgeSmartAccount ??
    registeredSmartAccount ??
    (validHintedWallet && hintedKind === 'smart_account' ? validHintedWallet : null);

  const activeSignerAddress =
    validHintedWallet ??
    primarySmartAccount ??
    registeredWallets[0]?.address ??
    bridgeAccount?.linkedWallets?.[0]?.address ??
    null;

  const walletMap = new Map<string, LinkedWalletSummary>();
  const primaryLower = primarySmartAccount?.toLowerCase() ?? null;

  const putWallet = (entry: LinkedWalletSummary, preferOverwrite = false) => {
    const key = entry.address.toLowerCase();
    const existing = walletMap.get(key);
    if (!existing || preferOverwrite) {
      walletMap.set(key, {
        ...entry,
        isPrimary: primaryLower ? key === primaryLower : entry.isPrimary,
      });
    }
  };

  if (primarySmartAccount) {
    const matchingRegistered = registeredWallets.find(
      (w) => w.address.toLowerCase() === primarySmartAccount.toLowerCase(),
    );
    const matchingUpstream = bridgeAccount?.linkedWallets?.find(
      (w) => w.address.toLowerCase() === primarySmartAccount.toLowerCase(),
    );
    putWallet({
      address: primarySmartAccount,
      label:
        matchingRegistered?.label ??
        (matchingUpstream ? normalizeWalletLabel(matchingUpstream.label, matchingUpstream.kind) : 'iOS Smart Account (CDP)'),
      kind: matchingRegistered?.kind ?? matchingUpstream?.kind ?? 'smart_account',
      chainId: matchingRegistered?.chainId ?? matchingUpstream?.chainId ?? 8453,
      isPrimary: true,
    });
  }

  // Persisted cross-surface wallets (iOS CDP Smart Account + Android Privy Embedded EOA + Web)
  for (const reg of registeredWallets) {
    putWallet({
      address: reg.address,
      label: reg.label,
      kind: reg.kind,
      chainId: reg.chainId ?? 8453,
      isPrimary: primaryLower ? reg.address.toLowerCase() === primaryLower : reg.kind === 'smart_account',
    });
  }

  // Current caller's hinted wallet (e.g., Android embedded EOA or iOS CDP smart account)
  if (validHintedWallet) {
    putWallet({
      address: validHintedWallet,
      label: defaultWalletLabelFor(hintedKind, hintedKind === 'embedded' ? 'android' : hintedKind === 'smart_account' ? 'ios' : 'web'),
      kind: hintedKind,
      chainId: 8453,
      isPrimary: primaryLower ? validHintedWallet.toLowerCase() === primaryLower : hintedKind === 'smart_account',
    });
  }

  // Upstream regents.sh linked wallets (Web wallets, hardware keys, embedded, etc.)
  for (const upstreamWallet of bridgeAccount?.linkedWallets ?? []) {
    putWallet({
      address: upstreamWallet.address,
      label: normalizeWalletLabel(upstreamWallet.label, upstreamWallet.kind),
      kind: upstreamWallet.kind,
      chainId: upstreamWallet.chainId ?? 8453,
      isPrimary: primaryLower ? upstreamWallet.address.toLowerCase() === primaryLower : upstreamWallet.isPrimary,
    });
  }

  // SIWA paired agent wallets
  for (const agent of agents) {
    putWallet({
      address: agent.walletAddress,
      label: agent.name,
      kind: 'agent',
      chainId: 8453,
      isPrimary: false,
    });
  }

  // Merge paired devices from regents.sh bridge + local QR store + paired agents
  const deviceMap = new Map<string, PairedDeviceSummary>();
  const nowIso = new Date((input.agentsDeps.now ?? Date.now)()).toISOString();

  for (const upstreamDev of bridgeAccount?.pairedDevices ?? []) {
    const id = upstreamDev.id ?? upstreamDev.deviceId;
    if (!id) continue;
    const platform = upstreamDev.platform ?? null;
    const kind: PairedDeviceKind =
      upstreamDev.kind ??
      (platform && ['macos', 'windows', 'linux'].includes(platform.toLowerCase())
        ? 'cloak_mac'
        : platform && ['ios', 'android'].includes(platform.toLowerCase())
          ? 'iphone'
          : 'web');
    deviceMap.set(id, {
      id,
      name: upstreamDev.name ?? upstreamDev.label ?? 'Cloak Desktop',
      kind,
      lastSeenAt: upstreamDev.lastSeenAt ?? null,
      pairedAt: upstreamDev.pairedAt ?? nowIso,
      ...(platform !== null ? { platform } : {}),
      ...(upstreamDev.tailscaleOrigin !== undefined ? { tailscaleOrigin: upstreamDev.tailscaleOrigin } : {}),
      ...(upstreamDev.fingerprint !== undefined ? { fingerprint: upstreamDev.fingerprint } : {}),
      ...(upstreamDev.boxPubKeyB64Url !== undefined ? { boxPubKeyB64Url: upstreamDev.boxPubKeyB64Url } : {}),
      ...(typeof upstreamDev.activeAtKeyboard === 'boolean' ? { activeAtKeyboard: upstreamDev.activeAtKeyboard } : {}),
    });
  }

  for (const device of qrDevices) {
    if (!deviceMap.has(device.id)) {
      deviceMap.set(device.id, {
        id: device.id,
        name: device.name,
        kind: device.kind as PairedDeviceKind,
        lastSeenAt: device.lastSeenAt,
        pairedAt: device.pairedAt,
      });
    }
  }

  for (const agent of agents) {
    if (agent.paired && !deviceMap.has(agent.id)) {
      deviceMap.set(agent.id, {
        id: agent.id,
        name: agent.name,
        kind: 'agent',
        lastSeenAt: null,
        pairedAt: agent.createdAt,
      });
    }
  }

  const pairedDevices = Array.from(deviceMap.values()).sort(
    (a, b) => b.pairedAt.localeCompare(a.pairedAt) || b.id.localeCompare(a.id),
  );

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
    activeSignerAddress,
    linkedWallets: Array.from(walletMap.values()),
    pairedDevices,
    source: bridgeAccount ? 'regents_bridge' : 'local_fallback',
  };
}
