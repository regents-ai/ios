import CryptoKit
import Foundation
import os
import OSLog
import RegentsCore

// MARK: - Hugging Face Checkpoint Metadata

public struct InklingCheckpointSpec: Sendable, Equatable {
    public let repoID: String
    public let localFolderName: String
    public let minimumFreeDiskBytes: Int64
    public let requiredFiles: [String]

    public init(
        repoID: String,
        localFolderName: String,
        minimumFreeDiskBytes: Int64,
        requiredFiles: [String]
    ) {
        self.repoID = repoID
        self.localFolderName = localFolderName
        self.minimumFreeDiskBytes = minimumFreeDiskBytes
        self.requiredFiles = requiredFiles
    }

    public static let inkling2Mini = InklingCheckpointSpec(
        repoID: "shinmegamiboson/Inkling-2-Mini-LookAtMyQuant-3.9-5.6GB",
        localFolderName: "inkling-2-mini-3.9-5.6gb",
        minimumFreeDiskBytes: 13_000_000_000,
        requiredFiles: [
            "config.json",
            "split.json",
            "tokenizer.json",
            "tokenizer_config.json",
            "head_packed.safetensors",
            "head_meta.json",
        ]
    )

    public var treeAPIURL: URL {
        URL(string: "https://huggingface.co/api/models/\(repoID)/tree/main?recursive=true")!
    }

    public func resolveURL(for relativePath: String) -> URL? {
        let encoded = relativePath
            .split(separator: "/")
            .compactMap { $0.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed) }
            .joined(separator: "/")
        return URL(string: "https://huggingface.co/\(repoID)/resolve/main/\(encoded)")
    }
}

public struct HuggingFaceTreeEntry: Codable, Sendable, Equatable {
    public struct LFSInfo: Codable, Sendable, Equatable {
        public let oid: String
        public let size: Int64
    }

    public let type: String
    public let path: String
    public let size: Int64?
    public let lfs: LFSInfo?

    public var expectedByteCount: Int64 {
        lfs?.size ?? size ?? 0
    }

    public var expectedSHA256: String? {
        lfs?.oid.lowercased()
    }

    public var isDownloadableFile: Bool {
        type == "file" && !path.isEmpty && !path.hasPrefix(".")
    }
}

// MARK: - Download State & Progress

public struct InklingDownloadProgress: Sendable, Equatable {
    public let downloadedBytes: Int64
    public let totalBytes: Int64
    public let completedFiles: Int
    public let totalFiles: Int
    public let currentFile: String

    public var fractionCompleted: Double {
        guard totalBytes > 0 else { return 0 }
        return min(1.0, max(0.0, Double(downloadedBytes) / Double(totalBytes)))
    }

    public init(
        downloadedBytes: Int64,
        totalBytes: Int64,
        completedFiles: Int,
        totalFiles: Int,
        currentFile: String
    ) {
        self.downloadedBytes = downloadedBytes
        self.totalBytes = totalBytes
        self.completedFiles = completedFiles
        self.totalFiles = totalFiles
        self.currentFile = currentFile
    }
}

public enum InklingModelInstallState: Sendable, Equatable {
    case notInstalled
    case checkingManifest
    case downloading(InklingDownloadProgress)
    case verifying(currentFile: String, completedFiles: Int, totalFiles: Int)
    case paused(downloadedBytes: Int64, totalBytes: Int64)
    case installed(totalBytes: Int64, fileCount: Int)
    case failed(String)

    public var isInstalled: Bool {
        if case .installed = self { return true }
        return false
    }

    public var isActive: Bool {
        switch self {
        case .checkingManifest, .downloading, .verifying:
            true
        default:
            false
        }
    }
}

public enum InklingModelError: Error, LocalizedError, Sendable, Equatable {
    case insufficientDiskSpace(availableBytes: Int64, requiredBytes: Int64)
    case invalidManifestPath(String)
    case emptyManifest
    case httpFailure(file: String, statusCode: Int)
    case checksumMismatch(file: String, expected: String, actual: String)
    case sizeMismatch(file: String, expected: Int64, actual: Int64)
    case missingRequiredFiles([String])
    case cancelled

    public var errorDescription: String? {
        switch self {
        case .insufficientDiskSpace(let available, let required):
            let availGB = Double(available) / 1_000_000_000.0
            let reqGB = Double(required) / 1_000_000_000.0
            return String(
                format: "Not enough free storage (%.1f GB available; at least %.1f GB required for Inkling 2 Mini).",
                availGB,
                reqGB
            )
        case .invalidManifestPath(let path):
            return "Rejected unsafe checkpoint path: \(path)"
        case .emptyManifest:
            return "Hugging Face returned an empty checkpoint file list."
        case .httpFailure(let file, let statusCode):
            return "Download failed for \(file) (HTTP \(statusCode))."
        case .checksumMismatch(let file, _, _):
            return "Integrity check failed for \(file). Re-run download to repair."
        case .sizeMismatch(let file, let expected, let actual):
            return "Size mismatch for \(file) (expected \(expected) bytes, got \(actual))."
        case .missingRequiredFiles(let missing):
            return "Checkpoint is incomplete; missing: \(missing.joined(separator: ", "))."
        case .cancelled:
            return "Model download paused."
        }
    }
}

// MARK: - Storage & Verification Helpers (Testable Pure Surface)

public struct InklingModelStorage: Sendable {
    public let baseDirectory: URL
    public let spec: InklingCheckpointSpec

    public init(baseDirectory: URL, spec: InklingCheckpointSpec = .inkling2Mini) {
        self.baseDirectory = baseDirectory
        self.spec = spec
    }

    public static func defaultApplicationSupport(spec: InklingCheckpointSpec = .inkling2Mini) -> InklingModelStorage {
        let appSupport = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? FileManager.default.temporaryDirectory
        return InklingModelStorage(
            baseDirectory: appSupport.appending(path: "Models", directoryHint: .isDirectory),
            spec: spec
        )
    }

    public var modelDirectory: URL {
        baseDirectory.appending(path: spec.localFolderName, directoryHint: .isDirectory)
    }

    /// Validates a manifest-provided relative path and resolves it inside `modelDirectory`,
    /// blocking traversal outside the checkpoint directory.
    public func safeDestinationURL(for relativePath: String) throws -> URL {
        let trimmed = relativePath.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty,
              !trimmed.hasPrefix("/"),
              !trimmed.contains("\\")
        else {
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

    /// Creates the checkpoint directory and marks both the parent `Models/` folder
    /// and checkpoint folder as `isExcludedFromBackup = true` (App Store Guideline 2.23).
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
        let target = FileManager.default.fileExists(atPath: baseDirectory.path)
            ? baseDirectory
            : baseDirectory.deletingLastPathComponent()
        guard let values = try? target.resourceValues(forKeys: [
            .volumeAvailableCapacityForImportantUsageKey,
            .volumeAvailableCapacityKey,
        ]) else {
            return nil
        }
        if let important = values.volumeAvailableCapacityForImportantUsage {
            return important
        }
        if let standard = values.volumeAvailableCapacity {
            return Int64(standard)
        }
        return nil
    }

    public func verifyFreeSpace(requiredBytes: Int64? = nil) throws {
        let floor = requiredBytes ?? spec.minimumFreeDiskBytes
        if let available = availableDiskBytes(), available < floor {
            throw InklingModelError.insufficientDiskSpace(
                availableBytes: available,
                requiredBytes: floor
            )
        }
    }

    /// Marker file present while a multi-file Hugging Face download is in progress so
    /// an interrupted parallel download never falsely reports `.installed`.
    public var inProgressMarkerURL: URL {
        modelDirectory.appending(path: ".download-in-progress")
    }

    /// Inspects local disk state to determine if the required checkpoint files are present.
    public func inspectInstalledState() -> InklingModelInstallState {
        let fm = FileManager.default
        let dir = modelDirectory
        guard fm.fileExists(atPath: dir.path) else {
            return .notInstalled
        }

        var totalBytes: Int64 = 0
        var fileCount = 0
        if let enumerator = fm.enumerator(
            at: dir,
            includingPropertiesForKeys: [.isRegularFileKey, .fileSizeKey],
            options: [.skipsHiddenFiles]
        ) {
            for case let url as URL in enumerator {
                guard !url.lastPathComponent.hasSuffix(".part") else { continue }
                let values = try? url.resourceValues(forKeys: [.isRegularFileKey, .fileSizeKey])
                if values?.isRegularFile == true {
                    fileCount += 1
                    totalBytes += Int64(values?.fileSize ?? 0)
                }
            }
        }

        let downloadIncomplete = fm.fileExists(atPath: inProgressMarkerURL.path)
        let missing = spec.requiredFiles.filter { rel in
            !fm.fileExists(atPath: dir.appending(path: rel).path)
        }
        if !downloadIncomplete && missing.isEmpty && fileCount >= spec.requiredFiles.count {
            return .installed(totalBytes: totalBytes, fileCount: fileCount)
        }

        if totalBytes > 0 {
            return .paused(downloadedBytes: totalBytes, totalBytes: 9_460_000_000)
        }
        return .notInstalled
    }

    /// Computes streaming SHA-256 in 1 MB chunks so multi-hundred-megabyte shards
    /// never allocate large contiguous buffers in RAM.
    public static func streamingSHA256Hex(of fileURL: URL, chunkSize: Int = 1_048_576) throws -> String {
        let handle = try FileHandle(forReadingFrom: fileURL)
        defer { try? handle.close() }

        var hasher = SHA256()
        while true {
            let chunk: Data? = try autoreleasepool {
                try handle.read(upToCount: chunkSize)
            }
            guard let chunk, !chunk.isEmpty else { break }
            hasher.update(data: chunk)
        }
        let digest = hasher.finalize()
        return digest.map { String(format: "%02x", $0) }.joined()
    }

    public func deleteInstalledFiles() throws {
        let fm = FileManager.default
        if fm.fileExists(atPath: modelDirectory.path) {
            try fm.removeItem(at: modelDirectory)
        }
    }
}

// MARK: - Resumable Checkpoint Download Manager

/// Manages resumable downloading, streaming SHA-256 verification, and deletion of
/// `shinmegamiboson/Inkling-2-Mini-LookAtMyQuant-3.9-5.6GB` (~9.45 GB, 72 files).
public actor InklingModelManager {
    public static let backgroundSessionIdentifier = "dev.regents.mobile.inkling-checkpoint-download"

    private static let logger = Logger(subsystem: "dev.regents.mobile", category: "InklingModelManager")

    public nonisolated let storage: InklingModelStorage
    private let session: URLSession
    private var activeTask: Task<Void, Never>?
    private var state: InklingModelInstallState
    private var continuations: [UUID: AsyncStream<InklingModelInstallState>.Continuation] = [:]
    private var backgroundCompletionHandler: (@Sendable () -> Void)?

    public init(
        storage: InklingModelStorage = .defaultApplicationSupport(),
        session: URLSession? = nil
    ) {
        self.storage = storage
        if let session {
            self.session = session
        } else {
            let config = URLSessionConfiguration.default
            config.waitsForConnectivity = true
            config.allowsExpensiveNetworkAccess = true
            config.allowsConstrainedNetworkAccess = true
            config.httpMaximumConnectionsPerHost = 6
            config.urlCache = nil
            config.requestCachePolicy = .reloadIgnoringLocalCacheData
            config.timeoutIntervalForRequest = 60
            config.timeoutIntervalForResource = 60 * 60
            self.session = URLSession(configuration: config)
        }
        self.state = storage.inspectInstalledState()
    }

    public func currentState() -> InklingModelInstallState {
        state
    }

    public func refreshLocalState() -> InklingModelInstallState {
        guard !state.isActive else { return state }
        let refreshed = storage.inspectInstalledState()
        updateState(refreshed)
        return refreshed
    }

    public func stateStream() -> AsyncStream<InklingModelInstallState> {
        let id = UUID()
        let snapshot = state
        return AsyncStream { continuation in
            continuation.yield(snapshot)
            self.continuations[id] = continuation
            continuation.onTermination = { [weak self] _ in
                Task { await self?.removeContinuation(id) }
            }
        }
    }

    private func removeContinuation(_ id: UUID) {
        continuations.removeValue(forKey: id)
    }

    private func updateState(_ next: InklingModelInstallState) {
        state = next
        for continuation in continuations.values {
            continuation.yield(next)
        }
    }

    public func registerBackgroundEventsCompletionHandler(
        identifier: String,
        completionHandler: @escaping @Sendable () -> Void
    ) {
        guard identifier == Self.backgroundSessionIdentifier else {
            completionHandler()
            return
        }
        backgroundCompletionHandler = completionHandler
        // Complete immediately if no active download session needs to flush.
        if activeTask == nil {
            backgroundCompletionHandler?()
            backgroundCompletionHandler = nil
        }
    }

    public func startDownload() {
        guard activeTask == nil else { return }
        activeTask = Task {
            await self.runDownloadPipeline()
            self.finishActiveTask()
        }
    }

    public func pauseDownload() {
        activeTask?.cancel()
        activeTask = nil
        let refreshed = storage.inspectInstalledState()
        if case .installed = refreshed {
            updateState(refreshed)
        } else if case .paused = refreshed {
            updateState(refreshed)
        } else {
            updateState(.paused(downloadedBytes: 0, totalBytes: 9_450_000_000))
        }
    }

    public func deleteModel() throws {
        activeTask?.cancel()
        activeTask = nil
        try storage.deleteInstalledFiles()
        updateState(.notInstalled)
    }

    /// Imports an already-downloaded `Inkling-2-Mini-LookAtMyQuant-3.9-5.6GB` folder from
    /// iOS Files / Finder File Sharing into Application Support with `isExcludedFromBackup = true`.
    public func importLocalDirectory(from sourceDirectory: URL) async throws {
        activeTask?.cancel()
        activeTask = nil

        let accessed = sourceDirectory.startAccessingSecurityScopedResource()
        defer {
            if accessed { sourceDirectory.stopAccessingSecurityScopedResource() }
        }

        let fm = FileManager.default
        let missing = storage.spec.requiredFiles.filter { rel in
            !fm.fileExists(atPath: sourceDirectory.appending(path: rel).path)
        }
        guard missing.isEmpty else {
            throw InklingModelError.missingRequiredFiles(missing)
        }

        try storage.ensureModelDirectoryExcludedFromBackup()

        guard let enumerator = fm.enumerator(
            at: sourceDirectory,
            includingPropertiesForKeys: [.isRegularFileKey, .fileSizeKey],
            options: [.skipsHiddenFiles]
        ) else {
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
            guard !rel.hasSuffix(".part") else { continue }
            files.append((item, rel, Int64(values?.fileSize ?? 0)))
        }

        let totalBytes = files.reduce(Int64(0)) { $0 + $1.size }
        try storage.verifyFreeSpace(requiredBytes: totalBytes + 256_000_000)

        var copiedBytes: Int64 = 0
        for (idx, file) in files.enumerated() {
            let dst = try storage.safeDestinationURL(for: file.relativePath)
            let parent = dst.deletingLastPathComponent()
            try fm.createDirectory(at: parent, withIntermediateDirectories: true)
            try storage.markExcludedFromBackup(parent)
            if fm.fileExists(atPath: dst.path) {
                try fm.removeItem(at: dst)
            }
            try fm.copyItem(at: file.source, to: dst)
            try storage.markExcludedFromBackup(dst)
            copiedBytes += file.size
            updateState(.downloading(InklingDownloadProgress(
                downloadedBytes: copiedBytes,
                totalBytes: totalBytes,
                completedFiles: idx + 1,
                totalFiles: files.count,
                currentFile: file.relativePath
            )))
        }

        try? fm.removeItem(at: storage.inProgressMarkerURL)
        let finalState = storage.inspectInstalledState()
        updateState(finalState)
    }

    /// Re-verifies every installed LFS shard on disk against Hugging Face's SHA-256 manifest.
    public func verifyInstalledCheckpoint() async throws -> Int {
        guard !state.isActive else { return 0 }
        updateState(.checkingManifest)
        do {
            let manifest = try await fetchManifest()
            var verified = 0
            for (idx, entry) in manifest.enumerated() {
                updateState(.verifying(
                    currentFile: entry.path,
                    completedFiles: idx,
                    totalFiles: manifest.count
                ))
                let dst = try storage.safeDestinationURL(for: entry.path)
                guard FileManager.default.fileExists(atPath: dst.path) else {
                    throw InklingModelError.missingRequiredFiles([entry.path])
                }
                if let expectedSHA = entry.expectedSHA256 {
                    let actualSHA = try InklingModelStorage.streamingSHA256Hex(of: dst)
                    guard actualSHA == expectedSHA else {
                        throw InklingModelError.checksumMismatch(
                            file: entry.path,
                            expected: expectedSHA,
                            actual: actualSHA
                        )
                    }
                }
                verified += 1
            }
            updateState(storage.inspectInstalledState())
            return verified
        } catch {
            updateState(.failed(error.localizedDescription))
            throw error
        }
    }

    private func finishActiveTask() {
        activeTask = nil
        backgroundCompletionHandler?()
        backgroundCompletionHandler = nil
    }

    private static let maxConcurrentDownloads = 4

    private func runDownloadPipeline() async {
        do {
            updateState(.checkingManifest)
            try storage.ensureModelDirectoryExcludedFromBackup()

            let manifest = try await fetchManifest()
            guard !manifest.isEmpty else {
                throw InklingModelError.emptyManifest
            }

            let totalBytes = manifest.reduce(Int64(0)) { $0 + $1.expectedByteCount }
            let existingBytes = existingInstalledBytes(for: manifest)
            let remainingBytes = max(Int64(0), totalBytes - existingBytes)
            // Enforce free-space floor when first downloading or needing remaining headroom.
            let requiredHeadroom = existingBytes == 0
                ? storage.spec.minimumFreeDiskBytes
                : (remainingBytes + 2_000_000_000)
            try storage.verifyFreeSpace(requiredBytes: requiredHeadroom)

            // Mark download in progress until every manifest file is verified on disk.
            let fm = FileManager.default
            fm.createFile(atPath: storage.inProgressMarkerURL.path, contents: Data())
            try? storage.markExcludedFromBackup(storage.inProgressMarkerURL)

            var alreadyCompletedBytes: Int64 = 0
            var alreadyCompletedFiles = 0
            var pending: [(entry: HuggingFaceTreeEntry, destination: URL)] = []

            for entry in manifest {
                try Task.checkCancellation()
                let destination = try storage.safeDestinationURL(for: entry.path)
                let parent = destination.deletingLastPathComponent()
                try fm.createDirectory(at: parent, withIntermediateDirectories: true)
                try storage.markExcludedFromBackup(parent)

                if isFileAlreadyComplete(at: destination, entry: entry) {
                    alreadyCompletedBytes += entry.expectedByteCount
                    alreadyCompletedFiles += 1
                } else {
                    pending.append((entry, destination))
                }
            }

            // Download largest shards first across parallel streams so no large shard
            // drags out the tail, and required metadata files land at the very end.
            pending.sort { $0.entry.expectedByteCount > $1.entry.expectedByteCount }

            let tracker = DownloadProgressTracker(
                completedBytes: alreadyCompletedBytes,
                completedFiles: alreadyCompletedFiles,
                totalBytes: totalBytes,
                totalFiles: manifest.count
            )

            updateState(.downloading(tracker.snapshot(currentFile: pending.first?.entry.path ?? "")))

            let session = self.session
            let storage = self.storage
            let emitProgress: @Sendable (InklingDownloadProgress) -> Void = { [weak self] progress in
                Task { await self?.updateState(.downloading(progress)) }
            }

            try await withThrowingTaskGroup(of: Void.self) { group in
                var iterator = pending.makeIterator()
                let initialBatch = min(Self.maxConcurrentDownloads, pending.count)
                for _ in 0 ..< initialBatch {
                    if let item = iterator.next() {
                        group.addTask {
                            try await Self.downloadAndVerifyFile(
                                entry: item.entry,
                                destination: item.destination,
                                session: session,
                                storage: storage,
                                tracker: tracker,
                                emitProgress: emitProgress
                            )
                        }
                    }
                }

                while try await group.next() != nil {
                    if let next = iterator.next() {
                        group.addTask {
                            try await Self.downloadAndVerifyFile(
                                entry: next.entry,
                                destination: next.destination,
                                session: session,
                                storage: storage,
                                tracker: tracker,
                                emitProgress: emitProgress
                            )
                        }
                    }
                }
            }

            try? fm.removeItem(at: storage.inProgressMarkerURL)

            let finalState = storage.inspectInstalledState()
            if case .installed = finalState {
                Self.logger.info("Inkling checkpoint installed (\(manifest.count) files, \(totalBytes) bytes)")
                updateState(finalState)
            } else {
                let missing = storage.spec.requiredFiles.filter {
                    !fm.fileExists(atPath: storage.modelDirectory.appending(path: $0).path)
                }
                throw InklingModelError.missingRequiredFiles(missing)
            }
        } catch is CancellationError {
            let snapshot = storage.inspectInstalledState()
            switch snapshot {
            case .installed, .paused:
                updateState(snapshot)
            default:
                updateState(.paused(downloadedBytes: 0, totalBytes: 9_460_000_000))
            }
        } catch {
            Self.logger.error("Inkling download failed: \(error.localizedDescription, privacy: .public)")
            updateState(.failed(error.localizedDescription))
        }
    }

    public func fetchManifest() async throws -> [HuggingFaceTreeEntry] {
        var request = URLRequest(url: storage.spec.treeAPIURL)
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        let (data, response) = try await session.data(for: request)
        guard let http = response as? HTTPURLResponse, (200 ..< 300).contains(http.statusCode) else {
            let code = (response as? HTTPURLResponse)?.statusCode ?? 0
            throw InklingModelError.httpFailure(file: "tree/main", statusCode: code)
        }
        let raw = try JSONDecoder().decode([HuggingFaceTreeEntry].self, from: data)
        return raw
            .filter(\.isDownloadableFile)
            .sorted { $0.path < $1.path }
    }

    private func existingInstalledBytes(for manifest: [HuggingFaceTreeEntry]) -> Int64 {
        let fm = FileManager.default
        var sum: Int64 = 0
        for entry in manifest {
            guard let url = try? storage.safeDestinationURL(for: entry.path),
                  let attrs = try? fm.attributesOfItem(atPath: url.path),
                  let size = attrs[.size] as? Int64
            else { continue }
            sum += size
        }
        return sum
    }

    private func isFileAlreadyComplete(at url: URL, entry: HuggingFaceTreeEntry) -> Bool {
        guard let attrs = try? FileManager.default.attributesOfItem(atPath: url.path),
              let size = attrs[.size] as? Int64
        else {
            return false
        }
        if entry.expectedByteCount > 0 && size != entry.expectedByteCount {
            return false
        }
        if let expectedSHA = entry.expectedSHA256 {
            guard let actualSHA = try? InklingModelStorage.streamingSHA256Hex(of: url) else {
                return false
            }
            return actualSHA == expectedSHA
        }
        return size > 0
    }

    /// Downloads a single file at native CFNetwork kernel speed via `URLSession.download(for:delegate:)`,
    /// verifies size and streaming SHA-256 off-actor, and atomically installs it into `destination`.
    private static func downloadAndVerifyFile(
        entry: HuggingFaceTreeEntry,
        destination: URL,
        session: URLSession,
        storage: InklingModelStorage,
        tracker: DownloadProgressTracker,
        emitProgress: @escaping @Sendable (InklingDownloadProgress) -> Void
    ) async throws {
        try Task.checkCancellation()
        guard let remoteURL = storage.spec.resolveURL(for: entry.path) else {
            throw InklingModelError.invalidManifestPath(entry.path)
        }

        let partURL = destination.appendingPathExtension("part")
        let fm = FileManager.default
        let filePath = entry.path

        let delegate = FileDownloadProgressDelegate { written in
            if let progress = tracker.recordInFlight(file: filePath, bytesWritten: written) {
                emitProgress(progress)
            }
        }

        var request = URLRequest(url: remoteURL)
        request.cachePolicy = .reloadIgnoringLocalCacheData

        let (tempURL, response): (URL, URLResponse)
        do {
            (tempURL, response) = try await session.download(for: request, delegate: delegate)
        } catch {
            tracker.clearInFlight(file: filePath)
            throw error
        }

        guard let http = response as? HTTPURLResponse else {
            tracker.clearInFlight(file: filePath)
            try? fm.removeItem(at: tempURL)
            throw InklingModelError.httpFailure(file: filePath, statusCode: 0)
        }
        guard (200 ..< 300).contains(http.statusCode) else {
            tracker.clearInFlight(file: filePath)
            try? fm.removeItem(at: tempURL)
            throw InklingModelError.httpFailure(file: filePath, statusCode: http.statusCode)
        }

        try Task.checkCancellation()

        // Immediately claim CFNetwork's temporary file into our `.part` staging path.
        if fm.fileExists(atPath: partURL.path) {
            try? fm.removeItem(at: partURL)
        }
        try fm.moveItem(at: tempURL, to: partURL)
        try? storage.markExcludedFromBackup(partURL)

        let actualSize = (try? fm.attributesOfItem(atPath: partURL.path)[.size] as? Int64) ?? 0
        if entry.expectedByteCount > 0 && actualSize != entry.expectedByteCount {
            tracker.clearInFlight(file: filePath)
            try? fm.removeItem(at: partURL)
            throw InklingModelError.sizeMismatch(
                file: filePath,
                expected: entry.expectedByteCount,
                actual: actualSize
            )
        }

        if let expectedSHA = entry.expectedSHA256 {
            let actualSHA = try await Task.detached(priority: .utility) {
                try InklingModelStorage.streamingSHA256Hex(of: partURL)
            }.value
            guard actualSHA == expectedSHA else {
                tracker.clearInFlight(file: filePath)
                try? fm.removeItem(at: partURL)
                throw InklingModelError.checksumMismatch(
                    file: filePath,
                    expected: expectedSHA,
                    actual: actualSHA
                )
            }
        }

        if fm.fileExists(atPath: destination.path) {
            try fm.removeItem(at: destination)
        }
        try fm.moveItem(at: partURL, to: destination)
        try storage.markExcludedFromBackup(destination)

        let reportedBytes = entry.expectedByteCount > 0 ? entry.expectedByteCount : actualSize
        let progress = tracker.markCompleted(file: filePath, bytes: reportedBytes)
        emitProgress(progress)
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
        self.totalBytes = totalBytes
        self.totalFiles = totalFiles
        self.state = OSAllocatedUnfairLock(initialState: State(
            completedBytes: completedBytes,
            completedFiles: completedFiles
        ))
    }

    func snapshot(currentFile: String) -> InklingDownloadProgress {
        state.withLock { s in
            let inFlight = s.inFlightBytes.values.reduce(Int64(0), +)
            return InklingDownloadProgress(
                downloadedBytes: min(totalBytes, s.completedBytes + inFlight),
                totalBytes: totalBytes,
                completedFiles: s.completedFiles,
                totalFiles: totalFiles,
                currentFile: currentFile
            )
        }
    }

    func recordInFlight(file: String, bytesWritten: Int64) -> InklingDownloadProgress? {
        state.withLock { s in
            s.inFlightBytes[file] = bytesWritten
            let now = Date()
            guard now.timeIntervalSince(s.lastEmitAt) >= 0.2 else { return nil }
            s.lastEmitAt = now
            let inFlight = s.inFlightBytes.values.reduce(Int64(0), +)
            return InklingDownloadProgress(
                downloadedBytes: min(totalBytes, s.completedBytes + inFlight),
                totalBytes: totalBytes,
                completedFiles: s.completedFiles,
                totalFiles: totalFiles,
                currentFile: file
            )
        }
    }

    func clearInFlight(file: String) {
        _ = state.withLock { s in
            s.inFlightBytes.removeValue(forKey: file)
        }
    }

    func markCompleted(file: String, bytes: Int64) -> InklingDownloadProgress {
        state.withLock { s in
            s.inFlightBytes.removeValue(forKey: file)
            s.completedBytes += bytes
            s.completedFiles += 1
            s.lastEmitAt = Date()
            let inFlight = s.inFlightBytes.values.reduce(Int64(0), +)
            return InklingDownloadProgress(
                downloadedBytes: min(totalBytes, s.completedBytes + inFlight),
                totalBytes: totalBytes,
                completedFiles: s.completedFiles,
                totalFiles: totalFiles,
                currentFile: file
            )
        }
    }
}

private final class FileDownloadProgressDelegate: NSObject, URLSessionDownloadDelegate, @unchecked Sendable {
    private let onProgress: @Sendable (Int64) -> Void

    init(onProgress: @escaping @Sendable (Int64) -> Void) {
        self.onProgress = onProgress
    }

    func urlSession(
        _ session: URLSession,
        downloadTask: URLSessionDownloadTask,
        didWriteData bytesWritten: Int64,
        totalBytesWritten: Int64,
        totalBytesExpectedToWrite: Int64
    ) {
        onProgress(totalBytesWritten)
    }

    func urlSession(
        _ session: URLSession,
        downloadTask: URLSessionDownloadTask,
        didFinishDownloadingTo location: URL
    ) {
        // Temp file movement is handled synchronously after `session.download(for:delegate:)` returns.
    }
}
