import { CdpClient, type EndUser } from '@coinbase/cdp-sdk';
import type { Address } from 'viem';

import { CoinbaseConfigurationError, requireCoinbaseApiCredentials } from './security.js';

/**
 * The signed-in person's own phone wallet, as Coinbase reports it.
 *
 * The app opens its Coinbase wallet with a sign-in token this server issues
 * for the person's user id, so the Coinbase end user behind a wallet access
 * token carries that id as its sign-in subject. The wallet is the person's
 * own only when that subject is the signed-in user.
 *
 * Coinbase answers 401 when the wallet access token is invalid or expired
 * (and also when this server's own API key is refused, which its message
 * tells apart for whoever reads the log), and 404 when no end user matches.
 */

export type WalletOwner = Pick<EndUser, 'authenticationMethods' | 'evmSmartAccounts'>;

/** Asks Coinbase who a wallet access token belongs to; throws when it cannot say. */
export type WalletAccessTokenValidator = (accessToken: string) => Promise<WalletOwner>;

export type PhoneWalletRead =
  | { kind: 'wallet'; walletAddress: Address }
  | { kind: 'not_yours' }
  | { kind: 'sign_in_ended'; coinbaseMessage: string }
  | { kind: 'missing_config' }
  | { kind: 'coinbase_error'; name: string };

let cdpClient: CdpClient | null = null;

export const validateWalletAccessToken: WalletAccessTokenValidator = (accessToken) => {
  cdpClient ??= new CdpClient(requireCoinbaseApiCredentials(process.env));
  return cdpClient.endUser.validateAccessToken({ accessToken });
};

export async function readPhoneWallet(
  userId: string,
  walletAccessToken: string,
  validate: WalletAccessTokenValidator,
): Promise<PhoneWalletRead> {
  let owner: WalletOwner;
  try {
    owner = await validate(walletAccessToken);
  } catch (error) {
    if (error instanceof CoinbaseConfigurationError) {
      return { kind: 'missing_config' };
    }
    // The SDK's API error carries Coinbase's status and message.
    const coinbase =
      error instanceof Error ? (error as Error & { statusCode?: number; errorMessage?: string }) : null;
    if (coinbase?.statusCode === 401) {
      return { kind: 'sign_in_ended', coinbaseMessage: coinbase.errorMessage ?? coinbase.message };
    }
    if (coinbase?.statusCode === 404) {
      return { kind: 'not_yours' };
    }
    return { kind: 'coinbase_error', name: coinbase?.name ?? typeof error };
  }

  const signedInAsUser = owner.authenticationMethods.some(
    (method) => method.type === 'jwt' && method.sub === userId,
  );
  const walletAddress = owner.evmSmartAccounts[0];
  return signedInAsUser && walletAddress
    ? { kind: 'wallet', walletAddress: walletAddress as Address }
    : { kind: 'not_yours' };
}

const PHONE_WALLET_CACHE_TTL_MS = 60_000;
const MAX_PHONE_WALLET_CACHE_ENTRIES = 500;
const MAX_CDP_DIRECTORY_PAGES = 25;

type PhoneWalletCacheEntry = {
  wallets: string[];
  expiresAt: number;
};

const phoneWalletCache = new Map<string, PhoneWalletCacheEntry>();

export function clearPhoneWalletCacheForTests() {
  phoneWalletCache.clear();
}

function readCachedPhoneWallets(userId: string, nowMs: number): string[] | null {
  const entry = phoneWalletCache.get(userId);
  if (!entry) return null;
  if (entry.expiresAt <= nowMs) {
    phoneWalletCache.delete(userId);
    return null;
  }
  return entry.wallets;
}

function writeCachedPhoneWallets(userId: string, wallets: string[], nowMs: number) {
  if (phoneWalletCache.has(userId)) {
    phoneWalletCache.delete(userId);
  } else if (phoneWalletCache.size >= MAX_PHONE_WALLET_CACHE_ENTRIES) {
    const oldest = phoneWalletCache.keys().next().value;
    if (oldest !== undefined) phoneWalletCache.delete(oldest);
  }
  phoneWalletCache.set(userId, { wallets, expiresAt: nowMs + PHONE_WALLET_CACHE_TTL_MS });
}

// Build 5 supplies no wallet proof token. Resolve its signed-in JWT subject in
// this project's directory instead of trusting a destination from that client.
// Bounded cache + page ceiling prevent repeated full-directory scans per request.
export async function listUserPhoneWallets(userId: string): Promise<string[]> {
  const nowMs = Date.now();
  const cached = readCachedPhoneWallets(userId, nowMs);
  if (cached !== null) {
    return cached;
  }
  cdpClient ??= new CdpClient(requireCoinbaseApiCredentials(process.env));
  let pageToken: string | undefined;
  let pagesRead = 0;
  do {
    const page = await cdpClient.endUser.listEndUsers({ pageSize: 100, ...(pageToken ? { pageToken } : {}) });
    pagesRead += 1;
    const person = page.endUsers.find((user) =>
      user.authenticationMethods.some((auth) => auth.type === 'jwt' && auth.sub === userId),
    );
    if (person) {
      const wallets = [...(person.evmSmartAccounts ?? []), ...(person.evmAccounts ?? [])];
      const unique = Array.from(new Set(wallets.map((w) => w.toLowerCase())));
      writeCachedPhoneWallets(userId, unique, nowMs);
      return unique;
    }
    pageToken = page.nextPageToken;
  } while (pageToken && pagesRead < MAX_CDP_DIRECTORY_PAGES);
  writeCachedPhoneWallets(userId, [], nowMs);
  return [];
}

export async function legacyPhoneWallet(userId: string): Promise<string | undefined> {
  const wallets = await listUserPhoneWallets(userId);
  return wallets[0];
}
