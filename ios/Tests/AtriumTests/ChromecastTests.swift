import XCTest
import Network
@testable import Atrium

/// A made-up television on this machine: the real messages, without the encryption.
private final class FakeTV {
    let listener: NWListener
    var line: NWConnection?
    var loads: [[String: Any]] = [], commands: [String] = []
    var refuse: Set<String> = []          // addresses it cannot play
    var running = false
    var showing = ""
    let ready = XCTestExpectation(description: "listening")

    init() throws {
        listener = try NWListener(using: .tcp)
        listener.newConnectionHandler = { [weak self] c in self?.line = c; c.start(queue: .main); self?.read(c) }
        listener.stateUpdateHandler = { [weak self] s in if case .ready = s { self?.ready.fulfill() } }
        listener.start(queue: .main)
    }
    var endpoint: NWEndpoint { .hostPort(host: "127.0.0.1", port: listener.port!) }

    private func read(_ c: NWConnection) {
        c.receive(minimumIncompleteLength: 4, maximumLength: 4) { [weak self] h, _, _, _ in
            guard let h, h.count == 4 else { return }
            let n = h.reduce(0) { $0 << 8 | Int($1) }
            c.receive(minimumIncompleteLength: n, maximumLength: n) { [weak self] b, _, _, _ in
                if let b, let m = CastMessage(body: b) { self?.hear(m) }
                self?.read(c)
            }
        }
    }
    func say(_ space: String, _ j: [String: Any], from: String = "receiver-0") {
        let text = String(decoding: try! JSONSerialization.data(withJSONObject: j), as: UTF8.self)
        line?.send(content: CastMessage(from: from, to: "sender-0", space: space, text: text).packed, completion: .contentProcessed { _ in })
    }
    func status() {
        let apps: [[String: Any]] = running ? [["appId": "CC1AD845", "transportId": "tv-1", "sessionId": "s-1"]] : [["appId": "Backdrop", "transportId": "b"]]
        say(CastMessage.box, ["type": "RECEIVER_STATUS", "status": ["applications": apps]])
    }
    func media(_ state: String, at: Double, why: String? = nil, full: Bool = true, id: Int = 1) {
        var s: [String: Any] = ["mediaSessionId": id, "playerState": state, "currentTime": at, "playbackRate": 1]
        if let why { s["idleReason"] = why }
        if full { s["media"] = ["contentId": showing, "duration": 3600.0] as [String: Any] }
        say(CastMessage.media, ["type": "MEDIA_STATUS", "status": [s]], from: "tv-1")
    }
    private func hear(_ m: CastMessage) {
        let j = (try? JSONSerialization.jsonObject(with: Data(m.text.utf8))) as? [String: Any] ?? [:]
        let type = j["type"] as? String ?? ""
        commands.append(type)
        if m.space == CastMessage.box && type == "GET_STATUS" { status() }
        if type == "LAUNCH" { running = true; status() }
        if type == "LOAD" {
            loads.append(j)
            let address = (j["media"] as? [String: Any])?["contentId"] as? String ?? ""
            if refuse.contains(address) {
                say(CastMessage.media, ["type": "LOAD_FAILED", "requestId": j["requestId"] ?? 0], from: "tv-1")
            } else {
                media("PLAYING", at: 5, id: 9)       // what was there before: must be ignored
                showing = address
                media("BUFFERING", at: 0, id: loads.count)
                media("PLAYING", at: j["currentTime"] as? Double ?? 0, id: loads.count)
            }
        }
        if type == "PAUSE" { media("PAUSED", at: 130, full: false, id: loads.count) }
        if type == "SEEK" { media("PLAYING", at: j["currentTime"] as? Double ?? 0, full: false, id: loads.count) }
        if type == "STOP" { running = false; status() }
    }
}

final class ChromecastTests: XCTestCase {
    private let a = CastItem(url: URL(string: "https://example.org/a.mkv")!), b = CastItem(url: URL(string: "https://example.org/b.mp4")!)

    func testMessage() {
        let long = String(repeating: "é", count: 300)
        let m = CastMessage(from: "x", to: "y", space: "z", text: long)
        XCTAssertEqual(CastMessage(body: m.packed.dropFirst(4)), m)
        XCTAssertNil(CastMessage(body: Data([0x12, 0x50, 1])))
        XCTAssertEqual(a.type, "video/x-matroska")
        XCTAssertEqual(CastItem.list([["url": "http://x.org/a"], ["url": "https://x.org/a", "ext": "mkv"]]).map(\.type), ["video/x-matroska"])
        XCTAssertNil(CastDevice(["fn": "Speaker", "ca": "4"], endpoint: .hostPort(host: "1.1.1.1", port: 1)))
        XCTAssertNotNil(CastDevice(["fn": "TV", "ca": "465413"], endpoint: .hostPort(host: "1.1.1.1", port: 1)))
    }

    private func wait(_ what: String, _ seconds: Double = 8, until ok: @escaping () -> Bool) {
        let e = expectation(for: NSPredicate { _, _ in ok() }, evaluatedWith: nil)
        e.expectationDescription = what
        wait(for: [e], timeout: seconds)
    }

    func testPlaysTheNextVersionAndObeys() throws {
        let tv = try FakeTV()
        wait(for: [tv.ready], timeout: 5)
        tv.refuse = [a.url.absoluteString]
        let s = CastSession(endpoint: tv.endpoint, title: "Film", items: [a, b], at: 120, parameters: .tcp)
        var started = 0, ended = 0, failed = 0
        s.onStarted = { started += 1 }; s.onEnded = { ended += 1 }; s.onFailed = { failed += 1 }
        s.start()
        wait("starts") { started == 1 }
        XCTAssertEqual(tv.loads.count, 2)
        XCTAssertEqual(tv.loads.last?["currentTime"] as? Double, 120)
        XCTAssertEqual(s.duration, 3600)
        XCTAssertTrue(s.isPlaying)
        XCTAssertEqual(s.position, 120, accuracy: 3)
        s.pause()
        wait("pauses") { !s.isPlaying && abs(s.position - 130) < 0.01 }
        s.seek(to: 900)
        wait("moves") { s.isPlaying && s.position >= 900 }
        // the line is cut, as iOS does when the phone is locked: it comes back to the same film
        tv.line?.forceCancel()
        wait("comes back", 10) { tv.commands.filter { $0 == "CONNECT" }.count >= 4 }
        XCTAssertEqual(tv.loads.count, 2)
        tv.media("IDLE", at: 3599, why: "FINISHED", full: false, id: 2)
        wait("ends") { ended == 1 }
        XCTAssertEqual([started, failed], [1, 0])
    }

    func testNothingPlays() throws {
        let tv = try FakeTV()
        wait(for: [tv.ready], timeout: 5)
        tv.refuse = [a.url.absoluteString]
        let s = CastSession(endpoint: tv.endpoint, title: "Film", items: [a], at: 0, parameters: .tcp)
        var failed = 0
        s.onFailed = { failed += 1 }
        s.start()
        wait("gives up") { failed == 1 }
        wait("closes it") { tv.commands.contains("STOP") }
    }

    func testStoppedOnTheTelevision() throws {
        let tv = try FakeTV()
        wait(for: [tv.ready], timeout: 5)
        let s = CastSession(endpoint: tv.endpoint, title: "Film", items: [b], at: 0, parameters: .tcp)
        var stopped = 0
        s.onStopped = { stopped += 1 }
        s.start()
        wait("starts") { s.started }
        tv.running = false
        tv.status()
        wait("stops") { stopped == 1 }
    }
}
