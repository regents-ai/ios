import CryptoKit
import Foundation

extension TechtreeUpliftOrders {
    public static func regents(
        site: WritingModelOrders.Site,
        session: URLSession? = nil,
        tokens: @escaping WritingModelOrders.TokenProvider
    ) -> TechtreeUpliftOrders {
        let api = TechtreeUpliftOrderAPI(site: site, session: session, tokens: tokens)
        return TechtreeUpliftOrders(
            site: site,
            list: { try await api.list() },
            download: { orderId, expectedSha256, preferredFilename, destinationDirectory in
                try await api.downloadPackage(
                    orderId: orderId,
                    expectedSha256: expectedSha256,
                    preferredFilename: preferredFilename,
                    destinationDirectory: destinationDirectory
                )
            }
        )
    }
}

private struct TechtreeUpliftOrderAPI: Sendable {
    private struct ListResponse: Decodable {
        let orders: [TechtreeUpliftOrder]
    }

    private static let defaultSession = RegentsHTTP.ephemeralNoRedirectSession(timeout: 45)
    private static let maxPackageBytes = 32 * 1024 * 1024

    let site: WritingModelOrders.Site
    let session: URLSession
    let tokens: WritingModelOrders.TokenProvider

    init(
        site: WritingModelOrders.Site,
        session: URLSession? = nil,
        tokens: @escaping WritingModelOrders.TokenProvider
    ) {
        self.site = site
        self.session = session ?? Self.defaultSession
        self.tokens = tokens
    }

    func list() async throws -> [TechtreeUpliftOrder] {
        let pair = try await tokens()
        try Task.checkCancellation()
        guard !pair.access.isEmpty else { throw RegentsAPIError.unauthenticated }

        var extraHeaders: [String: String] = [:]
        if !pair.identity.isEmpty {
            extraHeaders["Privy-Id-Token"] = pair.identity
        }

        let url = URL(string: "https://\(site.rawValue)/api/v1/account/techtree/orders")!
        let req = RegentsHTTP.makeJSONRequest(
            url: url,
            method: "GET",
            bearerToken: pair.access,
            extraHeaders: extraHeaders,
            bodyData: nil,
            cachePolicy: .reloadIgnoringLocalCacheData
        )
        let (data, response) = try await session.data(for: req)
        guard let http = response as? HTTPURLResponse else {
            throw RegentsAPIError.transport("Unexpected Techtree orders response.")
        }
        if http.statusCode == 401 { throw RegentsAPIError.unauthenticated }
        if (300..<400).contains(http.statusCode) {
            throw RegentsAPIError.transport("Unexpected redirect while loading Techtree orders.")
        }
        guard (200..<300).contains(http.statusCode) else {
            throw RegentsAPIError.http(
                status: http.statusCode,
                code: "techtree_orders_unavailable",
                message: "Couldn’t load your Techtree uplift orders. Try again."
            )
        }
        let decoded = try JSONDecoder().decode(ListResponse.self, from: data)
        return decoded.orders
    }

    func downloadPackage(
        orderId: String,
        expectedSha256: String?,
        preferredFilename: String?,
        destinationDirectory: URL?
    ) async throws -> TechtreeUpliftDownloadedPackage {
        let safeOrderId = try Self.validateOrderId(orderId)
        let pair = try await tokens()
        try Task.checkCancellation()
        guard !pair.access.isEmpty else { throw RegentsAPIError.unauthenticated }

        let url = URL(string: "https://\(site.rawValue)/api/v1/account/techtree/orders/\(safeOrderId)/package")!
        var req = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 60)
        req.httpMethod = "GET"
        req.setValue("Bearer \(pair.access)", forHTTPHeaderField: "Authorization")
        if !pair.identity.isEmpty {
            req.setValue(pair.identity, forHTTPHeaderField: "Privy-Id-Token")
        }
        req.setValue("application/gzip, application/octet-stream, */*", forHTTPHeaderField: "Accept")

        let (data, response) = try await session.data(for: req)
        guard let http = response as? HTTPURLResponse else {
            throw RegentsAPIError.transport("Unexpected package download response.")
        }
        if http.statusCode == 401 { throw RegentsAPIError.unauthenticated }
        if (300..<400).contains(http.statusCode) {
            throw RegentsAPIError.transport("Unexpected redirect while downloading Techtree package.")
        }
        if http.statusCode == 409 {
            throw RegentsAPIError.http(
                status: 409,
                code: "package_not_delivered",
                message: "This uplift package is not ready to download yet."
            )
        }
        guard (200..<300).contains(http.statusCode) else {
            throw RegentsAPIError.http(
                status: http.statusCode,
                code: "techtree_package_unavailable",
                message: "Couldn’t download this Techtree package (HTTP \(http.statusCode))."
            )
        }
        guard data.count <= Self.maxPackageBytes else {
            throw RegentsAPIError.transport("Downloaded Techtree package exceeded the 32 MiB limit.")
        }

        let computedSha = SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
        if let headerSha = Self.headerValue("x-package-sha256", from: http)?
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .lowercased(),
           !headerSha.isEmpty,
           headerSha != computedSha
        {
            throw RegentsAPIError.transport("Downloaded package checksum did not match server header; file was not saved.")
        }
        if let expected = expectedSha256?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased(),
           !expected.isEmpty,
           expected != computedSha
        {
            throw RegentsAPIError.transport("Downloaded package checksum did not match order record; file was not saved.")
        }

        let headerFilename = Self.headerValue("content-disposition", from: http)
            .flatMap(Self.extractDispositionFilename)
        let filename = Self.sanitizeFilename(preferredFilename ?? headerFilename, orderId: safeOrderId)
        let targetDir = destinationDirectory ?? Self.defaultPackagesDirectory()
        try FileManager.default.createDirectory(at: targetDir, withIntermediateDirectories: true)

        let destinationURL = Self.nonCollidingURL(in: targetDir, filename: filename)
        try data.write(to: destinationURL, options: [.atomic])
        return TechtreeUpliftDownloadedPackage(
            orderId: safeOrderId,
            fileURL: destinationURL,
            filename: destinationURL.lastPathComponent,
            sha256: computedSha,
            sizeBytes: data.count
        )
    }

    private static func validateOrderId(_ raw: String) throws -> String {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, trimmed.count <= 64,
              trimmed.allSatisfy({ $0.isASCII && ($0.isLetter || $0.isNumber || $0 == "-") })
        else {
            throw RegentsAPIError.transport("Invalid Techtree order identifier.")
        }
        return trimmed
    }

    private static func headerValue(_ name: String, from response: HTTPURLResponse) -> String? {
        for (key, value) in response.allHeaderFields {
            if String(describing: key).lowercased() == name.lowercased() {
                return String(describing: value)
            }
        }
        return nil
    }

    private static func extractDispositionFilename(_ disposition: String) -> String? {
        guard let range = disposition.range(of: "filename=", options: .caseInsensitive) else { return nil }
        let tail = disposition[range.upperBound...]
        let piece = tail.split(separator: ";").first.map(String.init) ?? ""
        let cleaned = piece.trimmingCharacters(in: .whitespacesAndNewlines).trimmingCharacters(in: CharacterSet(charactersIn: "\""))
        return cleaned.isEmpty ? nil : cleaned
    }

    private static func sanitizeFilename(_ raw: String?, orderId: String) -> String {
        let fallback = "techtree-order-\(orderId.prefix(8)).tar.gz"
        guard let raw else { return fallback }
        let leaf = raw.split(whereSeparator: { $0 == "/" || $0 == "\\" }).last.map(String.init) ?? ""
        let filtered = String(leaf.unicodeScalars.filter { scalar in
            guard scalar.isASCII else { return false }
            let ch = Character(scalar)
            return ch.isLetter || ch.isNumber || ch == "-" || ch == "_" || ch == "."
        }).trimmingCharacters(in: CharacterSet(charactersIn: "."))
        guard !filtered.isEmpty else { return fallback }
        let ensured = filtered.hasSuffix(".tar.gz") ? filtered : "\(filtered).tar.gz"
        return String(ensured.prefix(120))
    }

    private static func nonCollidingURL(in directory: URL, filename: String) -> URL {
        let first = directory.appendingPathComponent(filename, isDirectory: false)
        if !FileManager.default.fileExists(atPath: first.path) {
            return first
        }
        let stem = filename.hasSuffix(".tar.gz") ? String(filename.dropLast(7)) : filename
        for idx in 1...999 {
            let candidate = directory.appendingPathComponent("\(stem)-\(idx).tar.gz", isDirectory: false)
            if !FileManager.default.fileExists(atPath: candidate.path) {
                return candidate
            }
        }
        return directory.appendingPathComponent("\(stem)-\(UUID().uuidString.prefix(8)).tar.gz", isDirectory: false)
    }

    private static func defaultPackagesDirectory() -> URL {
        let base = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask).first
            ?? FileManager.default.temporaryDirectory
        return base.appendingPathComponent("TechtreePackages", isDirectory: true)
    }
}
