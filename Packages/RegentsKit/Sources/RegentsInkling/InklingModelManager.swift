import CryptoKit
import Foundation
import Network
import os
import OSLog
import RegentsCore

// MARK: - Hugging Face Checkpoint Metadata

public struct InklingCheckpointSpec: Sendable, Equatable {
    public static let pinnedInkling2MiniRevision = "5e4fec653bd6de51ff10bb5e1e11b4bdbe09fb45"
    public static let pinnedNanbeige43Revision = "e6193fbd567ea24853065f9ff554557051cf2472"

    public let repoID: String
    public let revision: String
    public let localFolderName: String
    public let minimumFreeDiskBytes: Int64
    public let expectedTotalBytes: Int64
    public let requiredFiles: [String]

    public init(
        repoID: String,
        revision: String = "main",
        localFolderName: String,
        minimumFreeDiskBytes: Int64,
        expectedTotalBytes: Int64 = 9_460_000_000,
        requiredFiles: [String]
    ) {
        self.repoID = repoID; self.revision = revision; self.localFolderName = localFolderName
        self.minimumFreeDiskBytes = minimumFreeDiskBytes; self.expectedTotalBytes = expectedTotalBytes
        self.requiredFiles = requiredFiles
    }

    public static let nanbeige43_3B = InklingCheckpointSpec(
        repoID: "barozp/Nanbeige4.3-3B-MLX-4bit",
        revision: pinnedNanbeige43Revision,
        localFolderName: "nanbeige-4.3-3b-mlx-4bit",
        minimumFreeDiskBytes: 5_000_000_000,
        expectedTotalBytes: 3_205_000_000,
        requiredFiles: ["config.json", "model.safetensors", "tokenizer.json", "tokenizer_config.json"]
    )

    public static let inkling2Mini = InklingCheckpointSpec(
        repoID: "shinmegamiboson/Inkling-2-Mini-LookAtMyQuant-3.9-5.6GB",
        revision: pinnedInkling2MiniRevision,
        localFolderName: "inkling-2-mini-3.9-5.6gb",
        minimumFreeDiskBytes: 13_000_000_000,
        expectedTotalBytes: 9_460_000_000,
        requiredFiles: ["config.json", "split.json", "tokenizer.json", "tokenizer_config.json", "head_packed.safetensors", "head_meta.json"]
    )

    public static func spec(for modelID: OnDeviceModelID) -> InklingCheckpointSpec {
        switch modelID {
        case .nanbeige43_3B: .nanbeige43_3B
        case .inkling2Mini: .inkling2Mini
        }
    }

    public static func detectModelID(in directory: URL) -> OnDeviceModelID {
        let url = directory.appending(path: "config.json")
        if let data = try? Data(contentsOf: url),
           let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
           let mt = obj["model_type"] as? String,
           mt.lowercased() == "nanbeige" {
            return .nanbeige43_3B
        }
        return .inkling2Mini
    }

    public var treeAPIURL: URL { URL(string: "https://huggingface.co/api/models/\(repoID)/tree/\(revision)?recursive=true")! }

    public func resolveURL(for relativePath: String) -> URL? {
        let encoded = relativePath.split(separator: "/").compactMap { $0.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed) }.joined(separator: "/")
        return URL(string: "https://huggingface.co/\(repoID)/resolve/\(revision)/\(encoded)")
    }
}

public struct HuggingFaceTreeEntry: Codable, Sendable, Equatable {
    public struct LFSInfo: Codable, Sendable, Equatable {
        public let oid: String
        public let size: Int64
        public init(oid: String, size: Int64) { self.oid = oid; self.size = size }
    }

    public let type: String
    public let path: String
    public let oid: String?
    public let size: Int64?
    public let lfs: LFSInfo?

    public init(type: String, path: String, oid: String? = nil, size: Int64? = nil, lfs: LFSInfo? = nil) {
        self.type = type; self.path = path; self.oid = oid; self.size = size; self.lfs = lfs
    }

    public var expectedByteCount: Int64 { lfs?.size ?? size ?? 0 }
    public var expectedSHA256: String? { lfs?.oid.lowercased() }
    public var expectedGitBlobSHA1: String? {
        guard lfs == nil, let raw = oid?.lowercased(), raw.count == 40,
              raw.utf8.allSatisfy({ (0x30...0x39).contains($0) || (0x61...0x66).contains($0) }) else { return nil }
        return raw
    }
    public var isJSONFile: Bool { path.lowercased().hasSuffix(".json") }
    public var isDownloadableFile: Bool { type == "file" && !path.isEmpty && !path.hasPrefix(".") }
}

// MARK: - Download State & Progress

public struct InklingDownloadProgress: Sendable, Equatable {
    public let downloadedBytes: Int64
    public let totalBytes: Int64
    public let completedFiles: Int
    public let totalFiles: Int
    public let currentFile: String

    public var fractionCompleted: Double {
        totalBytes > 0 ? min(1.0, max(0.0, Double(downloadedBytes) / Double(totalBytes))) : 0
    }

    public init(downloadedBytes: Int64, totalBytes: Int64, completedFiles: Int, totalFiles: Int, currentFile: String) {
        self.downloadedBytes = downloadedBytes; self.totalBytes = totalBytes
        self.completedFiles = completedFiles; self.totalFiles = totalFiles; self.currentFile = currentFile
    }
}

public enum InklingModelInstallState: Sendable, Equatable {
    case notInstalled, checkingManifest, waitingForWiFi
    case downloading(InklingDownloadProgress)
    case verifying(currentFile: String, completedFiles: Int, totalFiles: Int)
    case paused(downloadedBytes: Int64, totalBytes: Int64)
    case installed(totalBytes: Int64, fileCount: Int)
    case failed(String)

    public var isInstalled: Bool { if case .installed = self { return true }; return false }

    public var isActive: Bool {
        switch self {
        case .checkingManifest, .downloading, .verifying: true
        default: false
        }
    }
}

public enum InklingDownloadNetworkPolicy: Sendable, Equatable {
    /// Requires unconstrained Wi-Fi; pauses without starting downloads or discarding checkpoints on cellular/Low Data Mode.
    case wifiOnly
    /// Explicitly permits metered cellular or Low Data Mode transfers ("Download Anyway").
    case allowMetered
}

public enum InklingModelError: Error, LocalizedError, Sendable, Equatable {
    case insufficientDiskSpace(availableBytes: Int64, requiredBytes: Int64)
    case invalidManifestPath(String), emptyManifest
    case httpFailure(file: String, statusCode: Int)
    case rangeResponseUnsupported(file: String, statusCode: Int)
    case invalidContentRange(file: String, header: String)
    case checksumMismatch(file: String, expected: String, actual: String)
    case sizeMismatch(file: String, expected: Int64, actual: Int64)
    case invalidJSON(file: String)
    case missingRequiredFiles([String]), cancelled, localOnlyBlocked, offline, waitingForWiFi

    public var errorDescription: String? {
        switch self {
        case .insufficientDiskSpace(let available, let required):
            String(format: "Not enough free storage (%.1f GB available; at least %.1f GB required for Inkling 2 Mini).",
                   Double(available) / 1_000_000_000.0, Double(required) / 1_000_000_000.0)
        case .invalidManifestPath(let path): "Rejected unsafe checkpoint path: \(path)"
        case .emptyManifest: "Hugging Face returned an empty checkpoint file list."
        case .httpFailure(let file, let statusCode): "Download failed for \(file) (HTTP \(statusCode))."
        case .rangeResponseUnsupported(let file, let statusCode): "Parallel range download rejected HTTP \(statusCode) (expected 206 Partial Content) for \(file)."
        case .invalidContentRange(let file, let header): "Parallel range download rejected invalid Content-Range '\(header)' for \(file)."
        case .checksumMismatch(let file, _, _): "Integrity check failed for \(file). Re-run download to repair."
        case .sizeMismatch(let file, let expected, let actual): "Size mismatch for \(file) (expected \(expected) bytes, got \(actual))."
        case .invalidJSON(let file): "Checkpoint metadata file \(file) is corrupted JSON."
        case .missingRequiredFiles(let missing): "Checkpoint is incomplete; missing: \(missing.joined(separator: ", "))."
        case .cancelled: "Model download paused."
        case .localOnlyBlocked: "Model downloads are blocked while Allowed Connections is set to 'On this iPhone only'."
        case .offline: "You’re offline. Connect to Wi-Fi or cellular to download Inkling 2 Mini."
        case .waitingForWiFi: "Waiting for Wi-Fi. Download paused with progress preserved."
        }
    }
}

// MARK: - Storage & Verification Helpers (Testable Pure Surface)

public struct InklingModelStorage: Sendable {
    public let baseDirectory: URL
    public let spec: InklingCheckpointSpec

    public init(baseDirectory: URL, spec: InklingCheckpointSpec = .inkling2Mini) {
        self.baseDirectory = baseDirectory; self.spec = spec
    }

    public static func defaultApplicationSupport(spec: InklingCheckpointSpec = .inkling2Mini) -> InklingModelStorage {
        let appSupport = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first ?? FileManager.default.temporaryDirectory
        return InklingModelStorage(baseDirectory: appSupport.appending(path: "Models", directoryHint: .isDirectory), spec: spec)
    }

    public var modelDirectory: URL { baseDirectory.appending(path: spec.localFolderName, directoryHint: .isDirectory) }
    public var inProgressMarkerURL: URL { modelDirectory.appending(path: ".download-in-progress") }

    /// Validates a manifest-provided relative path and resolves it inside `modelDirectory`,
    /// blocking traversal outside the checkpoint directory.
    public func safeDestinationURL(for relativePath: String) throws -> URL {
        let trimmed = relativePath.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, !trimmed.hasPrefix("/"), !trimmed.contains("\\"), !trimmed.contains("\0") else {
            throw InklingModelError.invalidManifestPath(relativePath)
        }
        let segments = trimmed.split(separator: "/")
        guard !segments.isEmpty, !segments.contains(".."), !segments.contains(".") else {
            throw InklingModelError.invalidManifestPath(relativePath)
        }
        let candidate = modelDirectory.appending(path: trimmed).standardizedFileURL
        let rootPath = modelDirectory.standardizedFileURL.path
        let candidatePath = candidate.path
        guard candidatePath == rootPath || candidatePath.hasPrefix(rootPath + "/") else {
            throw InklingModelError.invalidManifestPath(relativePath)
        }
        return candidate
    }

    /// Creates the checkpoint directory and marks both `Models/` and checkpoint folder `isExcludedFromBackup = true`.
    public func ensureModelDirectoryExcludedFromBackup() throws {
        let fm = FileManager.default
        try fm.createDirectory(at: baseDirectory, withIntermediateDirectories: true)
        try fm.createDirectory(at: modelDirectory, withIntermediateDirectories: true)
        try markExcludedFromBackup(baseDirectory)
        try markExcludedFromBackup(modelDirectory)
    }

    public func markExcludedFromBackup(_ url: URL) throws {
        var mutable = url
        var values = URLResourceValues()
        values.isExcludedFromBackup = true
        try mutable.setResourceValues(values)
    }

    public func availableDiskBytes() -> Int64? {
        let target = FileManager.default.fileExists(atPath: baseDirectory.path) ? baseDirectory : baseDirectory.deletingLastPathComponent()
        guard let values = try? target.resourceValues(forKeys: [.volumeAvailableCapacityForImportantUsageKey, .volumeAvailableCapacityKey]) else {
            return nil
        }
        return values.volumeAvailableCapacityForImportantUsage ?? values.volumeAvailableCapacity.map(Int64.init)
    }

    public func verifyFreeSpace(requiredBytes: Int64? = nil) throws {
        let floor = requiredBytes ?? spec.minimumFreeDiskBytes
        if let available = availableDiskBytes(), available < floor {
            throw InklingModelError.insufficientDiskSpace(availableBytes: available, requiredBytes: floor)
        }
    }

    /// Inspects local disk state to determine if the required checkpoint files are present.
    public func inspectInstalledState() -> InklingModelInstallState {
        let fm = FileManager.default
        let dir = modelDirectory
        guard fm.fileExists(atPath: dir.path) else { return .notInstalled }

        var totalBytes: Int64 = 0
        var fileCount = 0
        if let enumerator = fm.enumerator(at: dir, includingPropertiesForKeys: [.isRegularFileKey, .fileSizeKey], options: [.skipsHiddenFiles]) {
            for case let url as URL in enumerator where !url.lastPathComponent.hasSuffix(".part")
                && !url.lastPathComponent.hasSuffix(".part.json")
                && !url.lastPathComponent.hasSuffix(".resume") {
                let values = try? url.resourceValues(forKeys: [.isRegularFileKey, .fileSizeKey])
                if values?.isRegularFile == true {
                    fileCount += 1
                    totalBytes += Int64(values?.fileSize ?? 0)
                }
            }
        }

        let downloadIncomplete = fm.fileExists(atPath: inProgressMarkerURL.path)
        let missing = spec.requiredFiles.filter { !fm.fileExists(atPath: dir.appending(path: $0).path) }
        if !downloadIncomplete && missing.isEmpty && fileCount >= spec.requiredFiles.count {
            return .installed(totalBytes: totalBytes, fileCount: fileCount)
        }
        return totalBytes > 0 ? .paused(downloadedBytes: totalBytes, totalBytes: spec.expectedTotalBytes) : .notInstalled
    }

    /// Sums verified in-progress bytes recorded across any `.part.json` parallel download checkpoints.
    public func partialParallelCheckpointBytes() -> Int64 {
        let fm = FileManager.default
        let dir = modelDirectory
        guard fm.fileExists(atPath: dir.path),
              let enumerator = fm.enumerator(at: dir, includingPropertiesForKeys: [.isRegularFileKey], options: [.skipsHiddenFiles]) else {
            return 0
        }
        var sum: Int64 = 0
        for case let url as URL in enumerator where url.lastPathComponent.hasSuffix(".part.json") {
            guard let data = try? Data(contentsOf: url),
                  let plan = try? RegentsJSON.decode(InklingParallelDownloadPlan.self, from: data) else { continue }
            sum += max(0, plan.totalCompletedBytes)
        }
        return sum
    }

    /// Computes streaming SHA-256 in 1 MB chunks so multi-hundred-megabyte shards never allocate large contiguous buffers.
    public static func streamingSHA256Hex(of fileURL: URL, chunkSize: Int = 1_048_576) throws -> String {
        let handle = try FileHandle(forReadingFrom: fileURL)
        defer { try? handle.close() }
        var hasher = SHA256()
        while true {
            let chunk: Data? = try autoreleasepool { try handle.read(upToCount: chunkSize) }
            guard let chunk, !chunk.isEmpty else { break }
            hasher.update(data: chunk)
        }
        return hasher.finalize().map { String(format: "%02x", $0) }.joined()
    }

    /// Computes Git blob SHA-1 (`"blob <bytes>\0" + content`) for verifying non-LFS Hugging Face files.
    public static func streamingGitBlobSHA1Hex(of fileURL: URL, chunkSize: Int = 1_048_576) throws -> String {
        let attrs = try FileManager.default.attributesOfItem(atPath: fileURL.path)
        let size = (attrs[.size] as? Int64) ?? 0
        let handle = try FileHandle(forReadingFrom: fileURL)
        defer { try? handle.close() }
        var hasher = Insecure.SHA1()
        hasher.update(data: Data("blob \(size)\0".utf8))
        while true {
            let chunk: Data? = try autoreleasepool { try handle.read(upToCount: chunkSize) }
            guard let chunk, !chunk.isEmpty else { break }
            hasher.update(data: chunk)
        }
        return hasher.finalize().map { String(format: "%02x", $0) }.joined()
    }

    /// Verifies a file matches its Hugging Face tree entry (LFS SHA-256, non-LFS Git blob SHA-1, size, and JSON validity).
    public static func verifyDownloadedFile(at fileURL: URL, entry: HuggingFaceTreeEntry) throws {
        let attrs = try FileManager.default.attributesOfItem(atPath: fileURL.path)
        let actualSize = (attrs[.size] as? Int64) ?? 0
        if entry.expectedByteCount > 0 && actualSize != entry.expectedByteCount {
            throw InklingModelError.sizeMismatch(file: entry.path, expected: entry.expectedByteCount, actual: actualSize)
        }
        if let expectedSHA = entry.expectedSHA256 {
            let actualSHA = try streamingSHA256Hex(of: fileURL)
            guard actualSHA == expectedSHA else {
                throw InklingModelError.checksumMismatch(file: entry.path, expected: expectedSHA, actual: actualSHA)
            }
        } else if let expectedBlob = entry.expectedGitBlobSHA1 {
            let actualBlob = try streamingGitBlobSHA1Hex(of: fileURL)
            guard actualBlob == expectedBlob else {
                throw InklingModelError.checksumMismatch(file: entry.path, expected: expectedBlob, actual: actualBlob)
            }
        }
        if entry.isJSONFile {
            let data = try Data(contentsOf: fileURL)
            do { _ = try JSONSerialization.jsonObject(with: data) }
            catch { throw InklingModelError.invalidJSON(file: entry.path) }
        }
    }

    public func deleteInstalledFiles() throws {
        let fm = FileManager.default
        if fm.fileExists(atPath: modelDirectory.path) { try fm.removeItem(at: modelDirectory) }
    }
}

// MARK: - 4-Way Intra-File Parallel HTTP Range Downloader

public struct InklingRangeSegment: Codable, Sendable, Equatable {
    public let index: Int
    public let startByte: Int64
    public let endByte: Int64
    public var completedBytes: Int64

    public init(index: Int, startByte: Int64, endByte: Int64, completedBytes: Int64 = 0) {
        self.index = index
        self.startByte = startByte
        self.endByte = endByte
        self.completedBytes = completedBytes
    }

    public var totalBytes: Int64 { max(0, endByte - startByte + 1) }
    public var nextByteOffset: Int64 { startByte + completedBytes }
    public var remainingBytes: Int64 { max(0, totalBytes - completedBytes) }
    public var isComplete: Bool { completedBytes >= totalBytes && totalBytes > 0 }
}

public struct InklingParallelDownloadPlan: Codable, Sendable, Equatable {
    public static let defaultMinimumFileSizeBytes: Int64 = 64 * 1024 * 1024
    public static let defaultSegmentCount = 4

    public let filePath: String
    public let totalBytes: Int64
    public let expectedSHA256: String?
    public var segments: [InklingRangeSegment]

    public init(filePath: String, totalBytes: Int64, expectedSHA256: String?, segments: [InklingRangeSegment]) {
        self.filePath = filePath
        self.totalBytes = totalBytes
        self.expectedSHA256 = expectedSHA256
        self.segments = segments
    }

    public var totalCompletedBytes: Int64 {
        segments.reduce(Int64(0)) { $0 + min(max(0, $1.completedBytes), $1.totalBytes) }
    }

    public var isComplete: Bool {
        !segments.isEmpty && segments.allSatisfy(\.isComplete)
    }

    public static func isEligibleWeightFile(
        path: String,
        byteCount: Int64,
        minimumBytes: Int64 = defaultMinimumFileSizeBytes
    ) -> Bool {
        guard byteCount >= minimumBytes, byteCount > 0 else { return false }
        let lower = path.lowercased()
        let isWeightExtension = lower.hasSuffix(".safetensors")
            || lower.hasSuffix(".gguf")
            || lower.hasSuffix(".bin")
            || lower.hasSuffix(".mlx")
        return isWeightExtension || byteCount >= defaultMinimumFileSizeBytes
    }

    public static func makePlan(
        filePath: String,
        totalBytes: Int64,
        expectedSHA256: String?,
        segmentCount: Int = defaultSegmentCount
    ) -> InklingParallelDownloadPlan {
        guard totalBytes > 0 else {
            return InklingParallelDownloadPlan(filePath: filePath, totalBytes: 0, expectedSHA256: expectedSHA256, segments: [])
        }
        let clampedCount = Int(min(Int64(max(1, segmentCount)), totalBytes))
        let baseChunk = totalBytes / Int64(clampedCount)
        let remainder = totalBytes % Int64(clampedCount)
        var segments: [InklingRangeSegment] = []
        segments.reserveCapacity(clampedCount)
        var cursor: Int64 = 0
        for idx in 0 ..< clampedCount {
            let length = baseChunk + (Int64(idx) < remainder ? 1 : 0)
            let end = cursor + length - 1
            segments.append(InklingRangeSegment(index: idx, startByte: cursor, endByte: end, completedBytes: 0))
            cursor = end + 1
        }
        return InklingParallelDownloadPlan(filePath: filePath, totalBytes: totalBytes, expectedSHA256: expectedSHA256, segments: segments)
    }

    public static func sidecarURL(for partURL: URL) -> URL {
        partURL.appendingPathExtension("json")
    }

    public func writeAtomically(to url: URL) throws {
        let data = try RegentsJSON.encode(self)
        try data.write(to: url, options: .atomic)
    }

    public static func loadCompatible(
        from url: URL,
        filePath: String,
        totalBytes: Int64,
        expectedSHA256: String?
    ) -> InklingParallelDownloadPlan? {
        guard let data = try? Data(contentsOf: url),
              let plan = try? RegentsJSON.decode(InklingParallelDownloadPlan.self, from: data),
              plan.filePath == filePath,
              plan.totalBytes == totalBytes,
              plan.expectedSHA256 == expectedSHA256,
              !plan.segments.isEmpty else {
            return nil
        }
        var expectedStart: Int64 = 0
        for (idx, seg) in plan.segments.enumerated() {
            guard seg.index == idx,
                  seg.startByte == expectedStart,
                  seg.endByte >= seg.startByte,
                  seg.completedBytes >= 0,
                  seg.completedBytes <= seg.totalBytes else {
                return nil
            }
            expectedStart = seg.endByte + 1
        }
        guard expectedStart == totalBytes else { return nil }
        return plan
    }
}

public struct InklingContentRange: Sendable, Equatable {
    public let start: Int64
    public let end: Int64
    public let total: Int64

    public init(start: Int64, end: Int64, total: Int64) {
        self.start = start
        self.end = end
        self.total = total
    }

    /// Parses strict HTTP `Content-Range: bytes <start>-<end>/<total>` headers.
    public static func parse(_ rawHeader: String?) -> InklingContentRange? {
        guard let raw = rawHeader?.trimmingCharacters(in: .whitespacesAndNewlines),
              raw.lowercased().hasPrefix("bytes ") else { return nil }
        let spec = raw.dropFirst(6).trimmingCharacters(in: .whitespaces)
        let slashParts = spec.split(separator: "/", omittingEmptySubsequences: false)
        guard slashParts.count == 2,
              let total = Int64(slashParts[1]), total > 0 else { return nil }
        let rangeParts = slashParts[0].split(separator: "-", omittingEmptySubsequences: false)
        guard rangeParts.count == 2,
              let start = Int64(rangeParts[0]),
              let end = Int64(rangeParts[1]),
              start >= 0, end >= start, end < total else { return nil }
        return InklingContentRange(start: start, end: end, total: total)
    }
}

public enum InklingParallelRangeDownloader {
    private static let writeBufferBytes = 256 * 1024
    private static let checkpointIntervalSeconds: TimeInterval = 1.5

    /// Strictly validates that a Range request returned HTTP 206 with an exact matching `Content-Range`.
    /// Fails closed on HTTP 200 (proxy/CDN stripped `Range` header) or mismatched byte boundaries.
    public static func validateRangeResponse(
        statusCode: Int,
        contentRangeHeader: String?,
        expectedStart: Int64,
        expectedEnd: Int64,
        expectedTotal: Int64,
        filePath: String
    ) throws -> InklingContentRange {
        guard statusCode == 206 else {
            throw InklingModelError.rangeResponseUnsupported(file: filePath, statusCode: statusCode)
        }
        guard let parsed = InklingContentRange.parse(contentRangeHeader),
              parsed.start == expectedStart,
              parsed.end == expectedEnd,
              parsed.total == expectedTotal else {
            throw InklingModelError.invalidContentRange(file: filePath, header: contentRangeHeader ?? "<missing>")
        }
        return parsed
    }

    public enum RangeProbeResult: Sendable {
        case supported(totalBytes: Int64)
        case unsupported
        case transientFailure(Error)
    }

    /// Probes the remote resource with `HEAD` to distinguish explicit lack of Range support
    /// from transient network/server errors so paused parallel checkpoints are never discarded on transient failures.
    public static func probeRangeSupport(
        url: URL,
        expectedSize: Int64,
        session: URLSession,
        allowMetered: Bool = false
    ) async -> RangeProbeResult {
        var req = URLRequest(url: url)
        req.httpMethod = "HEAD"
        req.cachePolicy = .reloadIgnoringLocalCacheData
        req.timeoutInterval = 15
        req.allowsExpensiveNetworkAccess = allowMetered
        req.allowsConstrainedNetworkAccess = allowMetered
        do {
            let (_, response) = try await session.data(for: req)
            guard let http = response as? HTTPURLResponse else {
                return .transientFailure(InklingModelError.httpFailure(file: url.lastPathComponent, statusCode: 0))
            }
            guard (200 ..< 300).contains(http.statusCode) else {
                return .transientFailure(InklingModelError.httpFailure(file: url.lastPathComponent, statusCode: http.statusCode))
            }
            let acceptRanges = (http.value(forHTTPHeaderField: "Accept-Ranges") ?? "").lowercased()
            guard acceptRanges.split(separator: ",").contains(where: { $0.trimmingCharacters(in: .whitespaces) == "bytes" }) else {
                return .unsupported
            }
            let contentLength: Int64
            if let rawLen = http.value(forHTTPHeaderField: "Content-Length"), let parsed = Int64(rawLen.trimmingCharacters(in: .whitespaces)), parsed > 0 {
                contentLength = parsed
            } else if http.expectedContentLength > 0 {
                contentLength = http.expectedContentLength
            } else {
                return .unsupported
            }
            if expectedSize > 0 && contentLength != expectedSize {
                return .unsupported
            }
            return .supported(totalBytes: contentLength)
        } catch {
            if Task.isCancelled || error is CancellationError || ((error as NSError).domain == NSURLErrorDomain && (error as NSError).code == NSURLErrorCancelled) {
                return .transientFailure(CancellationError())
            }
            return .transientFailure(error)
        }
    }

    /// Probes the remote resource with `HEAD` to confirm `Accept-Ranges: bytes` and exact `Content-Length`.
    public static func probeAcceptsRanges(
        url: URL,
        expectedSize: Int64,
        session: URLSession
    ) async -> Int64? {
        if case .supported(let totalBytes) = await probeRangeSupport(url: url, expectedSize: expectedSize, session: session) {
            return totalBytes
        }
        return nil
    }

    public static func makeDedicatedSegmentSession() -> URLSession {
        makeDedicatedSegmentSession(allowsExpensive: false, allowsConstrained: false)
    }

    public static func makeDedicatedSegmentSession(allowsExpensive: Bool, allowsConstrained: Bool) -> URLSession {
        let cfg = URLSessionConfiguration.ephemeral
        cfg.httpCookieStorage = nil
        cfg.httpShouldSetCookies = false
        cfg.urlCache = nil
        cfg.requestCachePolicy = .reloadIgnoringLocalCacheData
        cfg.httpMaximumConnectionsPerHost = 1
        cfg.waitsForConnectivity = true
        cfg.allowsExpensiveNetworkAccess = allowsExpensive
        cfg.allowsConstrainedNetworkAccess = allowsConstrained
        cfg.timeoutIntervalForRequest = allowsConstrained ? 90 : 60
        cfg.timeoutIntervalForResource = 60 * 60
        return URLSession(configuration: cfg)
    }

    /// Downloads `url` into `partURL` using up to `segmentCount` parallel HTTP `Range` streams,
    /// each backed by its own `URLSession` instance to avoid HTTP/2 single-connection multiplexing.
    /// Persists atomic `.part.json` resume checkpoints, validates HTTP `206 Content-Range` strictly,
    /// and automatically retries transient segment drops from the exact checkpointed byte offset.
    public static func download(
        url: URL,
        entry: HuggingFaceTreeEntry,
        partURL: URL,
        totalBytes: Int64,
        segmentCount: Int = InklingParallelDownloadPlan.defaultSegmentCount,
        maxSegmentRetries: Int = 2,
        storage: InklingModelStorage? = nil,
        sessionFactory: @escaping @Sendable () -> URLSession = makeDedicatedSegmentSession,
        retryDelay: @escaping @Sendable (Int) async throws -> Void = { attempt in
            let delaySeconds = min(pow(2.0, Double(attempt)), 8.0)
            try await Task.sleep(nanoseconds: UInt64(delaySeconds * 1_000_000_000))
        },
        onProgress: @escaping @Sendable (Int64) -> Void = { _ in }
    ) async throws {
        try Task.checkCancellation()
        let fm = FileManager.default
        let sidecarURL = InklingParallelDownloadPlan.sidecarURL(for: partURL)
        let partSize = (try? fm.attributesOfItem(atPath: partURL.path)[.size] as? Int64) ?? -1

        var plan: InklingParallelDownloadPlan
        if partSize == totalBytes,
           let loaded = InklingParallelDownloadPlan.loadCompatible(
               from: sidecarURL,
               filePath: entry.path,
               totalBytes: totalBytes,
               expectedSHA256: entry.expectedSHA256
           ) {
            plan = loaded
        } else {
            plan = InklingParallelDownloadPlan.makePlan(
                filePath: entry.path,
                totalBytes: totalBytes,
                expectedSHA256: entry.expectedSHA256,
                segmentCount: segmentCount
            )
            if fm.fileExists(atPath: partURL.path) { try? fm.removeItem(at: partURL) }
            fm.createFile(atPath: partURL.path, contents: nil)
            let prealloc = try FileHandle(forUpdating: partURL)
            defer { try? prealloc.close() }
            try prealloc.truncate(atOffset: UInt64(totalBytes))
            try plan.writeAtomically(to: sidecarURL)
            try? storage?.markExcludedFromBackup(partURL)
            try? storage?.markExcludedFromBackup(sidecarURL)
        }

        let coordinator = ParallelPlanCoordinator(plan: plan, sidecarURL: sidecarURL)
        onProgress(plan.totalCompletedBytes)
        if plan.isComplete { return }

        let incompleteIndices = plan.segments.filter { !$0.isComplete }.map(\.index)
        do {
            try await withThrowingTaskGroup(of: Void.self) { group in
                for segmentIndex in incompleteIndices {
                    group.addTask {
                        try await downloadSegmentWithRetry(
                            url: url,
                            filePath: entry.path,
                            segmentIndex: segmentIndex,
                            totalBytes: totalBytes,
                            partURL: partURL,
                            maxRetries: max(0, maxSegmentRetries),
                            sessionFactory: sessionFactory,
                            retryDelay: retryDelay,
                            coordinator: coordinator,
                            onProgress: onProgress
                        )
                    }
                }
                try await group.waitForAll()
            }
            try coordinator.flushCheckpoint(force: true)
            guard coordinator.isComplete else {
                throw InklingModelError.sizeMismatch(file: entry.path, expected: totalBytes, actual: coordinator.totalCompletedBytes)
            }
        } catch {
            try? coordinator.flushCheckpoint(force: true)
            throw error
        }
    }

    private static func downloadSegmentWithRetry(
        url: URL,
        filePath: String,
        segmentIndex: Int,
        totalBytes: Int64,
        partURL: URL,
        maxRetries: Int,
        sessionFactory: @Sendable () -> URLSession,
        retryDelay: @Sendable (Int) async throws -> Void,
        coordinator: ParallelPlanCoordinator,
        onProgress: @escaping @Sendable (Int64) -> Void
    ) async throws {
        var attempt = 0
        while true {
            try Task.checkCancellation()
            guard let currentSegment = coordinator.segmentSnapshot(at: segmentIndex), !currentSegment.isComplete else {
                return
            }
            do {
                try await downloadSegment(
                    url: url,
                    filePath: filePath,
                    segment: currentSegment,
                    totalBytes: totalBytes,
                    partURL: partURL,
                    sessionFactory: sessionFactory,
                    coordinator: coordinator,
                    onProgress: onProgress
                )
                return
            } catch {
                try? coordinator.flushCheckpoint(force: true)
                guard attempt < maxRetries, isRetryableSegmentError(error) else {
                    throw error
                }
                try await retryDelay(attempt)
                attempt += 1
            }
        }
    }

    private static func isRetryableSegmentError(_ error: any Error) -> Bool {
        if error is CancellationError { return false }
        if let modelErr = error as? InklingModelError {
            switch modelErr {
            case .rangeResponseUnsupported(_, let status), .httpFailure(_, let status):
                return RegentsRetryPolicy.isTransientHTTPStatus(status)
            case .sizeMismatch:
                // Truncated mid-stream drop on slow/flaky link — safe to resume from flushed checkpoint.
                return true
            default:
                return false
            }
        }
        return RegentsRetryPolicy.isTransientTransportError(error)
    }

    private static func downloadSegment(
        url: URL,
        filePath: String,
        segment: InklingRangeSegment,
        totalBytes: Int64,
        partURL: URL,
        sessionFactory: @Sendable () -> URLSession,
        coordinator: ParallelPlanCoordinator,
        onProgress: @escaping @Sendable (Int64) -> Void
    ) async throws {
        try Task.checkCancellation()
        let start = segment.nextByteOffset
        let end = segment.endByte
        let expectedBytes = end - start + 1
        guard expectedBytes > 0 else { return }

        let session = sessionFactory()
        defer { session.invalidateAndCancel() }

        var request = URLRequest(url: url)
        request.httpMethod = "GET"
        request.cachePolicy = .reloadIgnoringLocalCacheData
        request.setValue("bytes=\(start)-\(end)", forHTTPHeaderField: "Range")

        let (bytes, response): (URLSession.AsyncBytes, URLResponse)
        do {
            (bytes, response) = try await session.bytes(for: request)
        } catch {
            if Task.isCancelled || error is CancellationError || ((error as NSError).domain == NSURLErrorDomain && (error as NSError).code == NSURLErrorCancelled) {
                throw CancellationError()
            }
            throw error
        }
        defer { bytes.task.cancel() }

        guard let http = response as? HTTPURLResponse else {
            throw InklingModelError.httpFailure(file: filePath, statusCode: 0)
        }
        _ = try validateRangeResponse(
            statusCode: http.statusCode,
            contentRangeHeader: http.value(forHTTPHeaderField: "Content-Range"),
            expectedStart: start,
            expectedEnd: end,
            expectedTotal: totalBytes,
            filePath: filePath
        )

        let handle = try FileHandle(forUpdating: partURL)
        defer { try? handle.close() }
        try handle.seek(toOffset: UInt64(start))

        var buffer = Data()
        buffer.reserveCapacity(writeBufferBytes)
        var receivedForSegment: Int64 = 0

        func flushBuffer(forceCheckpoint: Bool) throws {
            guard !buffer.isEmpty else { return }
            try handle.write(contentsOf: buffer)
            let chunkCount = Int64(buffer.count)
            buffer.removeAll(keepingCapacity: true)
            let totalCompleted = coordinator.recordAdvance(segmentIndex: segment.index, deltaBytes: chunkCount)
            onProgress(totalCompleted)
            try? coordinator.flushCheckpoint(force: forceCheckpoint)
        }

        do {
            for try await byte in bytes {
                try Task.checkCancellation()
                receivedForSegment += 1
                if receivedForSegment > expectedBytes {
                    throw InklingModelError.sizeMismatch(file: filePath, expected: expectedBytes, actual: receivedForSegment)
                }
                buffer.append(byte)
                if buffer.count >= writeBufferBytes {
                    try flushBuffer(forceCheckpoint: false)
                }
            }
        } catch {
            // Persist any already-buffered bytes before retrying so resume skips them.
            try? flushBuffer(forceCheckpoint: true)
            if Task.isCancelled || error is CancellationError || ((error as NSError).domain == NSURLErrorDomain && (error as NSError).code == NSURLErrorCancelled) {
                throw CancellationError()
            }
            throw error
        }

        try flushBuffer(forceCheckpoint: true)
        guard receivedForSegment == expectedBytes else {
            throw InklingModelError.sizeMismatch(file: filePath, expected: expectedBytes, actual: receivedForSegment)
        }
    }
}

private final class ParallelPlanCoordinator: Sendable {
    private struct State {
        var plan: InklingParallelDownloadPlan
        var lastCheckpointAt: Date = .distantPast
    }

    private let state: OSAllocatedUnfairLock<State>
    private let sidecarURL: URL

    init(plan: InklingParallelDownloadPlan, sidecarURL: URL) {
        self.state = OSAllocatedUnfairLock(initialState: State(plan: plan))
        self.sidecarURL = sidecarURL
    }

    var isComplete: Bool { state.withLock { $0.plan.isComplete } }
    var totalCompletedBytes: Int64 { state.withLock { $0.plan.totalCompletedBytes } }

    func segmentSnapshot(at index: Int) -> InklingRangeSegment? {
        state.withLock { s in
            guard index >= 0 && index < s.plan.segments.count else { return nil }
            return s.plan.segments[index]
        }
    }

    func recordAdvance(segmentIndex: Int, deltaBytes: Int64) -> Int64 {
        state.withLock { s in
            if segmentIndex >= 0 && segmentIndex < s.plan.segments.count {
                s.plan.segments[segmentIndex].completedBytes += deltaBytes
            }
            return s.plan.totalCompletedBytes
        }
    }

    func flushCheckpoint(force: Bool) throws {
        let snapshot: InklingParallelDownloadPlan? = state.withLock { s in
            let now = Date()
            guard force || now.timeIntervalSince(s.lastCheckpointAt) >= 1.5 else { return nil }
            s.lastCheckpointAt = now
            return s.plan
        }
        if let snapshot {
            try snapshot.writeAtomically(to: sidecarURL)
        }
    }
}

// MARK: - Resumable Checkpoint Download Manager

public actor InklingModelManager {
    public static let backgroundSessionIdentifier = "dev.regents.mobile.inkling-checkpoint-download"
    public static let meteredBackgroundSessionIdentifier = "dev.regents.mobile.inkling-checkpoint-download.metered"
    private static let logger = Logger(subsystem: "dev.regents.mobile", category: "InklingModelManager")
    private static let maxConcurrentDownloads = 4

    public nonisolated let storage: InklingModelStorage
    private let injectedSession: URLSession?
    private var lazyManifestSession: URLSession?
    private var lazyDownloadSession: URLSession?
    private var lazyMeteredDownloadSession: URLSession?
    private var lazyWiFiCoordinator: BackgroundDownloadCoordinator?
    private var lazyMeteredCoordinator: BackgroundDownloadCoordinator?
    private let networkPostureProvider: (@Sendable () -> RegentNetworkPosture)?
    private let isParallelRangeNetworkEligibleOverride: (@Sendable () -> Bool)?
    private let enforcesWiFiOnlyGate: Bool
    private let segmentSessionFactoryOverride: (@Sendable () -> URLSession)?
    private let parallelRangeThresholdBytes: Int64
    private let parallelSegmentCount: Int
    private var allowedConnections: AllowedConnectionsPolicy = .cloudAllowed
    private var networkPolicy: InklingDownloadNetworkPolicy = .wifiOnly
    private var isWaitingForWiFiAutoResume = false
    private var activeTask: Task<Void, Never>?
    private var activeRunID: UUID?
    private var hasInspectedDisk: Bool
    private var state: InklingModelInstallState
    private var continuations: [UUID: AsyncStream<InklingModelInstallState>.Continuation] = [:]

    public init(
        storage: InklingModelStorage = .defaultApplicationSupport(),
        session: URLSession? = nil,
        parallelRangeThresholdBytes: Int64 = InklingParallelDownloadPlan.defaultMinimumFileSizeBytes,
        parallelSegmentCount: Int = InklingParallelDownloadPlan.defaultSegmentCount,
        isParallelRangeNetworkEligible: (@Sendable () -> Bool)? = nil,
        segmentSessionFactory: (@Sendable () -> URLSession)? = nil,
        networkPostureProvider: (@Sendable () -> RegentNetworkPosture)? = nil,
        deferDiskInspection: Bool = false
    ) {
        self.storage = storage
        self.injectedSession = session
        self.parallelRangeThresholdBytes = parallelRangeThresholdBytes
        self.parallelSegmentCount = max(1, parallelSegmentCount)
        self.isParallelRangeNetworkEligibleOverride = isParallelRangeNetworkEligible
        self.segmentSessionFactoryOverride = segmentSessionFactory
        self.enforcesWiFiOnlyGate = session == nil || isParallelRangeNetworkEligible != nil || networkPostureProvider != nil
        if let networkPostureProvider {
            self.networkPostureProvider = networkPostureProvider
        } else if session == nil {
            self.networkPostureProvider = { RegentNetworkState.shared.posture }
        } else {
            self.networkPostureProvider = nil
        }
        self.hasInspectedDisk = !deferDiskInspection
        self.state = deferDiskInspection ? .notInstalled : Self.inspectInstalledOrPartialState(storage: storage)
    }

    private nonisolated static func inspectInstalledOrPartialState(storage: InklingModelStorage) -> InklingModelInstallState {
        let base = storage.inspectInstalledState()
        switch base {
        case .installed:
            return base
        case .paused(let downloaded, let total):
            let partial = storage.partialParallelCheckpointBytes()
            return .paused(downloadedBytes: downloaded + partial, totalBytes: total)
        default:
            let partial = storage.partialParallelCheckpointBytes()
            return partial > 0 ? .paused(downloadedBytes: partial, totalBytes: storage.spec.expectedTotalBytes) : .notInstalled
        }
    }

    private func ensureManifestSession() -> URLSession {
        if let injectedSession { return injectedSession }
        if let existing = lazyManifestSession { return existing }
        let manifestConfig = URLSessionConfiguration.ephemeral
        manifestConfig.httpCookieStorage = nil
        manifestConfig.httpShouldSetCookies = false
        manifestConfig.urlCache = nil
        manifestConfig.waitsForConnectivity = false
        manifestConfig.allowsExpensiveNetworkAccess = true
        manifestConfig.allowsConstrainedNetworkAccess = true
        manifestConfig.timeoutIntervalForRequest = 30
        let created = URLSession(configuration: manifestConfig)
        lazyManifestSession = created
        return created
    }

    private static func makeBackgroundSessionConfiguration(identifier: String, allowMetered: Bool) -> URLSessionConfiguration {
        let bgConfig = URLSessionConfiguration.background(withIdentifier: identifier)
        bgConfig.isDiscretionary = false
        bgConfig.sessionSendsLaunchEvents = true
        bgConfig.waitsForConnectivity = true
        bgConfig.allowsExpensiveNetworkAccess = allowMetered
        bgConfig.allowsConstrainedNetworkAccess = allowMetered
        bgConfig.httpMaximumConnectionsPerHost = 4
        bgConfig.urlCache = nil
        bgConfig.requestCachePolicy = .reloadIgnoringLocalCacheData
        bgConfig.timeoutIntervalForRequest = 60
        bgConfig.timeoutIntervalForResource = 60 * 60
        return bgConfig
    }

    private var wifiSessionIdentifier: String {
        storage.spec == .inkling2Mini
            ? Self.backgroundSessionIdentifier
            : "\(Self.backgroundSessionIdentifier).\(storage.spec.localFolderName)"
    }

    private var meteredSessionIdentifier: String {
        storage.spec == .inkling2Mini
            ? Self.meteredBackgroundSessionIdentifier
            : "\(Self.backgroundSessionIdentifier).\(storage.spec.localFolderName).metered"
    }

    private func ensureDownloadSession(allowMetered: Bool = false) -> (session: URLSession, coordinator: BackgroundDownloadCoordinator?) {
        if let injectedSession { return (injectedSession, nil) }
        if allowMetered {
            let coordinator = lazyMeteredCoordinator ?? {
                let c = BackgroundDownloadCoordinator(storage: storage)
                lazyMeteredCoordinator = c
                return c
            }()
            if let existing = lazyMeteredDownloadSession { return (existing, coordinator) }
            let cfg = Self.makeBackgroundSessionConfiguration(
                identifier: meteredSessionIdentifier,
                allowMetered: true
            )
            let created = URLSession(configuration: cfg, delegate: coordinator, delegateQueue: nil)
            lazyMeteredDownloadSession = created
            return (created, coordinator)
        }
        let coordinator = lazyWiFiCoordinator ?? {
            let c = BackgroundDownloadCoordinator(storage: storage)
            lazyWiFiCoordinator = c
            return c
        }()
        if let existing = lazyDownloadSession { return (existing, coordinator) }
        let cfg = Self.makeBackgroundSessionConfiguration(
            identifier: wifiSessionIdentifier,
            allowMetered: false
        )
        let created = URLSession(configuration: cfg, delegate: coordinator, delegateQueue: nil)
        lazyDownloadSession = created
        return (created, coordinator)
    }

    private func currentNetworkIsWiFiEligible() -> Bool {
        if let override = isParallelRangeNetworkEligibleOverride { return override() }
        if let posture = networkPostureProvider?() {
            return posture.isOnline && !posture.isExpensive && !posture.isConstrained
        }
        return false
    }

    private func ensureDiskStateInspectedIfNeeded() {
        guard !hasInspectedDisk else { return }
        hasInspectedDisk = true
        guard case .notInstalled = state else { return }
        let refreshed = Self.inspectInstalledOrPartialState(storage: storage)
        if refreshed != state {
            updateState(refreshed)
        }
    }

    public func setAllowedConnections(_ policy: AllowedConnectionsPolicy) {
        allowedConnections = policy
        if policy == .localOnly && activeTask != nil {
            pauseDownload()
        }
    }

    public func currentState() -> InklingModelInstallState {
        ensureDiskStateInspectedIfNeeded()
        return state
    }

    public func refreshLocalState() -> InklingModelInstallState {
        hasInspectedDisk = true
        guard !state.isActive else { return state }
        let refreshed = Self.inspectInstalledOrPartialState(storage: storage)
        updateState(refreshed)
        return refreshed
    }

    public func stateStream() -> AsyncStream<InklingModelInstallState> {
        ensureDiskStateInspectedIfNeeded()
        let id = UUID()
        let snapshot = state
        return AsyncStream { continuation in
            continuation.yield(snapshot)
            self.continuations[id] = continuation
            continuation.onTermination = { [weak self] _ in Task { await self?.removeContinuation(id) } }
        }
    }

    private func removeContinuation(_ id: UUID) { continuations.removeValue(forKey: id) }

    private func updateState(_ next: InklingModelInstallState) {
        state = next
        for continuation in continuations.values { continuation.yield(next) }
    }

    public func registerBackgroundEventsCompletionHandler(identifier: String, completionHandler: @escaping @Sendable () -> Void) {
        guard identifier == wifiSessionIdentifier || identifier == meteredSessionIdentifier else {
            completionHandler(); return
        }
        let (_, coordinator) = ensureDownloadSession(allowMetered: identifier == meteredSessionIdentifier)
        if let coordinator {
            coordinator.setBackgroundEventsCompletionHandler(completionHandler)
        } else if activeTask == nil {
            completionHandler()
        }
    }

    public func startDownload(networkPolicy: InklingDownloadNetworkPolicy = .wifiOnly) {
        guard allowedConnections != .localOnly else {
            updateState(.failed(InklingModelError.localOnlyBlocked.localizedDescription))
            return
        }
        if let posture = networkPostureProvider?(), !posture.isOnline {
            updateState(.failed(InklingModelError.offline.localizedDescription))
            return
        }
        self.networkPolicy = networkPolicy
        if networkPolicy == .wifiOnly && enforcesWiFiOnlyGate && !currentNetworkIsWiFiEligible() {
            // Wait for Wi-Fi: start zero network transfers and preserve any paused parallel checkpoints intact.
            isWaitingForWiFiAutoResume = true
            updateState(waitingForWiFiState())
            return
        }
        guard activeTask == nil else { return }
        isWaitingForWiFiAutoResume = false
        let runID = UUID()
        activeRunID = runID
        activeTask = Task {
            await self.runDownloadPipeline(runID: runID, networkPolicy: networkPolicy)
            self.finishActiveTask(runID: runID)
        }
    }

    /// Resumes a Wi-Fi-deferred download automatically when unconstrained Wi-Fi returns.
    public func resumeIfWaitingForWiFi() {
        guard isWaitingForWiFiAutoResume || state == .waitingForWiFi else { return }
        guard activeTask == nil, allowedConnections != .localOnly, currentNetworkIsWiFiEligible() else { return }
        isWaitingForWiFiAutoResume = false
        startDownload(networkPolicy: .wifiOnly)
    }

    /// Explicitly honors "Wait for Wi-Fi": cancels any active transfer without touching `.part` or `.part.json` checkpoints.
    public func waitForWiFi() {
        networkPolicy = .wifiOnly
        isWaitingForWiFiAutoResume = true
        activeRunID = nil
        activeTask?.cancel(); activeTask = nil
        updateState(waitingForWiFiState())
    }

    public func pauseDownload() {
        isWaitingForWiFiAutoResume = false
        activeRunID = nil
        activeTask?.cancel(); activeTask = nil
        updateState(pausedOrInstalledState(fallbackTotalBytes: 9_460_000_000))
    }

    public func deleteModel() throws {
        isWaitingForWiFiAutoResume = false
        activeRunID = nil
        activeTask?.cancel(); activeTask = nil
        try storage.deleteInstalledFiles()
        updateState(.notInstalled)
    }

    /// Imports an already-downloaded `Inkling-2-Mini-LookAtMyQuant-3.9-5.6GB` folder from
    /// iOS Files / Finder File Sharing into Application Support with `isExcludedFromBackup = true`.
    public func importLocalDirectory(from sourceDirectory: URL) async throws {
        isWaitingForWiFiAutoResume = false
        activeRunID = nil
        activeTask?.cancel(); activeTask = nil
        let accessed = sourceDirectory.startAccessingSecurityScopedResource()
        defer { if accessed { sourceDirectory.stopAccessingSecurityScopedResource() } }

        let fm = FileManager.default
        let missing = storage.spec.requiredFiles.filter { rel in
            let url = sourceDirectory.appending(path: rel)
            guard let values = try? url.resourceValues(forKeys: [.isRegularFileKey, .fileSizeKey]),
                  values.isRegularFile == true, (values.fileSize ?? 0) > 0 else { return true }
            return false
        }
        guard missing.isEmpty else { throw InklingModelError.missingRequiredFiles(missing) }

        guard let enumerator = fm.enumerator(at: sourceDirectory, includingPropertiesForKeys: [.isRegularFileKey, .fileSizeKey], options: [.skipsHiddenFiles]) else {
            throw InklingModelError.emptyManifest
        }

        var files: [(source: URL, relativePath: String, size: Int64)] = []
        let basePath = sourceDirectory.standardizedFileURL.path
        while let item = enumerator.nextObject() as? URL {
            let values = try? item.resourceValues(forKeys: [.isRegularFileKey, .fileSizeKey])
            guard values?.isRegularFile == true else { continue }
            let fullPath = item.standardizedFileURL.path
            guard fullPath.hasPrefix(basePath + "/") else { continue }
            let rel = String(fullPath.dropFirst(basePath.count + 1))
            guard !rel.hasSuffix(".part"), !rel.hasSuffix(".part.json"), !rel.hasSuffix(".resume") else { continue }
            files.append((item, rel, Int64(values?.fileSize ?? 0)))
        }
        guard !files.isEmpty else { throw InklingModelError.emptyManifest }

        // Pre-validate metadata JSON and safetensors headers before overwriting any local files.
        for file in files {
            try Task.checkCancellation()
            _ = try storage.safeDestinationURL(for: file.relativePath)
            let lower = file.relativePath.lowercased()
            if lower.hasSuffix(".json") {
                let data = try Data(contentsOf: file.source)
                do {
                    _ = try JSONSerialization.jsonObject(with: data)
                } catch {
                    throw InklingModelError.invalidJSON(file: file.relativePath)
                }
            } else if lower.hasSuffix(".safetensors") {
                try Self.validateSafetensorsHeader(at: file.source, relativePath: file.relativePath, fileSize: file.size)
            }
        }

        try storage.ensureModelDirectoryExcludedFromBackup()
        let totalBytes = files.reduce(Int64(0)) { $0 + $1.size }
        try storage.verifyFreeSpace(requiredBytes: totalBytes + 256_000_000)

        fm.createFile(atPath: storage.inProgressMarkerURL.path, contents: Data())
        try? storage.markExcludedFromBackup(storage.inProgressMarkerURL)

        var copiedBytes: Int64 = 0
        do {
            for (idx, file) in files.enumerated() {
                try Task.checkCancellation()
                let dst = try storage.safeDestinationURL(for: file.relativePath)
                let parent = dst.deletingLastPathComponent()
                try fm.createDirectory(at: parent, withIntermediateDirectories: true)
                try storage.markExcludedFromBackup(parent)
                if fm.fileExists(atPath: dst.path) { try fm.removeItem(at: dst) }
                try fm.copyItem(at: file.source, to: dst)
                try storage.markExcludedFromBackup(dst)
                copiedBytes += file.size
                updateState(.downloading(InklingDownloadProgress(
                    downloadedBytes: copiedBytes, totalBytes: totalBytes,
                    completedFiles: idx + 1, totalFiles: files.count, currentFile: file.relativePath
                )))
                await Task.yield()
            }
            try? fm.removeItem(at: storage.inProgressMarkerURL)
            updateState(storage.inspectInstalledState())
        } catch {
            // Keep `.download-in-progress` on disk so interrupted imports never report as `.installed`.
            updateState(storage.inspectInstalledState())
            throw error
        }
    }

    private nonisolated static func validateSafetensorsHeader(at url: URL, relativePath: String, fileSize: Int64) throws {
        guard fileSize >= 10 else {
            throw InklingModelError.sizeMismatch(file: relativePath, expected: 10, actual: fileSize)
        }
        let handle = try FileHandle(forReadingFrom: url)
        defer { try? handle.close() }
        guard let lenBytes = try handle.read(upToCount: 8), lenBytes.count == 8 else {
            throw InklingModelError.sizeMismatch(file: relativePath, expected: 8, actual: fileSize)
        }
        var headerLen: UInt64 = 0
        for (i, byte) in lenBytes.enumerated() {
            headerLen |= UInt64(byte) << (UInt64(i) * 8)
        }
        guard headerLen >= 2, headerLen <= 64 * 1024 * 1024, Int64(headerLen) + 8 <= fileSize else {
            throw InklingModelError.invalidJSON(file: relativePath)
        }
        guard let headerData = try handle.read(upToCount: Int(headerLen)), headerData.count == Int(headerLen) else {
            throw InklingModelError.sizeMismatch(file: relativePath, expected: Int64(headerLen) + 8, actual: fileSize)
        }
        do {
            let parsed = try JSONSerialization.jsonObject(with: headerData)
            guard parsed is [String: Any] else {
                throw InklingModelError.invalidJSON(file: relativePath)
            }
        } catch let err as InklingModelError {
            throw err
        } catch {
            throw InklingModelError.invalidJSON(file: relativePath)
        }
    }

    /// Re-verifies every installed checkpoint file on disk against Hugging Face's pinned manifest.
    public func verifyInstalledCheckpoint() async throws -> Int {
        guard allowedConnections != .localOnly else { throw InklingModelError.localOnlyBlocked }
        guard !state.isActive else { return 0 }
        let priorState = storage.inspectInstalledState()
        let runID = UUID()
        activeRunID = runID
        updateState(.checkingManifest)
        defer {
            if activeRunID == runID { activeRunID = nil }
        }
        do {
            let manifest = try await fetchManifest()
            guard activeRunID == runID else { throw CancellationError() }
            var verified = 0
            for (idx, entry) in manifest.enumerated() {
                try Task.checkCancellation()
                guard activeRunID == runID else { throw CancellationError() }
                updateState(.verifying(currentFile: entry.path, completedFiles: idx, totalFiles: manifest.count))
                let dst = try storage.safeDestinationURL(for: entry.path)
                guard FileManager.default.fileExists(atPath: dst.path) else {
                    throw InklingModelError.missingRequiredFiles([entry.path])
                }
                try await Task.detached(priority: .utility) {
                    try InklingModelStorage.verifyDownloadedFile(at: dst, entry: entry)
                }.value
                verified += 1
            }
            if activeRunID == runID {
                updateState(storage.inspectInstalledState())
            }
            return verified
        } catch {
            if activeRunID == runID {
                if Self.isIntegrityError(error) {
                    updateState(.failed(error.localizedDescription))
                } else {
                    // Never clobber a valid installed 9.45 GB model when offline, on cellular, or on transient network errors.
                    let restored = storage.inspectInstalledState()
                    updateState(restored.isInstalled ? restored : priorState)
                }
            }
            throw error
        }
    }

    private nonisolated static func isIntegrityError(_ error: any Error) -> Bool {
        guard let modelErr = error as? InklingModelError else { return false }
        switch modelErr {
        case .checksumMismatch, .sizeMismatch, .invalidJSON, .missingRequiredFiles: return true
        default: return false
        }
    }

    private nonisolated static func isCancellationError(_ error: any Error) -> Bool {
        if Task.isCancelled || error is CancellationError { return true }
        let nsErr = error as NSError
        return nsErr.domain == NSURLErrorDomain && nsErr.code == NSURLErrorCancelled
    }

    private func pausedOrInstalledState(fallbackTotalBytes: Int64) -> InklingModelInstallState {
        let snapshot = Self.inspectInstalledOrPartialState(storage: storage)
        switch snapshot {
        case .installed, .paused: return snapshot
        default: return .paused(downloadedBytes: 0, totalBytes: fallbackTotalBytes)
        }
    }

    private func waitingForWiFiState() -> InklingModelInstallState {
        let snapshot = Self.inspectInstalledOrPartialState(storage: storage)
        switch snapshot {
        case .installed, .paused: return snapshot
        default: return .waitingForWiFi
        }
    }

    private func updateProgressIfActive(runID: UUID, progress: InklingDownloadProgress) {
        guard activeRunID == runID else { return }
        updateState(.downloading(progress))
    }

    private func finishActiveTask(runID: UUID) {
        guard activeRunID == runID else { return }
        activeTask = nil
        activeRunID = nil
    }

    private func runDownloadPipeline(runID: UUID, networkPolicy: InklingDownloadNetworkPolicy) async {
        do {
            guard activeRunID == runID else { return }
            guard allowedConnections != .localOnly else { throw InklingModelError.localOnlyBlocked }
            if let posture = networkPostureProvider?(), !posture.isOnline {
                throw InklingModelError.offline
            }
            let allowMetered = (networkPolicy == .allowMetered)
            if !allowMetered && enforcesWiFiOnlyGate && !currentNetworkIsWiFiEligible() {
                throw InklingModelError.waitingForWiFi
            }
            updateState(.checkingManifest)
            try storage.ensureModelDirectoryExcludedFromBackup()

            let manifest = try await fetchManifest(allowMetered: allowMetered)
            guard activeRunID == runID else { return }
            guard !manifest.isEmpty else { throw InklingModelError.emptyManifest }

            let totalBytes = manifest.reduce(Int64(0)) { $0 + $1.expectedByteCount }
            let existingBytes = existingInstalledBytes(for: manifest)
            let remainingBytes = max(Int64(0), totalBytes - existingBytes)
            try storage.verifyFreeSpace(requiredBytes: existingBytes == 0 ? storage.spec.minimumFreeDiskBytes : (remainingBytes + 2_000_000_000))

            let fm = FileManager.default
            fm.createFile(atPath: storage.inProgressMarkerURL.path, contents: Data())
            try? storage.markExcludedFromBackup(storage.inProgressMarkerURL)

            var alreadyCompletedBytes: Int64 = 0
            var alreadyCompletedFiles = 0
            var pending: [(entry: HuggingFaceTreeEntry, destination: URL)] = []

            for entry in manifest {
                try Task.checkCancellation()
                guard activeRunID == runID else { return }
                let destination = try storage.safeDestinationURL(for: entry.path)
                let parent = destination.deletingLastPathComponent()
                try fm.createDirectory(at: parent, withIntermediateDirectories: true)
                try storage.markExcludedFromBackup(parent)

                let complete = await Task.detached(priority: .utility) {
                    Self.isFileAlreadyComplete(at: destination, entry: entry)
                }.value
                if complete {
                    alreadyCompletedBytes += entry.expectedByteCount
                    alreadyCompletedFiles += 1
                } else {
                    pending.append((entry, destination))
                }
            }

            guard activeRunID == runID else { return }
            pending.sort { $0.entry.expectedByteCount > $1.entry.expectedByteCount }
            let tracker = DownloadProgressTracker(
                completedBytes: alreadyCompletedBytes, completedFiles: alreadyCompletedFiles,
                totalBytes: totalBytes, totalFiles: manifest.count
            )
            updateState(.downloading(tracker.snapshot(currentFile: pending.first?.entry.path ?? "")))

            let (downloadSession, coordinator) = ensureDownloadSession(allowMetered: allowMetered)
            let manifestSession = ensureManifestSession()
            let storage = self.storage
            let postureProvider = self.networkPostureProvider
            let eligibilityOverride = self.isParallelRangeNetworkEligibleOverride
            let enforcesWiFiOnlyGate = self.enforcesWiFiOnlyGate
            let isNetworkEligible: @Sendable () -> Bool = {
                if let eligibilityOverride { return eligibilityOverride() }
                if let posture = postureProvider?() {
                    return posture.isOnline && !posture.isExpensive && !posture.isConstrained
                }
                return false
            }
            let currentPosture = postureProvider?() ?? .onlineWiFi
            let effectiveParallelSegments = max(1, min(self.parallelSegmentCount, max(1, currentPosture.recommendedDownloadSegments)))
            let effectiveStandardConcurrency = max(1, min(Self.maxConcurrentDownloads, max(1, currentPosture.recommendedDownloadSegments)))
            let segmentSessionFactory = self.segmentSessionFactoryOverride ?? {
                let p = postureProvider?() ?? .onlineWiFi
                return InklingParallelRangeDownloader.makeDedicatedSegmentSession(
                    allowsExpensive: allowMetered && p.isExpensive,
                    allowsConstrained: allowMetered && p.isConstrained
                )
            }
            let parallelThreshold = self.parallelRangeThresholdBytes
            let emitProgress: @Sendable (InklingDownloadProgress) -> Void = { [weak self] progress in
                Task { await self?.updateProgressIfActive(runID: runID, progress: progress) }
            }

            // Partition large eligible weight files (1 file at a time across adaptive Range streams)
            // from smaller/standard files (bounded to adaptive concurrency for slow/constrained links).
            var parallelEligible: [(entry: HuggingFaceTreeEntry, destination: URL)] = []
            var standardPending: [(entry: HuggingFaceTreeEntry, destination: URL)] = []
            for item in pending {
                if isNetworkEligible(),
                   InklingParallelDownloadPlan.isEligibleWeightFile(
                       path: item.entry.path,
                       byteCount: item.entry.expectedByteCount,
                       minimumBytes: parallelThreshold
                   ) {
                    parallelEligible.append(item)
                } else {
                    standardPending.append(item)
                }
            }

            for item in parallelEligible {
                guard activeRunID == runID else { return }
                guard allowedConnections != .localOnly else { throw InklingModelError.localOnlyBlocked }
                try await Self.downloadAndVerifyFile(
                    entry: item.entry, destination: item.destination, session: downloadSession,
                    manifestSession: manifestSession, coordinator: coordinator, storage: storage,
                    tracker: tracker, allowParallelRanges: isNetworkEligible(),
                    allowMetered: allowMetered, enforcesWiFiOnlyGate: enforcesWiFiOnlyGate,
                    isNetworkEligible: isNetworkEligible,
                    parallelThresholdBytes: parallelThreshold, parallelSegmentCount: effectiveParallelSegments,
                    segmentSessionFactory: segmentSessionFactory, emitProgress: emitProgress
                )
            }

            try await withThrowingTaskGroup(of: Void.self) { group in
                var iterator = standardPending.makeIterator()
                func enqueueNext() {
                    guard let item = iterator.next() else { return }
                    group.addTask {
                        try await Self.downloadAndVerifyFile(
                            entry: item.entry, destination: item.destination, session: downloadSession,
                            manifestSession: manifestSession, coordinator: coordinator, storage: storage,
                            tracker: tracker, allowParallelRanges: false,
                            allowMetered: allowMetered, enforcesWiFiOnlyGate: enforcesWiFiOnlyGate,
                            isNetworkEligible: isNetworkEligible,
                            parallelThresholdBytes: parallelThreshold, parallelSegmentCount: effectiveParallelSegments,
                            segmentSessionFactory: segmentSessionFactory, emitProgress: emitProgress
                        )
                    }
                }
                for _ in 0 ..< min(effectiveStandardConcurrency, standardPending.count) { enqueueNext() }
                while try await group.next() != nil { enqueueNext() }
            }

            guard activeRunID == runID else { return }
            try? fm.removeItem(at: storage.inProgressMarkerURL)

            let finalState = storage.inspectInstalledState()
            if case .installed = finalState {
                Self.logger.info("Inkling checkpoint installed (\(manifest.count) files, \(totalBytes) bytes)")
                updateState(finalState)
            } else {
                let missing = storage.spec.requiredFiles.filter { !fm.fileExists(atPath: storage.modelDirectory.appending(path: $0).path) }
                throw InklingModelError.missingRequiredFiles(missing)
            }
        } catch {
            guard activeRunID == runID else { return }
            if Self.isCancellationError(error) {
                updateState(pausedOrInstalledState(fallbackTotalBytes: 9_460_000_000))
            } else if case InklingModelError.waitingForWiFi = error {
                isWaitingForWiFiAutoResume = true
                updateState(waitingForWiFiState())
            } else {
                Self.logger.error("Inkling download failed: \(error.localizedDescription, privacy: .public)")
                updateState(.failed(error.localizedDescription))
            }
        }
    }

    public func fetchManifest(allowMetered: Bool = false) async throws -> [HuggingFaceTreeEntry] {
        guard allowedConnections != .localOnly else { throw InklingModelError.localOnlyBlocked }
        if let posture = networkPostureProvider?(), !posture.isOnline {
            throw InklingModelError.offline
        }
        if !allowMetered && enforcesWiFiOnlyGate && !currentNetworkIsWiFiEligible() {
            throw InklingModelError.waitingForWiFi
        }
        let session = ensureManifestSession()
        var request = URLRequest(url: storage.spec.treeAPIURL)
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        request.setValue("gzip, deflate", forHTTPHeaderField: "Accept-Encoding")
        request.allowsExpensiveNetworkAccess = allowMetered
        request.allowsConstrainedNetworkAccess = allowMetered
        request.timeoutInterval = networkPostureProvider?().recommendedAPIReadTimeout ?? 20

        let policy = RegentsRetryPolicy.default
        var attempt = 0
        while true {
            let data: Data
            let response: URLResponse
            do {
                (data, response) = try await session.data(for: request)
            } catch {
                if Self.isCancellationError(error) { throw CancellationError() }
                if RegentsRetryPolicy.isOfflineError(error) { throw InklingModelError.offline }
                if attempt < policy.maxIdempotentRetries && RegentsRetryPolicy.isTransientTransportError(error) {
                    let delay = policy.delaySeconds(attempt: attempt)
                    attempt += 1
                    try await Task.sleep(nanoseconds: UInt64(delay * 1_000_000_000))
                    continue
                }
                throw error
            }
            let status = (response as? HTTPURLResponse)?.statusCode ?? 0
            if (200 ..< 300).contains(status) {
                return try RegentsJSON.decode([HuggingFaceTreeEntry].self, from: data)
                    .filter(\.isDownloadableFile)
                    .sorted { $0.path < $1.path }
            }
            if attempt < policy.maxIdempotentRetries && RegentsRetryPolicy.isTransientHTTPStatus(status) {
                let retryAfter = (response as? HTTPURLResponse)?.value(forHTTPHeaderField: "Retry-After")
                let delay = policy.delaySeconds(attempt: attempt, retryAfterHeader: retryAfter)
                attempt += 1
                try await Task.sleep(nanoseconds: UInt64(delay * 1_000_000_000))
                continue
            }
            throw InklingModelError.httpFailure(file: "tree/\(storage.spec.revision)", statusCode: status)
        }
    }

    private func existingInstalledBytes(for manifest: [HuggingFaceTreeEntry]) -> Int64 {
        let fm = FileManager.default
        return manifest.reduce(Int64(0)) { sum, entry in
            guard let url = try? storage.safeDestinationURL(for: entry.path),
                  let attrs = try? fm.attributesOfItem(atPath: url.path),
                  let size = attrs[.size] as? Int64 else { return sum }
            return sum + size
        }
    }

    private nonisolated static func isFileAlreadyComplete(at url: URL, entry: HuggingFaceTreeEntry) -> Bool {
        guard FileManager.default.fileExists(atPath: url.path) else { return false }
        do {
            try InklingModelStorage.verifyDownloadedFile(at: url, entry: entry)
            return true
        } catch {
            return false
        }
    }

    private nonisolated static func hasCompatibleParallelCheckpoint(
        partURL: URL,
        sidecarURL: URL,
        entry: HuggingFaceTreeEntry
    ) -> Bool {
        let fm = FileManager.default
        guard fm.fileExists(atPath: sidecarURL.path),
              entry.expectedByteCount > 0,
              let partSize = (try? fm.attributesOfItem(atPath: partURL.path)[.size] as? Int64),
              partSize == entry.expectedByteCount else { return false }
        return InklingParallelDownloadPlan.loadCompatible(
            from: sidecarURL,
            filePath: entry.path,
            totalBytes: entry.expectedByteCount,
            expectedSHA256: entry.expectedSHA256
        ) != nil
    }

    private static func downloadAndVerifyFile(
        entry: HuggingFaceTreeEntry, destination: URL, session: URLSession, manifestSession: URLSession,
        coordinator: BackgroundDownloadCoordinator?, storage: InklingModelStorage,
        tracker: DownloadProgressTracker, allowParallelRanges: Bool,
        allowMetered: Bool, enforcesWiFiOnlyGate: Bool,
        isNetworkEligible: @escaping @Sendable () -> Bool,
        parallelThresholdBytes: Int64, parallelSegmentCount: Int,
        segmentSessionFactory: @escaping @Sendable () -> URLSession,
        emitProgress: @escaping @Sendable (InklingDownloadProgress) -> Void
    ) async throws {
        try Task.checkCancellation()
        if !allowMetered && enforcesWiFiOnlyGate && !isNetworkEligible() {
            throw InklingModelError.waitingForWiFi
        }
        guard let remoteURL = storage.spec.resolveURL(for: entry.path) else {
            throw InklingModelError.invalidManifestPath(entry.path)
        }

        let partURL = destination.appendingPathExtension("part")
        let sidecarURL = InklingParallelDownloadPlan.sidecarURL(for: partURL)
        let resumeURL = destination.appendingPathExtension("resume")
        let fm = FileManager.default
        let filePath = entry.path
        let hasParallelCheckpoint = hasCompatibleParallelCheckpoint(partURL: partURL, sidecarURL: sidecarURL, entry: entry)

        var completedViaParallelRanges = false
        var serverRejectedRanges = false
        if allowParallelRanges,
           InklingParallelDownloadPlan.isEligibleWeightFile(
               path: entry.path, byteCount: entry.expectedByteCount, minimumBytes: parallelThresholdBytes
           ) {
            switch await InklingParallelRangeDownloader.probeRangeSupport(
                url: remoteURL, expectedSize: entry.expectedByteCount, session: manifestSession, allowMetered: allowMetered
            ) {
            case .supported(let confirmedBytes):
                let onProgress: @Sendable (Int64) -> Void = { written in
                    if let progress = tracker.recordInFlight(file: filePath, bytesWritten: written) { emitProgress(progress) }
                }
                do {
                    try await InklingParallelRangeDownloader.download(
                        url: remoteURL, entry: entry, partURL: partURL, totalBytes: confirmedBytes,
                        segmentCount: parallelSegmentCount, storage: storage,
                        sessionFactory: segmentSessionFactory, onProgress: onProgress
                    )
                    completedViaParallelRanges = true
                } catch is CancellationError {
                    tracker.clearInFlight(file: filePath)
                    throw CancellationError()
                } catch InklingModelError.rangeResponseUnsupported, InklingModelError.invalidContentRange {
                    Self.logger.warning("Falling back from parallel Range download for \(filePath, privacy: .public) after non-206 or invalid Content-Range response")
                    serverRejectedRanges = true
                    tracker.clearInFlight(file: filePath)
                    try? fm.removeItem(at: sidecarURL)
                    try? fm.removeItem(at: partURL)
                } catch {
                    tracker.clearInFlight(file: filePath)
                    throw error
                }
            case .unsupported:
                serverRejectedRanges = true
                try? fm.removeItem(at: sidecarURL)
                if hasParallelCheckpoint {
                    try? fm.removeItem(at: partURL)
                }
            case .transientFailure(let error):
                if Self.isCancellationError(error) {
                    throw CancellationError()
                }
                if !allowMetered && enforcesWiFiOnlyGate && !isNetworkEligible() {
                    throw InklingModelError.waitingForWiFi
                }
                if hasParallelCheckpoint {
                    // Preserve paused parallel progress rather than wiping `.part.json` on a transient probe error.
                    throw error
                }
            }
        }

        if !completedViaParallelRanges {
            try Task.checkCancellation()
            if !allowMetered && enforcesWiFiOnlyGate && !isNetworkEligible() {
                throw InklingModelError.waitingForWiFi
            }
            if hasParallelCheckpoint && !serverRejectedRanges {
                guard allowMetered else {
                    // Never discard paused parallel Range progress when falling back without explicit metered opt-in.
                    throw InklingModelError.waitingForWiFi
                }
                try? fm.removeItem(at: sidecarURL)
                try? fm.removeItem(at: partURL)
            } else if !hasParallelCheckpoint {
                try? fm.removeItem(at: sidecarURL)
            }
            if let coordinator {
                let resumeData = try? Data(contentsOf: resumeURL)
                try? fm.removeItem(at: resumeURL)
                let onProgress: @Sendable (Int64) -> Void = { written in
                    if let progress = tracker.recordInFlight(file: filePath, bytesWritten: written) { emitProgress(progress) }
                }
                do {
                    try await coordinator.download(
                        url: remoteURL, partURL: partURL, resumeURL: resumeURL, resumeData: resumeData,
                        session: session, filePath: filePath, allowMetered: allowMetered, onProgress: onProgress
                    )
                } catch {
                    tracker.clearInFlight(file: filePath)
                    throw error
                }
            } else {
                let existingOffset = (try? fm.attributesOfItem(atPath: partURL.path)[.size] as? Int64) ?? 0
                let delegate = FileDownloadProgressDelegate { written in
                    let totalWritten = existingOffset > 0 ? existingOffset + written : written
                    if let progress = tracker.recordInFlight(file: filePath, bytesWritten: totalWritten) { emitProgress(progress) }
                }
                var request = URLRequest(url: remoteURL)
                request.cachePolicy = .reloadIgnoringLocalCacheData
                request.allowsExpensiveNetworkAccess = allowMetered
                request.allowsConstrainedNetworkAccess = allowMetered
                if existingOffset > 0 && (entry.expectedByteCount == 0 || existingOffset < entry.expectedByteCount) {
                    request.setValue("bytes=\(existingOffset)-", forHTTPHeaderField: "Range")
                }

                let (tempURL, response): (URL, URLResponse)
                do { (tempURL, response) = try await session.download(for: request, delegate: delegate) }
                catch {
                    tracker.clearInFlight(file: filePath)
                    if Self.isCancellationError(error) { throw CancellationError() }
                    throw error
                }

                guard let http = response as? HTTPURLResponse, (200 ..< 300).contains(http.statusCode) else {
                    tracker.clearInFlight(file: filePath)
                    try? fm.removeItem(at: tempURL)
                    throw InklingModelError.httpFailure(file: filePath, statusCode: (response as? HTTPURLResponse)?.statusCode ?? 0)
                }

                try Task.checkCancellation()
                if http.statusCode == 206 && existingOffset > 0 && fm.fileExists(atPath: partURL.path) {
                    try await Task.detached(priority: .utility) {
                        let readHandle = try FileHandle(forReadingFrom: tempURL)
                        let writeHandle = try FileHandle(forUpdating: partURL)
                        defer { try? readHandle.close(); try? writeHandle.close(); try? FileManager.default.removeItem(at: tempURL) }
                        try writeHandle.seekToEnd()
                        while let chunk = try autoreleasepool(invoking: { try readHandle.read(upToCount: 1_048_576) }), !chunk.isEmpty {
                            try writeHandle.write(contentsOf: chunk)
                        }
                    }.value
                } else {
                    if fm.fileExists(atPath: partURL.path) { try? fm.removeItem(at: partURL) }
                    try fm.moveItem(at: tempURL, to: partURL)
                }
            }
        }
        try? storage.markExcludedFromBackup(partURL)

        do {
            try await Task.detached(priority: .utility) {
                try InklingModelStorage.verifyDownloadedFile(at: partURL, entry: entry)
            }.value
        } catch {
            tracker.clearInFlight(file: filePath)
            try? fm.removeItem(at: partURL)
            try? fm.removeItem(at: sidecarURL)
            try? fm.removeItem(at: resumeURL)
            throw error
        }

        let actualSize = (try? fm.attributesOfItem(atPath: partURL.path)[.size] as? Int64) ?? 0
        if fm.fileExists(atPath: destination.path) { try fm.removeItem(at: destination) }
        try fm.moveItem(at: partURL, to: destination)
        try? fm.removeItem(at: sidecarURL)
        try? fm.removeItem(at: resumeURL)
        try storage.markExcludedFromBackup(destination)

        let reportedBytes = entry.expectedByteCount > 0 ? entry.expectedByteCount : actualSize
        emitProgress(tracker.markCompleted(file: filePath, bytes: reportedBytes))
    }
}

private final class BackgroundDownloadCoordinator: NSObject, URLSessionDownloadDelegate, @unchecked Sendable {
    private struct ActiveJob {
        let filePath: String
        let partURL: URL
        let resumeURL: URL
        let onProgress: @Sendable (Int64) -> Void
        let continuation: CheckedContinuation<Void, Error>
        var finishedMoving = false
        var moveError: Error?
    }

    private struct State {
        var jobs: [Int: ActiveJob] = [:]
        var cancelledTaskIDs: Set<Int> = []
        var bgCompletionHandler: (@Sendable () -> Void)?
    }

    private let storage: InklingModelStorage
    private let state = OSAllocatedUnfairLock(initialState: State())

    init(storage: InklingModelStorage) {
        self.storage = storage
        super.init()
    }

    func setBackgroundEventsCompletionHandler(_ handler: @escaping @Sendable () -> Void) {
        state.withLock { $0.bgCompletionHandler = handler }
    }

    func download(
        url: URL, partURL: URL, resumeURL: URL, resumeData: Data?,
        session: URLSession, filePath: String, allowMetered: Bool, onProgress: @escaping @Sendable (Int64) -> Void
    ) async throws {
        try Task.checkCancellation()
        let task: URLSessionDownloadTask
        if let resumeData, !resumeData.isEmpty {
            task = session.downloadTask(withResumeData: resumeData)
        } else {
            var request = URLRequest(url: url)
            request.cachePolicy = .reloadIgnoringLocalCacheData
            request.allowsExpensiveNetworkAccess = allowMetered
            request.allowsConstrainedNetworkAccess = allowMetered
            task = session.downloadTask(with: request)
        }
        task.taskDescription = filePath
        let taskID = task.taskIdentifier

        try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
                let alreadyCancelled = state.withLock { s -> Bool in
                    if s.cancelledTaskIDs.remove(taskID) != nil || Task.isCancelled {
                        return true
                    }
                    s.jobs[taskID] = ActiveJob(filePath: filePath, partURL: partURL, resumeURL: resumeURL, onProgress: onProgress, continuation: continuation)
                    return false
                }
                if alreadyCancelled {
                    task.cancel()
                    continuation.resume(throwing: CancellationError())
                    return
                }
                task.resume()
            }
        } onCancel: {
            state.withLock { $0.cancelledTaskIDs.insert(taskID) }
            task.cancel { data in
                if let data, !data.isEmpty {
                    try? data.write(to: resumeURL, options: .atomic)
                }
            }
        }
    }

    func urlSession(_ session: URLSession, downloadTask: URLSessionDownloadTask,
                    didWriteData bytesWritten: Int64, totalBytesWritten: Int64, totalBytesExpectedToWrite: Int64) {
        let cb = state.withLock { $0.jobs[downloadTask.taskIdentifier]?.onProgress }
        cb?(totalBytesWritten)
    }

    func urlSession(_ session: URLSession, downloadTask: URLSessionDownloadTask, didFinishDownloadingTo location: URL) {
        let taskID = downloadTask.taskIdentifier
        let jobPartURL = state.withLock { $0.jobs[taskID]?.partURL }
        let resolvedPartURL: URL? = jobPartURL ?? downloadTask.taskDescription.flatMap { relPath in
            try? storage.safeDestinationURL(for: relPath).appendingPathExtension("part")
        }
        guard let partURL = resolvedPartURL else { return }
        let fm = FileManager.default
        var moveError: Error?
        if let http = downloadTask.response as? HTTPURLResponse, !(200 ..< 300).contains(http.statusCode) {
            let filePath = state.withLock { $0.jobs[taskID]?.filePath ?? downloadTask.taskDescription ?? "" }
            moveError = InklingModelError.httpFailure(file: filePath, statusCode: http.statusCode)
        } else {
            do {
                let parent = partURL.deletingLastPathComponent()
                try fm.createDirectory(at: parent, withIntermediateDirectories: true)
                if fm.fileExists(atPath: partURL.path) { try fm.removeItem(at: partURL) }
                try fm.moveItem(at: location, to: partURL)
                try? storage.markExcludedFromBackup(partURL)
            } catch {
                moveError = error
            }
        }
        let finalMoveError = moveError
        state.withLock {
            $0.jobs[taskID]?.finishedMoving = (finalMoveError == nil)
            $0.jobs[taskID]?.moveError = finalMoveError
        }
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
        let job = state.withLock { s -> ActiveJob? in
            s.cancelledTaskIDs.remove(task.taskIdentifier)
            return s.jobs.removeValue(forKey: task.taskIdentifier)
        }
        guard let job else { return }
        if let error {
            let nsErr = error as NSError
            if let resume = nsErr.userInfo[NSURLSessionDownloadTaskResumeData] as? Data, !resume.isEmpty {
                try? resume.write(to: job.resumeURL, options: .atomic)
            }
            if nsErr.domain == NSURLErrorDomain && nsErr.code == NSURLErrorCancelled {
                job.continuation.resume(throwing: CancellationError())
            } else {
                job.continuation.resume(throwing: error)
            }
            return
        }
        if let moveError = job.moveError {
            job.continuation.resume(throwing: moveError)
        } else if job.finishedMoving {
            job.continuation.resume()
        } else {
            let status = (task.response as? HTTPURLResponse)?.statusCode ?? 0
            job.continuation.resume(throwing: InklingModelError.httpFailure(file: job.filePath, statusCode: status))
        }
    }

    func urlSessionDidFinishEvents(forBackgroundURLSession session: URLSession) {
        let handler = state.withLock { s -> (@Sendable () -> Void)? in
            let h = s.bgCompletionHandler; s.bgCompletionHandler = nil; return h
        }
        handler?()
    }
}

// MARK: - Concurrent Download Progress Helpers

private final class DownloadProgressTracker: Sendable {
    private struct State {
        var completedBytes: Int64
        var completedFiles: Int
        var inFlightBytes: [String: Int64] = [:]
        var lastEmitAt: Date = .distantPast
    }

    private let totalBytes: Int64
    private let totalFiles: Int
    private let state: OSAllocatedUnfairLock<State>

    init(completedBytes: Int64, completedFiles: Int, totalBytes: Int64, totalFiles: Int) {
        self.totalBytes = totalBytes; self.totalFiles = totalFiles
        self.state = OSAllocatedUnfairLock(initialState: State(completedBytes: completedBytes, completedFiles: completedFiles))
    }

    func snapshot(currentFile: String) -> InklingDownloadProgress {
        state.withLock { makeProgress(state: $0, currentFile: currentFile) }
    }

    func recordInFlight(file: String, bytesWritten: Int64) -> InklingDownloadProgress? {
        state.withLock { s in
            s.inFlightBytes[file] = bytesWritten
            let now = Date()
            guard now.timeIntervalSince(s.lastEmitAt) >= 0.2 else { return nil }
            s.lastEmitAt = now
            return makeProgress(state: s, currentFile: file)
        }
    }

    func clearInFlight(file: String) {
        _ = state.withLock { $0.inFlightBytes.removeValue(forKey: file) }
    }

    func markCompleted(file: String, bytes: Int64) -> InklingDownloadProgress {
        state.withLock { s in
            s.inFlightBytes.removeValue(forKey: file)
            s.completedBytes += bytes; s.completedFiles += 1; s.lastEmitAt = Date()
            return makeProgress(state: s, currentFile: file)
        }
    }

    private func makeProgress(state s: State, currentFile: String) -> InklingDownloadProgress {
        let inFlight = s.inFlightBytes.values.reduce(Int64(0), +)
        return InklingDownloadProgress(
            downloadedBytes: min(totalBytes, s.completedBytes + inFlight),
            totalBytes: totalBytes, completedFiles: s.completedFiles, totalFiles: totalFiles, currentFile: currentFile
        )
    }
}

private final class FileDownloadProgressDelegate: NSObject, URLSessionDownloadDelegate, @unchecked Sendable {
    private let onProgress: @Sendable (Int64) -> Void

    init(onProgress: @escaping @Sendable (Int64) -> Void) { self.onProgress = onProgress }

    func urlSession(_ session: URLSession, downloadTask: URLSessionDownloadTask,
                    didWriteData bytesWritten: Int64, totalBytesWritten: Int64, totalBytesExpectedToWrite: Int64) {
        onProgress(totalBytesWritten)
    }

    func urlSession(_ session: URLSession, downloadTask: URLSessionDownloadTask, didFinishDownloadingTo location: URL) {}
}
