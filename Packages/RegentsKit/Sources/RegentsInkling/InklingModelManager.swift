import CryptoKit
import Foundation
import os
import OSLog
import RegentsCore

// MARK: - Hugging Face Checkpoint Metadata

public struct InklingCheckpointSpec: Sendable, Equatable {
    public static let pinnedInkling2MiniRevision = "5e4fec653bd6de51ff10bb5e1e11b4bdbe09fb45"

    public let repoID: String
    public let revision: String
    public let localFolderName: String
    public let minimumFreeDiskBytes: Int64
    public let requiredFiles: [String]

    public init(repoID: String, revision: String = "main", localFolderName: String, minimumFreeDiskBytes: Int64, requiredFiles: [String]) {
        self.repoID = repoID; self.revision = revision; self.localFolderName = localFolderName
        self.minimumFreeDiskBytes = minimumFreeDiskBytes; self.requiredFiles = requiredFiles
    }

    public static let inkling2Mini = InklingCheckpointSpec(
        repoID: "shinmegamiboson/Inkling-2-Mini-LookAtMyQuant-3.9-5.6GB",
        revision: pinnedInkling2MiniRevision,
        localFolderName: "inkling-2-mini-3.9-5.6gb",
        minimumFreeDiskBytes: 13_000_000_000,
        requiredFiles: ["config.json", "split.json", "tokenizer.json", "tokenizer_config.json", "head_packed.safetensors", "head_meta.json"]
    )

    public var treeAPIURL: URL { URL(string: "https://huggingface.co/api/models/\(repoID)/tree/\(revision)?recursive=true")! }

    public func resolveURL(for relativePath: String) -> URL? {
        let encoded = relativePath.split(separator: "/").compactMap { $0.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed) }.joined(separator: "/")
        return URL(string: "https://huggingface.co/\(repoID)/resolve/\(revision)/\(encoded)")
    }
}

public struct HuggingFaceTreeEntry: Codable, Sendable, Equatable {
    public struct LFSInfo: Codable, Sendable, Equatable { public let oid: String; public let size: Int64 }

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
    case notInstalled, checkingManifest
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

public enum InklingModelError: Error, LocalizedError, Sendable, Equatable {
    case insufficientDiskSpace(availableBytes: Int64, requiredBytes: Int64)
    case invalidManifestPath(String), emptyManifest
    case httpFailure(file: String, statusCode: Int)
    case checksumMismatch(file: String, expected: String, actual: String)
    case sizeMismatch(file: String, expected: Int64, actual: Int64)
    case invalidJSON(file: String)
    case missingRequiredFiles([String]), cancelled, localOnlyBlocked

    public var errorDescription: String? {
        switch self {
        case .insufficientDiskSpace(let available, let required):
            String(format: "Not enough free storage (%.1f GB available; at least %.1f GB required for Inkling 2 Mini).",
                   Double(available) / 1_000_000_000.0, Double(required) / 1_000_000_000.0)
        case .invalidManifestPath(let path): "Rejected unsafe checkpoint path: \(path)"
        case .emptyManifest: "Hugging Face returned an empty checkpoint file list."
        case .httpFailure(let file, let statusCode): "Download failed for \(file) (HTTP \(statusCode))."
        case .checksumMismatch(let file, _, _): "Integrity check failed for \(file). Re-run download to repair."
        case .sizeMismatch(let file, let expected, let actual): "Size mismatch for \(file) (expected \(expected) bytes, got \(actual))."
        case .invalidJSON(let file): "Checkpoint metadata file \(file) is corrupted JSON."
        case .missingRequiredFiles(let missing): "Checkpoint is incomplete; missing: \(missing.joined(separator: ", "))."
        case .cancelled: "Model download paused."
        case .localOnlyBlocked: "Model downloads are blocked while Allowed Connections is set to 'On this iPhone only'."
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
            for case let url as URL in enumerator where !url.lastPathComponent.hasSuffix(".part") && !url.lastPathComponent.hasSuffix(".resume") {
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
        return totalBytes > 0 ? .paused(downloadedBytes: totalBytes, totalBytes: 9_460_000_000) : .notInstalled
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

// MARK: - Resumable Checkpoint Download Manager

public actor InklingModelManager {
    public static let backgroundSessionIdentifier = "dev.regents.mobile.inkling-checkpoint-download"
    private static let logger = Logger(subsystem: "dev.regents.mobile", category: "InklingModelManager")
    private static let maxConcurrentDownloads = 4

    public nonisolated let storage: InklingModelStorage
    private let manifestSession: URLSession
    private let downloadSession: URLSession
    private let backgroundCoordinator: BackgroundDownloadCoordinator?
    private var allowedConnections: AllowedConnectionsPolicy = .cloudAllowed
    private var activeTask: Task<Void, Never>?
    private var state: InklingModelInstallState
    private var continuations: [UUID: AsyncStream<InklingModelInstallState>.Continuation] = [:]

    public init(storage: InklingModelStorage = .defaultApplicationSupport(), session: URLSession? = nil) {
        self.storage = storage
        if let session {
            self.manifestSession = session
            self.downloadSession = session
            self.backgroundCoordinator = nil
        } else {
            let manifestConfig = URLSessionConfiguration.ephemeral
            manifestConfig.httpCookieStorage = nil
            manifestConfig.httpShouldSetCookies = false
            manifestConfig.urlCache = nil
            manifestConfig.waitsForConnectivity = true
            manifestConfig.timeoutIntervalForRequest = 60
            self.manifestSession = URLSession(configuration: manifestConfig)

            let coordinator = BackgroundDownloadCoordinator()
            let bgConfig = URLSessionConfiguration.background(withIdentifier: Self.backgroundSessionIdentifier)
            bgConfig.isDiscretionary = false
            bgConfig.sessionSendsLaunchEvents = true
            bgConfig.waitsForConnectivity = true
            bgConfig.allowsExpensiveNetworkAccess = true
            bgConfig.allowsConstrainedNetworkAccess = true
            bgConfig.httpMaximumConnectionsPerHost = 6
            bgConfig.urlCache = nil
            bgConfig.requestCachePolicy = .reloadIgnoringLocalCacheData
            bgConfig.timeoutIntervalForRequest = 60
            bgConfig.timeoutIntervalForResource = 60 * 60
            self.backgroundCoordinator = coordinator
            self.downloadSession = URLSession(configuration: bgConfig, delegate: coordinator, delegateQueue: nil)
        }
        self.state = storage.inspectInstalledState()
    }

    public func setAllowedConnections(_ policy: AllowedConnectionsPolicy) {
        allowedConnections = policy
        if policy == .localOnly && activeTask != nil {
            pauseDownload()
        }
    }

    public func currentState() -> InklingModelInstallState { state }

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
            continuation.onTermination = { [weak self] _ in Task { await self?.removeContinuation(id) } }
        }
    }

    private func removeContinuation(_ id: UUID) { continuations.removeValue(forKey: id) }

    private func updateState(_ next: InklingModelInstallState) {
        state = next
        for continuation in continuations.values { continuation.yield(next) }
    }

    public func registerBackgroundEventsCompletionHandler(identifier: String, completionHandler: @escaping @Sendable () -> Void) {
        guard identifier == Self.backgroundSessionIdentifier else { completionHandler(); return }
        if let coordinator = backgroundCoordinator {
            coordinator.setBackgroundEventsCompletionHandler(completionHandler)
        } else if activeTask == nil {
            completionHandler()
        }
    }

    public func startDownload() {
        guard allowedConnections != .localOnly else {
            updateState(.failed(InklingModelError.localOnlyBlocked.localizedDescription))
            return
        }
        guard activeTask == nil else { return }
        activeTask = Task { await self.runDownloadPipeline(); self.finishActiveTask() }
    }

    public func pauseDownload() {
        activeTask?.cancel(); activeTask = nil
        updateState(pausedOrInstalledState(fallbackTotalBytes: 9_450_000_000))
    }

    public func deleteModel() throws {
        activeTask?.cancel(); activeTask = nil
        try storage.deleteInstalledFiles()
        updateState(.notInstalled)
    }

    /// Imports an already-downloaded `Inkling-2-Mini-LookAtMyQuant-3.9-5.6GB` folder from
    /// iOS Files / Finder File Sharing into Application Support with `isExcludedFromBackup = true`.
    public func importLocalDirectory(from sourceDirectory: URL) async throws {
        activeTask?.cancel(); activeTask = nil
        let accessed = sourceDirectory.startAccessingSecurityScopedResource()
        defer { if accessed { sourceDirectory.stopAccessingSecurityScopedResource() } }

        let fm = FileManager.default
        let missing = storage.spec.requiredFiles.filter { !fm.fileExists(atPath: sourceDirectory.appending(path: $0).path) }
        guard missing.isEmpty else { throw InklingModelError.missingRequiredFiles(missing) }

        try storage.ensureModelDirectoryExcludedFromBackup()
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
            if fm.fileExists(atPath: dst.path) { try fm.removeItem(at: dst) }
            try fm.copyItem(at: file.source, to: dst)
            try storage.markExcludedFromBackup(dst)
            copiedBytes += file.size
            updateState(.downloading(InklingDownloadProgress(
                downloadedBytes: copiedBytes, totalBytes: totalBytes,
                completedFiles: idx + 1, totalFiles: files.count, currentFile: file.relativePath
            )))
        }

        try? fm.removeItem(at: storage.inProgressMarkerURL)
        updateState(storage.inspectInstalledState())
    }

    /// Re-verifies every installed checkpoint file on disk against Hugging Face's pinned manifest.
    public func verifyInstalledCheckpoint() async throws -> Int {
        guard allowedConnections != .localOnly else { throw InklingModelError.localOnlyBlocked }
        guard !state.isActive else { return 0 }
        updateState(.checkingManifest)
        do {
            let manifest = try await fetchManifest()
            var verified = 0
            for (idx, entry) in manifest.enumerated() {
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
            updateState(storage.inspectInstalledState())
            return verified
        } catch {
            updateState(.failed(error.localizedDescription))
            throw error
        }
    }

    private func pausedOrInstalledState(fallbackTotalBytes: Int64) -> InklingModelInstallState {
        let snapshot = storage.inspectInstalledState()
        switch snapshot {
        case .installed, .paused: return snapshot
        default: return .paused(downloadedBytes: 0, totalBytes: fallbackTotalBytes)
        }
    }

    private func finishActiveTask() {
        activeTask = nil
    }

    private func runDownloadPipeline() async {
        do {
            guard allowedConnections != .localOnly else { throw InklingModelError.localOnlyBlocked }
            updateState(.checkingManifest)
            try storage.ensureModelDirectoryExcludedFromBackup()

            let manifest = try await fetchManifest()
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

            pending.sort { $0.entry.expectedByteCount > $1.entry.expectedByteCount }
            let tracker = DownloadProgressTracker(
                completedBytes: alreadyCompletedBytes, completedFiles: alreadyCompletedFiles,
                totalBytes: totalBytes, totalFiles: manifest.count
            )
            updateState(.downloading(tracker.snapshot(currentFile: pending.first?.entry.path ?? "")))

            let downloadSession = self.downloadSession
            let coordinator = self.backgroundCoordinator
            let storage = self.storage
            let emitProgress: @Sendable (InklingDownloadProgress) -> Void = { [weak self] progress in
                Task { await self?.updateState(.downloading(progress)) }
            }

            try await withThrowingTaskGroup(of: Void.self) { group in
                var iterator = pending.makeIterator()
                func enqueueNext() {
                    guard let item = iterator.next() else { return }
                    group.addTask {
                        try await Self.downloadAndVerifyFile(
                            entry: item.entry, destination: item.destination, session: downloadSession,
                            coordinator: coordinator, storage: storage, tracker: tracker, emitProgress: emitProgress
                        )
                    }
                }
                for _ in 0 ..< min(Self.maxConcurrentDownloads, pending.count) { enqueueNext() }
                while try await group.next() != nil { enqueueNext() }
            }

            try? fm.removeItem(at: storage.inProgressMarkerURL)

            let finalState = storage.inspectInstalledState()
            if case .installed = finalState {
                Self.logger.info("Inkling checkpoint installed (\(manifest.count) files, \(totalBytes) bytes)")
                updateState(finalState)
            } else {
                let missing = storage.spec.requiredFiles.filter { !fm.fileExists(atPath: storage.modelDirectory.appending(path: $0).path) }
                throw InklingModelError.missingRequiredFiles(missing)
            }
        } catch is CancellationError {
            updateState(pausedOrInstalledState(fallbackTotalBytes: 9_460_000_000))
        } catch {
            Self.logger.error("Inkling download failed: \(error.localizedDescription, privacy: .public)")
            updateState(.failed(error.localizedDescription))
        }
    }

    public func fetchManifest() async throws -> [HuggingFaceTreeEntry] {
        guard allowedConnections != .localOnly else { throw InklingModelError.localOnlyBlocked }
        var request = URLRequest(url: storage.spec.treeAPIURL)
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        let (data, response) = try await manifestSession.data(for: request)
        guard let http = response as? HTTPURLResponse, (200 ..< 300).contains(http.statusCode) else {
            throw InklingModelError.httpFailure(file: "tree/\(storage.spec.revision)", statusCode: (response as? HTTPURLResponse)?.statusCode ?? 0)
        }
        return try RegentsJSON.decode([HuggingFaceTreeEntry].self, from: data)
            .filter(\.isDownloadableFile)
            .sorted { $0.path < $1.path }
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

    private static func downloadAndVerifyFile(
        entry: HuggingFaceTreeEntry, destination: URL, session: URLSession,
        coordinator: BackgroundDownloadCoordinator?, storage: InklingModelStorage,
        tracker: DownloadProgressTracker, emitProgress: @escaping @Sendable (InklingDownloadProgress) -> Void
    ) async throws {
        try Task.checkCancellation()
        guard let remoteURL = storage.spec.resolveURL(for: entry.path) else {
            throw InklingModelError.invalidManifestPath(entry.path)
        }

        let partURL = destination.appendingPathExtension("part")
        let resumeURL = destination.appendingPathExtension("resume")
        let fm = FileManager.default
        let filePath = entry.path

        if let coordinator {
            let resumeData = try? Data(contentsOf: resumeURL)
            try? fm.removeItem(at: resumeURL)
            let onProgress: @Sendable (Int64) -> Void = { written in
                if let progress = tracker.recordInFlight(file: filePath, bytesWritten: written) { emitProgress(progress) }
            }
            do {
                try await coordinator.download(
                    url: remoteURL, partURL: partURL, resumeURL: resumeURL, resumeData: resumeData,
                    session: session, filePath: filePath, onProgress: onProgress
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
            if existingOffset > 0 && (entry.expectedByteCount == 0 || existingOffset < entry.expectedByteCount) {
                request.setValue("bytes=\(existingOffset)-", forHTTPHeaderField: "Range")
            }

            let (tempURL, response): (URL, URLResponse)
            do { (tempURL, response) = try await session.download(for: request, delegate: delegate) }
            catch { tracker.clearInFlight(file: filePath); throw error }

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
        try? storage.markExcludedFromBackup(partURL)

        do {
            try await Task.detached(priority: .utility) {
                try InklingModelStorage.verifyDownloadedFile(at: partURL, entry: entry)
            }.value
        } catch {
            tracker.clearInFlight(file: filePath)
            try? fm.removeItem(at: partURL)
            try? fm.removeItem(at: resumeURL)
            throw error
        }

        let actualSize = (try? fm.attributesOfItem(atPath: partURL.path)[.size] as? Int64) ?? 0
        if fm.fileExists(atPath: destination.path) { try fm.removeItem(at: destination) }
        try fm.moveItem(at: partURL, to: destination)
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
        var bgCompletionHandler: (@Sendable () -> Void)?
    }

    private let state = OSAllocatedUnfairLock(initialState: State())

    func setBackgroundEventsCompletionHandler(_ handler: @escaping @Sendable () -> Void) {
        state.withLock { $0.bgCompletionHandler = handler }
    }

    func download(
        url: URL, partURL: URL, resumeURL: URL, resumeData: Data?,
        session: URLSession, filePath: String, onProgress: @escaping @Sendable (Int64) -> Void
    ) async throws {
        let task: URLSessionDownloadTask
        if let resumeData, !resumeData.isEmpty {
            task = session.downloadTask(withResumeData: resumeData)
        } else {
            var request = URLRequest(url: url)
            request.cachePolicy = .reloadIgnoringLocalCacheData
            task = session.downloadTask(with: request)
        }
        let taskID = task.taskIdentifier

        try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
                state.withLock {
                    $0.jobs[taskID] = ActiveJob(filePath: filePath, partURL: partURL, resumeURL: resumeURL, onProgress: onProgress, continuation: continuation)
                }
                task.resume()
            }
        } onCancel: {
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
        guard let partURL = state.withLock({ $0.jobs[taskID]?.partURL }) else { return }
        let fm = FileManager.default
        var moveError: Error?
        if let http = downloadTask.response as? HTTPURLResponse, !(200 ..< 300).contains(http.statusCode) {
            let filePath = state.withLock { $0.jobs[taskID]?.filePath ?? "" }
            moveError = InklingModelError.httpFailure(file: filePath, statusCode: http.statusCode)
        } else {
            do {
                if fm.fileExists(atPath: partURL.path) { try fm.removeItem(at: partURL) }
                try fm.moveItem(at: location, to: partURL)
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
        let job = state.withLock { $0.jobs.removeValue(forKey: task.taskIdentifier) }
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
