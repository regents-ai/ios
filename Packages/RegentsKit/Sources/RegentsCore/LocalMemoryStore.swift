import Foundation

/// Cloak/Hermes-compatible local memory (`USER.md` and `MEMORY.md`), stored strictly
/// on-device in Application Support with iCloud backup disabled.
public struct LocalMemoryStore: Sendable {
    public static let userLimit = 1_375
    public static let memoryLimit = 2_200

    public struct Contents: Codable, Equatable, Sendable {
        public var userProfile: String
        public var memoryNotes: String

        public init(userProfile: String = "", memoryNotes: String = "") {
            self.userProfile = userProfile; self.memoryNotes = memoryNotes
        }

        public var isEmpty: Bool { userProfile.trimmedOrNil == nil && memoryNotes.trimmedOrNil == nil }

        public var localPromptBlock: String? {
            let user = userProfile.trimmedOrNil, memory = memoryNotes.trimmedOrNil
            guard user != nil || memory != nil else { return nil }
            let sections = [
                user.map { "[USER.md — local device only]\n\($0)" },
                memory.map { "[MEMORY.md — local device only]\n\($0)" },
            ].compactMap { $0 }
            return sections.joined(separator: "\n\n")
        }
    }

    public let folder: URL
    public init(folder: URL = Self.defaultFolder) { self.folder = folder }

    public static var defaultFolder: URL {
        (FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? FileManager.default.temporaryDirectory).appending(path: "RegentsLocalMemory", directoryHint: .isDirectory)
    }

    public var userFile: URL { folder.appending(path: "USER.md") }
    public var memoryFile: URL { folder.appending(path: "MEMORY.md") }

    public func load() -> Contents {
        Contents(userProfile: readTrimmed(userFile, limit: Self.userLimit), memoryNotes: readTrimmed(memoryFile, limit: Self.memoryLimit))
    }

    public func save(_ contents: Contents) throws {
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        excludeFromBackup(folder)
        try writePrivate(Self.clamped(contents.userProfile, limit: Self.userLimit), to: userFile)
        try writePrivate(Self.clamped(contents.memoryNotes, limit: Self.memoryLimit), to: memoryFile)
    }

    public static func clamped(_ text: String, limit: Int) -> String { text.count > limit ? String(text.prefix(limit)) : text }

    private func readTrimmed(_ url: URL, limit: Int) -> String {
        (try? String(contentsOf: url, encoding: .utf8)).map { Self.clamped($0, limit: limit) } ?? ""
    }

    private func writePrivate(_ text: String, to url: URL) throws {
        try Data(text.utf8).write(to: url, options: [.atomic, .completeFileProtectionUnlessOpen])
        excludeFromBackup(url)
    }

    private func excludeFromBackup(_ url: URL) {
        var mutable = url, values = URLResourceValues()
        values.isExcludedFromBackup = true
        try? mutable.setResourceValues(values)
    }
}
