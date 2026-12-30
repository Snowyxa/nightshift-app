import XCTest

@testable import NightKit

final class LinkTests: XCTestCase {
    func testTheCodeFromNightpair() {
        let link = ServerLink("nightshift://pair?pairingUrl=https%3A%2F%2Fhome.example.ts.net%3A8448%2Fpair%23token%3DABC123")
        XCTAssertEqual(link?.origin.absoluteString, "https://home.example.ts.net:8448")
        XCTAssertEqual(link?.first.absoluteString, "https://home.example.ts.net:8448/pair#token=ABC123")
    }

    func testATypedAddress() {
        XCTAssertEqual(ServerLink(" Home.Example.ts.net:8448 ")?.first.absoluteString, "https://home.example.ts.net:8448/")
        XCTAssertEqual(ServerLink("https://home.example.ts.net/settings?x=1")?.first.absoluteString, "https://home.example.ts.net/")
    }

    func testOnlyYourOwnTailscale() {
        for bad in [
            "", "https://evil.com", "http://home.example.ts.net", "https://home.example.ts.net.evil.com",
            "https://user@home.example.ts.net", "nightshift://pair", "nightshift://other?pairingUrl=https://a.ts.net",
            "nightshift://pair?pairingUrl=https%3A%2F%2Fevil.com%2Fpair%23token%3Dx", "javascript:alert(1)",
        ] {
            XCTAssertNil(ServerLink(bad), bad)
        }
    }

    func testWhatStaysInTheApp() {
        let home = URL(string: "https://home.example.ts.net:8448")!
        XCTAssertTrue(ServerLink.same(URL(string: "https://home.example.ts.net:8448/deals")!, home))
        XCTAssertFalse(ServerLink.same(URL(string: "https://home.example.ts.net:8444/")!, home))
        XCTAssertFalse(ServerLink.same(URL(string: "https://www.2dehands.be/x")!, home))
    }
}
