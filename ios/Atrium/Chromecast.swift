import Foundation
import Network
import Security

/// A television (or Chromecast) found on the Wi-Fi.
struct CastDevice: Equatable {
    let id: String
    let name: String
    let endpoint: NWEndpoint

    /// From what the device says of itself: "fn" its name, "id", "ca" what it can do (1: it has a picture).
    init?(_ record: [String: String], endpoint: NWEndpoint) {
        guard let name = record["fn"], !name.isEmpty else { return nil }
        if let can = record["ca"].flatMap({ Int($0) }), can & 1 == 0 { return nil }   // a speaker
        self.name = name
        self.id = record["id"] ?? name
        self.endpoint = endpoint
    }
}

final class CastBrowser {
    var onChange: (([CastDevice]) -> Void)?
    private var browser: NWBrowser?

    func start() {
        guard browser == nil else { return }
        let b = NWBrowser(for: .bonjourWithTXTRecord(type: "_googlecast._tcp", domain: nil), using: NWParameters())
        b.browseResultsChangedHandler = { [weak self] results, _ in
            var found: [CastDevice] = []
            for r in results {
                guard case .bonjour(let record) = r.metadata, let d = CastDevice(record.dictionary, endpoint: r.endpoint),
                      !found.contains(where: { $0.id == d.id }) else { continue }
                found.append(d)
            }
            self?.onChange?(found.sorted { $0.name < $1.name })
        }
        b.start(queue: .main)
        browser = b
    }

    func stop() {
        browser?.cancel()
        browser = nil
    }
}

/// One version of the title, as the television will fetch it by itself. The address is never logged.
struct CastItem: Equatable {
    let url: URL
    let type: String

    init(url: URL, type: String? = nil) {
        self.url = url
        switch (type ?? url.pathExtension).lowercased() {
        case "mkv": self.type = "video/x-matroska"
        case "webm": self.type = "video/webm"
        case "m3u8": self.type = "application/x-mpegurl"
        default: self.type = "video/mp4"
        }
    }

    /// What the page sent, best first: https addresses only, four at most.
    static func list(_ any: Any?) -> [CastItem] {
        let rows = (any as? [[String: Any]]) ?? []
        return Array(rows.compactMap { row -> CastItem? in
            guard let s = row["url"] as? String, let u = URL(string: s), u.scheme == "https" else { return nil }
            return CastItem(url: u, type: row["ext"] as? String)
        }.prefix(4))
    }
}

/// The envelope of every message to and from a Chromecast: a small protocol buffer with a JSON text in it.
struct CastMessage: Equatable {
    var from = "sender-0"
    var to = "receiver-0"
    var space: String
    var text: String

    static let link = "urn:x-cast:com.google.cast.tp.connection"
    static let beat = "urn:x-cast:com.google.cast.tp.heartbeat"
    static let box = "urn:x-cast:com.google.cast.receiver"
    static let media = "urn:x-cast:com.google.cast.media"

    private static func varint(_ value: Int) -> Data {
        var n = UInt64(value), out = Data()
        while n > 127 { out.append(UInt8(n & 127) | 128); n >>= 7 }
        out.append(UInt8(n))
        return out
    }

    /// With its length in front (4 bytes, big end first).
    var packed: Data {
        var body = Data([0x08, 0x00])                       // protocol version
        for (tag, value) in [(0x12, from), (0x1a, to), (0x22, space)] {
            let d = Data(value.utf8)
            body.append(UInt8(tag)); body.append(Self.varint(d.count)); body.append(d)
        }
        body.append(contentsOf: [0x28, 0x00])               // the payload is text
        let d = Data(text.utf8)
        body.append(0x32); body.append(Self.varint(d.count)); body.append(d)
        let n = UInt32(body.count)
        return Data([UInt8(n >> 24), UInt8((n >> 16) & 255), UInt8((n >> 8) & 255), UInt8(n & 255)]) + body
    }

    init(from: String = "sender-0", to: String = "receiver-0", space: String, text: String) {
        self.from = from; self.to = to; self.space = space; self.text = text
    }

    /// From a body without its length.
    init?(body: Data) {
        let bytes = [UInt8](body)
        var i = 0, fields: [Int: String] = [:]
        func varint() -> Int? {
            var value: UInt64 = 0, shift: UInt64 = 0
            while i < bytes.count, shift < 63 {
                let b = bytes[i]; i += 1
                value |= UInt64(b & 127) << shift
                if b < 128 { return Int(exactly: value) }
                shift += 7
            }
            return nil
        }
        while i < bytes.count {
            guard let key = varint() else { return nil }
            switch key & 7 {
            case 0: guard varint() != nil else { return nil }
            case 2:
                guard let n = varint(), n >= 0, n <= bytes.count - i else { return nil }
                fields[key >> 3] = String(decoding: bytes[i..<i + n], as: UTF8.self)
                i += n
            default: return nil
            }
        }
        guard let space = fields[4] else { return nil }
        self.init(from: fields[2] ?? "", to: fields[3] ?? "", space: space, text: fields[6] ?? "")
    }
}

/// Plays a title on a Chromecast: the television fetches the film by itself, the phone is only the remote control. It can be
/// locked or used for something else meanwhile. Everything happens on the main queue.
final class CastSession {
    static let app = "CC1AD845"          // the plain video player every Chromecast has

    var onStarted: (() -> Void)?
    var onFailed: (() -> Void)?          // it never played: no answer, or no version it can play
    var onEnded: (() -> Void)?           // the film is over
    var onStopped: (() -> Void)?         // stopped on the television, or something else was put on
    var onChange: (() -> Void)?

    /// Why it failed, in a few words for the screen.
    var why: String { transport == nil && !reached ? "The TV does not answer." : !launched || appSession == nil ? "The TV did not start its player." : "The TV refused every version." }
    private var reached = false
    private(set) var started = false
    private(set) var isPlaying = false
    private(set) var duration = 0.0
    private var base = 0.0
    private var baseAt = Date()
    private var moving = false           // false while it loads
    private var rate = 1.0

    private let endpoint: NWEndpoint
    private let parameters: NWParameters
    private let title: String
    private var items: [CastItem]
    private var connection: NWConnection?
    private var requests = 10
    private var launched = false
    private var transport: String?
    private var appSession: String?
    private var mediaID: Int?
    private var loadID = -1
    private var over = false
    private var retries = 0
    private var heardAt = Date()
    private var beat: Timer?
    private var deadline: DispatchWorkItem?

    init(endpoint: NWEndpoint, title: String, items: [CastItem], at start: Double, rate: Double = 1, parameters: NWParameters = CastSession.tls) {
        self.endpoint = endpoint
        self.title = title
        self.items = items
        self.base = start
        self.rate = rate
        self.parameters = parameters
    }

    /// Chromecasts sign their own certificates: any is taken, as every sender does.
    static var tls: NWParameters {
        let o = NWProtocolTLS.Options()
        sec_protocol_options_set_verify_block(o.securityProtocolOptions, { _, _, done in done(true) }, .main)
        let tcp = NWProtocolTCP.Options()
        tcp.connectionTimeout = 15
        return NWParameters(tls: o, tcp: tcp)
    }

    /// Where the film is now: the television only says it when something changes.
    var position: Double {
        let p = moving ? base + Date().timeIntervalSince(baseAt) * rate : base
        return duration > 0 ? min(p, duration) : p
    }

    // MARK: the remote control

    func start() {
        guard !items.isEmpty else { DispatchQueue.main.async { self.fail() }; return }
        wait(30)
        connect()
    }
    func play() { command("PLAY"); set(playing: true) }
    func pause() { command("PAUSE"); set(playing: false) }
    func seek(to seconds: Double) {
        let t = max(0, duration > 0 ? min(seconds, duration - 1) : seconds)
        command("SEEK", ["currentTime": t])
        base = t
        baseAt = Date()
        onChange?()
    }
    func setRate(_ r: Double) {
        base = position
        baseAt = Date()
        rate = r
        command("SET_PLAYBACK_RATE", ["playbackRate": r])
    }

    /// The app is in front again: iOS may have cut the line meanwhile.
    func resume() {
        guard !over else { return }
        retries = 0
        if connection == nil { connect() } else if transport != nil { ask() }
    }

    /// Ends it on the television too. `leave`: only lets go of the line (the next episode takes the same player).
    func stop(leave: Bool = false) {
        guard !over else { return }
        over = true
        beat?.invalidate()
        deadline?.cancel()
        if !leave, let s = appSession { say(CastMessage.box, ["type": "STOP", "sessionId": s]) }
        let c = connection
        connection = nil
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) { c?.cancel() }
    }

    // MARK: the line

    private func connect() {
        transport = nil
        let c = NWConnection(to: endpoint, using: parameters)
        connection = c
        heardAt = Date()
        c.stateUpdateHandler = { [weak self, weak c] state in
            guard let self, let c, self.connection === c, !self.over else { return }
            switch state {
            case .ready:
                self.say(CastMessage.link, ["type": "CONNECT"])
                self.say(CastMessage.box, ["type": "GET_STATUS"])
            case .failed, .cancelled: self.lost()
            default: break
            }
        }
        c.start(queue: .main)
        read(c)
        beat?.invalidate()
        beat = Timer.scheduledTimer(withTimeInterval: 5, repeats: true) { [weak self] _ in
            guard let self, !self.over, self.connection != nil else { return }
            if Date().timeIntervalSince(self.heardAt) > 20 { self.lost() } else { self.say(CastMessage.beat, ["type": "PING"]) }
        }
    }

    private func lost() {
        guard !over else { return }
        connection?.cancel()
        connection = nil
        transport = nil
        retries += 1
        if retries > 8 { if started { stopped() } else { fail() }; return }
        DispatchQueue.main.asyncAfter(deadline: .now() + 2) { [weak self] in
            guard let self, !self.over, self.connection == nil else { return }
            self.connect()
        }
    }

    private func read(_ c: NWConnection) {
        c.receive(minimumIncompleteLength: 4, maximumLength: 4) { [weak self, weak c] head, _, _, error in
            guard let self, let c, self.connection === c else { return }
            guard error == nil, let head, head.count == 4 else { self.lost(); return }
            let n = head.reduce(0) { $0 << 8 | Int($1) }
            guard n > 0, n <= 1 << 20 else { self.lost(); return }
            c.receive(minimumIncompleteLength: n, maximumLength: n) { [weak self, weak c] body, _, _, error in
                guard let self, let c, self.connection === c else { return }
                guard error == nil, let body, body.count == n else { self.lost(); return }
                self.heardAt = Date()
                if let m = CastMessage(body: body) { self.hear(m) }
                if self.connection === c { self.read(c) }
            }
        }
    }

    @discardableResult
    private func say(_ space: String, _ json: [String: Any], to: String = "receiver-0") -> Int {
        requests += 1
        var j = json
        if space == CastMessage.box || space == CastMessage.media { j["requestId"] = requests }
        guard let d = try? JSONSerialization.data(withJSONObject: j, options: .withoutEscapingSlashes) else { return requests }
        connection?.send(content: CastMessage(to: to, space: space, text: String(decoding: d, as: UTF8.self)).packed, completion: .contentProcessed { _ in })
        return requests
    }

    private func command(_ type: String, _ more: [String: Any] = [:]) {
        guard let transport, let mediaID else { return }
        say(CastMessage.media, more.merging(["type": type, "mediaSessionId": mediaID]) { $1 }, to: transport)
    }
    private func ask() {
        if let transport { say(CastMessage.media, ["type": "GET_STATUS"], to: transport) }
    }

    // MARK: what the television says

    private func hear(_ m: CastMessage) {
        guard !over, let j = (try? JSONSerialization.jsonObject(with: Data(m.text.utf8))) as? [String: Any], let type = j["type"] as? String else { return }
        reached = true
        switch type {
        case "PING": say(CastMessage.beat, ["type": "PONG"], to: m.from)
        case "RECEIVER_STATUS": receiver((j["status"] as? [String: Any])?["applications"] as? [[String: Any]] ?? [])
        case "LAUNCH_ERROR": fail()
        case "MEDIA_STATUS": media(j["status"] as? [[String: Any]] ?? [])
        case "LOAD_FAILED", "LOAD_CANCELLED", "INVALID_REQUEST", "ERROR":
            if (j["requestId"] as? Int) == loadID, !started { nextVersion() }
        default: break
        }
    }

    private func receiver(_ apps: [[String: Any]]) {
        guard let mine = apps.first(where: { $0["appId"] as? String == Self.app }), let t = mine["transportId"] as? String else {
            if started || transport != nil { gone() }        // the television shows something else now
            else if !launched { launched = true; say(CastMessage.box, ["type": "LAUNCH", "appId": Self.app]) }
            return
        }
        appSession = mine["sessionId"] as? String
        retries = 0
        guard transport != t else { return }
        transport = t
        launched = true
        say(CastMessage.link, ["type": "CONNECT"], to: t)
        if started { ask() } else { load() }
    }

    private func load() {
        guard let transport, let item = items.first else { return }
        wait(40)
        mediaID = nil
        var j: [String: Any] = ["type": "LOAD", "autoplay": true,
                                "media": ["contentId": item.url.absoluteString, "contentType": item.type, "streamType": "BUFFERED",
                                          "metadata": ["metadataType": 0, "title": title]] as [String: Any]]
        if base > 5 { j["currentTime"] = base }
        loadID = say(CastMessage.media, j, to: transport)
    }

    private func nextVersion() {
        items.removeFirst()
        if items.isEmpty { fail() } else { load() }
    }

    private func media(_ list: [[String: Any]]) {
        guard let s = list.first, let id = s["mediaSessionId"] as? Int else {
            if started { gone() }
            return
        }
        // only the film asked for: the player may still be speaking of what it showed before
        if let info = s["media"] as? [String: Any], let address = info["contentId"] as? String {
            guard address == items.first?.url.absoluteString else { return }
            mediaID = id
            if let d = info["duration"] as? Double, d > 0 { duration = d }
        }
        guard id == mediaID else { return }
        let state = s["playerState"] as? String ?? ""
        if state == "IDLE" {
            moving = false
            switch s["idleReason"] as? String {
            case "FINISHED": if started { ended() } else { nextVersion() }
            case "ERROR": if started { lastPlace(s); fail() } else { nextVersion() }
            case "CANCELLED": if started { stopped() }
            default: break
            }
            return
        }
        if started || state == "PLAYING" || state == "PAUSED" { lastPlace(s) }
        moving = state == "PLAYING"
        let playing = state != "PAUSED"
        if !started, state == "PLAYING" || state == "PAUSED" {
            started = true
            deadline?.cancel()
            isPlaying = playing
            if rate != 1 { command("SET_PLAYBACK_RATE", ["playbackRate": rate]) }
            onStarted?()
        }
        isPlaying = playing
        onChange?()
    }
    private func lastPlace(_ s: [String: Any]) {
        if let t = s["currentTime"] as? Double { base = t; baseAt = Date() }
        if let r = s["playbackRate"] as? Double, r > 0 { rate = r }
    }
    private func set(playing: Bool) {
        base = position
        baseAt = Date()
        isPlaying = playing
        moving = playing && started
        onChange?()
    }

    // MARK: the end

    private func wait(_ seconds: Double) {
        deadline?.cancel()
        let work = DispatchWorkItem { [weak self] in
            guard let self, !self.over, !self.started else { return }
            if self.transport != nil && !self.items.isEmpty { self.nextVersion() } else { self.fail() }
        }
        deadline = work
        DispatchQueue.main.asyncAfter(deadline: .now() + seconds, execute: work)
    }
    /// The player is no longer there, perhaps since long: the film was over if it was near its end.
    private func gone() {
        if duration > 0 && position > duration - 60 { ended() } else { stopped() }
    }
    private func close(_ tell: (() -> Void)?, leave: Bool) { guard !over else { return }; stop(leave: leave); tell?() }
    private func ended() { close(onEnded, leave: true) }
    private func stopped() { close(onStopped, leave: true) }
    private func fail() { close(onFailed, leave: false) }
}
