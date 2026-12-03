import CryptoKit
import Foundation
import Observation
import RegentsCore
import RegentsPrivateCloud

struct CloakPeerError: LocalizedError {
    let errorDescription: String?
    init(_ message: String) { errorDescription = message }
}

struct CloakInvitation: Identifiable {
    var id: URL { origin }
    let origin: URL
    let invite: String

    init(_ url: URL) throws {
        let invalid = CloakPeerError("Use the pairing invitation shown in Cloak on your desktop.")
        guard let link = URLComponents(url: url, resolvingAgainstBaseURL: false),
              link.scheme?.lowercased() == "regentsmobile", link.host == "cloak-pair",
              link.user == nil, link.password == nil, link.path.isEmpty, link.fragment == nil,
              let items = link.queryItems, items.count == 2,
              let server = items.first(where: { $0.name == "server" })?.value,
              let parsed = URLComponents(string: server), parsed.scheme == "https",
              let hostname = parsed.host?.lowercased(), hostname.hasSuffix(".ts.net"),
              parsed.user == nil, parsed.password == nil, parsed.query == nil, parsed.fragment == nil,
              parsed.path.isEmpty || parsed.path == "/", let origin = parsed.url,
              let token = items.first(where: { $0.name == "invite" })?.value,
              !token.isEmpty, token.utf8.count <= 256,
              token.utf8.allSatisfy({ (65...90).contains($0) || (97...122).contains($0) || (48...57).contains($0) || $0 == 45 || $0 == 95 })
        else { throw invalid }
        self.origin = origin
        self.invite = token
    }
}

private final class CloakRedirectPolicy: NSObject, URLSessionTaskDelegate, Sendable {
    func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
                    newRequest request: URLRequest, completionHandler: @escaping (URLRequest?) -> Void) {
        completionHandler(nil)
    }
}

@MainActor @Observable
final class CloakPeer {
    struct Connection: Codable, Identifiable {
        let id: UUID
        let origin: URL
        var name: String
        let token: String
        var invitation: String?
        var confirmed: Bool
    }
    private(set) var connection: Connection?
    private(set) var incoming: [CloakTranscript] = []
    private(set) var busy = false
    var notice: String?
    var invitation: CloakInvitation?
    private let session: URLSession

    init() {
        let config = URLSessionConfiguration.ephemeral
        config.httpShouldSetCookies = false
        config.urlCredentialStorage = nil
        config.urlCache = nil
        config.timeoutIntervalForRequest = 8
        session = URLSession(configuration: config, delegate: CloakRedirectPolicy(), delegateQueue: nil)
        if let data = PrivateCloudKeychain.loadData(for: .cloakPeer) {
            connection = try? JSONDecoder().decode(Connection.self, from: data)
        }
    }

    func review(_ link: URL) throws {
        guard connection == nil else { throw CloakPeerError("Disconnect your current desktop before pairing another one.") }
        invitation = try CloakInvitation(link)
    }

    private func save(_ peer: Connection) throws {
        guard PrivateCloudKeychain.saveData(try JSONEncoder().encode(peer), for: .cloakPeer)
        else { throw CloakPeerError("Unlock the iPhone to save this connection.") }
        connection = peer
    }

    func pair(_ invitation: CloakInvitation) async throws {
        guard connection == nil else { throw CloakPeerError("A desktop is already paired or waiting for confirmation.") }
        let random = SymmetricKey(size: .bits256).withUnsafeBytes { Data($0) }.base64EncodedString()
            .replacingOccurrences(of: "+", with: "-").replacingOccurrences(of: "/", with: "_").replacingOccurrences(of: "=", with: "")
        let peer = Connection(id: UUID(), origin: invitation.origin, name: invitation.origin.host ?? "Desktop",
                              token: random, invitation: invitation.invite, confirmed: false)
        try save(peer)
        self.invitation = nil
        try await refresh()
    }

    private func request(_ peer: Connection, _ method: String, _ path: String, body: Data? = nil,
                         authorization: String? = nil) async throws -> (Int, Data) {
        var req = URLRequest(url: peer.origin.appendingPathComponent("v1").appendingPathComponent(path))
        req.httpMethod = method
        req.httpBody = body
        req.setValue("Bearer " + (authorization ?? peer.token), forHTTPHeaderField: "Authorization")
        if body != nil { req.setValue("application/json", forHTTPHeaderField: "Content-Type") }
        let (data, response) = try await session.data(for: req)
        guard connection?.id == peer.id, let http = response as? HTTPURLResponse,
              response.url == req.url else { throw CloakPeerError("The desktop connection changed.") }
        return (http.statusCode, data)
    }

    func refresh() async throws {
        guard !busy, var peer = connection else { return }
        busy = true
        defer { busy = false }
        var (status, data) = try await request(peer, "GET", "device")
        if status == 401, let invite = peer.invitation {
            let body = try JSONEncoder().encode(["name": "Regents on iPhone", "token": peer.token])
            let (registered, _) = try await request(peer, "POST", "pair", body: body, authorization: invite)
            guard registered == 202 || registered == 200 else {
                throw CloakPeerError("Pairing wasn’t accepted. Check the invitation in Cloak.")
            }
            (status, data) = try await request(peer, "GET", "device")
        }
        guard status == 200 || status == 202 else {
            if status == 401 { clear(); throw CloakPeerError("Cloak disconnected this iPhone. Pair again to share chats.") }
            throw CloakPeerError("Cloak couldn’t confirm this connection.")
        }
        struct Device: Decodable { let name: String }
        peer.name = try JSONDecoder().decode(Device.self, from: data).name
        peer.confirmed = status == 200
        if peer.confirmed { peer.invitation = nil }
        if connection?.name != peer.name || connection?.confirmed != peer.confirmed { try save(peer) }
        guard peer.confirmed else { return }
        let (listStatus, payload) = try await request(peer, "GET", "transfers")
        guard listStatus == 200 else { throw CloakPeerError("Couldn’t read chats from Cloak.") }
        let batch = try JSONDecoder().decode([CloakTranscript].self, from: payload)
        for transfer in batch { try transfer.validate() }
        incoming = batch
    }

    func send(_ snapshot: CloakTranscript, to expectedPeer: UUID) async throws {
        guard let peer = connection, peer.confirmed, peer.id == expectedPeer else {
            throw CloakPeerError("Reconnect to the desktop you reviewed.")
        }
        try snapshot.validate()
        let (status, _) = try await request(peer, "POST", "transfers", body: JSONEncoder().encode(snapshot))
        guard status == 204 else { throw CloakPeerError("Cloak did not save this chat. The reviewed copy is waiting on iPhone.") }
    }

    func acknowledge(_ id: UUID) async throws {
        guard let peer = connection, peer.confirmed else { throw CloakPeerError("Reconnect to acknowledge this chat.") }
        let (status, _) = try await request(peer, "DELETE", "transfers/" + id.uuidString)
        guard status == 204 || status == 404 else { throw CloakPeerError("The chat was saved here. Cloak has not acknowledged it yet.") }
        incoming.removeAll { $0.id == id }
    }

    func disconnect() async throws {
        guard let peer = connection else { return }
        let (status, _) = try await request(peer, "DELETE", "device")
        guard status == 204 || status == 401 else { throw CloakPeerError("Reconnect to revoke this pairing in Cloak.") }
        clear()
    }

    func clear() {
        PrivateCloudKeychain.delete(.cloakPeer)
        connection = nil
        incoming = []
        invitation = nil
    }
}
