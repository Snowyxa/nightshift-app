import Foundation

public struct ChatSummary: Codable, Identifiable, Hashable, Sendable {
    public var id: String
    public var title: String
    public var updated: Double

    public var name: String { title.isEmpty ? "New chat" : title }
    public var date: Date { Date(timeIntervalSince1970: updated) }
}

public struct ChatList: Codable, Sendable {
    public var chats: [ChatSummary]
}

public struct Chat: Codable, Sendable {
    public var id: String
    public var title: String
    public var messages: [Message]
}

public struct FileInfo: Codable, Identifiable, Hashable, Sendable {
    public var id: String
    public var name: String
    public var kind: String
    public var size: Int

    public var isImage: Bool { kind.hasPrefix("image/") }
}

public struct Message: Codable, Identifiable, Hashable, Sendable {
    public var id: Int
    public var role: String
    public var text: String
    public var files: [FileInfo]
    public var engine: String
    public var status: String
    public var error: String
    /// What the AI is doing now, such as "Searching the web". Only while it is busy.
    public var note: String?

    public var isUser: Bool { role == "user" }
    public var isBusy: Bool { status == "busy" }

    public var engineName: String {
        switch engine {
        case "qwen": return "Qwen"
        case "opus": return "Claude Opus"
        case "claude", "haiku": return "Claude"
        default: return ""
        }
    }
}

public struct Asked: Codable, Sendable {
    public var question: Message
    public var answer: Message
}

/// One line of an answer that is being written.
public struct Piece: Codable, Sendable {
    public var add: String?
    /// The place to continue from after a lost connection. The server counts, because Swift counts letters differently.
    public var at: Int?
    public var engine: String?
    public var note: String?
    public var message: Message?
    public var title: String?

    public init(line: String) throws {
        self = try JSONDecoder().decode(Piece.self, from: Data(line.utf8))
    }
}

public enum Mode: String, CaseIterable, Codable, Sendable {
    case auto, qwen, claude, opus

    public var name: String {
        switch self {
        case .auto: return "Auto"
        case .qwen: return "Qwen"
        case .claude: return "Claude"
        case .opus: return "Claude Opus"
        }
    }

    public var hint: String {
        switch self {
        case .auto: return "Picks for you"
        case .qwen: return "Free, on your server"
        case .claude: return "Smarter"
        case .opus: return "Smartest, uses the most"
        }
    }
}

/// The address and key of the server, from the link nightshift://pair?url=…&key=…
public struct Server: Codable, Equatable, Sendable {
    public var url: URL
    public var key: String

    public init?(address: String, key: String) {
        var text = address.trimmingCharacters(in: .whitespacesAndNewlines)
        if !text.contains("://") { text = "https://" + text }
        while text.hasSuffix("/") { text.removeLast() }
        let key = key.trimmingCharacters(in: .whitespacesAndNewlines)
        // The key would travel in the open over http.
        guard let url = URL(string: text), url.scheme == "https", let host = url.host, !host.isEmpty, !key.isEmpty
        else { return nil }
        self.url = url
        self.key = key
    }

    public init?(link: URL) {
        guard link.scheme == "nightshift", link.host == "pair",
              let items = URLComponents(url: link, resolvingAgainstBaseURL: false)?.queryItems,
              let address = items.first(where: { $0.name == "url" })?.value,
              let key = items.first(where: { $0.name == "key" })?.value
        else { return nil }
        self.init(address: address, key: key)
    }
}
