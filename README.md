# Regents Mobile

[![License: Apache 2.0](https://img.shields.io/badge/license-Apache%202.0-lightgrey)](LICENSE)
[![Swift 6](https://img.shields.io/badge/swift-6-lightgrey)](https://swift.org)
[![iOS 18+](https://img.shields.io/badge/iOS-18%2B-lightgrey)](https://www.apple.com/ios/)
[![Chain: Base](https://img.shields.io/badge/chain-base-lightgrey)](https://base.org)
[![TestFlight: 2.0.0 (22) Approved](https://img.shields.io/badge/TestFlight-2.0.0%20(22)%20Approved-brightgreen)](https://testflight.apple.com/join/3m3VVGjF)

**Regents Mobile (`2.0.0`, Build 22 · Public TestFlight Approved)** is the native SwiftUI iPhone companion built by Regents Labs alongside our flagship products **[Regents Cloak](https://regents.sh/cloak)** (`0.9.3 Beta` on macOS, Windows, and Linux) and **[Techtree](https://regents.sh/techtree)** — uniting on-device private AI, gasless Base USDC smart accounts, Cloak Desktop companion control & Pillar 3 private-money approvals, SIWA agent payment requests, and Techtree order tracking links in one native Swift 6 app.

- **Public TestFlight (Build `2.0.0 (22)` Approved):** [testflight.apple.com/join/3m3VVGjF](https://testflight.apple.com/join/3m3VVGjF)
- **Product page & AASA:** [regents.sh/ios](https://regents.sh/ios) · Universal Links Team/Bundle ID `367G3Z7G3J.com.regentslabs.mobile`
- **Live mobile backend:** `regents-mobile-server` (`main-319cf67`, Direct APNs live + Direct FCM HTTP v1 ready, `90/90` tests green)

> [!IMPORTANT]
> The wallet moves real Base USDC and co-signs Cloak Desktop private-money intents (RAILGUN, Privacy Pools v2, zkAPI credentials, and LeanSPHINCS / EIP-8141 Frames). Funding an agent, paying an agent request, signing an AI-drafted transfer (`draft_agent_payment`), or approving a Cloak Desktop private-money request always requires explicit Face ID / biometric confirmation on the phone.

## Architecture

- **`RegentsMobile/`** — Native Swift 6 / SwiftUI iOS 18+ application (`RegentsMobile.xcodeproj`), four-tab IA (`Chat`, `Wallet`, `Agents`, `Work`, with Requests in Agents), isolated `@Observable` domain stores (`NavigationRouter`, `WalletStore`, `ChatStore`, `AgentsStore`, `CloakCompanionStore`, `RegentPreferences`), `RegentSheetPresenter` (`140 ms` transitions), native APNs push handling, Coinbase App2App & Guest Apple Pay checkout, CoreImage QR codes, Cloak Desktop Companion v3 controls (cross-platform macOS/Windows/Linux, remote Cloak Incognito pause/resume, Darkbloom idle earn, one-way Local-only lock, Pillar 3 private-money Face ID approvals), and `increased-memory-limit` + `extended-virtual-addressing` entitlements for local MLX inference.
- **`Packages/RegentsKit/`** — Modular SwiftPM package (`152` Swift Testing checks, `0` first-party warnings):
  - `RegentsCore`: Base USDC exact integer math (`BaseUSDC`), validated `EVMAddress`, typed `RegentsAPIClient` matching `api-contract.openapiv3.yaml`, Cloak Companion v3 + Cloak Mesh SSE + Pillar 3 Private Money approval models (`CloakCompanionModels`), `InklingChatTemplate` + `InklingStreamParser`, local `RegentsToolExecutor`, and ChaCha20-Poly1305 `EncryptedChatStore`.
  - `RegentsInkling` + `LookAtMyQuantInkling`: On-device `Inkling-2-Mini-LookAtMyQuant-3.9-5.6GB` MLX engine (streaming cold-expert runtime for 8 GB+ Apple Silicon iPhones), hardware RAM gate, and 4-way parallel HTTP 206 Range downloader with `.part.json` resume state, streaming verification of every file against the size and SHA-256 compiled into the app (`Packages/RegentsKit/Sources/RegentsInkling/InklingPinnedFiles.swift`; to move a model to a new revision, change it in `Packages/RegentsKit/Scripts/pin_model_files.py` and run that script), and `isExcludedFromBackup = true`.
  - `RegentsPrivateCloud`: Ephemeral direct-HTTPS `RemoteTransport` seam, `VeniceClient` (`Private` & `TEE` models, API key + Base USDC EIP-3009 `x402` top-up), `BoundlessClient` (`/mpp/v1/models`, Cloak gateway + Tempo `USDC.e` MPP payer protocol), Hybrid Auto inference cascade (Desktop Mesh → On-Device Inkling → Shielded Cloud), and device-only `PrivateCloudKeychain`.
  - `RegentsWallet`: Privy Passkey / Email / SMS OTP authentication (`PrivySDK`) + Coinbase CDP Base Smart Account (`CDPCore` with `CustomAuth`).
- **`server/`** — Express/TypeScript backend (`regents-mobile-server`, `90/90` tests) implementing `api-contract.openapiv3.yaml` (plus private Prometheus `/metrics` on `METRICS_PORT`, Base portfolio/balances, Coinbase buy/cash-out quotes, receipts & status, My Agents & SIWA v2 pairing, Payment Requests, Direct APNs + Direct FCM HTTP v1 zero-SDK push delivery, Redis CAS spend policies, and Coinbase ramp webhooks). To wire Firebase FCM secrets to Fly, run `./server/scripts/setup-fcm-fly.sh`.
- **`Rust/boundless-mpp-ios/`** — Optional Rust C-FFI staticlib scaffold (`mpp = 0.20.0`, `tempo-alloy = 1.11.0`) for building an in-process Tempo mainnet (`chain 4217`) `USDC.e` MPP `BoundlessMPP.xcframework`.

## What You Can Do Today

- **Chat (Dual Mode):**
  - Run **`Inkling-2-Mini-LookAtMyQuant-3.9-5.6GB`** 100% locally on 8 GB+ iPhones via Apple Silicon Metal (MLX) with `Instant`, `Fast`, `Balanced`, and `Deep` reasoning effort (`0 bytes sent`).
  - In Settings, choose **Import from Files** to install a complete Inkling or Nanbeige folder. The phone needs room for a temporary copy. It checks every listed file before replacing an existing model. Unrelated files stay in the source folder. **Check files** works offline. If a check fails, import a matching folder or retry the download when online.
  - On iOS 27, local text conversations use an Apple Foundation Models session backed by the downloaded Inkling checkpoint. Conversations with Regents Tools and earlier versions of iOS use the local Inkling engine directly.
  - Switch per thread to **Venice AI** (`Private` / `TEE` zero-retention models via API key or Base USDC `x402`) or **Boundless** (Tempo `USDC.e` MPP / Cloak HTTPS gateway), with honest Cloak-style Privacy Boundary pills.
  - Toggle **Regents Tools** per thread to inspect Base balances, list paired agents, inspect waiting payment requests, or draft human-signed Base USDC sends inline.
  - All conversations are sealed at rest with ChaCha20-Poly1305 using a device-only Keychain key. If saved chats won’t open, use **Retry** or **Start separate history**. The original stays on the iPhone. You can reopen it from **Chat threads** or save an encrypted copy when its file is readable.
  - Tap a cloud reply’s receipt to inspect the uploaded prompt, even if the provider rejected it or the reply stopped early. **Earlier request** identifies records from older builds whose upload status is unknown.
  - If a reply stops before its first word or finishes without an answer, tap **Retry** beside the status to rerun the same prompt. Retrying a cloud reply opens a new thread so the original request and its receipt stay available.
  - Tap a suggested prompt to edit it. Return adds a line. Scroll to dismiss the keyboard. Draft text stays with its chat after relaunch. While you read earlier messages, tap **New reply** or **Jump to latest** to return to the end. Tap the arrow or press Command-Return on a hardware keyboard to send. Tap the model name above the chat to adjust reasoning effort.
  - On iOS 27, press and hold an answer, then drag the selection handles to copy part of the prose or code. Use the reply menu for **Copy All**, **Speak**, and **Fork**.
  - If iOS closes Regents for exceeding its memory limit, open **Settings → Diagnostics → Memory-limit reports** on iOS 27. You can inspect or share the ten most recent reports that iOS has delivered.
  - Inkling frees its memory after one minute without a reply in progress. Your chat stays saved. The next reply loads the model again.
- **Base Wallet:**
  - Sign in with Privy (Email or SMS OTP) to open your Coinbase CDP Base Smart Account.
  - Choose **Add money** or **Cash out** to review a Coinbase quote. Open **Activity** to return to a purchase, authorize the exact Base USDC transfer requested by a sale, or check a payout. **Send**, **Receive**, and Venice top-up are separate actions.
  - In **Send**, tap **Paste** to fill the recipient address, then review the address and amount before sending.
  - Eligible buys on iPhones with a compatible Coinbase app offer **Continue in Coinbase** and **Continue in browser**. If the native handoff is unavailable, the browser opens the same reviewed purchase. Eligible US customers can use guest Apple Pay when Coinbase has enabled Embedded Orders for the project and the backend has `COINBASE_GUEST_APPLE_PAY_ENABLED=true`. Coinbase handles identity verification and presents the payment button.
  - Register `regentsmobile://onramp-return` and `regentsmobile://offramp-return` in the iOS project’s **Payments → Onramp & Offramp → Domain Allowlist**. Subscribe the mobile server’s `/webhooks/onramp` endpoint to buy and sell transaction events. The receipt can also refresh from Coinbase when the user returns. [Coinbase return URL settings](https://docs.cdp.coinbase.com/onramp/security-requirements)
  - Native checkout uses the HTTPS return host `https://regents-mobile-server.fly.dev` in the same allowlist. Once Coinbase enables App2App for the project, register `367G3Z7G3J.com.regentslabs.mobile` under **Payments → Onramp & Offramp → App2App iOS**. [Coinbase App2App setup](https://docs.cdp.coinbase.com/onramp/app2app/setup)
- **My Agents:**
  - Open **Agents → Find screenshots**. Pair both devices through Cloak on your Tailscale network and approve a screenshot folder on the Mac. Choose that folder, describe what you want to find (for example, `invoice`), then tap a match to view it. Search runs on the Mac. **Stop search** asks the Mac to cancel that search. The iPhone receives matching filenames and downloads a preview of the screenshot you open. You can search while signed out.
  - Add an agent by Base address or pair it with a 10-minute single-use SIWA code (`POST /agent/pair`), inspect live Base USDC balances, rename, remove, or fund directly.
  - In **Pair Agent**, copy the command to a terminal with `uv` and the agent’s SIWA key. Enter the code at the prompt, then confirm the displayed wallet address on your iPhone. The command also accepts the code on standard input for agent hosts.
- **Payment Requests:**
  - Review, pay (human-signed CDP UserOp after strict Base USDC calldata verification), or decline payment requests from paired agents, including directly from APNs notifications.

## SIWA Signing Contract (`server/`)

A signed request to `/agent/*` carries no query string. The header names and what is signed come from the shared SIWA signing contract: `server/src/siwa/` holds generated copies of `elixir-utils`'s `siwa/contract/contract.json` and `fixtures.json` pinned by `server/siwa-contract.lock.json`. Run `npm run siwa:contract -- --check` in `server/` (also enforced by `npm test`) to verify contract parity.

## Run Locally

### 1. Backend (`server/`)

```sh
cd server
npm install
npm run dev
```

### 2. Native iOS App (`RegentsMobile/`)

Create an optional untracked local config override (`RegentsMobile/Config/RegentsMobile.local.xcconfig`) with your public client IDs (never backend secrets):

```text
REGENTS_API_BASE_URL = https:/$()/your-backend.example
REGENTS_PRIVY_APP_ID = your-public-privy-app-id
REGENTS_PRIVY_CLIENT_ID = your-public-privy-client-id
REGENTS_CDP_PROJECT_ID = your-public-cdp-project-id
```

Build `RegentsMobile/RegentsMobile.xcodeproj` with Xcode 27 and Swift 6.4 or later. The app targets iOS 18 and later. The simulator uses a deterministic Inkling preview. An iPhone with at least 8 GB of RAM runs the downloaded model.

When you archive for iPhone, Xcode downloads the matching crash symbols from the pinned Coinbase SDK release, verifies their checksum and binary identifier, and includes them in the archive for TestFlight.

To exercise the writing-model order preview, launch a Debug build with `-ui-preview writing-training` and open **Agents → Train a writing model**. Use `writing-training-outside-us` to see the storefront without checkout. Both previews use sample orders and simulated payments.

## Checks

| Command | What it does |
| --- | --- |
| `cd server && npm run typecheck && npm test` | Typechecks the backend and runs the full Express + OpenAPI contract parity test suite. |
| `cd Packages/RegentsKit && xcodebuild test -scheme RegentsKit-Package -destination 'platform=iOS Simulator,name=iPhone 18 Pro' -only-testing:RegentsKitTests` | Compiles all `RegentsKit` modules and runs the Swift Testing suite. |
| `xcodebuild build -project RegentsMobile/RegentsMobile.xcodeproj -scheme RegentsMobile -destination 'platform=iOS Simulator,name=iPhone 18 Pro' CODE_SIGNING_ALLOWED=NO` | Builds the native SwiftUI app for iOS Simulator. |
| `xcodebuild build -project RegentsMobile/RegentsMobile.xcodeproj -scheme RegentsMobile -destination 'generic/platform=iOS' CODE_SIGNING_ALLOWED=NO` | Builds the native SwiftUI app for physical arm64 iOS hardware (including MLX Metal paths). |

> [!WARNING]
> Keep all backend secrets out of `RegentsMobile/` and `Info.plist`. All money movement remains strictly human-signed on the phone.

## License

Apache 2.0 — see [LICENSE](LICENSE) and [THIRD_PARTY_NOTICES.md](THIRD_PARTY_NOTICES.md).
