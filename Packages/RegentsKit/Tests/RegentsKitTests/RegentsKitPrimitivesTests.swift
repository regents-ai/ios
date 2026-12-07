import Foundation
import RegentsCore
import Testing

@Suite("RegentsKitPrimitives")
struct RegentsKitPrimitivesTests {
    // MARK: - RegentsJSON

    private struct SamplePayload: Codable, Sendable, Equatable {
        let zebra: Int
        let alpha: String
        let url: String
    }

    private struct DatedPayload: Codable, Sendable, Equatable {
        let createdAt: Date
    }

    @Test("RegentsJSON encodes standard, sorted-keys, and pretty-sorted-keys without escaping slashes")
    func regentsJSONEncodingVariants() throws {
        let payload = SamplePayload(zebra: 42, alpha: "hello", url: "https://regents.sh/mobile/v1")

        let compact = try RegentsJSON.encode(payload)
        let decoded = try RegentsJSON.decode(SamplePayload.self, from: compact)
        #expect(decoded == payload)

        let sortedData = try RegentsJSON.encodeSortedKeys(payload)
        let sortedText = try #require(String(data: sortedData, encoding: .utf8))
        #expect(sortedText == #"{"alpha":"hello","url":"https:\/\/regents.sh\/mobile\/v1","zebra":42}"#)

        let prettyData = try RegentsJSON.encodePrettySortedKeys(payload)
        let prettyText = try #require(String(data: prettyData, encoding: .utf8))
        #expect(prettyText.contains("\n"))
        #expect(prettyText.contains(#""url" : "https://regents.sh/mobile/v1""#))
        let alphaIdx = try #require(prettyText.range(of: #""alpha""#)?.lowerBound)
        let urlIdx = try #require(prettyText.range(of: #""url""#)?.lowerBound)
        let zebraIdx = try #require(prettyText.range(of: #""zebra""#)?.lowerBound)
        #expect(alphaIdx < urlIdx && urlIdx < zebraIdx)
    }

    @Test("RegentsJSON decodeISO8601 and decodeRFC3339 handle standard, fractional, offset, and invalid dates")
    func regentsJSONDateDecoding() throws {
        let isoJSON = Data(#"{"createdAt":"2026-12-07T15:06:00Z"}"#.utf8)
        let isoDecoded = try RegentsJSON.decodeISO8601(DatedPayload.self, from: isoJSON)
        #expect(Int(isoDecoded.createdAt.timeIntervalSince1970) == 1_796_655_960)

        let rfcFractional = Data(#"{"createdAt":"2026-12-07T15:06:00.250Z"}"#.utf8)
        let rfcDecoded = try RegentsJSON.decodeRFC3339(DatedPayload.self, from: rfcFractional)
        #expect(abs(rfcDecoded.createdAt.timeIntervalSince1970 - 1_796_655_960.250) < 0.002)

        let rfcOffset = Data(#"{"createdAt":"2026-12-07T10:06:00-05:00"}"#.utf8)
        let rfcOffsetDecoded = try RegentsJSON.decodeRFC3339(DatedPayload.self, from: rfcOffset)
        #expect(Int(rfcOffsetDecoded.createdAt.timeIntervalSince1970) == 1_796_655_960)

        #expect(throws: DecodingError.self) {
            _ = try RegentsJSON.decode(SamplePayload.self, from: Data("not-json".utf8))
        }
        #expect(throws: DecodingError.self) {
            _ = try RegentsJSON.decodeISO8601(DatedPayload.self, from: Data(#"{"createdAt":"not-a-date"}"#.utf8))
        }
        #expect(throws: DecodingError.self) {
            _ = try RegentsJSON.decodeRFC3339(DatedPayload.self, from: Data(#"{"createdAt":"not-a-date"}"#.utf8))
        }
    }

    @Test("RegentsJSON supports concurrent Swift 6 TaskGroup encode and decode calls without contention errors")
    func regentsJSONConcurrentTaskGroup() async throws {
        let expectedTimestamp = 1_796_655_960
        try await withThrowingTaskGroup(of: Void.self) { group in
            for i in 0..<64 {
                group.addTask {
                    let item = SamplePayload(zebra: i, alpha: "item-\(i)", url: "https://regents.sh/items/\(i)")
                    let raw = try RegentsJSON.encode(item)
                    let sorted = try RegentsJSON.encodeSortedKeys(item)
                    let pretty = try RegentsJSON.encodePrettySortedKeys(item)

                    #expect(try RegentsJSON.decode(SamplePayload.self, from: raw) == item)
                    #expect(try RegentsJSON.decode(SamplePayload.self, from: sorted) == item)
                    #expect(try RegentsJSON.decode(SamplePayload.self, from: pretty) == item)

                    let iso = Data(#"{"createdAt":"2026-12-07T15:06:00Z"}"#.utf8)
                    let rfc = Data(#"{"createdAt":"2026-12-07T15:06:00.500Z"}"#.utf8)
                    let d1 = try RegentsJSON.decodeISO8601(DatedPayload.self, from: iso)
                    let d2 = try RegentsJSON.decodeRFC3339(DatedPayload.self, from: rfc)
                    #expect(Int(d1.createdAt.timeIntervalSince1970) == expectedTimestamp)
                    #expect(abs(d2.createdAt.timeIntervalSince1970 - (Double(expectedTimestamp) + 0.5)) < 0.002)
                }
            }
            try await group.waitForAll()
        }
    }

    // MARK: - RegentsHTTP

    @Test("RegentsHTTP buildURL, encodedPathComponent, and makeJSONRequest construct canonical requests")
    func regentsHTTPRequestConstruction() throws {
        let baseWithSlash = try #require(URL(string: "https://api.regents.sh/v1/"))
        let baseNoSlash = try #require(URL(string: "https://api.regents.sh/v1"))

        let url1 = try #require(RegentsHTTP.buildURL(base: baseWithSlash, path: "/agents"))
        let url2 = try #require(RegentsHTTP.buildURL(base: baseNoSlash, path: "/agents"))
        #expect(url1.absoluteString == "https://api.regents.sh/v1/agents")
        #expect(url2.absoluteString == "https://api.regents.sh/v1/agents")

        let queryURL = try #require(RegentsHTTP.buildURL(
            base: baseNoSlash,
            path: "/activity",
            query: [URLQueryItem(name: "limit", value: "25"), URLQueryItem(name: "cursor", value: "abc+1")]
        ))
        let components = try #require(URLComponents(url: queryURL, resolvingAgainstBaseURL: false))
        #expect(components.path == "/v1/activity")
        #expect(components.queryItems?.count == 2)

        #expect(RegentsHTTP.encodedPathComponent("agent one?x=1#frag") == "agent%20one%3Fx=1%23frag")

        let body = Data(#"{"ok":true}"#.utf8)
        let authedReq = RegentsHTTP.makeJSONRequest(
            url: url1,
            method: "POST",
            bearerToken: "tok_123",
            accept: "text/event-stream",
            extraHeaders: ["X-Regents-Client": "ios"],
            bodyData: body,
            timeout: 12,
            cachePolicy: .reloadIgnoringLocalCacheData
        )
        #expect(authedReq.httpMethod == "POST")
        #expect(authedReq.value(forHTTPHeaderField: "Accept") == "text/event-stream")
        #expect(authedReq.value(forHTTPHeaderField: "Authorization") == "Bearer tok_123")
        #expect(authedReq.value(forHTTPHeaderField: "X-Regents-Client") == "ios")
        #expect(authedReq.value(forHTTPHeaderField: "Content-Type") == "application/json")
        #expect(authedReq.httpBody == body)
        #expect(authedReq.timeoutInterval == 12)
        #expect(authedReq.cachePolicy == .reloadIgnoringLocalCacheData)

        let unauthedReq = RegentsHTTP.makeJSONRequest(url: url1, method: "GET", bearerToken: "")
        #expect(unauthedReq.value(forHTTPHeaderField: "Authorization") == nil)
        #expect(unauthedReq.value(forHTTPHeaderField: "Content-Type") == nil)
        #expect(unauthedReq.httpBody == nil)
    }

    @Test("RegentsHTTP sendRaw decodes APIErrorEnvelope, HTTP fallbacks, and transport failures")
    func regentsHTTPSendRawAndErrorEnvelope() async throws {
        let targetURL = try #require(URL(string: "https://api.regents.sh/mobile/test"))
        let req = RegentsHTTP.makeJSONRequest(url: targetURL, method: "GET")

        // 200 OK
        let okData = try await RegentsHTTP.sendRaw(request: req) { request in
            let resp = HTTPURLResponse(url: request.url!, statusCode: 200, httpVersion: nil, headerFields: nil)!
            return (Data("ok".utf8), resp)
        }
        #expect(String(data: okData, encoding: .utf8) == "ok")

        // 429 with structured APIErrorEnvelope
        let envelopeData = Data(#"{"error":{"code":"RATE_LIMITED","message":"Too many requests"}}"#.utf8)
        let directEnvelope = try RegentsJSON.decode(APIErrorEnvelope.self, from: envelopeData)
        #expect(directEnvelope.error.code == "RATE_LIMITED")
        #expect(directEnvelope.error.message == "Too many requests")

        await #expect(throws: RegentsAPIError.http(status: 429, code: "RATE_LIMITED", message: "Too many requests")) {
            _ = try await RegentsHTTP.sendRaw(request: req) { request in
                let resp = HTTPURLResponse(url: request.url!, statusCode: 429, httpVersion: nil, headerFields: nil)!
                return (envelopeData, resp)
            }
        }

        // 503 with plain-text body -> fallback HTTP503 error
        do {
            _ = try await RegentsHTTP.sendRaw(request: req) { request in
                let resp = HTTPURLResponse(url: request.url!, statusCode: 503, httpVersion: nil, headerFields: nil)!
                return (Data("Service Unavailable".utf8), resp)
            }
            Issue.record("Expected RegentsAPIError.http for 503")
        } catch {
            if case .http(let status, let code, _) = error {
                #expect(status == 503)
                #expect(code == "HTTP503")
            } else {
                Issue.record("Expected .http error, got \(error)")
            }
        }

        // Non-HTTP response -> transport
        await #expect(throws: RegentsAPIError.transport("non-HTTP response")) {
            _ = try await RegentsHTTP.sendRaw(request: req) { request in
                (Data(), URLResponse(url: request.url!, mimeType: nil, expectedContentLength: 0, textEncodingName: nil))
            }
        }
    }

    @Test("RegentsHTTP NoRedirectDelegate refuses HTTP redirects")
    func regentsHTTPNoRedirectDelegateRefusal() async throws {
        let delegate = RegentsHTTP.NoRedirectDelegate()
        let session = RegentsHTTP.ephemeralNoRedirectSession(timeout: 5)
        defer { session.invalidateAndCancel() }

        let origURL = try #require(URL(string: "https://api.regents.sh/start"))
        let nextURL = try #require(URL(string: "https://evil.example.com/steal-token"))
        let task = session.dataTask(with: origURL)
        defer { task.cancel() }

        let redirectResponse = try #require(HTTPURLResponse(
            url: origURL,
            statusCode: 302,
            httpVersion: "HTTP/1.1",
            headerFields: ["Location": nextURL.absoluteString]
        ))

        let redirectedRequest: URLRequest? = await withCheckedContinuation { continuation in
            delegate.urlSession(
                session,
                task: task,
                willPerformHTTPRedirection: redirectResponse,
                newRequest: URLRequest(url: nextURL)
            ) { result in
                continuation.resume(returning: result)
            }
        }
        #expect(redirectedRequest == nil)
    }

    // MARK: - RegentsTimestamp

    @Test("RegentsTimestamp parses fractional and whole-second ISO8601 dates and rejects blanks")
    func regentsTimestampEdgeCases() throws {
        #expect(RegentsTimestamp.parse(nil) == nil)
        #expect(RegentsTimestamp.parse("") == nil)
        #expect(RegentsTimestamp.parse("   \n\t ") == nil)
        #expect(RegentsTimestamp.parse("not-a-timestamp") == nil)

        let whole = try #require(RegentsTimestamp.parse("  2026-12-07T15:06:00Z  "))
        let frac = try #require(RegentsTimestamp.parse("2026-12-07T15:06:00.375Z"))
        #expect(Int(whole.timeIntervalSince1970) == 1_796_655_960)
        #expect(abs(frac.timeIntervalSince(whole) - 0.375) < 0.002)

        let formatted = RegentsTimestamp.format(frac)
        let roundTripped = try #require(RegentsTimestamp.parse(formatted))
        #expect(abs(roundTripped.timeIntervalSince(frac)) < 0.002)
    }

    // MARK: - CloakEndpointValidator

    @Test("CloakEndpointValidator enforces Tailscale HTTPS, private/local LAN hosts, and invite token bounds")
    func cloakEndpointValidatorEdgeCases() {
        // Tailscale origins
        #expect(CloakEndpointValidator.validatedTailscaleOrigin(" https://mac.tail123.ts.net:8443/ ")?.absoluteString == "https://mac.tail123.ts.net:8443")
        #expect(CloakEndpointValidator.validatedTailscaleOrigin("http://mac.tail123.ts.net") == nil)
        #expect(CloakEndpointValidator.validatedTailscaleOrigin("https://ts.net") == nil)
        #expect(CloakEndpointValidator.validatedTailscaleOrigin("https://evil.example.com") == nil)
        #expect(CloakEndpointValidator.validatedTailscaleOrigin("https://user:pass@mac.tail123.ts.net") == nil)
        #expect(CloakEndpointValidator.validatedTailscaleOrigin("https://mac.tail123.ts.net/api") == nil)
        #expect(CloakEndpointValidator.validatedTailscaleOrigin("https://mac.tail123.ts.net?x=1") == nil)
        #expect(CloakEndpointValidator.validatedTailscaleOrigin("https://mac.tail123.ts.net#frag") == nil)

        // LAN origins
        #expect(CloakEndpointValidator.validatedLANOrigin("http://localhost:17654")?.absoluteString == "http://localhost:17654")
        #expect(CloakEndpointValidator.validatedLANOrigin("https://studio.local/")?.absoluteString == "https://studio.local")
        #expect(CloakEndpointValidator.validatedLANOrigin("http://192.168.1.42:17654") != nil)
        #expect(CloakEndpointValidator.validatedLANOrigin("http://10.0.0.1") != nil)
        #expect(CloakEndpointValidator.validatedLANOrigin("http://172.16.0.1") != nil)
        #expect(CloakEndpointValidator.validatedLANOrigin("http://172.31.255.254") != nil)
        #expect(CloakEndpointValidator.validatedLANOrigin("http://100.64.0.1") == nil)
        #expect(CloakEndpointValidator.validatedLANOrigin("http://100.100.100.100") == nil)
        #expect(CloakEndpointValidator.validatedLANOrigin("http://[::1]:17654") != nil)
        #expect(CloakEndpointValidator.validatedLANOrigin("http://[fe80::1]:8080") != nil)
        #expect(CloakEndpointValidator.validatedLANOrigin("http://[fd12:3456::1]") != nil)

        // Reject public IPs, out-of-range RFC1918/CGNAT, bad schemes, and paths
        #expect(CloakEndpointValidator.validatedLANOrigin("http://172.15.0.1") == nil)
        #expect(CloakEndpointValidator.validatedLANOrigin("http://172.32.0.1") == nil)
        #expect(CloakEndpointValidator.validatedLANOrigin("http://100.63.0.1") == nil)
        #expect(CloakEndpointValidator.validatedLANOrigin("http://100.128.0.1") == nil)
        #expect(CloakEndpointValidator.validatedLANOrigin("http://8.8.8.8") == nil)
        #expect(CloakEndpointValidator.validatedLANOrigin("http://localhost/path") == nil)
        #expect(CloakEndpointValidator.validatedLANOrigin("ftp://localhost:17654") == nil)

        // Invite tokens
        #expect(CloakEndpointValidator.isValidInviteToken("AbC_09-xyz"))
        #expect(CloakEndpointValidator.isValidInviteToken(String(repeating: "a", count: 256)))
        #expect(!CloakEndpointValidator.isValidInviteToken(""))
        #expect(!CloakEndpointValidator.isValidInviteToken(String(repeating: "a", count: 257)))
        #expect(!CloakEndpointValidator.isValidInviteToken("bad token"))
        #expect(!CloakEndpointValidator.isValidInviteToken("bad/token"))
    }

    // MARK: - CloakLocalWalletsSummary.refillTargets

    @Test("CloakLocalWalletsSummary.refillTargets filters invalid/disabled rails and resolves Base primary target")
    func cloakLocalWalletsSummaryRefillTargets() {
        let validAddr1 = "0x1111111111111111111111111111111111111111"
        let validAddr2 = "0x2222222222222222222222222222222222222222"
        let validAddr3 = "0x3333333333333333333333333333333333333333"

        // Case 1: Only non-Base rails refillable; Base rails have invalid address or canRefill=false
        let nonBaseSummary = CloakLocalWalletsSummary(
            generatedAt: "2026-12-07T15:00:00Z",
            deviceName: "Studio Mac",
            securityProfile: .privateCloud,
            totalSpendableMicroUSD: 5_000_000,
            formattedTotalUSD: "$5.00",
            isLowBalance: false,
            boundless: CloakBoundlessWalletSummary(
                status: .ready, depositAddress: validAddr1,
                walletBalanceMicroUSD: 1_000_000, activeDepositMicroUSD: 0, totalMicroUSD: 1_000_000, canRefill: true
            ),
            surplus: CloakSurplusWalletSummary(
                status: .idle, depositAddress: "not-an-evm-address",
                walletBalanceMicroUSD: 0, apiCreditMicroUSD: 0, totalMicroUSD: 0, canRefill: true
            ),
            venice: CloakVeniceWalletSummary(
                status: .idle, depositAddress: validAddr2,
                walletBalanceMicroUSD: 0, usdCreditMicroUSD: 0, diemCreditMicroUSD: 0, totalMicroUSD: 0, canRefill: false
            ),
            arc: CloakArcWalletSummary(
                status: .ready, depositAddress: validAddr3,
                erc20BalanceMicroUSD: 4_000_000, gatewayBalanceMicroUSD: 0, totalMicroUSD: 4_000_000, canRefill: true
            ),
            shielded: CloakShieldedWalletSummary(status: .idle)
        )
        #expect(nonBaseSummary.refillTargets.map(\.rail) == [.boundless, .arc])
        #expect(nonBaseSummary.primaryBaseRefillTarget == nil)

        // Case 2: Venice refillable on Base (chain 8453) while Surplus disabled -> primaryBaseRefillTarget == .venice
        let venicePrimarySummary = CloakLocalWalletsSummary(
            generatedAt: "2026-12-07T15:00:00Z",
            deviceName: "Studio Mac",
            securityProfile: .privateCloud,
            totalSpendableMicroUSD: 2_000_000,
            formattedTotalUSD: "$2.00",
            isLowBalance: false,
            boundless: CloakBoundlessWalletSummary(
                status: .idle, depositAddress: nil,
                walletBalanceMicroUSD: 0, activeDepositMicroUSD: 0, totalMicroUSD: 0, canRefill: false
            ),
            surplus: CloakSurplusWalletSummary(
                status: .idle, depositAddress: validAddr1,
                walletBalanceMicroUSD: 0, apiCreditMicroUSD: 0, totalMicroUSD: 0, canRefill: false
            ),
            venice: CloakVeniceWalletSummary(
                status: .ready, depositAddress: validAddr2,
                walletBalanceMicroUSD: 2_000_000, usdCreditMicroUSD: 0, diemCreditMicroUSD: 0, totalMicroUSD: 2_000_000, canRefill: true
            ),
            arc: CloakArcWalletSummary(
                status: .idle, depositAddress: validAddr3,
                erc20BalanceMicroUSD: 0, gatewayBalanceMicroUSD: 0, totalMicroUSD: 0, canRefill: false
            ),
            shielded: CloakShieldedWalletSummary(status: .idle)
        )
        #expect(venicePrimarySummary.refillTargets.map(\.rail) == [.venice])
        #expect(venicePrimarySummary.primaryBaseRefillTarget?.rail == .venice)
        #expect(venicePrimarySummary.primaryBaseRefillTarget?.depositAddress.lowercased == validAddr2)
    }

    // MARK: - Markdown.cachedBlocks(for:)

    @Test("Markdown.cachedBlocks(for:) handles empty, nested quotes, cache hits, cache clear, and concurrency")
    func markdownCachedBlocksEdgeCases() async {
        Markdown.clearBlockCache()

        #expect(Markdown.cachedBlocks(for: "").isEmpty)
        #expect(Markdown.cachedBlocks(for: "   \n  \n").isEmpty)

        let doc = """
        # Title

        > level 1
        > > level 2
        > > > level 3
        > > > > clamped level 4

        ```swift
        let x = 1
        ```

        | A | B |
        | - | - |
        | 1 | 2 |
        """

        let first = Markdown.cachedBlocks(for: doc)
        let second = Markdown.cachedBlocks(for: doc)
        #expect(first.count == 4)
        #expect(second.count == 4)

        if case .heading(let level, let text) = first[0] {
            #expect(level == 1 && text == "Title")
        } else {
            Issue.record("Expected heading block at index 0")
        }

        // Quote depth is capped at 3: 4th `>` stays literal inside the 3rd quote's paragraph
        if case .quote(let l1) = first[1],
           case .paragraph(let p1) = l1[0],
           case .quote(let l2) = l1[1],
           case .paragraph(let p2) = l2[0],
           case .quote(let l3) = l2[1],
           case .paragraph(let p3) = l3[0] {
            #expect(p1 == "level 1")
            #expect(p2 == "level 2")
            #expect(p3.contains("> clamped level 4"))
        } else {
            Issue.record("Expected 3-level nested quote structure")
        }

        if case .code(let code) = first[2] {
            #expect(code == "let x = 1")
        } else {
            Issue.record("Expected code block at index 2")
        }

        if case .table(let header, let rows) = first[3] {
            #expect(header == ["A", "B"])
            #expect(rows == [["1", "2"]])
        } else {
            Issue.record("Expected table block at index 3")
        }

        Markdown.clearBlockCache()
        let afterClear = Markdown.cachedBlocks(for: doc)
        #expect(afterClear.count == 4)

        await withTaskGroup(of: Int.self) { group in
            for idx in 0..<32 {
                group.addTask {
                    let sample = "## Heading \(idx % 4)\n\nBody \(idx % 4)"
                    return Markdown.cachedBlocks(for: sample).count
                }
            }
            for await count in group {
                #expect(count == 2)
            }
        }
    }
}
