import Foundation

/// The only chat fields a paired device can receive.
public struct CloakTranscript: Codable, Equatable, Identifiable, Sendable {
    public enum Role: String, Codable, Sendable { case user, assistant }

    public struct Message: Codable, Equatable, Identifiable, Sendable {
        public let id: UUID
        public let parentID: UUID?
        public let role: Role
        public let text: String
        public let model: String?
    }

    public var id: UUID
    public let threadID: UUID
    public let title: String
    public var messages: [Message]

    public init(reviewing thread: ChatThread, excluding activeID: UUID?, throughLastQuestion: Bool) {
        id = UUID()
        threadID = thread.cloakThreadID ?? thread.id
        title = thread.title
        var reviewed: [Message] = []
        for m in thread.messages {
            guard m.id != activeID, !m.wasStopped, m.toolCalls.isEmpty, m.walletApproval == nil,
                  let role = Role(rawValue: m.role.rawValue),
                  !m.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { continue }
            reviewed.append(Message(id: m.id, parentID: reviewed.last?.id, role: role,
                                    text: m.text, model: role == .assistant ? m.answerModel : nil))
        }
        if throughLastQuestion, let i = reviewed.lastIndex(where: { $0.role == .user }) {
            reviewed = Array(reviewed[...i])
        }
        messages = reviewed
    }

    public func validate() throws {
        guard !messages.isEmpty, messages.count <= 512, title.utf8.count <= 512, !title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
              Set(messages.map(\.id)).count == messages.count,
              try JSONEncoder().encode(self).count <= 1_048_576 else { throw CocoaError(.fileReadCorruptFile) }
        for (index, message) in messages.enumerated() {
            let parent = index == 0 ? nil : messages[index - 1].id
            guard message.parentID == parent, !message.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            else { throw CocoaError(.fileReadCorruptFile) }
        }
    }

    public func localThread() -> ChatThread {
        let local = messages.map { item in
            var m = ChatMessage(id: item.id, role: item.role == .user ? .user : .assistant, text: item.text)
            m.answerModel = item.model
            return m
        }
        var thread = ChatThread(title: title, route: .onDeviceInkling(effort: .medium), messages: local)
        thread.cloakThreadID = threadID
        thread.cloakReceivedTransferID = id
        return thread
    }
}
