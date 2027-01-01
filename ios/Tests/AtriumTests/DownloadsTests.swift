import XCTest
@testable import Atrium

/// The real store and the real player on a generated file (a test pattern; no film, no private address).
@MainActor
final class DownloadsTests: XCTestCase {
    private var folder: URL!
    private var stores: [Downloads] = []
    private let sample = URL(string: "https://raw.githubusercontent.com/Jeysxn9321/IPTV/main/ios/Tests/IPTVTests/generated.mkv")!

    override func setUp() async throws {
        folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
    }
    override func tearDown() async throws {
        stores.forEach { $0.invalidate() }
        stores.removeAll()
        try? FileManager.default.removeItem(at: folder)
    }

    private func store(stubbed: Bool = false) -> Downloads {
        let config = URLSessionConfiguration.ephemeral   // a background session cannot be stubbed, and would outlive the test
        if stubbed { config.protocolClasses = [Answers.self] }
        let s = Downloads(folder: folder, configuration: config)
        stores.append(s)
        return s
    }

    private func wait(_ what: String, _ seconds: Double = 60, until ok: () -> Bool) async throws {
        let end = Date().addingTimeInterval(seconds)
        while !ok() {
            if Date() > end { XCTFail("waited for: \(what)"); return }
            try await Task.sleep(nanoseconds: 100_000_000)
        }
    }

    private func item(_ key: String) -> DownloadItem {
        var i = DownloadItem(key: key)
        i.title = "Test pattern"
        return i
    }

    private func indexText() throws -> String {
        try String(contentsOf: folder.appendingPathComponent("index.json"), encoding: .utf8)
    }

    func testDownloadStaysAndIsRemoved() async throws {
        let first = store()
        XCTAssertTrue(first.add(item("tt0000001:1:1"), from: sample))
        try await wait("done") { first.items["tt0000001:1:1"]?.state != "downloading" }
        XCTAssertEqual(first.items["tt0000001:1:1"]?.state, "done", first.items["tt0000001:1:1"]?.fail ?? "")
        let file = try XCTUnwrap(first.fileURL("tt0000001:1:1"))
        XCTAssertEqual(file.pathExtension, "mkv")
        XCTAssertFalse(try indexText().lowercased().contains("http"), "no address in the index")

        let again = store()
        XCTAssertEqual(again.items["tt0000001:1:1"]?.state, "done")
        XCTAssertNotNil(again.fileURL("tt0000001:1:1"))
        again.playing = "tt0000001:1:1"
        XCTAssertFalse(again.remove("tt0000001:1:1"), "what plays stays")
        again.playing = nil
        XCTAssertTrue(again.remove("tt0000001:1:1"))
        XCTAssertFalse(FileManager.default.fileExists(atPath: file.path))
        XCTAssertNil(again.items["tt0000001:1:1"])
    }

    func testWhatIsNotAFilmFails() async throws {
        let s = store(stubbed: true)
        for (key, path) in [("tt0000002", "missing.mkv"), ("tt0000003", "page.mkv"), ("tt0000004", "small.mkv")] {
            XCTAssertTrue(s.add(item(key), from: try XCTUnwrap(URL(string: "https://stub.test/\(path)"))))
        }
        try await wait("all three answered", 20) { s.items.values.allSatisfy { $0.state == "failed" } }
        XCTAssertEqual(s.items["tt0000002"]?.fail, "status")
        XCTAssertEqual(s.items["tt0000003"]?.fail, "type")
        XCTAssertEqual(s.items["tt0000004"]?.fail, "tiny")
        XCTAssertNil(s.fileURL("tt0000002"))
        XCTAssertFalse(try indexText().lowercased().contains("http"))
    }

    func testBadKeyIsRefused() throws {
        let s = store(stubbed: true)
        for key in ["", "../x", "a b", String(repeating: "a", count: 81)] {
            XCTAssertFalse(s.add(item(key), from: try XCTUnwrap(URL(string: "https://stub.test/a.mkv"))), key)
        }
        XCTAssertTrue(s.items.isEmpty)
    }

    func testDownloadedFilePlaysAndKeepsItsPlace() async throws {
        let s = store()
        s.add(item("tt0000005"), from: sample)
        try await wait("done") { s.items["tt0000005"]?.state == "done" }
        let file = try XCTUnwrap(s.fileURL("tt0000005"))

        let scene = try XCTUnwrap(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        for _ in 0..<300 where scene.activationState != .foregroundActive { try await Task.sleep(nanoseconds: 100_000_000) }
        let window = UIWindow(windowScene: scene)
        window.rootViewController = UIViewController()
        window.makeKeyAndVisible()
        defer { window.isHidden = true }

        let vc = PlayerViewController(url: file, title: "Test pattern", start: 0, audioLanguage: "eng")
        vc.onProgress = { pos, dur, ended in s.setPosition("tt0000005", pos: pos, dur: dur, ended: ended) }
        vc.modalPresentationStyle = .fullScreen
        window.rootViewController!.present(vc, animated: false)

        func all(_ v: UIView) -> [UIView] { [v] + v.subviews.flatMap(all) }
        try await wait("time goes on", 30) {
            all(vc.view).contains { ["0:04", "0:05", "0:06"].contains(($0 as? UILabel)?.text ?? "") }
        }
        let close = try XCTUnwrap(all(vc.view).compactMap { $0 as? UIButton }.first { $0.accessibilityLabel == tr("Close") })
        close.sendActions(for: .touchUpInside)
        try await wait("the place is kept", 10) { (s.items["tt0000005"]?.pos ?? 0) > 2 }
        XCTAssertGreaterThan(s.items["tt0000005"]?.dur ?? 0, 5)
        XCTAssertTrue(try indexText().contains("posAt"))
        try await wait("the player closes", 10) { window.rootViewController!.presentedViewController == nil }
    }
}

/// Answers like a source that does not give a film.
private final class Answers: URLProtocol {
    override class func canInit(with request: URLRequest) -> Bool { request.url?.host == "stub.test" }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func stopLoading() {}
    override func startLoading() {
        guard let url = request.url else { return }
        let path = url.lastPathComponent
        let status = path == "missing.mkv" ? 404 : 200
        let type = path == "page.mkv" ? "text/html" : "video/x-matroska"
        let body = Data(repeating: 65, count: path == "small.mkv" ? 500 : 200_000)
        guard let response = HTTPURLResponse(url: url, statusCode: status, httpVersion: "HTTP/1.1",
                                             headerFields: ["Content-Type": type, "Content-Length": "\(body.count)"]) else { return }
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: body)
        client?.urlProtocolDidFinishLoading(self)
    }
}
