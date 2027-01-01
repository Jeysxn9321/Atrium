import UIKit
import AVKit
import VLCKit

/// What both players need around VLC 4: making a player, letting one go, and the track lists.
enum VLCEngine {
    private static let prepared: Void = {
        VLCLibrary.sharedEventsConfiguration = VLCEventsLegacyConfiguration()   // events arrive on the main queue
    }()

    static func makePlayer() -> VLCMediaPlayer {
        _ = prepared
        let p = VLCMediaPlayer()
        p.timeChangeUpdateInterval = 0.25   // how fresh `time` is (1 s otherwise)
        return p
    }

    /// Stops a player and lets it go once it has really stopped: VLC 4 stops in the background, and releasing a player
    /// that is still reading would freeze the screen. `done` runs (main queue) when it is gone, or after 5 s.
    static func retire(_ player: VLCMediaPlayer, done: @escaping () -> Void = {}) {
        RetiringPlayer.start(player, done: done)
    }
}

private final class RetiringPlayer: NSObject, VLCMediaPlayerDelegate {
    private static var waiting: Set<RetiringPlayer> = []
    private var player: VLCMediaPlayer?
    private var done: (() -> Void)?

    static func start(_ player: VLCMediaPlayer, done: @escaping () -> Void) {
        let r = RetiringPlayer()
        r.player = player
        r.done = done
        waiting.insert(r)
        player.delegate = r
        DispatchQueue.global().async {
            let d = player.drawable
            player.drawable = d   // waits for a play() still in VLC's queue, which would come after the stop
            player.stop()
        }
        // a player that never opened anything says nothing when it is stopped
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) {
            if r.player?.state == .stopped { r.finish() }
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + 5) { r.report() }
    }

    func mediaPlayerStateChanged(_ newState: VLCMediaPlayerState) {
        if newState == .stopped { finish() }
    }

    private func report() {
        let d = done
        done = nil
        d?()
    }

    private func finish() {
        guard let p = player else { return }
        p.delegate = nil
        p.drawable = nil
        let held = Unmanaged.passRetained(p)
        player = nil
        DispatchQueue.global().asyncAfter(deadline: .now() + 0.3) { held.release() }   // never the last one on the main thread
        report()
        Self.waiting.remove(self)
    }
}

/// The track lists as names and numbers, "Off" (-1) first.
extension VLCMediaPlayer {
    private static func label(_ t: VLCMediaPlayer.Track) -> String {
        // VLC writes some languages twice, "[Spanish; Castilian]": the first is enough
        let name = t.trackName.replacingOccurrences(of: ";[^\\]]*(?=\\]$)", with: "", options: .regularExpression)
        guard let lang = t.language, !lang.isEmpty, !name.contains("[") else { return name.isEmpty ? "Track" : name }
        return name.isEmpty ? "[\(lang)]" : "\(name) [\(lang)]"
    }
    private static func numbers(_ count: Int) -> [NSNumber] { [-1] + (0..<count).map { NSNumber(value: $0) } }

    var audioTrackNames: [String] { ["Off"] + audioTracks.map(Self.label) }
    var audioTrackIndexes: [NSNumber] { Self.numbers(audioTracks.count) }
    var currentAudioTrackIndex: Int32 {
        get { Int32(audioTracks.firstIndex { $0.isSelected } ?? -1) }
        set {
            let tracks = audioTracks
            if tracks.indices.contains(Int(newValue)) { tracks[Int(newValue)].isSelectedExclusively = true } else { deselectAllAudioTracks() }
        }
    }

    var videoSubTitlesNames: [String] { ["Off"] + textTracks.map(Self.label) }
    var videoSubTitlesIndexes: [NSNumber] { Self.numbers(textTracks.count) }
    var currentVideoSubTitleIndex: Int32 {
        get { Int32(textTracks.firstIndex { $0.isSelected } ?? -1) }
        set {
            let tracks = textTracks
            if tracks.indices.contains(Int(newValue)) { tracks[Int(newValue)].isSelectedExclusively = true } else { deselectAllTextTracks() }
        }
    }
}

/// What VLC draws into, and the iPhone's own Picture in Picture for it: VLC opens the system window (subtitles
/// included) and asks this view to play, pause and skip.
final class PictureView: UIView, VLCPictureInPictureDrawable, VLCPictureInPictureMediaControlling {
    var playerNow: () -> VLCMediaPlayer? = { nil }
    var live = false
    /// May the small window open now (not while the picture is on a TV; with two channels, only the one with the sound).
    var allowed = true { didSet { if allowed != oldValue { applyRules() } } }
    /// The small window opened (true) or closed (false).
    var onChange: ((Bool) -> Void)?
    private(set) var isFloating = false
    private var control: VLCPictureInPictureWindowControlling?

    static var supported: Bool { AVPictureInPictureController.isPictureInPictureSupported() }

    private var system: AVPictureInPictureController? {
        guard let object = control as? NSObject, object.responds(to: NSSelectorFromString("avPipController")) else { return nil }
        return object.value(forKey: "avPipController") as? AVPictureInPictureController
    }
    var canFloat: Bool { allowed && (isFloating || system?.isPictureInPicturePossible == true) }

    func toggle() {
        if isFloating { control?.stopPictureInPicture() } else if allowed { control?.startPictureInPicture() }
    }
    func stopFloating() {
        if isFloating { control?.stopPictureInPicture() }
    }
    /// The player paused, went on, or jumped: the small window shows it.
    func refresh() { control?.invalidatePlaybackState() }
    /// Before the player is let go: the window must not ask a player that is gone.
    func detach() {
        let s = system
        control?.stateChangeEventHandler = nil
        s?.stopPictureInPicture()
        s?.contentSource = nil
        control = nil
        if isFloating {
            isFloating = false
            onChange?(false)
        }
    }

    private func applyRules() {
        system?.canStartPictureInPictureAutomaticallyFromInline = allowed   // leaving the app opens it by itself
        system?.requiresLinearPlayback = live
        if !allowed { stopFloating() }
    }

    // VLC puts its picture in at the size this view had: it always fills it.
    override func layoutSubviews() {
        super.layoutSubviews()
        for v in subviews where v.frame != bounds { v.frame = bounds }
    }
    override func didAddSubview(_ subview: UIView) {
        super.didAddSubview(subview)
        setNeedsLayout()
    }

    // MARK: asked by VLC

    func mediaController() -> (any VLCPictureInPictureMediaControlling)! { self }

    func pictureInPictureReady() -> (((any VLCPictureInPictureWindowControlling)?) -> Void)! {
        return { [weak self] ready in
            // at once when VLC calls on the main queue (it does): no moment where a window exists that detach() cannot see
            let take = {
                guard let self, let ready else { return }
                self.control = ready
                self.applyRules()
                ready.stateChangeEventHandler = { [weak self] open in
                    DispatchQueue.main.async {
                        guard let self, self.isFloating != open else { return }
                        self.isFloating = open
                        self.onChange?(open)
                    }
                }
            }
            if Thread.isMainThread { take() } else { DispatchQueue.main.async(execute: take) }
        }
    }

    func play() { playerNow()?.play(); refreshSoon() }
    func pause() { playerNow()?.pause(); refreshSoon() }
    func seek(by offset: Int64, completion: (() -> Void)!) {
        if !live, let p = playerNow() {
            if offset < 0 { p.jumpBackward(Double(-offset) / 1000) } else { p.jumpForward(Double(offset) / 1000) }
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) { [weak self] in
            completion?()
            self?.refresh()
        }
    }
    func mediaLength() -> Int64 { live ? 0 : Int64(playerNow()?.media?.length.intValue ?? 0) }
    func mediaTime() -> Int64 { Int64(playerNow()?.time.intValue ?? 0) }
    func isMediaSeekable() -> Bool { !live }
    func isMediaPlaying() -> Bool { playerNow()?.isPlaying ?? false }

    private func refreshSoon() {
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) { [weak self] in self?.refresh() }
    }
}
