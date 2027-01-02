import XCTest
@testable import Atrium

/// Links, the "resume" message and the Spotlight list. Made-up titles only.
final class SystemTests: XCTestCase {
    private func route(_ text: String) -> AtriumRoute? { AtriumRoute.parse(URL(string: text)!) }

    func testLinks() {
        XCTAssertEqual(route("atrium://film/tt0000001"), .title(type: "movie", id: "tt0000001"))
        XCTAssertEqual(route("atrium://series/tt0000001"), .title(type: "series", id: "tt0000001"))
        XCTAssertEqual(route("atrium://anime/kitsu:12"), .title(type: "anime", id: "kitsu:12"))
        XCTAssertEqual(route("atrium://resume"), .resume)
        XCTAssertEqual(route("atrium://somnia"), .somnia)
        XCTAssertEqual(route("atrium://downloads"), .downloads)
        // resume takes nothing at all, and no link searches
        for bad in ["atrium://resume?x=1", "atrium://resume/tt0000001", "atrium://resume#a", "atrium://a@resume",
                    "atrium://search", "atrium://search?q=a", "atrium://home", "atrium://film/abc", "https://resume"] {
            XCTAssertNil(route(bad), bad)
        }
    }

    func testScripts() {
        XCTAssertTrue(AtriumRoute.resume.script.contains("AtriumResume()"))
        let script = AtriumRoute.search("a'); alert(1); (\"").script
        XCTAssertTrue(script.contains(#"AtriumSearch(["a'); alert(1); (\""][0])"#))
    }

    func testResume() {
        let good: [String: Any] = ["id": "tt0000001", "vid": "tt0000001:2:4", "type": "series", "title": "Show",
                                   "sub": "S2 : E4 · Name", "progress": 1.7, "art": "http://example.com/a.jpg"]
        let item = Resume.parse(good)
        XCTAssertEqual(item?.vid, "tt0000001:2:4")
        XCTAssertEqual(item?.progress, 1)
        XCTAssertEqual(item?.art, "")
        var bad = good
        bad["id"] = "../x"
        XCTAssertNil(Resume.parse(bad))
        bad = good
        bad["type"] = "other"
        XCTAssertNil(Resume.parse(bad))
        XCTAssertNil(Resume.parse(NSNull()))
        XCTAssertNil(Resume.parse(nil))
    }

    func testResumeIsKeptAndRemoved() {
        let name = "atrium.tests.resume"
        let store = UserDefaults(suiteName: name)!
        store.removePersistentDomain(forName: name)
        let item = ResumeItem(id: "tt0000001", vid: "tt0000001", type: "movie", title: "Film", sub: "", progress: 0.5, art: "")
        XCTAssertTrue(Resume.save(item, in: store))
        XCTAssertFalse(Resume.save(item, in: store))
        XCTAssertTrue(Resume.save(nil, in: store))
        XCTAssertNil(store.data(forKey: Resume.storeKey))
    }

    func testSpotlight() {
        let good: [String: Any] = ["id": "tt0000001", "type": "movie", "title": "Film", "year": "2013",
                                   "art": "https://images.metahub.space/poster/small/tt0000001/img"]
        var other = good
        other["id"] = "tt0000002"
        other["art"] = "https://example.com/a.jpg"
        let entries = Spotlight.entries(from: [good, good, other, ["id": "x"], "text"])
        XCTAssertEqual(entries.map { $0.id }, ["tt0000001", "tt0000002"])
        XCTAssertEqual(entries[1].art, "")
        XCTAssertEqual(Spotlight.route(Spotlight.identifier(entries[0])), .title(type: "movie", id: "tt0000001"))
        XCTAssertNil(Spotlight.route("atrium.title.movie.abc"))
        XCTAssertNil(Spotlight.route("other"))
        let many = (0..<600).map { ["id": String(format: "tt%07d", $0), "type": "series", "title": "S"] as [String: Any] }
        XCTAssertEqual(Spotlight.entries(from: many).count, 500)
    }

    func testSharedSignInIsPlainTextOnly() throws {
        XCTAssertNil(WebViewController.sharedSignIn(from: nil))
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("signin-test.txt")
        defer { try? FileManager.default.removeItem(at: url) }
        try "ABCdef123456==\n".write(to: url, atomically: true, encoding: .utf8)
        let script = try XCTUnwrap(WebViewController.sharedSignIn(from: url))
        XCTAssertTrue(script.contains("window.AtriumShared = 'ABCdef123456=='"))
        XCTAssertTrue(script.contains(WebViewController.host))
        try "ABCdef1234'; alert(1)".write(to: url, atomically: true, encoding: .utf8)
        XCTAssertNil(WebViewController.sharedSignIn(from: url))
    }

    func testSpareVersionsAreHttpsAndFew() {
        let rows: [[String: Any]] = [["url": "https://a.example/1.mkv", "air": "https://a.example/1.mp4"], ["url": "file:///etc/hosts"],
                                     ["url": "http://a.example/2.mkv"], ["air": "https://a.example/3.mp4"], ["url": "https://a.example/4.mkv", "air": "vlc://x"]]
        let list = SpareVersion.list(rows)
        XCTAssertEqual(list.map(\.url.lastPathComponent), ["1.mkv", "4.mkv"])
        XCTAssertEqual(list.first?.air?.lastPathComponent, "1.mp4")
        XCTAssertNil(list.last?.air)
        XCTAssertEqual(SpareVersion.list(Array(repeating: rows[0], count: 20)).count, 6)
        XCTAssertTrue(SpareVersion.list(nil).isEmpty)
        XCTAssertTrue(SpareVersion.list("https://a.example").isEmpty)
    }
}
