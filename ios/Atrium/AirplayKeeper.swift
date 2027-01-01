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
        load()
    }

    /// Where the film is; nil while it is being reopened.
    var position: Double? {
        guard !live, !pending, !seeking else { return nil }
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

    private func load() {
        let item = AVPlayerItem(url: url)
        status?.invalidate()
        status = item.observe(\.status, options: [.new]) { [weak self] observed, _ in
            guard observed.status == .failed else { return }
            let why = Self.describe(observed.error)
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
    }

    /// Twice a second.
    func tick() {
        guard !stopped, !pending else { return }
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
            if wantsPlay, let w = waitingSince, Date().timeIntervalSince(w) > limit { recover("the stream stopped arriving") }
        default:
            playingSince = nil
            waitingSince = nil
        }
    }

    /// Opens the address again, a little later each time.
    func recover(_ why: String) {
        guard !stopped, !pending else { return }
        playingSince = nil
        // never played at all: one more try, then it is not a stream AirPlay can play
        guard tries < (everPlayed ? Self.delays.count : 1) else {
            stop()
            gaveUp?(why)
            return
        }
        pending = true
        let delay = Self.delays[tries]
        tries += 1
        NSLog("AirPlay: reconnecting (%d): %@", tries, why)
        DispatchQueue.main.asyncAfter(deadline: .now() + delay) { [weak self] in
            guard let self, !self.stopped else { return }
            self.pending = false
            self.reconnections += 1
            try? AVAudioSession.sharedInstance().setActive(true)
            self.load()
            if self.wantsPlay { self.player.play() }
        }
    }

    @objc private func itemEnded(_ n: Notification) {
        let item = n.object as? AVPlayerItem
        DispatchQueue.main.async { [weak self] in
            guard let self, !self.stopped, item === self.player.currentItem, item != nil else { return }
            if self.live { self.recover("the channel's stream ended"); return }
            self.ended?()
        }
    }

    @objc private func itemBroke(_ n: Notification) {
        let item = n.object as? AVPlayerItem
        let why = Self.describe(n.userInfo?[AVPlayerItemFailedToPlayToEndTimeErrorKey] as? Error)
        DispatchQueue.main.async { [weak self] in
            guard let self, item === self.player.currentItem, item != nil else { return }
            self.recover(why)
        }
    }

    @objc private func rateChanged(_ n: Notification) {
        let reason = n.userInfo?[AVPlayer.rateDidChangeReasonKey] as? AVPlayer.RateDidChangeReason
        DispatchQueue.main.async { [weak self] in
            guard let self, !self.stopped, !self.pending else { return }
            if reason == .setRateCalled {
                self.wantsPlay = self.player.rate > 0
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
    private static func describe(_ error: Error?) -> String {
        guard let e = error as NSError? else { return "unknown error" }
        let under = (e.userInfo[NSUnderlyingErrorKey] as? NSError).map { ", \($0.domain) \($0.code)" } ?? ""
        return "\(e.domain) \(e.code)\(under)"
    }
}
