import Foundation
import os

public enum RegentAppLockPolicy {
    public static let defaultGraceInterval: TimeInterval = 30

    public static func shouldLock(
        appLockEnabled: Bool, backgroundedAt: Date?, now: Date = Date(), graceInterval: TimeInterval = defaultGraceInterval
    ) -> Bool {
        guard appLockEnabled, let backgroundedAt else { return false }
        let elapsed = now.timeIntervalSince(backgroundedAt)
        return elapsed >= graceInterval || elapsed < -5
    }
}

public enum RegentQuickAction: String, CaseIterable, Sendable, Equatable {
    case newChat = "com.regentslabs.mobile.shortcut.new-chat"
    case sendUSDC = "com.regentslabs.mobile.shortcut.send-usdc"
    case pendingRequests = "com.regentslabs.mobile.shortcut.pending-requests"
    case macScreenshots = "com.regentslabs.mobile.shortcut.mac-screenshots"

    public var title: String {
        switch self {
        case .newChat: "New Private Chat"; case .sendUSDC: "Send Base USDC"
        case .pendingRequests: "Agent Requests"; case .macScreenshots: "Find Mac Screenshots"
        }
    }

    public var systemSymbol: String {
        switch self {
        case .newChat: "bubble.left.and.text.bubble.right"; case .sendUSDC: "arrow.up.right.circle"
        case .pendingRequests: "bell.badge"; case .macScreenshots: "photo.on.rectangle.angled"
        }
    }

    public func subtitle(pendingRequestCount: Int) -> String {
        switch self {
        case .newChat: "On-device Inkling 2 Mini"
        case .sendUSDC: "Gasless Smart Account transfer"
        case .pendingRequests: pendingRequestCount > 0 ? "\(pendingRequestCount) awaiting your signature" : "Review Base USDC requests"
        case .macScreenshots: "Search paired Cloak folders"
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

public struct RegentNetworkPosture: Equatable, Sendable {
    public let isOnline: Bool
    public let isExpensive: Bool
    public let isConstrained: Bool
    public let isWiFi: Bool

    public init(isOnline: Bool, isExpensive: Bool, isConstrained: Bool, isWiFi: Bool = false) {
        self.isOnline = isOnline
        self.isExpensive = isExpensive
        self.isConstrained = isConstrained
        self.isWiFi = isWiFi
    }

    public static let onlineWiFi = RegentNetworkPosture(isOnline: true, isExpensive: false, isConstrained: false, isWiFi: true)
    public static let offline = RegentNetworkPosture(isOnline: false, isExpensive: false, isConstrained: false, isWiFi: false)

    public var shouldWarnBeforeLargeDownload: Bool { isOnline && (isExpensive || isConstrained) }
    public var isLowBandwidth: Bool { isOnline && (isExpensive || isConstrained) }
    public var offlineBannerLabel: String? { isOnline ? nil : "Offline · On-Device Ready" }
    public var constrainedBannerLabel: String? { (isOnline && isConstrained) ? "Low Data Mode · Lean Sync" : nil }

    /// Adaptive API read timeout (longer on constrained/cellular links so slow responses succeed).
    public var recommendedAPIReadTimeout: TimeInterval {
        if isConstrained { return 25 }
        if isExpensive { return 20 }
        return 15
    }

    /// Adaptive parallel download segment count for large checkpoint downloads.
    /// Avoids TCP congestion thrashing on slow cellular / Low Data Mode links.
    public var recommendedDownloadSegments: Int {
        guard isOnline else { return 0 }
        if isConstrained { return 1 }
        if isExpensive { return 2 }
        return 4
    }

    /// Minimum age before auto-refreshing Venice/Boundless model catalogs on launch.
    public var recommendedCatalogRefreshInterval: TimeInterval {
        if isConstrained { return 7200 }
        if isExpensive { return 3600 }
        return 1800
    }

    /// Maximum concurrent secondary receipt polls during wallet refresh.
    public var maxConcurrentSecondaryRequests: Int {
        if !isOnline { return 0 }
        if isConstrained { return 1 }
        if isExpensive { return 2 }
        return 5
    }
}

/// Thread-safe, lock-protected live network posture shared from `NWPathMonitor` to
/// `RegentsAPIClient`, `DirectHTTPSTransport`, and `InklingModelManager`.
public final class RegentNetworkState: Sendable {
    public static let shared = RegentNetworkState()
    private let storage: OSAllocatedUnfairLock<RegentNetworkPosture>

    public init(initial: RegentNetworkPosture = .onlineWiFi) {
        self.storage = OSAllocatedUnfairLock(initialState: initial)
    }

    public var posture: RegentNetworkPosture {
        storage.withLock { $0 }
    }

    @discardableResult
    public func update(_ next: RegentNetworkPosture) -> (previous: RegentNetworkPosture, changed: Bool) {
        storage.withLock { current in
            let prev = current
            guard prev != next else { return (prev, false) }
            current = next
            return (prev, true)
        }
    }
}

public enum RegentCommandPaletteMatcher {
    public struct Candidate: Sendable, Equatable {
        public let id: String, title: String, keywords: [String]
        public init(id: String, title: String, keywords: [String] = []) {
            self.id = id; self.title = title; self.keywords = keywords
        }
    }

    public static func rank(_ candidates: [Candidate], query rawQuery: String) -> [String] {
        let query = rawQuery.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard !query.isEmpty else { return candidates.map(\.id) }
        var scored: [(id: String, score: Int, index: Int)] = []
        for (idx, item) in candidates.enumerated() {
            var best = 0
            for (fieldIndex, field) in ([item.title] + item.keywords).enumerated() {
                let lower = field.lowercased(), bonus = fieldIndex == 0 ? 40 : 0
                if lower == query { best = max(best, 500 + bonus) }
                else if lower.hasPrefix(query) { best = max(best, 400 + bonus) }
                else if lower.split(whereSeparator: { !$0.isLetter && !$0.isNumber }).contains(where: { $0.hasPrefix(query) }) { best = max(best, 300 + bonus) }
                else if lower.contains(query) { best = max(best, 200 + bonus) }
                else if isSubsequence(query, in: lower) { best = max(best, 100 + bonus) }
            }
            if best > 0 { scored.append((item.id, best, idx)) }
        }
        return scored.sorted { $0.score != $1.score ? $0.score > $1.score : $0.index < $1.index }.map(\.id)
    }

    private static func isSubsequence(_ needle: String, in haystack: String) -> Bool {
        var nIdx = needle.startIndex, hIdx = haystack.startIndex
        while nIdx < needle.endIndex && hIdx < haystack.endIndex {
            if needle[nIdx] == haystack[hIdx] { nIdx = needle.index(after: nIdx) }
            hIdx = haystack.index(after: hIdx)
        }
        return nIdx == needle.endIndex
    }
}
