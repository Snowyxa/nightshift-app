import Foundation

/// Where the app can go: the server, and the page to open first.
public struct ServerLink: Equatable, Sendable {
    /// `https://name.tailnet.ts.net:8448`, remembered for next time.
    public let origin: URL
    /// The page that signs this phone in, or the start page.
    public let first: URL

    /// Reads the code from `nightpair`, a pasted link, or a typed address.
    ///
    /// Any app or website can open a `nightshift://` link, so only a `https` address inside
    /// Tailscale (`.ts.net`) is taken, and the app still asks before it connects.
    public init?(_ text: String) {
        var text = text.trimmingCharacters(in: .whitespacesAndNewlines)
        if let link = URLComponents(string: text), link.scheme?.lowercased() == "nightshift" {
            guard link.host == "pair",
                  let inside = link.queryItems?.first(where: { $0.name == "pairingUrl" })?.value
            else { return nil }
            text = inside
        }
        if !text.contains("://") { text = "https://" + text }
        guard let page = URLComponents(string: text), page.scheme?.lowercased() == "https",
              page.user == nil, page.password == nil,
              let host = page.host?.lowercased(), host.hasSuffix(".ts.net")
        else { return nil }
        var start = URLComponents()
        start.scheme = "https"
        start.host = host
        start.port = page.port
        guard let origin = start.url else { return nil }
        self.origin = origin
        // Only the sign-in page is taken over from the link.
        if page.path == "/pair" {
            start.path = "/pair"
            start.percentEncodedFragment = page.percentEncodedFragment
        } else {
            start.path = "/"
        }
        self.first = start.url ?? origin
    }

    /// Whether a page belongs to the server, and so stays inside the app.
    public static func same(_ one: URL, _ other: URL) -> Bool {
        one.scheme?.lowercased() == other.scheme?.lowercased()
            && one.host?.lowercased() == other.host?.lowercased()
            && (one.port ?? 443) == (other.port ?? 443)
    }
}
