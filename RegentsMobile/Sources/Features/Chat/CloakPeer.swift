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
    @ObservationIgnored private var hasHydrated = false
    @ObservationIgnored private lazy var session: URLSession = {
        let config = URLSessionConfiguration.ephemeral
        config.httpShouldSetCookies = false
        config.urlCredentialStorage = nil
        config.urlCache = nil
        config.timeoutIntervalForRequest = 8
        return URLSession(configuration: config, delegate: CloakRedirectPolicy(), delegateQueue: nil)
    }()

    init() {}

    func hydrateFromKeychain() async {
        guard !hasHydrated else { return }
        hasHydrated = true
        guard connection == nil else { return }
        let loaded = await Self.loadSavedConnectionOffMain()
        if connection == nil {
            connection = loaded
        }
    }

    @concurrent
    private static func loadSavedConnectionOffMain() async -> Connection? {
        guard let data = PrivateCloudKeychain.loadData(for: .cloakPeer) else { return nil }
        return try? JSONDecoder().decode(Connection.self, from: data)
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
                         authorization: String? = nil, responseLimit: Int? = nil) async throws -> (Int, Data) {
        var req = URLRequest(url: peer.origin.appendingPathComponent("v1").appendingPathComponent(path))
        req.httpMethod = method
        req.httpBody = body
        req.setValue("Bearer " + (authorization ?? peer.token), forHTTPHeaderField: "Authorization")
        if body != nil { req.setValue("application/json", forHTTPHeaderField: "Content-Type") }
        let data: Data
        let response: URLResponse
        if let responseLimit {
            (data, response) = try await Self.limitedResponse(for: req, session: session, limit: responseLimit)
        } else {
            (data, response) = try await session.data(for: req)
        }
        guard connection?.id == peer.id, let http = response as? HTTPURLResponse,
              response.url == req.url else { throw CloakPeerError("The desktop connection changed.") }
        return (http.statusCode, data)
    }

    @concurrent
    private static func limitedResponse(for request: URLRequest, session: URLSession, limit: Int) async throws -> (Data, URLResponse) {
        let (bytes, response) = try await session.bytes(for: request)
        defer { bytes.task.cancel() }
        let tooLarge = CloakPeerError("This screenshot is too large to open.")
        guard response.expectedContentLength <= limit else { throw tooLarge }
        var data = Data()
        data.reserveCapacity(Int(max(0, response.expectedContentLength)))
        for try await byte in bytes {
            guard data.count < limit else { throw tooLarge }
            data.append(byte)
        }
        return (data, response)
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

struct CloakScreenshotFolder: Decodable, Identifiable {
    let id: String
    let name: String
}

struct CloakScreenshotSearch: Encodable, Identifiable, Equatable {
    let id: UUID
    let folderID: String
    let query: String
}

struct CloakScreenshotResult: Decodable, Identifiable {
    let id: String
    let name: String
}

extension CloakPeer {
    func screenshotFolders(on device: UUID) async throws -> [CloakScreenshotFolder] {
        struct Response: Decodable { let folders: [CloakScreenshotFolder] }
        let data = try await screenshotRequest(on: device, path: "screenshots/folders",
                                              missing: "Update Cloak on your Mac to search screenshots.")
        return try JSONDecoder().decode(Response.self, from: data).folders
    }

    func searchScreenshots(_ search: CloakScreenshotSearch, on device: UUID) async throws -> [CloakScreenshotResult] {
        struct Response: Decodable {
            enum State: String, Decodable { case searching, ready, failed }
            let state: State
            let results: [CloakScreenshotResult]
            let error: String?
        }
        try Task.checkCancellation()
        let path = "screenshots/search/" + search.id.uuidString
        let body = try JSONEncoder().encode(search)
        // Let submission finish before sending a cancellation, so it can't arrive before the search.
        let submission = Task {
            try await screenshotRequest(on: device, path: "screenshots/search", body: body,
                                        missing: "This folder is no longer available. Refresh the approved folders.")
        }
        defer {
            if Task.isCancelled, let peer = connection, peer.id == device, peer.confirmed {
                Task { _ = try? await request(peer, "DELETE", path) }
            }
        }
        _ = try await submission.value
        while true {
            try Task.checkCancellation()
            let data = try await screenshotRequest(on: device, path: path,
                                                   missing: "This search has expired. Search again.")
            let response = try JSONDecoder().decode(Response.self, from: data)
            switch response.state {
            case .ready:
                return response.results
            case .failed:
                throw CloakPeerError(response.error ?? "Cloak couldn’t finish this search. Try again.")
            case .searching:
                try await Task.sleep(for: .seconds(1))
            }
        }
    }

    func screenshotImage(_ result: CloakScreenshotResult, searchID: UUID, on device: UUID) async throws -> Data {
        // Preserve the spelling of the opaque ID on the wire and confine it to one URL component.
        guard UUID(uuidString: result.id) != nil else { throw CloakPeerError("Cloak returned an invalid screenshot.") }
        return try await screenshotRequest(on: device,
                                           path: "screenshots/search/" + searchID.uuidString + "/results/" + result.id,
                                           missing: "This screenshot is no longer available. Search again.",
                                           responseLimit: 1_480_000)
    }

    private func screenshotRequest(on device: UUID, path: String, body: Data? = nil, missing: String,
                                   responseLimit: Int? = nil) async throws -> Data {
        try Task.checkCancellation()
        guard let peer = connection, peer.id == device, peer.confirmed else {
            throw CloakPeerError("Reconnect to the Mac you chose.")
        }
        let status: Int
        let data: Data
        do {
            (status, data) = try await request(peer, body == nil ? "GET" : "POST", path, body: body, responseLimit: responseLimit)
        } catch let error as URLError where error.code != .cancelled {
            throw CloakPeerError("Can’t reach \(peer.name). Open Cloak on your Mac and connect both devices to Tailscale.")
        }
        try Task.checkCancellation()
        guard status == (body == nil ? 200 : 202) else {
            switch status {
            case 401:
                clear()
                let message = "Cloak disconnected this iPhone. Pair with your Mac again."
                notice = message
                throw CloakPeerError(message)
            case 403:
                throw CloakPeerError("Your Mac no longer shares this folder. Refresh the approved folders.")
            case 404:
                throw CloakPeerError(missing)
            default:
                throw CloakPeerError("Cloak couldn’t complete the request. Try again.")
            }
        }
        return data
    }
}
