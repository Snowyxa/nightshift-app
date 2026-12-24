import Foundation
import NightKit

/// Example chats for the pictures that the build makes: start the app with "-demo chat". Never on in the app you install.
enum Demo {
    #if DEBUG
    static let screen = UserDefaults.standard.string(forKey: "demo") ?? ""
    #else
    static let screen = ""
    #endif
    static var on: Bool { !screen.isEmpty }
    static let server = Server(address: "https://server.example.ts.net:8444", key: "demo")
    static let status = Status(server: "my-server", qwen: true, claude: true, speech: true, chats: 5, week_qwen: 42, week_claude: 9)
    static let title = screen == "chat" ? "Wine stain" : ""

    static let chats: [ChatSummary] = ["Wine stain", "Train to Ghent", "Pasta for four", "Swift crash", "Gift ideas"].enumerated().map {
        ChatSummary(id: "\($0)", title: $1, updated: Date.now.timeIntervalSince1970 - Double($0) * 50_000)
    }

    static let messages: [Message] = screen != "chat" ? [] : [
        message(1, "user", "How do I get red wine out of a wool jumper?"),
        message(2, "assistant", """
            **Be gentle:** cold water, no rubbing.

            1. **Blot** with a clean cloth.
            2. **Dab** with 1 part white vinegar and 2 parts cold water.
            3. **Dry flat**, away from heat.

            | Use | Avoid |
            |---|---|
            | Wool detergent | Bleach |
            | Cold water | Hot water |

            More at [Woolmark](https://www.woolmark.com).
            """, engine: "claude"),
        message(3, "user", "Thanks! And cotton?"),
        message(4, "assistant", "Cotton is easier.", engine: "qwen", status: "busy", note: "Searching the web"),
    ]

    private static func message(_ id: Int, _ role: String, _ text: String, engine: String = "", status: String = "done", note: String? = nil) -> Message {
        Message(id: id, role: role, text: text, files: [], engine: engine, status: status, error: "", note: note)
    }
}
