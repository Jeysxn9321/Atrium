import AVFoundation

/// Keeps an AirPlay session going: when the stream fails, ends too soon or stalls, the same player opens the address
/// again at the same place, so the TV stays connected. It gives up only after several tries in a row. Main thread only.
final class AirplayKeeper: NSObject {
    private let player: AVPlayer
    private let url: URL          // never logged
    private let live: Bool
    /// Every try failed. The text says why (no address in it).
    var gaveUp: ((String) -> Void)?
    /// A film reached its end.
    var ended: (() -> Void)?

    private(set) var reconnections = 0
    private var place: Double               // the last good position (films)
    private var wantsPlay = true            // false once the person pauses
    private var stopped = false
    private var tries = 0
    private var pending = false             // a new try is on its way
    private var seeking = false
    private(set) var everPlayed = false
    private var playingSince: Date?
    private var waitingSince: Date?
    private var status: NSKeyValueObservation?
    private var direct: URL?                // where the address really leads, asked again for every opening
    private var opening = 0
    private var finding = false             // the real address is being looked for
    private let begun = Date()
    private var breaks: [String] = []
    /// What the last AirPlay session went through, for the TV menu (no address in it).
    private(set) static var lastReport: String?
    private static let delays: [Double] = [0.3, 1.5, 3, 6, 12, 20]

    init(player: AVPlayer, url: URL, live: Bool, start: Double) {
        self.player = player
        self.url = url
        self.live = live
        place = start
        super.init()
        player.allowsExternalPlayback = true
        player.usesExternalPlaybackWhileExternalScreenIsActive = true
        player.audiovisualBackgroundPlaybackPolicy = .continuesIfPossible   // phone locked, or another app in front
        let center = NotificationCenter.default
        center.addObserver(self, selector: #selector(itemEnded(_:)), name: .AVPlayerItemDidPlayToEndTime, object: nil)
        center.addObserver(self, selector: #selector(itemBroke(_:)), name: .AVPlayerItemFailedToPlayToEndTime, object: nil)
        center.addObserver(self, selector: #selector(rateChanged(_:)), name: AVPlayer.rateDidChangeNotification, object: player)
        center.addObserver(self, selector: #selector(interrupted(_:)), name: AVAudioSession.interruptionNotification, object: nil)
        Self.lastReport = nil
        load()
    }

    /// Where the film is; nil while it is being reopened.
    var position: Double? {
        guard !live, !pending, !finding, !seeking, player.currentItem != nil else { return nil }
        let t = player.currentTime().seconds
        return t.isFinite && t > 1 ? t : nil
    }

    func play() {
        wantsPlay = true
        player.play()
    }

    func stop() {
        stopped = true
        status?.invalidate()
        status = nil
        NotificationCenter.default.removeObserver(self)
    }

    /// The TV fetches the stream itself. When the address only redirects to the real one, the TV may follow that redirect
    /// again and again, and one refusal is a break: the real address is found first and given to it. When that one does not
    /// play, the next try uses the address as it is.
    private func load() {
        opening += 1
        let mine = opening
        finding = true
        let wantDirect = tries % 2 == 0 && !url.isFileURL   // a download: nothing to ask anyone
        Task { @MainActor [weak self, url, live] in
            let found = wantDirect ? await Self.realAddress(of: url, live: live) : nil
            guard let self, !self.stopped, mine == self.opening else { return }
            self.finding = false
            self.direct = found
            self.open(found ?? url)
        }
    }

    /// Only the answer's head is read.
    static func realAddress(of url: URL, live: Bool) async -> URL? {
        guard url.scheme == "http" || url.scheme == "https" else { return nil }
        var ask = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 6)
        if !live { ask.setValue("bytes=0-1", forHTTPHeaderField: "Range") }
        guard let (bytes, answer) = try? await URLSession.shared.bytes(for: ask) else { return nil }
        bytes.task.cancel()
        guard let http = answer as? HTTPURLResponse, (200..<300).contains(http.statusCode), let real = http.url, real != url,
              real.scheme == "http" || real.scheme == "https" else { return nil }
        if live && real.pathExtension.lowercased() != "m3u8" { return nil }
        return real
    }

    private func open(_ address: URL) {
        let item = AVPlayerItem(url: address)
        status?.invalidate()
        status = item.observe(\.status, options: [.new]) { [weak self] observed, _ in
            guard observed.status == .failed else { return }
            let why = Self.describe(observed.error, observed)
            DispatchQueue.main.async {
                guard let self, observed === self.player.currentItem else { return }
                self.recover(why)
            }
        }
        waitingSince = nil
        player.replaceCurrentItem(with: item)
        if !live && place > 1 {
            seeking = true
            player.seek(to: CMTime(seconds: place, preferredTimescale: 600)) { [weak self] _ in
                DispatchQueue.main.async {
                    guard let self, item === self.player.currentItem else { return }
                    self.seeking = false
                }
            }
        } else {
            seeking = false
        }
        if wantsPlay { player.play() }
    }

    /// Twice a second.
    func tick() {
        guard !stopped, !pending, !finding else { return }
        if let p = position { place = p }
        switch player.timeControlStatus {
        case .playing:
            everPlayed = true
            waitingSince = nil
            if playingSince == nil { playingSince = Date() }
            if let s = playingSince, Date().timeIntervalSince(s) > 30 { tries = 0 }
        case .waitingToPlayAtSpecifiedRate:
            playingSince = nil
            if waitingSince == nil { waitingSince = Date() }
            let limit: Double = !everPlayed ? 40 : (live ? 12 : 25)
            if wantsPlay, let w = waitingSince, Date().timeIntervalSince(w) > limit { recover(tr("the stream stopped arriving")) }
        default:
            playingSince = nil
            waitingSince = nil
        }
    }

    /// Opens the address again, a little later each time.
    func recover(_ why: String) {
        guard !stopped, !pending else { return }
        playingSince = nil
        if everPlayed {
            breaks.append("\(Int(Date().timeIntervalSince(begun) / 60)) min: \(why)\(direct == nil ? "" : " [direct]")")
            Self.lastReport = breaks.suffix(4).joined(separator: "\n")
        }
        // never played at all: one more try, then it is not a stream AirPlay can play
        guard tries < (everPlayed ? Self.delays.count : 1) else {
            stop()
            gaveUp?(why)
            return
        }
        pending = true
        let delay = Self.delays[tries]
        tries += 1
        opening += 1     // an opening still on its way is dropped
        NSLog("AirPlay: reconnecting (%d): %@", tries, why)
        DispatchQueue.main.asyncAfter(deadline: .now() + delay) { [weak self] in
            guard let self, !self.stopped else { return }
            self.pending = false
            self.reconnections += 1
            try? AVAudioSession.sharedInstance().setActive(true)
            self.load()
        }
    }

    @objc private func itemEnded(_ n: Notification) {
        let item = n.object as? AVPlayerItem
        DispatchQueue.main.async { [weak self] in
            guard let self, !self.stopped, item === self.player.currentItem, item != nil else { return }
            if self.live { self.recover(tr("the channel's stream ended")); return }
            self.ended?()
        }
    }

    @objc private func itemBroke(_ n: Notification) {
        let item = n.object as? AVPlayerItem
        let why = Self.describe(n.userInfo?[AVPlayerItemFailedToPlayToEndTimeErrorKey] as? Error, item)
        DispatchQueue.main.async { [weak self] in
            guard let self, item === self.player.currentItem, item != nil else { return }
            self.recover(why)
        }
    }

    @objc private func rateChanged(_ n: Notification) {
        let reason = n.userInfo?[AVPlayer.rateDidChangeReasonKey] as? AVPlayer.RateDidChangeReason
        let rate = player.rate      // as it is now: a reopening may start the player again before the lines below run
        DispatchQueue.main.async { [weak self] in
            guard let self, !self.stopped else { return }
            if reason == .setRateCalled {
                self.wantsPlay = rate > 0
                if rate == 0 && self.player.rate > 0 { self.player.pause() }
            } else if reason == .appBackgrounded, self.wantsPlay, self.player.isExternalPlaybackActive {
                self.player.play()      // the picture is on the TV: leaving the app or locking the phone must not pause it
            }
        }
    }

    /// A call or another app's sound: goes on afterwards when iOS says so.
    @objc private func interrupted(_ n: Notification) {
        guard let raw = n.userInfo?[AVAudioSessionInterruptionTypeKey] as? UInt, AVAudioSession.InterruptionType(rawValue: raw) == .ended else { return }
        let options = AVAudioSession.InterruptionOptions(rawValue: n.userInfo?[AVAudioSessionInterruptionOptionKey] as? UInt ?? 0)
        guard options.contains(.shouldResume) else { return }
        DispatchQueue.main.async { [weak self] in
            guard let self, !self.stopped, self.wantsPlay else { return }
            try? AVAudioSession.sharedInstance().setActive(true)
            self.player.play()
        }
    }

    /// The error's kind and number only: its text can hold the address.
    private static func describe(_ error: Error?, _ item: AVPlayerItem?) -> String {
        let log = item?.errorLog()?.events.last.map { ", log \($0.errorDomain) \($0.errorStatusCode)" } ?? ""
        guard let e = error as NSError? else { return tr("unknown error") + log }
        let under = (e.userInfo[NSUnderlyingErrorKey] as? NSError).map { ", \($0.domain) \($0.code)" } ?? ""
        return "\(e.domain) \(e.code)\(under)\(log)"
    }
}
