import Foundation

// MARK: - Biometric App Lock Policy (Grace-Window Aware)

public enum RegentAppLockPolicy {
    /// Default 30-second grace window so quick switches to Coinbase or Safari never trigger annoying re-prompts.
    public static let defaultGraceInterval: TimeInterval = 30

    public static func shouldLock(
        appLockEnabled: Bool,
        backgroundedAt: Date?,
        now: Date = Date(),
        graceInterval: TimeInterval = defaultGraceInterval
    ) -> Bool {
        guard appLockEnabled, let backgroundedAt else { return false }
        let elapsed = now.timeIntervalSince(backgroundedAt)
        // Lock if elapsed >= graceInterval, or if the system clock jumped backwards significantly (> 5s).
        return elapsed >= graceInterval || elapsed < -5
    }
}

// MARK: - Home Screen Long-Press Quick Actions

public enum RegentQuickAction: String, CaseIterable, Sendable, Equatable {
    case newChat = "com.regentslabs.mobile.shortcut.new-chat"
    case sendUSDC = "com.regentslabs.mobile.shortcut.send-usdc"
    case pendingRequests = "com.regentslabs.mobile.shortcut.pending-requests"
    case macScreenshots = "com.regentslabs.mobile.shortcut.mac-screenshots"

    public var title: String {
        switch self {
        case .newChat: "New Private Chat"
        case .sendUSDC: "Send Base USDC"
        case .pendingRequests: "Agent Requests"
        case .macScreenshots: "Find Mac Screenshots"
        }
    }

    public var systemSymbol: String {
        switch self {
        case .newChat: "bubble.left.and.text.bubble.right"
        case .sendUSDC: "arrow.up.right.circle"
        case .pendingRequests: "bell.badge"
        case .macScreenshots: "photo.on.rectangle.angled"
        }
    }

    public func subtitle(pendingRequestCount: Int) -> String {
        switch self {
        case .newChat:
            "On-device Inkling 2 Mini"
        case .sendUSDC:
            "Gasless Smart Account transfer"
        case .pendingRequests:
            if pendingRequestCount > 0 {
                "\(pendingRequestCount) awaiting your signature"
            } else {
                "Review Base USDC requests"
            }
        case .macScreenshots:
            "Search paired Cloak folders"
        }
    }

    public var deepLinkURL: URL {
        switch self {
        case .newChat: URL(string: "regentsmobile://chat?new=1")!
        case .sendUSDC: URL(string: "regentsmobile://wallet?action=send")!
        case .pendingRequests: URL(string: "regentsmobile://requests")!
        case .macScreenshots: URL(string: "regentsmobile://agents?action=screenshots")!
        }
    }
}

// MARK: - Network Connectivity & Cellular Download Guard

public struct RegentNetworkPosture: Equatable, Sendable {
    public let isOnline: Bool
    public let isExpensive: Bool
    public let isConstrained: Bool

    public init(isOnline: Bool, isExpensive: Bool, isConstrained: Bool) {
        self.isOnline = isOnline
        self.isExpensive = isExpensive
        self.isConstrained = isConstrained
    }

    public static let onlineWiFi = RegentNetworkPosture(isOnline: true, isExpensive: false, isConstrained: false)
    public static let offline = RegentNetworkPosture(isOnline: false, isExpensive: false, isConstrained: false)

    /// True when downloading the 9.45 GB Inkling weights should prompt about cellular or Low Data Mode usage.
    public var shouldWarnBeforeLargeDownload: Bool {
        isOnline && (isExpensive || isConstrained)
    }

    public var offlineBannerLabel: String? {
        guard !isOnline else { return nil }
        return "Offline · On-Device Ready"
    }
}

// MARK: - Quick Command Palette Fuzzy Matcher

public enum RegentCommandPaletteMatcher {
    public struct Candidate: Sendable, Equatable {
        public let id: String
        public let title: String
        public let keywords: [String]

        public init(id: String, title: String, keywords: [String] = []) {
            self.id = id
            self.title = title
            self.keywords = keywords
        }
    }

    /// Ranks candidates by exact prefix > word-boundary prefix > substring > ordered subsequence match.
    public static func rank(_ candidates: [Candidate], query rawQuery: String) -> [String] {
        let query = rawQuery.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard !query.isEmpty else { return candidates.map(\.id) }

        var scored: [(id: String, score: Int, index: Int)] = []
        for (idx, item) in candidates.enumerated() {
            let fields = [item.title] + item.keywords
            var best = 0
            for (fieldIndex, field) in fields.enumerated() {
                let lower = field.lowercased()
                let bonus = fieldIndex == 0 ? 40 : 0
                if lower == query {
                    best = max(best, 500 + bonus)
                } else if lower.hasPrefix(query) {
                    best = max(best, 400 + bonus)
                } else if lower.split(whereSeparator: { !$0.isLetter && !$0.isNumber }).contains(where: { $0.hasPrefix(query) }) {
                    best = max(best, 300 + bonus)
                } else if lower.contains(query) {
                    best = max(best, 200 + bonus)
                } else if isSubsequence(query, in: lower) {
                    best = max(best, 100 + bonus)
                }
            }
            if best > 0 {
                scored.append((item.id, best, idx))
            }
        }
        return scored
            .sorted { lhs, rhs in
                if lhs.score != rhs.score { return lhs.score > rhs.score }
                return lhs.index < rhs.index
            }
            .map(\.id)
    }

    private static func isSubsequence(_ needle: String, in haystack: String) -> Bool {
        var nIdx = needle.startIndex
        var hIdx = haystack.startIndex
        while nIdx < needle.endIndex && hIdx < haystack.endIndex {
            if needle[nIdx] == haystack[hIdx] {
                nIdx = needle.index(after: nIdx)
            }
            hIdx = haystack.index(after: hIdx)
        }
        return nIdx == needle.endIndex
    }
}
