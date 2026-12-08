<!-- BEGIN REPO CONTRACT -->
## Repo Contract

Repository ownership is documented below and in the local `repo.yaml`. Follow the workspace `regent-workflow` for execution.

- Repo contract: `ios/repo.yaml`
- Owner: `ios`
- Release group: `public_beta`
- Owned areas: `mobile_wallet`, `mobile_action_signing`, `mobile_regent_records`.
- Change API or CLI behavior in the owning YAML contract before changing code.
<!-- END REGENT META GENERATED -->
# Regents Mobile Agent Guide

This repo owns the native SwiftUI iOS app (`RegentsMobile` + `Packages/RegentsKit`) and the repo-local backend (`server/`, deployed as `regents-mobile-server` on Fly). Regents Mobile pairs alongside Regents Labs' flagship focus products **[Regents Cloak](https://regents.sh/cloak)** (`0.9.3 Beta` desktop companion) and **[Techtree](https://regents.sh/techtree)** (order tracking & storefront previews).

Current public TestFlight baseline: **`2.0.0 (22)` Approved** (`4ecad28`, `https://testflight.apple.com/join/3m3VVGjF`, live landing at `https://regents.sh/ios`, AASA `367G3Z7G3J.com.regentslabs.mobile`, `regents-mobile-server` `main-319cf67` with Direct APNs live + Direct FCM HTTP v1 ready).

## Source Of Truth

- `layer2.md` defines this repo's ownership, boundaries, secret rules, and acceptance checks.
- `api-contract.openapiv3.yaml` is the source of truth for the mobile backend surface.
- `mobile-services-contract.openapiv3.yaml` records shared mobile service routes.
- `README.md` explains local setup, TestFlight status, and the current product reality.

## Core Rules

- The app may hold only public mobile configuration (`RegentsMobile/Config/`).
- Backend secrets stay in `server/` runtime configuration (Fly secrets on `regents-mobile-server`) and must never move into the app bundle.
- Live wallet state, Platform state, product state, and chain state outrank preview Regent data.
- Push tokens, wallet tokens, access tokens, signing keys, and webhook secrets must stay out of logs and app bundles.
- Passkey and Universal Link work must preserve Apple App Site Association (`367G3Z7G3J.com.regentslabs.mobile`) and native entitlements.
- Use `uv` for Python work if any is added.
- **Never read or modify `.env`, `.env.local`, or `.envrc` files.** `.env.example` is allowed.
- **Never run `gh run watch` or tight polling loops** — use one-shot status checks (`gh run view` / `gh run list --limit 5`) or wait for reactive notifications.
- **Xcode build, archive, and TestFlight release rules:**
  - Always verify `0` first-party compiler warnings, `TOTAL_TOKEN_VIOLATIONS=0`, and `ITMS_90626_VIOLATIONS=0` (`CFBundleVersion` / `CFBundleShortVersionString` consistency across main app + `RegentsWidgets` + `RegentsShare`) before uploading to TestFlight.
  - Use `xcodebuild` (not bare `swift build`) when compiling MLX / Metal targets so `default.metallib` compiles and links cleanly.
  - Before cutting a TestFlight archive, run both `RegentsKit` tests (`swift test` / `xcodebuild test`) and `cd server && npm run typecheck && npm test`, verify `git status` is clean, tag `ios/testflight-build<N>`, and publish the matching GitHub prerelease.
  - Keep `LookAtMyQuantInkling` MLX Metal kernels untouched unless explicitly refactoring inference kernels.
  - Never delete git branches (local or remote) and never run `rm -rf`.

## Validation

```bash
cd server && npm run typecheck && npm test
cd Packages/RegentsKit && xcodebuild test -scheme RegentsKit-Package -destination 'platform=iOS Simulator,name=iPhone 18 Pro' -only-testing:RegentsKitTests
xcodebuild build -project RegentsMobile/RegentsMobile.xcodeproj -scheme RegentsMobile -destination 'platform=iOS Simulator,name=iPhone 18 Pro' CODE_SIGNING_ALLOWED=NO
xcodebuild build -project RegentsMobile/RegentsMobile.xcodeproj -scheme RegentsMobile -destination 'generic/platform=iOS' CODE_SIGNING_ALLOWED=NO
```

<!-- BEGIN REGENT ROLLOUT REVIEW -->
## Code Review Rules

### Human and agent guidance drift

For every code review, read `.agents/skills/rollout-guidance-check/SKILL.md` and assess the diff's guidance
impact, even when no prose files changed. Trace affected behavior into public docs,
product/developer Skills, human-to-agent prompts, tooltips and other UI copy,
WebMCP/MCP schemas and descriptions, CLI help/errors/examples, OpenAPI, manifests
and generated or bundled copies. Shared behavior starts in ash-template and its
libraries; inspect affected consumers when available.

Report concrete mismatches introduced or made relevant by this change, with the
failing user/agent action and exact source locations. Distinguish source, packaged,
published and deployed versions; name missing cross-repository or live evidence.
Preserve dated history and avoid cosmetic findings. Do not inflate severity or
claim that no findings proves complete coverage. This is read-only review: never
sign, pay, activate earnings, publish or deploy to test an instruction.
<!-- END REGENT ROLLOUT REVIEW -->
