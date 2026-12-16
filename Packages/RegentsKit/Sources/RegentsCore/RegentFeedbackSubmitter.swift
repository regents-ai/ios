import CoreGraphics
import Foundation
import ImageIO
import UniformTypeIdentifiers

// MARK: - Contextual Per-Screen Help Topics

public struct RegentHelpTip: Identifiable, Sendable, Equatable, Hashable {
    public let id: String
    public let symbol: String
    public let title: String
    public let detail: String

    public init(id: String, symbol: String, title: String, detail: String) {
        self.id = id
        self.symbol = symbol
        self.title = title
        self.detail = detail
    }
}

public enum RegentHelpTopic: String, CaseIterable, Identifiable, Sendable, Hashable {
    case chat
    case wallet
    case agents
    case requests
    case work
    case controlDeck
    case settings
    case modelPicker
    case vaultGuardian
    case activity
    case signIn
    case transfer
    case funding
    case spendPolicy
    case screenshots
    case connectedVaults
    case accountCard
    case approval
    case trioSetup
    case aztecPrivateRamp

    public var id: String { rawValue }

    /// Compact screen identifier sent in Sentinel's `active_view` field (<= 80 chars).
    public var activeViewTag: String {
        switch self {
        case .chat: "iOS · Chat"
        case .wallet: "iOS · Base Wallet"
        case .agents: "iOS · Agents"
        case .requests: "iOS · Requests"
        case .work: "iOS · Work"
        case .controlDeck: "iOS · Control Deck"
        case .settings: "iOS · Settings"
        case .modelPicker: "iOS · Model Picker"
        case .vaultGuardian: "iOS · Vault Guardian"
        case .activity: "iOS · Unified Activity"
        case .signIn: "iOS · Sign In"
        case .transfer: "iOS · Send & Pay"
        case .funding: "iOS · Add or Cash Out"
        case .spendPolicy: "iOS · Spend Guardrails"
        case .screenshots: "iOS · Screenshot Search"
        case .connectedVaults: "iOS · Connected Vaults"
        case .accountCard: "iOS · Regents Account"
        case .approval: "iOS · Remote Approval"
        case .trioSetup: "iOS · Connect Devices"
        case .aztecPrivateRamp: "iOS · Aztec & Revolut"
        }
    }

    public var shortTitle: String {
        switch self {
        case .chat: "Chat"
        case .wallet: "Base Wallet"
        case .agents: "Agents"
        case .requests: "Requests"
        case .work: "Work"
        case .controlDeck: "Control Deck"
        case .settings: "Settings"
        case .modelPicker: "Models"
        case .vaultGuardian: "Vault Guardian"
        case .activity: "Activity"
        case .signIn: "Sign In"
        case .transfer: "Transfers"
        case .funding: "Funding"
        case .spendPolicy: "Spend Guardrails"
        case .screenshots: "Screenshots"
        case .connectedVaults: "Connected Vaults"
        case .accountCard: "Account"
        case .approval: "Approvals"
        case .trioSetup: "Connect Devices"
        case .aztecPrivateRamp: "Aztec · zk.money"
        }
    }

    public var title: String { "\(shortTitle) Help" }

    public var subtitle: String {
        switch self {
        case .chat:
            "Private conversations powered by on-device models, paired Cloak Desktop, or shielded Private Cloud."
        case .wallet:
            "Your gasless Base Smart Account for USDC transfers, Coinbase funding, and connected Cloak vaults."
        case .agents:
            "Pair AI agents, review Base USDC payment requests, track balances, set spend limits, and search paired desktop folders."
        case .requests:
            "Every agent payment request waits here inside Agents for your explicit human review and Face ID Slide-to-Sign."
        case .work:
            "Remotely monitor and control Darkbloom, Antseed, Taskmarket, and Cloak Incognito guardrails on your paired laptop."
        case .controlDeck:
            "Inspect on-device RAM/GPU telemetry, manage local model weights, and control your paired Cloak Desktop."
        case .settings:
            "Configure Face ID lock, Local-Only mode, Privacy Shield redaction, Private Cloud keys, and encrypted histories."
        case .modelPicker:
            "Choose an on-device model, Auto (Hybrid Cascade), a paired Cloak Desktop model, or Private Cloud."
        case .vaultGuardian:
            "Store a biometric-locked recovery shard for your desktop .cloakvault inside this iPhone's Keychain."
        case .activity:
            "Review verified BaseScan receipts across transfers, ramps, and agent payments, or export CSV/JSON."
        case .signIn:
            "Sign in with Passkey, Apple, email, or SMS to open your Base Smart Account. On-device models need no sign-in."
        case .transfer:
            "Send gasless Base USDC or co-sign an agent payment request with deliberate Slide-to-Sign confirmation."
        case .funding:
            "Add Base USDC or cash out via Coinbase App2App or Guest Apple Pay straight to your Smart Account."
        case .spendPolicy:
            "Bound what an agent can request with daily caps, Face ID thresholds, or an instant spend pause."
        case .screenshots:
            "Search only the folders you explicitly approved inside your paired Cloak Desktop over encrypted LAN or Tailscale."
        case .connectedVaults:
            "View your Base Smart Account alongside Venice Private Cloud credit and paired Cloak Desktop rails."
        case .accountCard:
            "Inspect your unified Regents identity, Keyfleet Key, linked wallets, and active sessions."
        case .approval:
            "Review and cryptographically co-sign desktop spend, private money rails, or web QR sign-in challenges."
        case .trioSetup:
            "Connect your iPhone, Cloak Desktop (Mac, Windows, or Linux), and regents.sh web app at your own pace."
        case .aztecPrivateRamp:
            "Prepare a Revolut-to-Aztec preview deposit, verify your zero-knowledge payment proof on-device, and co-sign with Cloak Desktop."
        }
    }

    public var tips: [RegentHelpTip] {
        switch self {
        case .chat:
            [
                .init(id: "chat-local", symbol: "cpu", title: "100% Offline On-Device Models", detail: "Download Nanbeige 4.3 3B (3.20 GB) or Inkling 2 Mini (9.45 GB) once in Models or Control Deck to chat in Airplane Mode with zero bytes leaving your iPhone."),
                .init(id: "chat-hybrid", symbol: "arrow.triangle.branch", title: "Auto (Hybrid) & Cloak Mesh", detail: "Routes to your paired Cloak Desktop over LAN or Tailscale first, falls back to an on-device model, and only uses Private Cloud if allowed."),
                .init(id: "chat-shield", symbol: "lock.shield", title: "Pre-Send Privacy Shield", detail: "Blocks API keys, private keys, and seed phrases before cloud send, masks sensitive entities locally, and lets you inspect every cloud request."),
                .init(id: "chat-attach", symbol: "doc.viewfinder", title: "Local Files & Photo OCR", detail: "PDFs, text files, and photos are extracted on-device and never uploaded to third-party cloud models."),
            ]
        case .wallet:
            [
                .init(id: "wallet-gasless", symbol: "bolt.shield", title: "Gasless Base Smart Account", detail: "Base USDC transfers are sponsored by the CDP Paymaster — you don't need ETH for gas."),
                .init(id: "wallet-fund", symbol: "plus.circle", title: "Add Money & Cash Out", detail: "Use Add Money for Express Coinbase App2App or Guest Apple Pay, or tap Receive for your Base address and QR code."),
                .init(id: "wallet-privacy", symbol: "eye.slash", title: "Balance Privacy Shield", detail: "Tap the eye icon to mask USDC, ETH, and credit totals across the app, widgets, and App Switcher."),
                .init(id: "wallet-qr", symbol: "qrcode.viewfinder", title: "Universal QR Scanner", detail: "Scan one QR code to pay an EIP-681 Base USDC URI, pair Cloak Desktop, connect an agent, or approve regents.sh sign-in."),
            ]
        case .agents:
            [
                .init(id: "agents-siwa", symbol: "qrcode", title: "One-Time SIWA Pairing", detail: "Tap + → Pair Agent to generate a short-lived code your agent signs cryptographically before you confirm."),
                .init(id: "agents-guardrails", symbol: "slider.horizontal.3", title: "Per-Agent Spend Guardrails", detail: "Set daily limits, Face ID thresholds, or pause spending for any paired agent at any time."),
                .init(id: "agents-cloak", symbol: "photo.on.rectangle.angled", title: "Paired Desktop Screenshots", detail: "Search approved folders on your paired macOS, Windows, or Linux Cloak machine without uploading your library to the cloud."),
            ]
        case .requests:
            [
                .init(id: "req-hitl", symbol: "hand.raised", title: "Human-in-the-Loop Co-Signing", detail: "Paired agents can propose Base USDC payments, but funds never move until you inspect the recipient and Slide-to-Sign."),
                .init(id: "req-verify", symbol: "checkmark.shield", title: "Calldata Verification", detail: "Regents verifies Base chain ID, official USDC contract, recipient, and exact micro-USDC amount on-device before signing."),
                .init(id: "req-decline", symbol: "xmark.circle", title: "Instant Decline", detail: "Tap any waiting request to review the agent's note and decline it with one tap if anything looks unexpected."),
            ]
        case .work:
            [
                .init(id: "work-earn", symbol: "bolt.shield", title: "Darkbloom & Antseed Serving", detail: "Start or stop idle compute serving on your paired laptop over encrypted Wi-Fi or Tailscale without weakening desktop QoS guardrails."),
                .init(id: "work-taskmarket", symbol: "briefcase", title: "Taskmarket Remote Cockpit", detail: "Track active Base USDC agent jobs, accept or decline offers, toggle auto-accept, and pause your laptop worker remotely."),
                .init(id: "work-lock", symbol: "lock.fill", title: "One-Way Local-Only Kill Switch", detail: "Locking your laptop to Local Only halts cloud AI, serving, and remote tasks immediately until re-enabled directly on the machine."),
            ]
        case .controlDeck:
            [
                .init(id: "deck-weights", symbol: "arrow.down.circle", title: "Resumable On-Device Model Downloads", detail: "Downloads use 4-way parallel HTTP ranges with SHA-256 verification and Wait-for-Wi-Fi protection by default."),
                .init(id: "deck-cloak", symbol: "laptopcomputer.and.iphone", title: "Cloak Desktop Pairing", detail: "Pair macOS, Windows, or Linux Cloak over Bonjour LAN with automatic Tailscale failover to stream desktop models and pause Cloak Incognito apps."),
                .init(id: "deck-lock", symbol: "lock.fill", title: "One-Way Local-Only Lock", detail: "Emergency lock forces your paired Cloak Desktop to Local Only; re-enabling cloud requires physical confirmation on the desktop."),
            ]
        case .settings:
            [
                .init(id: "set-local", symbol: "airplane", title: "On This iPhone Only", detail: "Switch Allowed Connections to Local Only to hard-block all cloud AI, wallet API, and remote feedback requests."),
                .init(id: "set-lock", symbol: "faceid", title: "Biometric App Lock & Curtain", detail: "Require Face ID or Touch ID after 30 seconds in the background and shield balances in the iOS App Switcher."),
                .init(id: "set-history", symbol: "lock.doc", title: "Encrypted Chat Histories", detail: "Chats are sealed with ChaCha20-Poly1305 keys in your device Keychain and excluded from cloud backup."),
            ]
        case .modelPicker:
            [
                .init(id: "mp-local", symbol: "cpu", title: "On-device models", detail: "Choose Nanbeige 4.3 3B or Inkling 2 Mini. Set reasoning effort to Instant, Fast, Balanced, or Deep, then tap Use."),
                .init(id: "mp-desktop", symbol: "desktopcomputer", title: "Paired Cloak Desktop", detail: "Stream larger local models (Qwen 3.8, Llama 3.3, MLX/llama.cpp) from your paired computer over LAN or Tailscale."),
                .init(id: "mp-cloud", symbol: "cloud", title: "Venice & Boundless", detail: "Private/TEE cloud inference guarded by Pre-Send Privacy Shield and optional Review Before Send."),
            ]
        case .vaultGuardian:
            [
                .init(id: "vg-shard", symbol: "key.shield", title: "Biometric-Protected Shard", detail: "Your recovery shard is sealed inside this iPhone's hardware-backed Keychain and requires Face ID/Touch ID to reveal."),
                .init(id: "vg-qr", symbol: "qrcode", title: "Offline QR Restore", detail: "Display the verified Restore QR directly on screen when recovering a .cloakvault on desktop."),
            ]
        case .activity:
            [
                .init(id: "act-verify", symbol: "link", title: "Verified BaseScan Receipts", detail: "Tap any settled entry to inspect its verified BaseScan transaction link and exact micro-USDC amount."),
                .init(id: "act-export", symbol: "square.and.arrow.up", title: "Formula-Safe Export", detail: "Export your activity ledger as sanitized CSV or JSON for accounting without spreadsheet injection risks."),
            ]
        case .signIn:
            [
                .init(id: "si-local", symbol: "cpu", title: "Chat Without Signing In", detail: "You can close this sheet and run on-device models completely offline without an account."),
                .init(id: "si-wallet", symbol: "person.badge.key", title: "Passkey, Apple, Email, or SMS", detail: "Signing in creates or restores your gasless Base Smart Account and syncs your paired agents."),
            ]
        case .transfer:
            [
                .init(id: "tx-slide", symbol: "hand.draw", title: "Deliberate Slide-to-Sign", detail: "Every Base USDC transfer requires an intentional drag gesture plus Face ID/Touch ID confirmation."),
                .init(id: "tx-shortfall", symbol: "plus.circle", title: "Shortfall Assistance", detail: "If your Smart Account balance is short, Regents calculates the exact top-up needed before sending."),
            ]
        case .funding:
            [
                .init(id: "fund-express", symbol: "applelogo", title: "Coinbase App2App & Apple Pay", detail: "Buy Base USDC directly into your Smart Account with Apple App Attest verified handoff or Guest Apple Pay."),
                .init(id: "fund-cashout", symbol: "arrow.down.left.circle", title: "Cash Out Quotes", detail: "Review live fiat payout fees and quote expiry before approving any sell transfer."),
            ]
        case .spendPolicy:
            [
                .init(id: "sp-caps", symbol: "dollarsign.circle", title: "Daily Cap & Face ID Threshold", detail: "Keep daily auto-approve at $0 to require your explicit confirmation on every single request."),
                .init(id: "sp-pause", symbol: "pause.circle", title: "Instant Spend Pause", detail: "Toggle Pause Spending to immediately block all new prepared transactions for this agent server-side."),
            ]
        case .screenshots:
            [
                .init(id: "ss-approved", symbol: "folder.badge.questionmark", title: "Approved Folders Only", detail: "Only directories you explicitly granted in Cloak Desktop are searchable from this iPhone."),
                .init(id: "ss-lan", symbol: "wifi", title: "LAN-First Encrypted Search", detail: "Queries run locally on your desktop over LAN or Tailscale with HMAC-verified responses."),
            ]
        case .connectedVaults:
            [
                .init(id: "cv-unified", symbol: "square.stack.3d.up", title: "All Rails in One View", detail: "Monitor your Base Smart Account, Venice x402 inference balance, and paired Cloak Desktop vaults together."),
                .init(id: "cv-refill", symbol: "arrow.triangle.2.circlepath", title: "Fast Refills", detail: "Top up Venice with Base USDC x402 or refill your paired desktop Base rail directly from iPhone."),
            ]
        case .accountCard:
            [
                .init(id: "acc-id", symbol: "person.text.rectangle", title: "Unified Regents Identity", detail: "View your handle, Keyfleet Key, linked Base wallets, and authenticated devices in one card."),
                .init(id: "acc-qr", symbol: "qrcode.viewfinder", title: "QR Web Sign-In", detail: "Scan a regents.sh login QR to approve desktop web sessions with biometric confirmation."),
            ]
        case .approval:
            [
                .init(id: "app-verify", symbol: "checkmark.seal", title: "Device-Bound P-256 Signature", detail: "Approvals are signed by a hardware Secure Enclave key on this iPhone after biometric verification."),
                .init(id: "app-guards", symbol: "exclamationmark.shield", title: "Automatic Private Money Guards", detail: "Unverified Privacy Pools v2 ASP roots, non-Tor testnet requests, and clearnet Post-Quantum frames are blocked from approval."),
            ]
        case .trioSetup:
            [
                .init(id: "trio-cloak", symbol: "laptopcomputer.and.iphone", title: "Pair Cloak Desktop Over Wi-Fi or Tailscale", detail: "Open Cloak on Mac, Windows, or Linux, click Pair iPhone to show a 5-minute QR, then scan it from Regents Mobile."),
                .init(id: "trio-web", symbol: "globe", title: "Passwordless regents.sh Web Sign-In", detail: "Open regents.sh/account in your browser, choose Sign in with iPhone QR, and approve with Face ID — your keys never leave your phone."),
                .init(id: "trio-optional", symbol: "hand.thumbsup", title: "Completely Optional", detail: "Every connection is opt-in and reversible. You can run Regents Mobile completely standalone or offline anytime."),
            ]
        case .aztecPrivateRamp:
            [
                .init(id: "aztec-preview", symbol: "testtube.2", title: "Sandbox & Testnet Preview Only", detail: "This flow runs strictly on Aztec Sandbox and Aztec Testnet — live mainnet transfers are disabled to protect real funds."),
                .init(id: "aztec-local-zk", symbol: "lock.shield", title: "Zero Bank Credentials Shared", detail: "Your Revolut login, cookies, IBAN, and raw statements never leave your iPhone. Only the locally checked zkTLS proof commitment reaches Cloak Desktop."),
                .init(id: "aztec-binding", symbol: "faceid", title: "Hardware Face ID Co-Sign", detail: "Desktop mints a single-use ApprovalBindingV3 tied to the proof SHA-256 and your current PolicyEpoch before proving your shielded Aztec note."),
            ]
        }
    }

    public var offlineNote: String {
        switch self {
        case .chat, .modelPicker, .controlDeck:
            "Airplane Mode: On-device models run with zero internet once downloaded; LAN Cloak works on local Wi-Fi without internet."
        case .wallet, .agents, .requests, .work, .activity, .connectedVaults, .accountCard:
            "Airplane Mode: Your last synced balances, Receive QR, agents, and request history stay readable locally; reconnect to sign or send."
        case .vaultGuardian, .settings:
            "Airplane Mode: Keychain recovery shards, encrypted chat histories, and local privacy locks work 100% offline."
        case .signIn, .transfer, .funding, .spendPolicy, .screenshots, .approval, .trioSetup, .aztecPrivateRamp:
            "Requires a network connection (or local Wi-Fi for paired Cloak Desktop actions). Local zkTLS proof verification works offline."
        }
    }
}

// MARK: - Direct Feedback Submitter (Parity with Regents Cloak -> Sentinel /api/feedback)

public enum RegentFeedbackKind: String, Sendable, Equatable, CaseIterable {
    case feedback
    case bugReport = "bug_report"
    case screenshot
}

public struct RegentFeedbackAttachment: Sendable, Equatable {
    public let filename: String
    public let data: Data
    public let isCurrentScreen: Bool

    public init(filename: String, data: Data, isCurrentScreen: Bool = false) {
        self.filename = filename
        self.data = data
        self.isCurrentScreen = isCurrentScreen
    }
}

public struct RegentFeedbackSubmission: Sendable, Equatable {
    public let kind: RegentFeedbackKind
    public let message: String
    public let appVersion: String
    public let activeView: String?
    public let attachments: [RegentFeedbackAttachment]

    public init(
        kind: RegentFeedbackKind,
        message: String,
        appVersion: String,
        activeView: String? = nil,
        attachments: [RegentFeedbackAttachment] = []
    ) {
        self.kind = kind
        self.message = message
        self.appVersion = appVersion
        self.activeView = activeView
        self.attachments = attachments
    }
}

public struct RegentFeedbackReceipt: Sendable, Decodable, Equatable {
    public let ok: Bool
    public let id: String
    public let riskLevel: String
    public let attachmentCount: Int
    public let secretsRedacted: Bool
    public let message: String

    enum CodingKeys: String, CodingKey {
        case ok, id, message
        case riskLevel = "risk_level"
        case attachmentCount = "attachment_count"
        case secretsRedacted = "secrets_redacted"
    }

    public init(ok: Bool, id: String, riskLevel: String, attachmentCount: Int, secretsRedacted: Bool, message: String) {
        self.ok = ok
        self.id = id
        self.riskLevel = riskLevel
        self.attachmentCount = attachmentCount
        self.secretsRedacted = secretsRedacted
        self.message = message
    }
}

public enum RegentFeedbackError: Error, LocalizedError, Equatable, Sendable {
    case blockedByLocalOnly
    case offline
    case emptySubmission
    case secretsDetected([String])
    case tooManyImages(max: Int)
    case invalidImage(name: String)
    case imageTooLarge(name: String)
    case totalImagesTooLarge
    case rateLimited(retryAfterSeconds: Int?)
    case serverRejected(status: Int, message: String)
    case networkError(String)

    public var errorDescription: String? {
        switch self {
        case .blockedByLocalOnly:
            "Direct feedback is blocked while Allowed Connections is set to 'On this iPhone only'. Copy your message or allow connections in Settings."
        case .offline:
            "You’re offline. Reconnect to send feedback directly, or copy your message to send later."
        case .emptySubmission:
            "Write a message or attach a screenshot before sending."
        case .secretsDetected(let kinds):
            "Blocked before sending — detected possible secret (\(kinds.joined(separator: ", "))). Tap Scrub Secrets or remove it first."
        case .tooManyImages(let max):
            "Direct send supports at most \(max) images per submission."
        case .invalidImage(let name):
            "Could not prepare \(name) as a valid PNG or JPEG image."
        case .imageTooLarge(let name):
            "\(name) exceeds the 4 MB per-image limit even after compression."
        case .totalImagesTooLarge:
            "Attached images exceed the 10 MB total direct-send limit."
        case .rateLimited(let seconds):
            seconds.map { "Too many feedback submissions. Try again in \($0)s." } ?? "Too many feedback submissions. Please try again shortly."
        case .serverRejected(_, let message):
            message
        case .networkError(let detail):
            "Could not reach Regents Sentinel: \(detail)"
        }
    }
}

public struct PreparedFeedbackImage: Sendable, Equatable {
    public let filename: String
    public let contentType: String
    public let data: Data
    public let isCurrentScreen: Bool

    public init(filename: String, contentType: String, data: Data, isCurrentScreen: Bool) {
        self.filename = filename
        self.contentType = contentType
        self.data = data
        self.isCurrentScreen = isCurrentScreen
    }
}

/// Direct sanitized feedback & screenshot submitter matching Cloak's Sentinel intake
/// contract (`POST https://sentinel.regents.sh/api/feedback`).
public enum RegentFeedbackSubmitter {
    public typealias DataLoader = @Sendable (URLRequest) async throws -> (Data, URLResponse)

    public static let productionEndpoint = URL(string: "https://sentinel.regents.sh/api/feedback")!
    public static let docsURL = URL(string: "https://regents.sh/docs/iphone")!
    public static let xURL = URL(string: "https://x.com/regents_sh")!
    public static let supportEmail = "build@regents.sh"

    public static let maxDirectImages = 4
    public static let maxSingleImageBytes = 4 * 1024 * 1024
    public static let maxTotalImageBytes = 10 * 1024 * 1024
    public static let maxMessageCharacters = 8_000
    public static let maxImageEdgePixels = 4_096

    /// Re-encodes any attached image through ImageIO (stripping EXIF/GPS metadata and
    /// downscaling/compressing to stay within Sentinel's 4 MB per-image budget).
    public static func prepareImage(_ payload: RegentFeedbackAttachment) throws(RegentFeedbackError) -> PreparedFeedbackImage {
        let baseName = sanitizeFilename(payload.filename)
        let opts = [kCGImageSourceShouldCache: false] as CFDictionary
        guard let source = CGImageSourceCreateWithData(payload.data as CFData, opts) else {
            throw .invalidImage(name: baseName)
        }
        // Apply EXIF orientation transform directly into pixels while downscaling & stripping EXIF/GPS metadata.
        let thumbOpts: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceThumbnailMaxPixelSize: maxImageEdgePixels,
            kCGImageSourceShouldCacheImmediately: true,
        ]
        guard let sized = CGImageSourceCreateThumbnailAtIndex(source, 0, thumbOpts as CFDictionary)
                ?? CGImageSourceCreateImageAtIndex(source, 0, opts).map({ downscaleIfNeeded($0, maxEdge: maxImageEdgePixels) }) else {
            throw .invalidImage(name: baseName)
        }
        if (payload.isCurrentScreen || baseName.lowercased().hasSuffix(".png")),
           let png = encodeImage(sized, type: UTType.png.identifier as CFString, quality: nil),
           png.count <= maxSingleImageBytes {
            return PreparedFeedbackImage(
                filename: ensureExtension(baseName, ext: "png"),
                contentType: "image/png",
                data: png,
                isCurrentScreen: payload.isCurrentScreen
            )
        }
        var candidate = sized
        for maxEdge in [maxImageEdgePixels, 2_560, 1_920, 1_280] {
            if candidate.width > maxEdge || candidate.height > maxEdge {
                candidate = downscaleIfNeeded(candidate, maxEdge: maxEdge)
            }
            for quality in [0.86, 0.72, 0.58] {
                if let jpg = encodeImage(candidate, type: UTType.jpeg.identifier as CFString, quality: quality),
                   jpg.count <= maxSingleImageBytes {
                    return PreparedFeedbackImage(
                        filename: ensureExtension(baseName, ext: "jpg"),
                        contentType: "image/jpeg",
                        data: jpg,
                        isCurrentScreen: payload.isCurrentScreen
                    )
                }
            }
        }
        throw .imageTooLarge(name: baseName)
    }

    public static func buildRequest(
        _ submission: RegentFeedbackSubmission,
        allowedConnections: AllowedConnectionsPolicy,
        isOnline: Bool = true,
        endpoint: URL = productionEndpoint,
        boundary: String = "RegentsFeedback-\(UUID().uuidString.replacingOccurrences(of: "-", with: ""))"
    ) throws(RegentFeedbackError) -> URLRequest {
        guard allowedConnections != .localOnly else { throw .blockedByLocalOnly }
        guard isOnline else { throw .offline }

        let trimmed = String(submission.message.trimmingCharacters(in: .whitespacesAndNewlines).prefix(maxMessageCharacters))
        guard !trimmed.isEmpty || !submission.attachments.isEmpty else { throw .emptySubmission }

        let findings = SecretTripwire.scan(trimmed)
        if !findings.isEmpty {
            throw .secretsDetected(findings.map(\.kind))
        }

        guard submission.attachments.count <= maxDirectImages else {
            throw .tooManyImages(max: maxDirectImages)
        }

        var prepared: [PreparedFeedbackImage] = []
        prepared.reserveCapacity(submission.attachments.count)
        var totalBytes = 0
        for item in submission.attachments {
            let clean = try prepareImage(item)
            totalBytes += clean.data.count
            guard totalBytes <= maxTotalImageBytes else { throw .totalImagesTooLarge }
            prepared.append(clean)
        }

        var body = Data()
        let appendField: (String, String) -> Void = { name, value in
            body.append(Data("--\(boundary)\r\nContent-Disposition: form-data; name=\"\(name)\"\r\n\r\n\(value)\r\n".utf8))
        }
        appendField("kind", submission.kind.rawValue)
        appendField("message", trimmed)
        appendField("app_version", String(submission.appVersion.prefix(64)))
        appendField("platform", "ios")
        if let activeView = submission.activeView?.trimmingCharacters(in: .whitespacesAndNewlines), !activeView.isEmpty {
            appendField("active_view", String(activeView.prefix(80)))
        }
        if !prepared.isEmpty,
           let metaData = try? JSONSerialization.data(withJSONObject: prepared.map { ["is_current_screen": $0.isCurrentScreen] }),
           let metaStr = String(data: metaData, encoding: .utf8) {
            appendField("image_meta", metaStr)
        }
        for img in prepared {
            body.append(Data("--\(boundary)\r\nContent-Disposition: form-data; name=\"images[]\"; filename=\"\(img.filename)\"\r\nContent-Type: \(img.contentType)\r\n\r\n".utf8))
            body.append(img.data)
            body.append(Data("\r\n".utf8))
        }
        body.append(Data("--\(boundary)--\r\n".utf8))

        var req = URLRequest(url: endpoint)
        req.httpMethod = "POST"
        req.timeoutInterval = 30
        req.httpBody = body
        req.setValue("multipart/form-data; boundary=\(boundary)", forHTTPHeaderField: "Content-Type")
        req.setValue("application/json", forHTTPHeaderField: "Accept")
        req.setValue("RegentsMobile/\(submission.appVersion) (iOS)", forHTTPHeaderField: "User-Agent")
        return req
    }

    public static func submit(
        _ submission: RegentFeedbackSubmission,
        allowedConnections: AllowedConnectionsPolicy,
        networkPosture: RegentNetworkPosture = RegentNetworkState.shared.posture,
        endpoint: URL = productionEndpoint,
        dataLoader: DataLoader? = nil
    ) async throws(RegentFeedbackError) -> RegentFeedbackReceipt {
        let request = try buildRequest(
            submission,
            allowedConnections: allowedConnections,
            isOnline: networkPosture.isOnline,
            endpoint: endpoint
        )

        let data: Data
        let response: URLResponse
        do {
            if let dataLoader {
                (data, response) = try await dataLoader(request)
            } else {
                let session = RegentsHTTP.ephemeralNoRedirectSession(timeout: 30)
                defer { session.finishTasksAndInvalidate() }
                (data, response) = try await session.data(for: request)
            }
        } catch {
            if RegentsRetryPolicy.isOfflineError(error) { throw .offline }
            throw .networkError(error.localizedDescription)
        }

        guard let http = response as? HTTPURLResponse else {
            throw .networkError("Unexpected non-HTTP response.")
        }
        if (200..<300).contains(http.statusCode) {
            do {
                return try RegentsJSON.decode(RegentFeedbackReceipt.self, from: data)
            } catch {
                throw .serverRejected(status: http.statusCode, message: "Invalid receipt from Sentinel.")
            }
        }
        if http.statusCode == 429 {
            throw .rateLimited(retryAfterSeconds: http.value(forHTTPHeaderField: "Retry-After").flatMap(Int.init))
        }
        struct ErrEnv: Decodable { struct Inner: Decodable { let message: String? }; let error: Inner? }
        let msg = (try? RegentsJSON.decode(ErrEnv.self, from: data).error?.message) ?? "Sentinel returned HTTP \(http.statusCode)."
        throw .serverRejected(status: http.statusCode, message: msg)
    }

    private static func encodeImage(_ image: CGImage, type: CFString, quality: Double?) -> Data? {
        let out = NSMutableData()
        guard let dest = CGImageDestinationCreateWithData(out, type, 1, nil) else { return nil }
        let props = quality.map { [kCGImageDestinationLossyCompressionQuality: $0] as CFDictionary }
        CGImageDestinationAddImage(dest, image, props)
        return CGImageDestinationFinalize(dest) ? (out as Data) : nil
    }

    private static func downscaleIfNeeded(_ image: CGImage, maxEdge: Int) -> CGImage {
        let longest = max(image.width, image.height)
        guard longest > maxEdge, longest > 0 else { return image }
        let scale = Double(maxEdge) / Double(longest)
        let w = max(1, Int((Double(image.width) * scale).rounded()))
        let h = max(1, Int((Double(image.height) * scale).rounded()))
        let cs = CGColorSpace(name: CGColorSpace.sRGB) ?? CGColorSpaceCreateDeviceRGB()
        guard let ctx = CGContext(
            data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: 0,
            space: cs, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ) else { return image }
        ctx.interpolationQuality = .high
        ctx.draw(image, in: CGRect(x: 0, y: 0, width: w, height: h))
        return ctx.makeImage() ?? image
    }

    private static func sanitizeFilename(_ raw: String) -> String {
        let allowed = CharacterSet(charactersIn: "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789._-")
        let cleaned = String((raw as NSString).lastPathComponent.unicodeScalars.map { allowed.contains($0) ? Character($0) : "_" })
        let trimmed = cleaned.trimmingCharacters(in: CharacterSet(charactersIn: "._"))
        return trimmed.isEmpty ? "screenshot" : String(trimmed.prefix(64))
    }

    private static func ensureExtension(_ filename: String, ext: String) -> String {
        let base = (filename as NSString).deletingPathExtension
        return "\(base.isEmpty ? "screenshot" : base).\(ext)"
    }
}
