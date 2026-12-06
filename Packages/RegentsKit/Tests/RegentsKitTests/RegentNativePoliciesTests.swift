import Foundation
import RegentsCore
import Testing

@Suite("RegentNativePolicies")
struct RegentNativePoliciesTests {
    @Test("RegentAppLockPolicy honors 30-second grace window and clock skew protection")
    func appLockGraceWindow() {
        let t0 = Date(timeIntervalSince1970: 1_765_100_000)
        // Disabled never locks
        #expect(!RegentAppLockPolicy.shouldLock(appLockEnabled: false, backgroundedAt: t0, now: t0.addingTimeInterval(300)))
        // Missing timestamp never locks
        #expect(!RegentAppLockPolicy.shouldLock(appLockEnabled: true, backgroundedAt: nil, now: t0))
        // Quick switch to Coinbase / Safari (15s) stays unlocked
        #expect(!RegentAppLockPolicy.shouldLock(appLockEnabled: true, backgroundedAt: t0, now: t0.addingTimeInterval(15)))
        #expect(!RegentAppLockPolicy.shouldLock(appLockEnabled: true, backgroundedAt: t0, now: t0.addingTimeInterval(29.9)))
        // At and past 30s locks cleanly
        #expect(RegentAppLockPolicy.shouldLock(appLockEnabled: true, backgroundedAt: t0, now: t0.addingTimeInterval(30)))
        #expect(RegentAppLockPolicy.shouldLock(appLockEnabled: true, backgroundedAt: t0, now: t0.addingTimeInterval(120)))
        // Backward clock jump > 5s fails closed (locks)
        #expect(RegentAppLockPolicy.shouldLock(appLockEnabled: true, backgroundedAt: t0, now: t0.addingTimeInterval(-10)))
    }

    @Test("RegentQuickAction maps all 4 Home Screen shortcuts cleanly to deep link routes")
    func quickActionsMapping() {
        #expect(RegentQuickAction.allCases.count == 4)
        #expect(RegentQuickAction.pendingRequests.subtitle(pendingRequestCount: 0) == "Review Base USDC requests")
        #expect(RegentQuickAction.pendingRequests.subtitle(pendingRequestCount: 3) == "3 awaiting your signature")
        #expect(RegentsDeepLinkRoute.parse(RegentQuickAction.newChat.deepLinkURL) == .chat(newThread: true))
        #expect(RegentsDeepLinkRoute.parse(RegentQuickAction.pendingRequests.deepLinkURL) == .requests(requestID: nil))
        #expect(RegentsDeepLinkRoute.parse(RegentQuickAction.sendUSDC.deepLinkURL) == .wallet(rampID: nil, openSend: true))
        #expect(RegentsDeepLinkRoute.parse(RegentQuickAction.macScreenshots.deepLinkURL) == .agents(openScreenshots: true))
    }

    @Test("RegentNetworkPosture flags cellular/Low Data Mode downloads and offline banner")
    func networkPostureChecks() {
        #expect(!RegentNetworkPosture.onlineWiFi.shouldWarnBeforeLargeDownload)
        #expect(RegentNetworkPosture.onlineWiFi.offlineBannerLabel == nil)

        let cellular = RegentNetworkPosture(isOnline: true, isExpensive: true, isConstrained: false)
        #expect(cellular.shouldWarnBeforeLargeDownload)
        #expect(cellular.offlineBannerLabel == nil)

        let constrained = RegentNetworkPosture(isOnline: true, isExpensive: false, isConstrained: true)
        #expect(constrained.shouldWarnBeforeLargeDownload)

        #expect(!RegentNetworkPosture.offline.shouldWarnBeforeLargeDownload)
        #expect(RegentNetworkPosture.offline.offlineBannerLabel == "Offline · On-Device Ready")
    }

    @Test("RegentCommandPaletteMatcher ranks prefix > word boundary > substring > fuzzy subsequence")
    func commandPaletteRanking() {
        let items: [RegentCommandPaletteMatcher.Candidate] = [
            .init(id: "deck", title: "Control Deck", keywords: ["ram", "gpu", "sparkline", "inkling"]),
            .init(id: "send", title: "Send Base USDC", keywords: ["transfer", "pay", "wallet"]),
            .init(id: "privacy", title: "Hide Balances", keywords: ["privacy", "shield", "mask"]),
            .init(id: "screenshots", title: "Find Mac Screenshots", keywords: ["cloak", "search", "mac"]),
        ]

        #expect(RegentCommandPaletteMatcher.rank(items, query: "") == ["deck", "send", "privacy", "screenshots"])
        #expect(RegentCommandPaletteMatcher.rank(items, query: "send").first == "send")
        #expect(RegentCommandPaletteMatcher.rank(items, query: "gpu").first == "deck")
        #expect(RegentCommandPaletteMatcher.rank(items, query: "usdc").first == "send")
        #expect(RegentCommandPaletteMatcher.rank(items, query: "fms").first == "screenshots")
        #expect(RegentCommandPaletteMatcher.rank(items, query: "zzzzz").isEmpty)
    }
}
