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

    @Test("AppIntent metadata contains no Apple platform or trademark words (ITMS-90626)")
    func appIntentMetadataExcludesApplePlatformWords() throws {
        let testFileURL = URL(fileURLWithPath: #filePath)
        let repoRoot = testFileURL
            .deletingLastPathComponent() // RegentsKitTests
            .deletingLastPathComponent() // Tests
            .deletingLastPathComponent() // RegentsKit
            .deletingLastPathComponent() // Packages
            .deletingLastPathComponent() // repo root

        let intentFiles = [
            "RegentsMobile/Sources/RegentsAppIntents.swift",
            "RegentsMobile/Extensions/RegentsWidgets/RegentsWidgetsBundle.swift",
        ]

        let forbiddenRegex = try NSRegularExpression(
            pattern: #"\b(mac|macos|iphone|ipad|ipados|apple|siri|ios|watch|watchos|tvos|visionos|homepod|airpods|macbook|imac)\b"#,
            options: [.caseInsensitive]
        )
        let stringLiteralRegex = try NSRegularExpression(
            pattern: #""((?:\\.|[^"\\])*)""#,
            options: []
        )

        for relativePath in intentFiles {
            let fileURL = repoRoot.appendingPathComponent(relativePath)
            let source = try String(contentsOf: fileURL, encoding: .utf8)
            var insideIntentOrShortcut = false
            var braceDepth = 0

            for (index, rawLine) in source.components(separatedBy: .newlines).enumerated() {
                let codeLine = rawLine.components(separatedBy: "//").first ?? rawLine
                if !insideIntentOrShortcut && (codeLine.contains(": AppIntent") || codeLine.contains(": AppShortcutsProvider")) {
                    insideIntentOrShortcut = true
                    braceDepth = 0
                }
                guard insideIntentOrShortcut else { continue }

                // Check declaration identifier itself (e.g., struct FooIntent: AppIntent)
                if codeLine.contains(": AppIntent") {
                    let typeRange = NSRange(codeLine.startIndex..., in: codeLine)
                    let matches = forbiddenRegex.matches(in: codeLine, range: typeRange)
                    #expect(matches.isEmpty, "Forbidden word in AppIntent declaration at \(relativePath):\(index + 1): \(codeLine)")
                }

                // Check all string literals inside AppIntent / AppShortcutsProvider blocks
                let lineRange = NSRange(codeLine.startIndex..., in: codeLine)
                for literalMatch in stringLiteralRegex.matches(in: codeLine, range: lineRange) {
                    guard let range = Range(literalMatch.range(at: 1), in: codeLine) else { continue }
                    let literal = String(codeLine[range])
                    let literalNSRange = NSRange(literal.startIndex..., in: literal)
                    let forbiddenMatches = forbiddenRegex.matches(in: literal, range: literalNSRange)
                    #expect(
                        forbiddenMatches.isEmpty,
                        "ITMS-90626 violation in \(relativePath):\(index + 1): \"\(literal)\""
                    )
                }

                for ch in codeLine {
                    if ch == "{" { braceDepth += 1 }
                    else if ch == "}" { braceDepth -= 1 }
                }
                if braceDepth <= 0 && codeLine.contains("}") {
                    insideIntentOrShortcut = false
                }
            }
        }
    }
}
