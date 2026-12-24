import Foundation
import NightKit
import Security

struct ServerError: LocalizedError {
    var status: Int
    var text: String
    var errorDescription: String? { text }
}

/// Talks to the server. Every call carries the key.
struct API: Sendable {
    let server: Server

    private static let session: URLSession = {
        let settings = URLSessionConfiguration.ephemeral    // chats are private: nothing is kept on disk
        settings.timeoutIntervalForRequest = 60
        settings.waitsForConnectivity = false
        return URLSession(configuration: settings)
    }()

    private func request(_ method: String, _ path: String, query: [URLQueryItem] = []) -> URLRequest {
        var parts = URLComponents(url: server.url.appendingPathComponent("api/" + path), resolvingAgainstBaseURL: false)!
        if !query.isEmpty { parts.queryItems = query }
        // A plus sign would arrive as a space.
        parts.percentEncodedQuery = parts.percentEncodedQuery?.replacingOccurrences(of: "+", with: "%2B")
        var request = URLRequest(url: parts.url!)
        request.httpMethod = method
        request.setValue("Bearer " + server.key, forHTTPHeaderField: "Authorization")
        return request
    }

    private func send(_ request: URLRequest, body: Data? = nil) async throws -> Data {
        let (data, response) = body == nil
            ? try await Self.session.data(for: request)
            : try await Self.session.upload(for: request, from: body!)
        try check(response, data)
        return data
    }

    private func check(_ response: URLResponse, _ data: Data) throws {
        let status = (response as? HTTPURLResponse)?.statusCode ?? 0
        guard status != 200 else { return }
        struct Answer: Decodable { var error: String }
        let text = (try? JSONDecoder().decode(Answer.self, from: data))?.error
        throw ServerError(status: status, text: text ?? "The server isn't answering. Is Tailscale on?")
    }

    private func get<T: Decodable>(_ path: String, query: [URLQueryItem] = []) async throws -> T {
        try JSONDecoder().decode(T.self, from: try await send(request("GET", path, query: query)))
    }

    /// Asks the server for its key. It only says yes to your own devices, and only when you just asked for it there.
    static func pair(_ address: String) async throws -> Server {
        struct Answer: Decodable { var key: String }
        guard let blank = Server(address: address, key: "-") else {
            throw ServerError(status: 0, text: "This address doesn't look right.")
        }
        let answer: Answer = try await API(server: blank).get("pair")
        guard let server = Server(address: address, key: answer.key) else { throw ServerError(status: 0, text: "Something went wrong.") }
        return server
    }

    func status() async throws -> Status { try await get("status") }

    func deleteAll() async throws { _ = try await send(request("DELETE", "chats")) }

    func hello() async throws { _ = try await send(request("GET", "hello")) }

    func chats(search: String) async throws -> [ChatSummary] {
        let list: ChatList = try await get("chats", query: [URLQueryItem(name: "search", value: search)])
        return list.chats
    }

    func chat(_ id: String) async throws -> Chat { try await get("chats/" + id) }

    func delete(_ id: String) async throws { _ = try await send(request("DELETE", "chats/" + id)) }

    func rename(_ id: String, to title: String) async throws {
        _ = try await send(request("PATCH", "chats/" + id), body: JSONEncoder().encode(["title": title]))
    }

    func ask(chat: String, text: String, files: [String], mode: Mode, replace: Int?) async throws -> Asked {
        struct Question: Encodable {
            var text: String
            var files: [String]
            var mode: Mode
            var replace: Int?
        }
        let body = try JSONEncoder().encode(Question(text: text, files: files, mode: mode, replace: replace))
        return try JSONDecoder().decode(Asked.self, from: try await send(request("POST", "chats/\(chat)/messages"), body: body))
    }

    func stop(_ answer: Int) async throws { _ = try await send(request("POST", "answers/\(answer)/stop")) }

    /// The answer, piece by piece, from a given place on.
    func follow(_ answer: Int, from place: Int, piece: @MainActor (Piece) -> Void) async throws {
        let request = request("GET", "answers/\(answer)", query: [URLQueryItem(name: "from", value: String(place))])
        let (bytes, response) = try await Self.session.bytes(for: request)
        if (response as? HTTPURLResponse)?.statusCode != 200 {
            var data = Data()
            for try await byte in bytes { data.append(byte) }
            try check(response, data)
        }
        for try await line in bytes.lines where !line.isEmpty {
            await piece(try Piece(line: line))
        }
    }

    func upload(_ data: Data, name: String) async throws -> FileInfo {
        var request = request("POST", "files")
        request.setValue(name.addingPercentEncoding(withAllowedCharacters: .alphanumerics) ?? "file", forHTTPHeaderField: "X-Name")
        return try JSONDecoder().decode(FileInfo.self, from: try await send(request, body: data))
    }

    func file(_ id: String) async throws -> Data { try await send(request("GET", "files/" + id)) }

    /// Sound to text: 16 kHz, 16 bit, one channel.
    func write(_ sound: Data) async throws -> String {
        struct Heard: Decodable { var text: String }
        var request = request("POST", "speech")
        request.timeoutInterval = 150
        return try JSONDecoder().decode(Heard.self, from: try await send(request, body: sound)).text
    }
}

/// Keeps the address and key in the iPhone's keychain.
enum Vault {
    private static let query: [String: Any] = [
        kSecClass as String: kSecClassGenericPassword,
        kSecAttrService as String: "app.nightshift.server",
        kSecAttrAccount as String: "server",
    ]

    static func load() -> Server? {
        var result: CFTypeRef?
        let search = query.merging([kSecReturnData as String: true]) { $1 }
        guard SecItemCopyMatching(search as CFDictionary, &result) == errSecSuccess, let data = result as? Data else { return nil }
        return try? JSONDecoder().decode(Server.self, from: data)
    }

    static func save(_ server: Server?) {
        SecItemDelete(query as CFDictionary)
        guard let server, let data = try? JSONEncoder().encode(server) else { return }
        SecItemAdd(query.merging([
            kSecValueData as String: data,
            kSecAttrAccessible as String: kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly,
        ]) { $1 } as CFDictionary, nil)
    }
}
