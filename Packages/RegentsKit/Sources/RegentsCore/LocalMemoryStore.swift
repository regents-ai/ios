import Foundation

/// Cloak/Hermes-compatible local memory (`USER.md` and `MEMORY.md`), stored strictly
/// on-device in Application Support with iCloud backup disabled.
///
/// Used ONLY for On-Device `Inkling-2-Mini` turns — never transmitted to Venice or Boundless.
public struct LocalMemoryStore: Sendable {
    public static let userLimit = 1_375
    public static let memoryLimit = 2_200

    public struct Contents: Codable, Equatable, Sendable {
        public var userProfile: String
        public var memoryNotes: String

        public init(userProfile: String = "", memoryNotes: String = "") {
            self.userProfile = userProfile
            self.memoryNotes = memoryNotes
        }

        public var isEmpty: Bool {
            userProfile.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                && memoryNotes.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        }

        /// Formats local memory for system prompt injection strictly in local on-device mode.
        public var localPromptBlock: String? {
            let user = userProfile.trimmingCharacters(in: .whitespacesAndNewlines)
            let memory = memoryNotes.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !user.isEmpty || !memory.isEmpty else { return nil }
            var sections: [String] = []
            if !user.isEmpty {
                sections.append("[USER.md — local device only]\n\(user)")
            }
            if !memory.isEmpty {
                sections.append("[MEMORY.md — local device only]\n\(memory)")
            }
            return sections.joined(separator: "\n\n")
        }
    }

    public let folder: URL

    public init(folder: URL = Self.defaultFolder) {
        self.folder = folder
    }

    public static var defaultFolder: URL {
        let appSupport = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? FileManager.default.temporaryDirectory
        return appSupport.appending(path: "RegentsLocalMemory", directoryHint: .isDirectory)
    }

    public var userFile: URL { folder.appending(path: "USER.md") }
    public var memoryFile: URL { folder.appending(path: "MEMORY.md") }

    public func load() -> Contents {
        let user = readTrimmed(userFile, limit: Self.userLimit)
        let memory = readTrimmed(memoryFile, limit: Self.memoryLimit)
        return Contents(userProfile: user, memoryNotes: memory)
    }

    public func save(_ contents: Contents) throws {
        let fm = FileManager.default
        try fm.createDirectory(at: folder, withIntermediateDirectories: true)
        var mutableFolder = folder
        var values = URLResourceValues()
        values.isExcludedFromBackup = true
        try? mutableFolder.setResourceValues(values)

        try writePrivate(Self.clamped(contents.userProfile, limit: Self.userLimit), to: userFile)
        try writePrivate(Self.clamped(contents.memoryNotes, limit: Self.memoryLimit), to: memoryFile)
    }

    public static func clamped(_ text: String, limit: Int) -> String {
        guard text.count > limit else { return text }
        return String(text.prefix(limit))
    }

    private func readTrimmed(_ url: URL, limit: Int) -> String {
        guard let raw = try? String(contentsOf: url, encoding: .utf8) else { return "" }
        return Self.clamped(raw, limit: limit)
    }

    private func writePrivate(_ text: String, to url: URL) throws {
        let data = Data(text.utf8)
        try data.write(to: url, options: [.atomic, .completeFileProtectionUnlessOpen])
        var mutableURL = url
        var values = URLResourceValues()
        values.isExcludedFromBackup = true
        try? mutableURL.setResourceValues(values)
    }
}
