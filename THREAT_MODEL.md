# Threat Model — Regents Mobile iOS & Backend (`regents-ai/ios`)

**Status:** Living document
**Scope:** Native SwiftUI iOS client (`RegentsMobile`, `Packages/RegentsKit`, `RegentsWidgets`, `RegentsShare`) and repo-local Node.js/TypeScript backend (`server/`, deployed as `regents-mobile-server` on Fly.io).

This document defines the security boundaries, protected assets, attacker assumptions, active controls, known gaps, and roadmap for `regents-ai/ios`. Any pull request touching security-sensitive code must update this document or explicitly confirm review (`Threat-Model: reviewed`; enforced by `.github/workflows/security-review.yml`).

---

## 1. System Architecture & Trust Boundaries

```text
+-----------------------------------------------------------------------+
| iOS Device (Untrusted Host OS Boundary vs Hardware Root of Trust)     |
|                                                                       |
|  RegentsMobile (SwiftUI) + Extensions (RegentsWidgets, RegentsShare)  |
|   |- Secure Enclave / Keychain (WhenUnlockedThisDeviceOnly)           |
|   |- DCAppAttestService (Hardware App Attest, production env)         |
|   |- RegentsInkling / LookAtMyQuantInkling (On-device MLX Metal LLM)  |
|   |- PrivacyShield (Outbound redaction & secret tripwire)             |
|   |- CloakCompanionTransport (LAN SPKI-pinned TLS / Tailscale HTTPS)  |
|   |- Privy Embedded Wallet & CDP App-to-App Checkout                  |
+------------------+-----------------------------+----------------------+
                   |                             |
       LAN / Tailscale (*.ts.net)            HTTPS (ATS / TLS 1.2+)
                   |                             |
                   v                             v
   +-------------------------------+   +--------------------------------+
   | Paired Cloak Desktop Companion|   | regents-mobile-server (Fly.io) |
   |  - /v1/pair, /v1/device       |   |  - Node 24 non-root (setpriv)  |
   |  - /v1/control/*, /v1/wallets |   |  - Privy JWT auth middleware   |
   |  - /v1/approvals (BindingV3)  |   |  - SIWA /agent/* HTTP verifier |
   |  - /v1/wallets/aztec/handoffs |   |  - QR auth (Redis Lua CAS)     |
   |  - .cloakvault Guardian sync  |   |  - Coinbase CDP proxy & hooks  |
   +-------------------------------+   |  - Direct APNs & FCM HTTP v1   |
                                       |  - Private :9091 /metrics      |
                                       +--------+---------------+-------+
                                                |               |
                                       HTTPS + Bearer     HTTPS + HMAC/JWT
                                                |               |
                                                v               v
                                      siwa.regents.sh    Privy / Coinbase CDP
                                      & regents.sh       / APNs / FCM / Base RPC
```

### Trust Boundaries
1. **Device hardware vs. app sandbox:** Private keys for remote Cloak approvals live in the Apple Secure Enclave when available; Keychain items are restricted to `kSecAttrAccessibleWhenUnlockedThisDeviceOnly` so secrets never leave the device via iCloud Keychain or unencrypted backups.
2. **On-device MLX runtime vs. network:** Local inference models run strictly in-process on Apple Silicon Metal; prompts and tokens never cross a network interface unless the user selects a remote provider under `AllowedConnectionsPolicy.cloudAllowed`.
3. **iPhone vs. local Wi-Fi / Tailscale network (`CloakCompanionTransport`):** Local Wi-Fi is treated as an active attacker network (MITM, Bonjour/mDNS spoofing, redirect hijacking).
4. **Public internet vs. `regents-mobile-server`:** All public requests terminate TLS at Fly.io (`force_https = true`) and are untrusted until verified via Privy JWT (`validateAccessToken`), SIWA HTTP signature (`verifySignedAgentRequest`), or Coinbase HMAC webhook signature (`verifyWebhookSignature`).
5. **App bundle vs. backend secrets:** `RegentsMobile/Info.plist` and `RegentsMobile/Config/` carry only public configuration (`RegentsAPIBaseURL`, `RegentsPrivyAppID`, `RegentsPrivyClientID`, `RegentsCDPProjectID`, `RegentsWritingOrderHost`). All signing keys, webhook secrets, push credentials, CDP API secrets, and `SIWA_SERVER_KEY` remain exclusively in `server/` Fly runtime secrets.

---

## 2. Protected Assets

| Asset | Storage / Location | Protection Mechanism | Impact if Compromised |
| :--- | :--- | :--- | :--- |
| Cloak remote approval P-256 private key | Secure Enclave (`com.regentslabs.mobile.cloak-approval-signing-key.v1`) | `SecureEnclave.P256.Signing.PrivateKey` (`[.privateKeyUsage]`, `WhenUnlockedThisDeviceOnly`) | Forged `ApprovalBindingV3` approvals for paired desktop actions |
| `.cloakvault` recovery guardian shard | iOS Keychain (`com.regentslabs.mobile.cloak-vault-guardian.v1`) | Integrity check before write; `SecAccessControl` `[.userPresence]` + `WhenUnlockedThisDeviceOnly` | Compromise of one recovery shard toward desktop vault recovery |
| Cloak Companion bearer token & SPKI pin | iOS Keychain (`com.regentslabs.mobile.cloak-companion-endpoint.v2`) | 256-bit random token, `WhenUnlockedThisDeviceOnly` | Unauthorized companion API calls to paired Cloak Desktop |
| Local encrypted chat keys & remote AI API keys | iOS Keychain (`PrivateCloudKeychain`) | Per-history 256-bit symmetric keys + Venice/Boundless keys, `WhenUnlockedThisDeviceOnly` | Exposure of encrypted local chat history or user-supplied AI provider keys |
| App Attest key registration | iOS Keychain (`PrivateCloudKeychain.coinbaseAppRegistration`) | Hardware-bound `DCAppAttestService` key ID per CDP project | Replay/spoofing of Coinbase app-to-app checkout session requests |
| Privy session JWT & embedded wallet | Privy iOS SDK + Keychain | Verified server-side per request (`validateAccessToken`, <=5 min cache) | Account takeover or unauthorized backend API calls |
| Server secrets (`CDP_API_KEY_*`, `WEBHOOK_SECRET`, `SIWA_SERVER_KEY`, APNs/FCM keys, `REDIS_URL`) | Fly.io runtime secrets (`regents-mobile-server`) | Server-only env, never bundled, never logged (SHA-256 identifier hashing) | Financial webhook spoofing, forged agent verification, push abuse |

---

## 3. Threat Actors Considered

- **Local network attacker (coffee-shop / LAN MITM):** Attempts mDNS/Bonjour spoofing (`_cloak-handoff._tcp`), ARP/DNS spoofing, HTTP redirect hijacking, or rogue TLS certificate presentation against `CloakCompanionTransport`.
- **Compromised or malicious remote agent:** Attempts to forge, replay, or tamper with `/agent/*` requests (header smuggling, duplicate proof headers, query-string injection, body tampering, cross-wallet spoofing).
- **Stolen JWT / scripted mobile client:** Attempts to abuse `regents-mobile-server` endpoints, hijack another user's QR sign-in challenge or Coinbase `partnerUserRef`, bypass biometric approval flags, or exhaust rate limits via spoofed `X-Forwarded-For` headers.
- **Supply-chain / model-weight tamperer:** Attempts to substitute poisoned MLX checkpoint files, chat templates, or transitive npm/SwiftPM packages.
- **Physical device thief / backup extractor:** Attempts to extract secrets from iCloud backups, device transfers, or locked-device storage.

---

## 4. Security Controls by Subsystem

### 4.1 iOS Keychain, Secure Enclave & Entitlements
- **Device-only Keychain protection:** Both `PrivateCloudKeychain` (`Packages/RegentsKit/Sources/RegentsPrivateCloud/PrivateCloudKeychain.swift`) and `CloakCompanionKeychain` (`RegentsMobile/Sources/Features/Cloak/CloakCompanionTransport.swift`) store items with `kSecAttrAccessibleWhenUnlockedThisDeviceOnly`. Updates explicitly re-apply device-only accessibility so older items migrate cleanly.
- **Secure Enclave approval signing:** `CloakCompanionKeychain.loadOrCreateApprovalSigningKey()` generates a non-exportable `SecureEnclave.P256.Signing.PrivateKey` (`[.privateKeyUsage]`) on supported hardware (falling back to Keychain software P-256 only where Secure Enclave is unavailable, such as simulators). Every remote approval decision signs either the canonical v3 RFC 8785 JCS exact-effect payload (`v3|<decision>|<jcs-json>`) or legacy canonical payload in ASN.1 DER (`p256-der-base64:`), verified by Cloak Desktop against the X9.63 public key registered during `POST /v1/pair`.
- **Biometric-gated recovery shard:** `.cloakvault` guardian bundles pass `verifyIntegrity()` prior to storage and require `SecAccessControl` `[.userPresence]` on read (`LAContext` prompt off the main thread).
- **Entitlements & Universal Links (`RegentsMobile/RegentsMobile.entitlements`, `RegentsMobile/Info.plist`):**
  - Associated domains are pinned to `applinks:regents.sh`, `applinks:regents-mobile-server.fly.dev`, and `webcredentials:regents.sh` (AASA `367G3Z7G3J.com.regentslabs.mobile`).
  - `com.apple.developer.devicecheck.appattest-environment` is set to `production`.
  - `RegentsMobile/Info.plist` sets `ITSAppUsesNonExemptEncryption = false`, declares only `_cloak-handoff._tcp` for Bonjour, and restricts `LSApplicationQueriesSchemes` to `com.coinbase.cdp.onramp.v2` and `com.coinbase.cdp.onramp`.

### 4.2 Hardware Attestation (`DCAppAttestService`)
- **Current production coverage:** `CoinbaseAppCheckout` (`RegentsMobile/Sources/Features/Wallet/CoinbaseAppCheckout.swift`) requires `DCAppAttestService.shared.isSupported` before enabling Coinbase app-to-app checkout:
  1. Requests a single-use attestation challenge (`coinbaseAppAttestationChallenge`), computes `SHA256(challengeBytes)`, calls `generateKey()` and `attestKey(_:clientDataHash:)`, and registers the attested key with the backend (`registerCoinbaseAppKey`), verifying the returned key ID matches before persisting to `PrivateCloudKeychain`.
  2. For each purchase session, requests a fresh challenge (`coinbaseAppPurchaseChallenge`), generates a hardware assertion (`generateAssertion(_:clientDataHash:)`), and exchanges it for the checkout session URL.
  3. Bounded single-retry recovery handles `AppAttestKeyInvalid` / `DCError.invalidKey` (purging the stale registration) and `AppAttestChallengeExpired`.
- **Expansion roadmap:** Extend `DCAppAttestService` hardware assertions beyond Coinbase checkout to protect sensitive `regents-mobile-server` mutations—specifically `/mobile/account/*`, `/mobile/qr-auth/approve`, `/mobile/spend-policies`, `/push-tokens`, and SIWA-linked mobile agent pairing/approval endpoints—paired with server-side assertion counter verification and replay rejection.

### 4.3 On-Device MLX Inference Privacy Boundary (`RegentsInkling` & `LookAtMyQuantInkling`)
- **Zero-egress local execution:** `InklingEngine` (`Packages/RegentsKit/Sources/RegentsInkling/InklingEngine.swift`) executes quantized Metal/MLX checkpoints (`Inkling-2-Mini-LookAtMyQuant-3.9-5.6GB`, `Nanbeige4.3-3B-MLX-4bit`) directly on device. Prompts, KV caches, and generated tokens remain in device memory and local encrypted chat storage.
- **Cryptographic weight & template pinning:** `InklingPinnedFiles.swift` pins the exact Hugging Face commit revision plus per-file byte count and SHA-256 digest for every `.safetensors`, `.bin`, tokenizer, and `chat_template.jinja` artifact. Unverified or modified files are rejected before loading.
- **Strict Local-Only mode (`AllowedConnectionsPolicy.localOnly`):**
  - Blocks Venice and Boundless remote cloud requests, feedback uploads, POIDH desktop staging, ERC-20 allowance scans, and model downloads (`InklingModelManager` cancels active downloads on transition to `.localOnly`).
  - `CloakCompanionTransport.handleAllowedConnectionsChanged(.localOnly)` unconditionally cancels active Tailscale streaming tasks, downgrades any Tailscale route to `.offline`, clears in-flight Aztec zkTLS handoffs/approvals, and increments async generation tokens so stale responses cannot overwrite live state.
- **Outbound cloud protection:** When `.cloudAllowed` is explicitly selected, `PrivacyShield` scans and redacts secrets/PII before prompts leave the device, and `DirectHTTPSTransport` enforces zero cookies, zero disk cache, no redirects, and a 2 MiB non-stream response ceiling.

### 4.4 `CloakCompanionTransport` (LAN/Tailscale Pairing, Aztec zkTLS & PQC Roadmap)
- **Untrusted mDNS discovery:** Bonjour (`_cloak-handoff._tcp`) is used strictly to discover candidate LAN endpoints. Unauthenticated mDNS TXT records are never trusted for capability flags (`effectiveCapabilities` only honors authenticated `/v1/device` and HMAC-signed `/v1/control/status`).
- **Pairing handshake:** Generates a 256-bit base64url bearer token on-device, submits `POST /v1/pair` with the 5-minute QR invitation and the Secure Enclave P-256 public key, confirms status via `GET /v1/device`, and commits the new pairing only after handshake verification succeeds.
- **SPKI certificate pinning & challenge-nonce verification:**
  - `CloakCompanionSessionDelegate` disables HTTP redirects (`willPerformHTTPRedirection -> nil`) and runs on an ephemeral `URLSession` (no cookies, no cache, no shared credential storage).
  - Tailscale origins (`*.ts.net`) require standard CA-validated HTTPS.
  - Private/local LAN HTTPS origins enforce constant-time X.509 **SPKI SHA-256 pinning** (`CloakSPKIPinVerifier` in `Packages/RegentsKit/Sources/RegentsCore/CloakPinnedTLS.swift`, validating minimal DER length encoding and extracting `TBSCertificate.subjectPublicKeyInfo`). Any certificate mismatch cancels the TLS authentication challenge immediately.
  - Re-discovered LAN endpoints without pinned TLS must pass a fresh 128-bit random nonce probe (`GET /v1/probe?nonce=...` + `X-Cloak-Challenge`) verified via constant-time HMAC-SHA256 (`X-Cloak-Signature`) derived from the paired bearer token before the client adopts the new IP.
- **Aztec / zk.money + Revolut zkTLS preview boundary (`CloakAztecZkTLSModels.swift`):**
  - Strictly allows only preview networks (`aztec-sandbox`, `aztec-testnet`); any mainnet or unknown network name is parsed as `.unsupported` and blocked.
  - Enforces `sha256:<64-lower-hex>` digests for commitments/nullifiers, allowlists only `revolut.me` and `pay.revolut.com` payment hosts, caps decoded proof payloads at `192 KiB` (`256 KiB` encoded), scrubs banking PII locally before transmission, and binds desktop execution via RFC 8785 JCS `ApprovalBindingV3` signed by the Secure Enclave P-256 key.
- **Post-Quantum Cryptography (PQC) companion upgrade roadmap (`X25519+ML-KEM-768`):**
  - **Current state:** LAN companion connections use SPKI-pinned TLS where advertised by desktop (with HMAC-SHA256 response verification and legacy HTTP LAN compatibility) and CA-validated HTTPS over WireGuard-encrypted Tailscale (`*.ts.net`).
  - **Planned hardening:**
    1. Retire cleartext HTTP LAN companion fallback once all supported Cloak Desktop releases serve local TLS by default.
    2. Upgrade both LAN TLS 1.3 transport and application-layer companion pairing to hybrid **`X25519+ML-KEM-768`** (`X25519MLKEM768`) key exchange with ephemeral forward-secret session keys, mitigating harvest-now-decrypt-later eavesdropping on local networks.

### 4.5 `regents-mobile-server` (`server/`)
- **Runtime & HTTP hardening (`app.ts`, `Dockerfile`, `fly.toml`, `.npmrc`):**
  - Node 24 container executes as an unprivileged user (`setpriv` in `docker-entrypoint.sh`); `server/.npmrc` sets `ignore-scripts=true` to block npm lifecycle script execution.
  - Fly.io enforces `force_https = true`; Prometheus `/metrics` is isolated on private port `9091` (unreachable from the public API listener).
  - Release runtimes require `REDIS_URL` and complete APNs config at startup; `x-powered-by` is disabled; every response sets `Content-Security-Policy: default-src 'none'; frame-ancestors 'none'`, `X-Content-Type-Options: nosniff`, `X-Frame-Options: DENY`, `Referrer-Policy: no-referrer`, and `Strict-Transport-Security: max-age=31536000` on HTTPS.
  - Strict CORS allowlist (`ALLOWED_ORIGINS`) rejects unauthorized browser origins with a structured `403` JSON error envelope.
- **Privy session auth (`validateToken.ts`) & rate limiting (`rateLimits.ts`):**
  - All routes outside `/healthz`, `/readyz`, `/.well-known/jwks.json`, `/webhooks/*`, and `/agent/*` require a verified Privy Bearer JWT. Verified tokens are cached in memory for at most 5 minutes (clamped to JWT `exp`, capped at 10,000 entries).
  - `app.set('trust proxy', 1)` pairs with `trustedClientIp` preferring Fly's authoritative `Fly-Client-IP` header over spoofable `X-Forwarded-For`. Authenticated routes rate-limit by verified `userId` (`300/min` read, `60/min` write); public routes (`60/min` read, `10/min` write) and webhooks (`100/min`) limit by trusted client IP, backed by an atomic Redis Lua fixed-window store (`regents:rl:v1:*`) in production so counters persist across deploys and share state across replicas.
- **SIWA signed agent requests (`routes/signedAgentRequest.ts`, `services/siwaHttpVerifier.ts`):**
  - `/agent/*` mounts raw body parsing capped at `4096` bytes (`express.raw`).
  - Rejects requests carrying any query string (`401 unsupported_query`), duplicate proof headers (`401 duplicate_proof`), missing required proof headers (`401 http_headers_missing`), or malformed `Host` headers (`400`).
  - Forwards strictly the pinned contract proof headers (`server/src/siwa/contract.json`), normalized `@authority`, and RFC 9530 `sha-256=:<base64>:` `Content-Digest` of exact received bytes (never the body) to `POST {SIWA_SERVER_URL}/api/shared/siwa/http-verify` with `Authorization: Bearer ${SIWA_SERVER_KEY}` and `x-siwa-audience: regents-mobile` (`5s` timeout). Release runtime (`isReleaseRuntime()`) enforces `SIWA_SERVER_KEY` at startup (`assertSiwaReleaseConfig`) and refuses unsigned verification calls if unset.
  - Refuses all `/agent/*` traffic (`503`) if `SIWA_SERVER_URL` or `SIWA_SERVER_KEY` (release) is missing or the verifier is unreachable/busy; separates replays (`409`) from rejections (`401`); accepts only verified Base (`chainId: 8453`) wallet principals whose address matches `x-agent-wallet-address` and `audience === 'regents-mobile'`.
- **QR Auth & device linking (`qrAuth.ts`, `routes/qrAuth.ts`):**
  - Server mints random 144-bit challenge IDs (`qr_<base64url>`), rejects client-supplied IDs, and restricts `origin` strictly to `https://regents.sh` or `https://*.regents.sh` (no custom port, path, query, fragment, or userinfo).
  - Enforces bounded TTL (`30s`–`600s`, `410` on expiry), owner isolation (`403` across accounts), explicit `biometricVerified: true` on approve (`403 BiometricVerificationRequired`), single-use atomic challenge transitions via Redis Lua CAS (`409 QrChallengeAlreadyUsed`), and atomic CAS linked-device list updates (`addLinkedDevice`).
  - Bridge calls to `regents.sh` refuse non-HTTPS URLs in release runtime, time out after `5s`, validate responses with Zod, and emit `Cache-Control: private, no-store`.
- **Coinbase CDP proxy, balances, push tokens, webhooks, spend policies & secret hygiene (`security.ts`, `verifyWebhookSignature.ts`, `spendPolicies.ts`, `pushTokens.ts`, `postCommitDispatcher.ts`):**
  - `buildCoinbaseProxyRequest` + `validateBuiltProxyTarget` allow only `POST https://api.cdp.coinbase.com/platform/v2/onramp/sessions`, enforce `partnerUserRef === currentUserId`, require idempotency keys, and restrict spot-price token symbols to `/^[A-Z0-9]{1,12}$/` to prevent URL path/query injection.
  - `GET /balances/evm` (`routes/balances.ts`) checks paired agents before querying the bounded/TTL-cached CDP phone-wallet directory (`phoneWallet.ts`), applies `8s` `AbortSignal.timeout` to upstream calls, and caches spot prices with a bounded 60s TTL cache.
  - Push token persistence (`pushTokens.ts`) uses atomic Redis Lua CAS and a bounded LRU local fallback; post-commit agent push notifications dispatch through a bounded `PostCommitDispatcher` drained cleanly on `SIGTERM` before Redis shutdown.
  - Onramp webhooks (`routes/onrampWebhook.ts`) require `WEBHOOK_SECRET`, parse raw JSON bytes, validate `t/h/v1` HMAC-SHA256 signatures with `crypto.timingSafeEqual` within a 300-second replay window (`-60s` clock skew), and deduplicate events with Redis leases. `rampStore.ts` bounds CAS retries (`MAX_CAS_ATTEMPTS = 20`) and prunes owner indexes to 500 entries.
  - Spend policies block paused/exceeded agent payments, record daily spend atomically via Redis CAS, and share cross-language conformance vectors (`contracts/spend-policy-vectors.json`) with Swift `RegentSpendPolicy`.
  - Log summaries (`summarizeWebhookLog`, `summarizePushTokenRegistrationLog`, `summarizeErrorLog`) emit only structural key names and truncated SHA-256 hashes—never raw tokens, addresses, secrets, or error internals.

### 4.6 ATS & TLS (`X25519MLKEM768`) Transport Posture
- **Strict ATS by default:** `RegentsMobile/Info.plist` contains no `NSAppTransportSecurity` relaxation keys (`NSAllowsArbitraryLoads` is absent), so iOS enforces App Transport Security (HTTPS, forward secrecy, SHA-256 certificates, TLS 1.2+) across all public endpoints.
- **Explicit HTTPS TLS 1.3 transport guard:** `DirectHTTPSTransport` (`Packages/RegentsKit/Sources/RegentsPrivateCloud/RemoteTransport.swift`) rejects non-`https` URLs prior to socket creation, disables redirects/cookies/caches, and enforces `.TLSv13` minimum (verified live on `regents-mobile-server.fly.dev`, `api.venice.ai`, and `regents.sh`).
- **Hybrid post-quantum TLS (`X25519MLKEM768`):** iOS 18+ / iOS 26+ Apple TLS 1.3 (`URLSession` / Network.framework) supports hybrid **`X25519MLKEM768`** key agreement automatically against supporting TLS 1.3 endpoints (such as modern Cloudflare / Fly.io edge listeners serving `regents.sh` and `regents-mobile-server.fly.dev`). First-party server endpoints enforce HTTPS (`force_https = true` + HSTS).

---

## 5. Known Gaps & Hardening Roadmap

| Priority | Area | Current Posture | Planned Hardening |
| :--- | :--- | :--- | :--- |
| High | `DCAppAttestService` coverage | Enforced on Coinbase app-to-app checkout only | Require App Attest assertions on `/mobile/account/*`, `/mobile/qr-auth/approve`, `/mobile/spend-policies`, `/push-tokens`, and SIWA-linked mobile agent routes |
| High | `CloakCompanionTransport` PQC & TLS | SPKI-pinned TLS on LAN HTTPS + legacy HTTP HMAC fallback | Remove cleartext LAN fallback; adopt hybrid `X25519+ML-KEM-768` TLS 1.3 + PQC-authenticated pairing handshake |
| Medium | QR auth biometric assertion | Server requires `biometricVerified: true` flag from authenticated client | Cryptographically bind Face ID / Secure Enclave assertion (or App Attest assertion) to QR approval payloads |
| Low | SwiftPM / Xcode CI automation | `security-review.yml` audits `server/` deps, tests, and threat-model drift | Add automated SwiftPM advisory checks and `RegentsKitTests` runs when macOS CI runners are enabled |
| Resolved | `SIWA_SERVER_KEY` enforcement | **Resolved:** `assertSiwaReleaseConfig` requires non-empty `SIWA_SERVER_KEY` in release runtime (`isReleaseRuntime()`) | Verified active on Fly.io (`SIWA_SERVER_KEY` secret deployed) |
| Resolved | First-party TLS 1.3 floor | **Resolved:** `DirectHTTPSTransport` enforces `.TLSv13` minimum; `CloakCompanionKeychain` replaces existing items on biometric `SecAccessControl` writes | Verified TLS 1.3 (`TLS_AES_256_GCM_SHA384`) on `regents-mobile-server.fly.dev`, `api.venice.ai`, and `regents.sh` |

---

## 6. Maintenance & Pull Request Policy

Every PR that modifies any of the following security-sensitive surfaces **must** either update `THREAT_MODEL.md` in the same PR or include `Threat-Model: reviewed` (with a one-line justification) in the PR description:

- `server/src/security*`, `server/src/siwa*`, `server/src/services/siwa*`, `server/src/routes/signedAgentRequest*`
- `server/src/qrAuth*`, `server/src/routes/qrAuth*`, `server/src/validateToken*`, `server/src/verifyWebhookSignature*`
- `RegentsMobile/Sources/Features/Auth/`, `RegentsMobile/Sources/Features/Wallet/`, `RegentsMobile/Sources/Features/Cloak/`
- Any `*.entitlements` or `Info.plist` file

This policy is checked automatically by `.github/workflows/security-review.yml`.
