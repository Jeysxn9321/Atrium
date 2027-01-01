import XCTest
@testable import Atrium

/// What the page may fetch through the app. No network: a stub answers.
final class WebBridgeTests: XCTestCase {
    private func allowed(_ address: String, _ method: String = "GET") -> Bool {
        guard let url = URL(string: address) else { return false }
        return WebBridge.allowed(url, method)
    }

    func testTrakt() {
        XCTAssertTrue(allowed("https://api.trakt.tv/sync/watchlist/movies?page=1&limit=100"))
        XCTAssertTrue(allowed("https://api.trakt.tv/scrobble/start", "POST"))
        XCTAssertTrue(allowed("https://auth.trakt.tv/oauth/token", "POST"))
        XCTAssertTrue(allowed("https://api.trakt.tv/users/hidden/progress_watched", "DELETE"))
        XCTAssertFalse(allowed("https://api.trakt.tv/sync/history", "PUT"))
        XCTAssertFalse(allowed("http://api.trakt.tv/sync/history"))
        XCTAssertFalse(allowed("https://trakt.tv/"))
        XCTAssertFalse(allowed("https://api.trakt.tv.example.com/"))
        XCTAssertFalse(allowed("https://user@api.trakt.tv/"))
        XCTAssertFalse(allowed("https://user:word@api.trakt.tv/"))
        XCTAssertFalse(allowed("https://api.trakt.tv@example.com/"))
        XCTAssertFalse(allowed("https://api.trakt.tv:8443/"))
        XCTAssertFalse(allowed("file:///etc/hosts"))
    }

    func testLetterboxdOnlyTheFeed() {
        XCTAssertTrue(allowed("https://letterboxd.com/some_one9/rss/"))
        XCTAssertFalse(allowed("https://letterboxd.com/some_one9/rss/", "POST"))
        XCTAssertFalse(allowed("https://letterboxd.com/some_one9/"))
        XCTAssertFalse(allowed("https://letterboxd.com/some_one9/rss"))
        XCTAssertFalse(allowed("https://letterboxd.com/some_one9/films/rss/"))
        XCTAssertFalse(allowed("https://letterboxd.com/%2E%2E/rss/"))
        XCTAssertFalse(allowed("https://letterboxd.com/some_one9/rss/?x=1"))
        XCTAssertFalse(allowed("https://www.letterboxd.com/some_one9/rss/"))
        XCTAssertFalse(allowed("https://letterboxd.com/" + String(repeating: "a", count: 41) + "/rss/"))
    }

    func testHeaders() {
        let given: [String: Any] = ["Content-Type": "application/json", "authorization": "Bearer x", "trakt-api-key": "k",
                                    "trakt-api-version": "2", "Cookie": "no", "Host": "no"]
        let trakt = WebBridge.headers(given, for: URL(string: "https://api.trakt.tv/")!)
        XCTAssertEqual(Set(trakt.keys), ["Content-Type", "Authorization", "trakt-api-key", "trakt-api-version"])
        let other = WebBridge.headers(given, for: URL(string: "https://letterboxd.com/a/rss/")!)
        XCTAssertEqual(Set(other.keys), ["Content-Type"])
    }

    func testFileNames() {
        XCTAssertEqual(WebBridge.fileName("atrium-letterboxd-2027-01-01.csv"), "atrium-letterboxd-2027-01-01.csv")
        XCTAssertNil(WebBridge.fileName("../a.csv"))
        XCTAssertNil(WebBridge.fileName("a/b.csv"))
        XCTAssertNil(WebBridge.fileName(".hidden.csv"))
        XCTAssertNil(WebBridge.fileName("a.txt"))
    }

    func testAnswersAndRefusals() {
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [FeedStub.self]
        let answered = expectation(description: "answered")
        WebBridge.fetch(URL(string: "https://letterboxd.com/some_one/rss/")!, method: "GET", headers: [:], body: "", configuration: config) { a in
            XCTAssertEqual(a["status"] as? Int, 200)
            XCTAssertEqual(a["text"] as? String, "<rss/>")
            XCTAssertEqual((a["headers"] as? [String: String])?["retry-after"], "3")
            answered.fulfill()
        }
        let refused = expectation(description: "refused")
        WebBridge.fetch(URL(string: "https://example.com/")!, method: "GET", headers: [:], body: "") { a in
            XCTAssertNotNil(a["error"])
            refused.fulfill()
        }
        wait(for: [answered, refused], timeout: 10)
    }
}

private final class FeedStub: URLProtocol {
    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func startLoading() {
        let response = HTTPURLResponse(url: request.url!, statusCode: 200, httpVersion: nil, headerFields: ["Retry-After": "3"])!
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: Data("<rss/>".utf8))
        client?.urlProtocolDidFinishLoading(self)
    }
    override func stopLoading() {}
}
