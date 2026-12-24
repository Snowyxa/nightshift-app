import XCTest
@testable import NightKit

final class NightKitTests: XCTestCase {
    func testBlocks() {
        let text = """
        ## Hi **you**
        One
        two

        - a
          - b
        1. c
           more

        ```swift
        let x = 1

        // - no list
        ```
        > q
        > r
        ---
        | A | B |
        |---|:-:|
        | 1 | 2 | 3 |
        | x\\|y |
        """
        XCTAssertEqual(Markdown.blocks(text), [
            .heading(2, "Hi **you**"), .text("One\ntwo"),
            .item(depth: 0, marker: "•", text: "a"), .item(depth: 1, marker: "•", text: "b"),
            .item(depth: 0, marker: "1.", text: "c\nmore"),
            .code(language: "swift", text: "let x = 1\n\n// - no list"),
            .quote("q\nr"), .line, .table([["A", "B"], ["1", "2"], ["x|y", ""]]),
        ])
    }

    func testHalfAnswers() {
        XCTAssertEqual(Markdown.blocks("```py\nprint(1)"), [.code(language: "py", text: "print(1)")])
        XCTAssertEqual(Markdown.blocks("**bold** start"), [.text("**bold** start")])
        XCTAssertEqual(Markdown.blocks("2026 was fine. #1"), [.text("2026 was fine. #1")])
        XCTAssertEqual(Markdown.blocks(""), [])
        // Every start of an answer must be drawable, because that is what you see while it is written.
        let all = "# A\n- b\n```\nc\n```\n|a|b|\n|-|-|\n|1|2|\n> d\n1) e"
        for end in all.indices { _ = Markdown.blocks(String(all[..<end])) }
    }

    func testSpoken() {
        XCTAssertEqual(Markdown.spoken("**Hi** [there](https://a.b/c_d)\n```\ncode\n```\n1. `one` snake_case"), "Hi there\n1. one snake_case")
    }

    func testPairing() {
        let link = URL(string: "nightshift://pair?url=https%3A%2F%2Fhome.ts.net%3A8444%2F&key=a-b_c")!
        XCTAssertEqual(Server(link: link)?.url.absoluteString, "https://home.ts.net:8444")
        XCTAssertEqual(Server(link: link)?.key, "a-b_c")
        XCTAssertNil(Server(address: "http://home", key: "x"))
        XCTAssertNil(Server(address: "home.ts.net", key: " "))
        XCTAssertNil(Server(link: URL(string: "nightshift://other?url=a&key=b")!))
    }

    func testTypedAddress() {
        XCTAssertEqual(Server.address(" Home.tail1.ts.net/ "), "https://home.tail1.ts.net:8444")
        XCTAssertEqual(Server.address("https://home.tail1.ts.net:9000/x"), "https://home.tail1.ts.net:9000")
        for wrong in ["", "home", "http://home.ts.net", "two words.net", "home."] { XCTAssertNil(Server.address(wrong), wrong) }
    }

    func testPieces() throws {
        let piece = try Piece(line: #"{"add": "h\u00e9 \ud83c\udf19", "at": 4, "engine": "qwen", "note": ""}"#)
        XCTAssertEqual(piece.add, "hé 🌙")
        let end = try Piece(line: #"{"message": {"id": 2, "role": "assistant", "text": "x", "files": [], "engine": "haiku", "status": "done", "error": "", "created": 1.5}, "title": "T"}"#)
        XCTAssertEqual(end.message?.engineName, "Claude")
    }
}
