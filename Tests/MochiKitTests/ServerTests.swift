import XCTest
@testable import MochiKit

/// Server codes from supabase/new-backend.sh. Never calls MochiServer.use: that would point the
/// test run's defaults at another server while other tests read the owner's names.
final class ServerTests: XCTestCase {
    func testCodeRoundTrips() {
        let setup = MochiServer.Setup(url: "https://abcdefghijklmnopqrst.supabase.co", key: "sb_publishable_example",
                                      email: "lena@example.com", name: "Lena Park", short: "Lena", about: "runs a studio")
        let code = MochiServer.code(for: setup)
        XCTAssertTrue(code.hasPrefix("mochi-server:"))
        XCTAssertFalse(code.contains("=") || code.contains("+") || code.contains("/"))
        XCTAssertEqual(MochiServer.parse("  \(code)\n"), setup)
    }

    func testTidiesTheCode() {
        let setup = MochiServer.Setup(url: "https://abc.supabase.co/", key: "k", email: "Lena@Example.com",
                                      name: "Lena Park", short: "", about: "")
        let parsed = MochiServer.parse(MochiServer.code(for: setup))
        XCTAssertEqual(parsed?.url, "https://abc.supabase.co")
        XCTAssertEqual(parsed?.email, "lena@example.com")
    }

    func testRefusesWhatIsNotACode() {
        XCTAssertNil(MochiServer.parse(""))
        XCTAssertNil(MochiServer.parse("mochi-setup:abc:def"))
        XCTAssertNil(MochiServer.parse("mochi-server:not base64!"))
        let plainHTTP = MochiServer.Setup(url: "http://abc.supabase.co", key: "k", email: "a@b.c", name: "A", short: "", about: "")
        XCTAssertNil(MochiServer.parse(MochiServer.code(for: plainHTTP)))
        let noEmail = MochiServer.Setup(url: "https://abc.supabase.co", key: "k", email: "", name: "A", short: "", about: "")
        XCTAssertNil(MochiServer.parse(MochiServer.code(for: noEmail)))
    }

    func testOwnerNames() {
        XCTAssertEqual(MochiServer.names(of: nil), ["Me"])
        XCTAssertTrue(MochiServer.names(of: MochiServer.legacy).isSuperset(of: ["Oli", "Sam Rivera", "Me"]))
        let lena = MochiServer.Setup(url: "https://abc.supabase.co", key: "k", email: "a@b.c", name: "Lena Park", short: "", about: "")
        XCTAssertEqual(MochiServer.names(of: lena), ["Me", "Lena Park", "Lena"])
    }
}
