<!-- BEGIN REGENT META GENERATED -->
## Layer 2 Generated View

Summary of this repo's `repo.yaml`. Local notes may live outside this block.

- Owner: `ios`
- Release group: `public_beta`
- Required for public beta: `true`
- Owned areas: `mobile_wallet`, `mobile_action_signing`.

Contracts:
- `ios_api` (api, owner `ios`): `api-contract.openapiv3.yaml`
- `ios_mobile_services_api` (api, owner `ios`): `mobile-services-contract.openapiv3.yaml`

Acceptance checks:
- `ios/Packages/RegentsKit`: `xcodebuild test -scheme RegentsKit-Package -destination 'platform=iOS Simulator,name=iPhone 18 Pro' -only-testing:RegentsKitTests`
- `ios`: `xcodebuild build -project RegentsMobile/RegentsMobile.xcodeproj -scheme RegentsMobile -destination 'platform=iOS Simulator,name=iPhone 18 Pro' CODE_SIGNING_ALLOWED=NO`
- `ios/server`: `npm run typecheck && npm test`
<!-- END REGENT META GENERATED -->
# iOS Layer 2

This file is the repo contract for Regents Mobile.

## Purpose

Regents Mobile is the native SwiftUI iPhone app for Regent. It owns the iOS app, local on-device Inkling-2-Mini inference, Cloak-aligned private remote inference (Venice `Private`/`TEE` and Boundless MPP), the Base USDC smart wallet experience, the mobile-only backend under `server/`, My Agents, and agent payment requests.

## Canonical Identity

- Repo: `ios`
- Product name: Regents Mobile
- Runtime shape: Native Swift 6 / SwiftUI iOS 18+ app (`RegentsMobile/` + `Packages/RegentsKit/`) plus a repo-local Express backend (`server/`)
- Main contracts: `api-contract.openapiv3.yaml` (with `/metrics` served on private `METRICS_PORT`) and `mobile-services-contract.openapiv3.yaml`

## Owned Surface

- Mobile sign-in with Privy (Email/SMS OTP) and wallet bootstrap into Coinbase CDP Base Smart Account
- Focused Base USDC wallet flows: hosted Coinbase buy and cash out, wallet activity and receipts, embedded guest Apple Pay for eligible projects, gasless Base USDC send, QR receive, and Venice `x402` Base USDC top-up
- Dual-mode Chat tab: on-device `Inkling-2-Mini-LookAtMyQuant-3.9-5.6GB` MLX inference, Venice `Private`/`TEE`, Boundless MPP, encrypted ChaCha20-Poly1305 chat store, and opt-in local Regents Assistant tools (human-signed payment drafts only)
- Base balance reads, user-scoped ramp quotes and status, native APNs push registration/delivery, and Coinbase ramp webhooks
- My Agents list, 10-minute SIWA pairing codes (`POST /agent/pair`), and agent payment requests (`/agent/payment-requests*`, `/mobile/payment-requests*`)

## Removed Surfaces (Intentionally Out of Scope)

- Autolaunch bidding, `$REGENT` staking (Earn), Nous Portal OAuth pairing, ChatGPT Codex OAuth loopback, Solana, Techtree, and Expo/React Native/CocoaPods.

## Source-Of-Truth Files

- `/Users/sean/Documents/regent/repos/ios/api-contract.openapiv3.yaml`
- `/Users/sean/Documents/regent/repos/ios/mobile-services-contract.openapiv3.yaml`
- `/Users/sean/Documents/regent/repos/ios/README.md`

## Secret Boundary

- The iPhone app holds only public mobile configuration values (`RegentsAPIBaseURL`, `RegentsPrivyAppID`, `RegentsPrivyClientID`, `RegentsCDPProjectID`) and user-supplied private cloud keys in the device-only iOS Keychain (`WhenUnlockedThisDeviceOnly`; every save, add or update, sets that protection).
- The backend verifies Privy access tokens against the configured app's published signing keys. It holds CDP API keys, JWT signing keys, webhook secrets, APNs credentials, and Redis connection details.
- Every transfer and payment request requires explicit human signing on the phone.

## Acceptance Checks

- `cd server && npm run typecheck && npm test` (including bidirectional `api-contract.openapiv3.yaml` parity)
- `cd Packages/RegentsKit && xcodebuild test -scheme RegentsKit-Package -destination 'platform=iOS Simulator,name=iPhone 18 Pro' -only-testing:RegentsKitTests`
- `xcodebuild build -project RegentsMobile/RegentsMobile.xcodeproj -scheme RegentsMobile -destination 'platform=iOS Simulator,name=iPhone 18 Pro' CODE_SIGNING_ALLOWED=NO`
- `xcodebuild build -project RegentsMobile/RegentsMobile.xcodeproj -scheme RegentsMobile -destination 'generic/platform=iOS' CODE_SIGNING_ALLOWED=NO`
