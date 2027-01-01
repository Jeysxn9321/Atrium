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
        guard let lang = t.language, !lang.isEmpty, !name.contains("[") else { return name.isEmpty ? tr("Track") : name }
        return name.isEmpty ? "[\(lang)]" : "\(name) [\(lang)]"
    }
    private static func numbers(_ count: Int) -> [NSNumber] { [-1] + (0..<count).map { NSNumber(value: $0) } }

    var audioTrackNames: [String] { [tr("Off")] + audioTracks.map(Self.label) }
    var audioTrackIndexes: [NSNumber] { Self.numbers(audioTracks.count) }
    var currentAudioTrackIndex: Int32 {
        get { Int32(audioTracks.firstIndex { $0.isSelected } ?? -1) }
        set {
            let tracks = audioTracks
            if tracks.indices.contains(Int(newValue)) { tracks[Int(newValue)].isSelectedExclusively = true } else { deselectAllAudioTracks() }
        }
    }

    var videoSubTitlesNames: [String] { [tr("Off")] + textTracks.map(Self.label) }
    var videoSubTitlesIndexes: [NSNumber] { Self.numbers(textTracks.count) }
    var currentVideoSubTitleIndex: Int32 {
        get { Int32(textTracks.firstIndex { $0.isSelected } ?? -1) }
        set {
            let tracks = textTracks
            if tracks.indices.contains(Int(newValue)) { tracks[Int(newValue)].isSelectedExclusively = true } else { deselectAllTextTracks() }
        }
    }
}

/// What VLC draws into, with the iPhone's own Picture in Picture. This one owns the system window itself, so the window
/// stays open from one channel to the next. (VLC leaves subtitles out of it: films use FilmPictureView.)
class PictureView: UIView, AVPictureInPictureControllerDelegate, AVPictureInPictureSampleBufferPlaybackDelegate {
    var playerNow: () -> VLCMediaPlayer? = { nil }
    var live = true
    /// May the small window open now (not while the picture is on a TV; with two channels, only the one with the sound).
    var allowed = true { didSet { if allowed != oldValue { applyRules() } } }
    /// The small window opened (true) or closed (false).
    var onChange: ((Bool) -> Void)?
    fileprivate(set) var isFloating = false
    private var own: AVPictureInPictureController?
    private var asked = false   // the button was tapped and the window has not opened yet

    static var supported: Bool { AVPictureInPictureController.isPictureInPictureSupported() }

    fileprivate var system: AVPictureInPictureController? { own }
    var canFloat: Bool { allowed && (isFloating || system?.isPictureInPicturePossible == true) }

    /// For the tests' messages.
    var state: String {
        guard let s = system else { return "no window" }
        return "possible \(s.isPictureInPicturePossible) active \(s.isPictureInPictureActive) suspended \(s.isPictureInPictureSuspended)"
    }

    func toggle() {
        if isFloating { system?.stopPictureInPicture() } else { asked = true; open(tries: 3) }
    }
    /// iOS lets a request go unanswered when it comes as soon as the window is possible: it is asked again.
    private func open(tries: Int) {
        guard asked, allowed, !isFloating, tries > 0, let s = system else { return }
        if !s.isPictureInPictureActive { s.startPictureInPicture() }
        DispatchQueue.main.asyncAfter(deadline: .now() + 2) { [weak self] in self?.open(tries: tries - 1) }
    }
    func stopFloating() {
        if isFloating { system?.stopPictureInPicture() }
    }
    /// The player paused, went on, or jumped: the small window shows it.
    func refresh() { system?.invalidatePlaybackState() }

    /// Twice a second: VLC draws every channel in a new layer, and the window goes on in the new one.
    func follow() {
        guard Self.supported, let layer = Self.pictureLayer(in: self), layer !== own?.contentSource?.sampleBufferDisplayLayer else { return }
        let source = AVPictureInPictureController.ContentSource(sampleBufferDisplayLayer: layer, playbackDelegate: self)
        if let own {
            own.contentSource = source
        } else {
            let c = AVPictureInPictureController(contentSource: source)
            c.delegate = self
            own = c
        }
        applyRules()
    }
    private static func pictureLayer(in view: UIView) -> AVSampleBufferDisplayLayer? {
        for v in view.subviews.reversed() {
            if let l = v.layer as? AVSampleBufferDisplayLayer { return l }
            if let l = pictureLayer(in: v) { return l }
        }
        return nil
    }

    /// Another film or channel is about to take this view.
    func mediaWillChange() {}

    /// Before the player is let go: the window closes and asks nothing more.
    func detach() {
        own?.stopPictureInPicture()
        own?.contentSource = nil
        own = nil
        closed()
    }
    fileprivate func closed() {
        guard isFloating else { return }
        isFloating = false
        onChange?(false)
    }
    fileprivate func opened() {
        asked = false
        guard !isFloating else { return }
        isFloating = true
        onChange?(true)
    }

    fileprivate func applyRules() {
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

    // MARK: asked by the system window

    func pictureInPictureControllerWillStartPictureInPicture(_ c: AVPictureInPictureController) { c.invalidatePlaybackState() }
    func pictureInPictureController(_ c: AVPictureInPictureController, failedToStartPictureInPictureWithError error: any Error) {
        NSLog("Picture in Picture did not open: %@", String(describing: error))
    }
    func pictureInPictureControllerDidStartPictureInPicture(_ c: AVPictureInPictureController) { if c === own { opened() } }
    func pictureInPictureControllerDidStopPictureInPicture(_ c: AVPictureInPictureController) { if c === own { closed() } }
    func pictureInPictureController(_ c: AVPictureInPictureController, restoreUserInterfaceForPictureInPictureStopWithCompletionHandler done: @escaping (Bool) -> Void) { done(true) }
    func pictureInPictureController(_ c: AVPictureInPictureController, setPlaying playing: Bool) { if playing { play() } else { pause() } }
    func pictureInPictureControllerTimeRangeForPlayback(_ c: AVPictureInPictureController) -> CMTimeRange { CMTimeRange(start: .negativeInfinity, duration: .positiveInfinity) }
    func pictureInPictureControllerIsPlaybackPaused(_ c: AVPictureInPictureController) -> Bool { !isMediaPlaying() }
    func pictureInPictureController(_ c: AVPictureInPictureController, didTransitionToRenderSize size: CMVideoDimensions) {}
    func pictureInPictureController(_ c: AVPictureInPictureController, skipByInterval interval: CMTime, completion done: @escaping () -> Void) { done() }

    @objc func play() { playerNow()?.play(); refreshSoon() }
    @objc func pause() { playerNow()?.pause(); refreshSoon() }
    @objc func isMediaPlaying() -> Bool { playerNow()?.isPlaying ?? false }

    private func refreshSoon() {
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) { [weak self] in self?.refresh() }
    }
}

/// Films and episodes: VLC itself opens the system window, with the subtitles in it, and asks this view to play, pause and skip.
final class FilmPictureView: PictureView, VLCPictureInPictureDrawable, VLCPictureInPictureMediaControlling {
    private var control: VLCPictureInPictureWindowControlling?

    override init(frame: CGRect) {
        super.init(frame: frame)
        live = false
    }
    required init?(coder: NSCoder) { fatalError("not used") }

    override fileprivate var system: AVPictureInPictureController? {
        guard let object = control as? NSObject, object.responds(to: NSSelectorFromString("avPipController")) else { return nil }
        return object.value(forKey: "avPipController") as? AVPictureInPictureController
    }
    override func follow() {}
    override func refresh() { control?.invalidatePlaybackState() }
    override func mediaWillChange() { detach() }   // iOS must not ask a window whose picture VLC takes down
    override func detach() {
        let s = system
        control?.stateChangeEventHandler = nil
        s?.stopPictureInPicture()
        s?.contentSource = nil
        control = nil
        closed()
    }

    func mediaController() -> (any VLCPictureInPictureMediaControlling)! { self }

    func pictureInPictureReady() -> (((any VLCPictureInPictureWindowControlling)?) -> Void)! {
        return { [weak self] ready in
            // at once when VLC calls on the main queue (it does): no moment where a window exists that detach() cannot see
            let take = {
                guard let self, let ready else { return }
                self.control = ready
                self.applyRules()
                ready.stateChangeEventHandler = { [weak self] open in
                    DispatchQueue.main.async { if open { self?.opened() } else { self?.closed() } }
                }
            }
            if Thread.isMainThread { take() } else { DispatchQueue.main.async(execute: take) }
        }
    }

    func seek(by offset: Int64, completion: (() -> Void)!) {
        if let p = playerNow() {
            if offset < 0 { p.jumpBackward(Double(-offset) / 1000) } else { p.jumpForward(Double(offset) / 1000) }
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) { [weak self] in
            completion?()
            self?.refresh()
        }
    }
    func mediaLength() -> Int64 { Int64(playerNow()?.media?.length.intValue ?? 0) }
    func mediaTime() -> Int64 { Int64(playerNow()?.time.intValue ?? 0) }
    func isMediaSeekable() -> Bool { true }
}
