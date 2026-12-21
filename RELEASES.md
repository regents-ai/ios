# Releases

Operational release log for `regents-ai/ios` (`regents-mobile-server` on Fly.io and TestFlight iOS builds).

## Fly.io Backend — `v21` (`2026-12-21`)

- **App:** `regents-mobile-server` (`https://regents-mobile-server.fly.dev`)
- **Commit:** `a74a50f` (`main`)
- **Docker Image:** `registry.fly.io/regents-mobile-server:main-a74a50f`
- **Image Digest:** `sha256:130f8ce132814160eb3461a0633a74e2d096ad4afa57b16c2cc419aefb8760f5`
- **Machine:** `d89639da126158` (`iad`, `started`, `/readyz` healthy)
- **Rollback Target:** Fly release `v20` — `registry.fly.io/regents-mobile-server:main-3ae75bf` (`fly deploy --image registry.fly.io/regents-mobile-server:main-3ae75bf --config server/fly.toml`)

### Highlights Shipped
- Decomposed `server/src/app.ts` into pure `createApp.ts`, `routes/balances.ts`, `routes/pushTokens.ts`, `routes/onrampWebhook.ts`, `pushTokens.ts`, and bounded `postCommitDispatcher.ts` with ordered `SIGTERM` drain before APNs and Redis close.
- Added bounded 60s TTL spot-price caching, 8s upstream `AbortSignal.timeout`, agent-first ownership short-circuiting, and bounded TTL/page-capped CDP directory lookup on `GET /balances/evm`.
- Converted `qrAuth.addLinkedDevice`, `RefillStore.record`, and `pushTokenStore` to atomic Redis Lua CAS; capped `rampStore.update` CAS retries at 20 with owner ZSET pruning (500); batched `paymentRequests.listPaymentRequestsForUser` via Redis `MGET`; moved agent payment-request pushes to non-blocking post-commit dispatch.
- Backed `rateLimits.ts` with atomic Redis Lua fixed-window counters (`regents:rl:v1:*`) and required `SIWA_SERVER_KEY` at release startup.
- Synced all 7 missing live routes into `api-contract.openapiv3.yaml` (`44/44` exact parity), added cross-language `contracts/spend-policy-vectors.json`, raised `DirectHTTPSTransport` to TLS 1.3, modularized `RegentsCore/Cloak/` (5 files) and `CloakPinnedSessionDelegate.swift` / `CloakCompanionKeychain.swift`, decoupled `CloakCompanionStore` from `ChatStore`, and updated `THREAT_MODEL.md`.

### Verification Evidence
- **Server (`server/`):** `npm run typecheck` (exit 0), `npm run build` (exit 0), `npm test` (`100/100` green, exit 0), `npm audit --audit-level=high` (`0` vulnerabilities), TypeScript import DAG check (`49` prod files, `126` edges, `0` cycles).
- **SwiftPM (`Packages/RegentsKit`):** `swift test --skip AuditAdversarialTests` (`168` tests across `21` suites green in `2.33s`, exit 0 — including cross-language `contracts/spend-policy-vectors.json` conformance).
- **iOS Xcode Simulator:** `xcodebuild -project RegentsMobile/RegentsMobile.xcodeproj -scheme RegentsMobile -sdk iphonesimulator ARCHS=arm64 ONLY_ACTIVE_ARCH=YES CODE_SIGNING_ALLOWED=NO build` (`BUILD SUCCEEDED`, exit 0, including `RegentsWidgets.appex` and `RegentsShare.appex`).
- **Live Fly.io Production (`2026-12-21T14:35Z`):**
  - `GET /healthz` → `HTTP/2 200` with `CSP`, `X-Content-Type-Options: nosniff`, `X-Frame-Options: DENY`, `Referrer-Policy: no-referrer`, `HSTS`.
  - `GET /readyz` → `HTTP/2 200`, `{"ok":true,"redis":"ok"}`.
  - `GET /.well-known/jwks.json` → `HTTP/2 200`, valid ES256 JWKS + `RateLimit-Limit: 60` / `RateLimit-Remaining: 59` from Redis Lua rate limiter.
  - `GET /.well-known/apple-app-site-association` → `HTTP/2 200` (`367G3Z7G3J.com.regentslabs.mobile`).
  - Unauthenticated `/mobile/account`, `/mobile/spend-policies`, `/balances/evm`, `/metrics` → all `HTTP 401`.
  - Boot logs confirm `Using Redis for server state storage (production)` and `Direct APNs delivery configured (production)` with zero runtime errors.
