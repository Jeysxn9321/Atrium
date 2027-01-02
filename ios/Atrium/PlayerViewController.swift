import UIKit
import AVFoundation
import MediaPlayer
import AVKit
import VLCKit

/// Plays one video with VLC's engine: every format, every sound track. It starts on the English sound track (or the
/// language it is told), keeps the screen awake, and tells the page where you are every 20 seconds so Stremio's
/// "Continue watching" follows you to every device. The TV button casts it (Chromecast, AirPlay, second screen).
final class PlayerViewController: UIViewController, VLCMediaPlayerDelegate, UIGestureRecognizerDelegate {
    var onProgress: ((Double, Double, Bool) -> Void)?   // position and length in seconds, and whether it ended
    var onClose: (() -> Void)?
    var onState: ((Bool, Double, Double) -> Void)?      // playing or paused, at this position of this length
    var onNextSoon: ((String) -> Void)?                // about 90 s are left of the episode with this key
    var onSwitched: ((String, URL, String) -> Void)?   // now playing the next one: its key, address and title

    // these change when the next episode takes over this screen
    private var url: URL
    private var titleText: String
    private let startAt: Double
    private var language: String

    private var player = VLCEngine.makePlayer()   // a fresh one each time the picture moves to or from a TV
    private let videoView = UIView()
    private let renderView = FilmPictureView()       // what VLC draws into: in videoView, or on the TV's own window

    // Play on TV
    private var airURL: URL?                // an MP4 of the same title, for AirPlay. Never logged.
    private let tvButton = UIButton(type: .system)
    private let tableTVButton = UIButton(type: .system)
    private var discoverers: [VLCRendererDiscoverer] = []
    private var renderers: [VLCRendererItem] = []
    private var renderer: VLCRendererItem?  // the Chromecast in use, for a downloaded file: VLC sends it from the phone
    private let castBrowser = CastBrowser()
    private var castDevices: [CastDevice] = []
    private var castDevice: CastDevice?     // the Chromecast in use, for a stream: the television fetches it by itself
    private var cast: CastSession?
    private var castPlaying = false
    var castItems: [CastItem] = []          // the versions a television is likely to play, best first
    private var tvSheet: UIAlertController?
    private weak var tvSource: UIView?
    private var sheetRefresh: DispatchWorkItem?
    private var switching = false           // between two players: a stop must not close the screen
    private var switchGeneration = 0
    private var switchedAt = Date.distantPast
    private var switchBaseline: Double?
    private var resumeFloor = 0.0
    private var everStarted = false
    private var knownLength = 0.0
    private var notice = ""
    private var noticeUntil = Date.distantPast
    private var externalWindow: UIWindow?
    private var displayRegistration: AnyObject?   // iOS 27: a UISceneAccessoryRegistration
    private var airplayHost: AVPlayerViewController?
    private var airplayShown = false
    private var airplayKeeper: AirplayKeeper?
    private let controls = UIView()
    private let titleLabel = UILabel()
    private let messageLabel = UILabel()
    private let closeButton = UIButton(type: .system)
    private let audioButton = UIButton(type: .system)
    private let subtitleButton = UIButton(type: .system)
    private let fitButton = UIButton(type: .system)
    private let speedButton = UIButton(type: .system)
    private let tableModeButton = UIButton(type: .system)
    private let tablePanel = UIView()
    private let tableAudioButton = UIButton(type: .system)
    private let tableSubtitleButton = UIButton(type: .system)
    private let tableSpeedButton = UIButton(type: .system)
    private let tableFitButton = UIButton(type: .system)
    private let tableBrightness = UISlider()
    private let tableVolume = MPVolumeView()
    private var tableScrollView: UIScrollView?
    private let tablePlay = UIButton(type: .system)
    private let tableProgress = UISlider()
    private let tableElapsed = UILabel()
    private let tableRemaining = UILabel()
    private var videoBottomConstraint: NSLayoutConstraint!
    private var videoTableHeightConstraint: NSLayoutConstraint!
    private var tablePanelTopConstraint: NSLayoutConstraint!
    private var tablePanelBottomConstraint: NSLayoutConstraint!
    private var tabletopMode = false
    private var hingeIsAvailable = false
    private var hingeIsPartiallyOpen = false
    private var hingeRecheck: DispatchWorkItem?
    private let gestureHint = UILabel()
    private let playButton = UIButton(type: .system)
    private let backButton = UIButton(type: .system)
    private let forwardButton = UIButton(type: .system)
    private let slider = UISlider()
    private let elapsedLabel = UILabel()
    private let remainingLabel = UILabel()

    private var ticker: Timer?
    private var hideWork: DispatchWorkItem?
    private var scrubbing = false
    private var started = false
    private var pickedAudio = false
    private var closing = false
    private var lastSent = Date.distantPast
    // Fit (the whole picture, subtitles never cut) unless the person chose Fill on this screen shape:
    // the Duo's outer and inner screens, upright or sideways, and tabletop each remember their own choice.
    private var fillChoices: [String: Bool] = (UserDefaults.standard.dictionary(forKey: "atrium.player.fill") as? [String: Bool]) ?? [:]
    private var shownFill: Bool?
    private var screenShape: String {
        if tabletopMode { return "tabletop" }
        let s = videoView.bounds.size
        guard s.width > 0, s.height > 0 else { return "landscape" }
        let r = s.width / s.height
        return r < 1 ? "portrait" : (r >= 1.95 ? "wide" : "landscape")
    }
    private var fill: Bool { fillChoices[screenShape] ?? false }
    private var remoteTargets: [(MPRemoteCommand, Any)] = []
    private var subtitleRel = 16    // VLC's relative subtitle size: 16 is normal, a bigger number is smaller text
    private var nowPlayingAt = Date.distantPast
    private var shownFit: VLCMediaPlayer.VideoFitMode?
    private var begun = false              // VLC opened what it was last given: until then a "stopped" belongs to what played before
    private var resumeAt = 0.0             // where the film goes on, until VLC has been told
    private var resumeRetried = false
    private var failed = false             // an error is followed by a "stopped", which is not the end
    // Other versions of the same title, best first: taken up one after the other when one does not play.
    var spares: [SpareVersion] = []
    private var versionIndex = 0           // 0: the one chosen on the page, then the spares in their order
    private var deadVersions: [Int] = []   // told to the page once another one plays (the network was fine then)
    private var triedAgain = false         // one that stopped half-way is opened again once, before another is taken
    var onDeadVersions: ((String, [Int]) -> Void)?
    private var subtitlesWanted = false    // VLC turns on a file's default subtitles by itself: off unless asked for

    // Picture in Picture and narrow windows (Split View)
    private let pipButton = UIButton(type: .system)
    private var pipBeside: [NSLayoutConstraint] = []
    private var pipBelow: [NSLayoutConstraint] = []
    private var rowSizes: [NSLayoutConstraint] = []
    private var heldInBackground = false   // the small window was closed away from the app: nothing plays until it is back
    private var lastPos = 0.0
    private var startedAt = Date.distantPast
    private let playbackRates: [Float] = [0.75, 1, 1.25, 1.5, 2]
    private var playbackRateIndex = 1
    private var brightnessAtPanStart: CGFloat = 0

    // Subtitle sync and sleep timer (PlayerExtras.swift)
    private let syncPanel = SubtitleSyncPanel()
    private var syncTop: NSLayoutConstraint!
    private var subtitleDelay = 0.0       // seconds, remembered for each title and episode
    private var sleep = SleepTimer()
    private let sleepMoon = UIImageView()
    private let tableSleepMoon = UIImageView()
    private var sleepNote: UILabel?

    // Subtitles to turn on, in order of preference (a Spanish series: ["eng", "fre"]); empty = off.
    private var subtitleLanguages: [String] = []
    private var pickedSubs = false

    // The next episode: the page hands it over near the end, the offer shows in the last 10 seconds.
    var itemKey = ""                  // the page's id of what plays; empty with an older page: nothing is asked

    // Intro, recap and credits, from the file's own chapter names.
    var autoSkip = false
    private let skipButton = UIButton(type: .system)
    private var segments: [SkipSegment] = []
    private var chaptersRead = false
    private var skipping: SkipSegment?          // the intro or recap we are inside
    private var skipSince = Date.distantPast
    private var autoSkipped: [Double] = []      // once each: going back shows it again without jumping
    private var upcoming: NextEpisode?
    private var askedNext = false
    private var nextDismissed = false
    private var nextAfterEnd = false  // the episode is over and the offer is what is left
    private var nextLeft = 0
    private var nextTimer: Timer?
    private var swappedAt = Date.distantPast
    private let nextBox = UIView()
    private let nextRing = CountdownRing()
    private let nextCount = UILabel()
    private let nextName = UILabel()
    private let tableTitle = UILabel()

    init(url: URL, title: String, start: Double, audioLanguage: String, subtitleLanguages: [String] = [], airURL: URL? = nil) {
        self.airURL = airURL
        self.subtitleLanguages = subtitleLanguages.map { $0.lowercased() }.filter { !$0.isEmpty }
        self.url = url
        self.titleText = title
        self.startAt = start
        self.language = audioLanguage.lowercased()
        super.init(nibName: nil, bundle: nil)
    }
    required init?(coder: NSCoder) { fatalError("not used") }

    override var prefersStatusBarHidden: Bool { true }
    override var prefersHomeIndicatorAutoHidden: Bool { true }
    // iPhone Duo inner displays do not obey a fixed orientation. Adapt to the current
    // window instead of locking it to landscape, and keep portrait available for folding.
    override var supportedInterfaceOrientations: UIInterfaceOrientationMask { .allButUpsideDown }
    override var preferredInterfaceOrientationForPresentation: UIInterfaceOrientation { .landscapeRight }

    override func viewDidAppear(_ animated: Bool) {
        super.viewDidAppear(animated)
        requestOuterDisplayLandscapeIfNeeded()
        applyFill(force: true)
        endAirplay()   // back from the AirPlay screen
    }

    override func viewDidLayoutSubviews() {
        super.viewDidLayoutSubviews()
        // Recalculate after any fold, window resize, Split View or rotation.
        layoutTopRow()
        titleLabel.isHidden = view.bounds.width < 540
        if tabletopMode { controls.alpha = 0; controls.isUserInteractionEnabled = false }
        applyFill()
        layoutSyncPanel()
        if shownFill != fill { updateFitIcons() }
        if hingeIsAvailable { updateAutomaticTabletop() }
    }

    /// The app has the whole screen: no Split View and no small window.
    private var fillsTheScreen: Bool {
        guard let window = view.window, let screen = window.windowScene?.screen else { return true }
        let a = window.bounds.size, b = screen.bounds.size
        return abs(max(a.width, a.height) - max(b.width, b.height)) < 2 && abs(min(a.width, a.height) - min(b.width, b.height)) < 2
    }

    /// In a narrow window the Picture in Picture button moves under the close button, and the top buttons sit closer.
    private func layoutTopRow() {
        guard !rowSizes.isEmpty else { return }
        let width = view.bounds.width
        let size: CGFloat = width < 380 ? 36 : 44
        if rowSizes[0].constant != size { rowSizes.forEach { $0.constant = size } }
        let below = width < 540
        if below == pipBelow[0].isActive { return }
        NSLayoutConstraint.deactivate(below ? pipBeside : pipBelow)
        NSLayoutConstraint.activate(below ? pipBelow : pipBeside)
    }

    private func requestOuterDisplayLandscapeIfNeeded() {
        // For the compact outer display, landscape is more comfortable for video.
        // The inner display should resize naturally, without a forced orientation.
        guard traitCollection.horizontalSizeClass == .compact,
              view.bounds.height > view.bounds.width, fillsTheScreen else { return }   // never in Split View
        if #available(iOS 16.0, *) {
            view.window?.windowScene?.requestGeometryUpdate(.iOS(interfaceOrientations: .landscape)) { error in
                NSLog("Atrium outer display orientation: %@", error.localizedDescription)
            }
        } else {
            UIViewController.attemptRotationToDeviceOrientation()
        }
    }

    // MARK: setup

    override func loadView() {
        view = TapView()
    }

    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = .black
        try? AVAudioSession.sharedInstance().setCategory(.playback, mode: .moviePlayback)
        try? AVAudioSession.sharedInstance().setActive(true)

        videoView.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(videoView)
        controls.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(controls)
        videoBottomConstraint = videoView.bottomAnchor.constraint(equalTo: view.bottomAnchor)
        videoTableHeightConstraint = videoView.heightAnchor.constraint(equalTo: view.heightAnchor, multiplier: 0.5)
        NSLayoutConstraint.activate([
            videoView.topAnchor.constraint(equalTo: view.topAnchor), videoBottomConstraint,
            videoView.leadingAnchor.constraint(equalTo: view.leadingAnchor), videoView.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            controls.topAnchor.constraint(equalTo: view.topAnchor), controls.bottomAnchor.constraint(equalTo: view.bottomAnchor),
            controls.leadingAnchor.constraint(equalTo: view.leadingAnchor), controls.trailingAnchor.constraint(equalTo: view.trailingAnchor),
        ])
        buildControls()
        buildNextBox()
        buildSkipButton()
        buildTabletopControls()
        configureTabletopShortcut()
        installAutomaticTabletopDetection()
        buildSyncPanel()
        buildSleepMenu()
        Haptics.attach(to: view)
        subtitleDelay = SubtitleSync.saved(for: itemKey)

        // One tap shows the controls, the next tap hides them, at once. The tap is read from the touches themselves
        // (TapView), not from a tap recognizer: on the iPhone Duo a recognizer on this screen often never fired.
        (view as? TapView)?.onTap = { [weak self] _ in
            guard let self else { return }
            if self.syncPanel.isHidden { self.toggleControls() } else { self.closeSyncPanel() }   // a tap closes the panel first
        }
        // a quick double tap on the left or right still jumps 10 s
        let double = UITapGestureRecognizer(target: self, action: #selector(doubleTapped(_:)))
        double.numberOfTapsRequired = 2
        double.delaysTouchesEnded = false
        double.cancelsTouchesInView = false
        double.delegate = self
        view.addGestureRecognizer(double)
        // A vertical swipe on the left adjusts screen brightness.
        // A horizontal swipe scrubs relative to the current playback position.
        let pan = UIPanGestureRecognizer(target: self, action: #selector(videoPan(_:)))
        pan.maximumNumberOfTouches = 1
        pan.cancelsTouchesInView = false
        pan.delegate = self
        view.addGestureRecognizer(pan)
        // the picture takes no touches: VLC's own recognizer on the view it draws into must not swallow a tap
        videoView.isUserInteractionEnabled = false

        renderView.frame = videoView.bounds
        renderView.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        renderView.isUserInteractionEnabled = false
        videoView.addSubview(renderView)
        lastPos = max(0, startAt)
        startPlayer()
        UIApplication.shared.isIdleTimerDisabled = true
        setupPip()

        ticker = Timer.scheduledTimer(withTimeInterval: 0.5, repeats: true) { [weak self] _ in self?.tick() }
        setupRemoteCommands()
        updateFitIcons()
        showControls()
        NotificationCenter.default.addObserver(self, selector: #selector(externalScreenChanged),
                                               name: ExternalSceneDelegate.changed, object: nil)
        registerExternalDisplay()
        updateExternalScreen()
    }

    private func symbol(_ name: String, _ size: CGFloat = 22) -> UIImage? {
        UIImage(systemName: name, withConfiguration: UIImage.SymbolConfiguration(pointSize: size, weight: .semibold))
    }

    private func buildControls() {
        let shade = UIView()
        shade.translatesAutoresizingMaskIntoConstraints = false
        shade.backgroundColor = UIColor.black.withAlphaComponent(0.35)
        shade.isUserInteractionEnabled = false
        controls.addSubview(shade)
        NSLayoutConstraint.activate([
            shade.topAnchor.constraint(equalTo: controls.topAnchor), shade.bottomAnchor.constraint(equalTo: controls.bottomAnchor),
            shade.leadingAnchor.constraint(equalTo: controls.leadingAnchor), shade.trailingAnchor.constraint(equalTo: controls.trailingAnchor),
        ])

        for b in [closeButton, tvButton, audioButton, subtitleButton, fitButton, speedButton, playButton, backButton, forwardButton] {
            b.translatesAutoresizingMaskIntoConstraints = false
            b.tintColor = .white
            controls.addSubview(b)
        }
        pipButton.translatesAutoresizingMaskIntoConstraints = false
        pipButton.tintColor = .white
        pipButton.setImage(AVPictureInPictureController.pictureInPictureButtonStartImage, for: .normal)
        pipButton.accessibilityLabel = tr("Picture in Picture")
        pipButton.isHidden = true
        pipButton.addTarget(self, action: #selector(pipTapped), for: .touchUpInside)
        controls.addSubview(pipButton)
        closeButton.setImage(symbol("xmark"), for: .normal)
        closeButton.accessibilityLabel = tr("Close")
        closeButton.addTarget(self, action: #selector(closeTapped), for: .touchUpInside)
        tvButton.setImage(symbol("tv"), for: .normal)
        tvButton.accessibilityLabel = tr("Play on TV")
        tvButton.addTarget(self, action: #selector(tvTapped(_:)), for: .touchUpInside)
        audioButton.setImage(symbol("waveform"), for: .normal)
        audioButton.showsMenuAsPrimaryAction = true
        subtitleButton.setImage(symbol("captions.bubble"), for: .normal)
        subtitleButton.showsMenuAsPrimaryAction = true
        fitButton.setImage(symbol("arrow.up.left.and.arrow.down.right"), for: .normal)
        fitButton.accessibilityLabel = tr("Toggle full screen video crop")
        fitButton.accessibilityHint = tr("Switch between filling the screen and showing the whole picture")
        fitButton.addTarget(self, action: #selector(fitTapped), for: .touchUpInside)
        speedButton.setTitle("1×", for: .normal)
        speedButton.titleLabel?.font = .systemFont(ofSize: 15, weight: .bold)
        speedButton.accessibilityLabel = tr("Playback speed")
        tableModeButton.setImage(symbol("rectangle.split.2x1"), for: .normal)
        tableModeButton.accessibilityLabel = tr("Tabletop mode")
        tableModeButton.addTarget(self, action: #selector(toggleTabletop), for: .touchUpInside)
        playButton.setImage(symbol("pause.fill", 40), for: .normal)
        playButton.addTarget(self, action: #selector(playTapped), for: .touchUpInside)
        backButton.setImage(symbol("gobackward.10", 30), for: .normal)
        backButton.addTarget(self, action: #selector(backTapped), for: .touchUpInside)
        forwardButton.setImage(symbol("goforward.10", 30), for: .normal)
        forwardButton.addTarget(self, action: #selector(forwardTapped), for: .touchUpInside)

        titleLabel.translatesAutoresizingMaskIntoConstraints = false
        titleLabel.text = titleText
        titleLabel.textColor = .white
        titleLabel.font = .systemFont(ofSize: 17, weight: .semibold)
        titleLabel.lineBreakMode = .byTruncatingTail
        controls.addSubview(titleLabel)

        messageLabel.translatesAutoresizingMaskIntoConstraints = false
        messageLabel.textColor = .white
        messageLabel.font = .systemFont(ofSize: 18, weight: .semibold)
        messageLabel.textAlignment = .center
        messageLabel.numberOfLines = 0
        messageLabel.text = tr("Loading…")
        view.addSubview(messageLabel)
        gestureHint.translatesAutoresizingMaskIntoConstraints = false
        gestureHint.textColor = .white
        gestureHint.backgroundColor = UIColor.black.withAlphaComponent(0.65)
        gestureHint.layer.cornerRadius = 12
        gestureHint.clipsToBounds = true
        gestureHint.textAlignment = .center
        gestureHint.font = .monospacedDigitSystemFont(ofSize: 16, weight: .semibold)
        gestureHint.isHidden = true
        gestureHint.isUserInteractionEnabled = false
        view.addSubview(gestureHint)

        for l in [elapsedLabel, remainingLabel] {
            l.translatesAutoresizingMaskIntoConstraints = false
            l.textColor = .white
            l.font = .monospacedDigitSystemFont(ofSize: 13, weight: .medium)
            l.text = "0:00"
            controls.addSubview(l)
        }
        remainingLabel.textAlignment = .right
        slider.translatesAutoresizingMaskIntoConstraints = false
        slider.minimumTrackTintColor = UIColor(red: 0.9, green: 0.04, blue: 0.08, alpha: 1)
        slider.addTarget(self, action: #selector(scrubStarted), for: .touchDown)
        slider.addTarget(self, action: #selector(scrubMoved), for: .valueChanged)
        slider.addTarget(self, action: #selector(scrubEnded), for: [.touchUpInside, .touchUpOutside, .touchCancel])
        controls.addSubview(slider)

        let g = controls.safeAreaLayoutGuide
        // gives way first: in a narrow window the (hidden) title must not squeeze the buttons
        let titleLead = titleLabel.leadingAnchor.constraint(equalTo: closeButton.trailingAnchor, constant: 56)
        titleLead.priority = .defaultLow
        pipBeside = [pipButton.centerYAnchor.constraint(equalTo: closeButton.centerYAnchor),
                     pipButton.leadingAnchor.constraint(equalTo: closeButton.trailingAnchor, constant: 4)]
        pipBelow = [pipButton.topAnchor.constraint(equalTo: closeButton.bottomAnchor, constant: 10),
                    pipButton.centerXAnchor.constraint(equalTo: closeButton.centerXAnchor)]
        NSLayoutConstraint.activate(pipBeside + [pipButton.widthAnchor.constraint(equalToConstant: 44), pipButton.heightAnchor.constraint(equalToConstant: 44)])
        rowSizes = [fitButton, speedButton, subtitleButton, audioButton, tvButton].map { $0.widthAnchor.constraint(equalToConstant: 44) }
        NSLayoutConstraint.activate(rowSizes)
        NSLayoutConstraint.activate([
            closeButton.topAnchor.constraint(equalTo: g.topAnchor, constant: 12), closeButton.leadingAnchor.constraint(equalTo: g.leadingAnchor, constant: 16),
            closeButton.widthAnchor.constraint(equalToConstant: 44), closeButton.heightAnchor.constraint(equalToConstant: 44),
            fitButton.centerYAnchor.constraint(equalTo: closeButton.centerYAnchor), fitButton.trailingAnchor.constraint(equalTo: g.trailingAnchor, constant: -16),
            fitButton.heightAnchor.constraint(equalToConstant: 44),
            speedButton.centerYAnchor.constraint(equalTo: closeButton.centerYAnchor), speedButton.trailingAnchor.constraint(equalTo: fitButton.leadingAnchor, constant: -4),
            speedButton.heightAnchor.constraint(equalToConstant: 44),
            subtitleButton.centerYAnchor.constraint(equalTo: closeButton.centerYAnchor), subtitleButton.trailingAnchor.constraint(equalTo: speedButton.leadingAnchor, constant: -4),
            subtitleButton.heightAnchor.constraint(equalToConstant: 44),
            audioButton.centerYAnchor.constraint(equalTo: closeButton.centerYAnchor), audioButton.trailingAnchor.constraint(equalTo: subtitleButton.leadingAnchor, constant: -4),
            audioButton.heightAnchor.constraint(equalToConstant: 44),
            titleLabel.centerYAnchor.constraint(equalTo: closeButton.centerYAnchor), titleLead,
            tvButton.centerYAnchor.constraint(equalTo: closeButton.centerYAnchor), tvButton.trailingAnchor.constraint(equalTo: audioButton.leadingAnchor, constant: -4),
            tvButton.heightAnchor.constraint(equalToConstant: 44),
            titleLabel.trailingAnchor.constraint(equalTo: tvButton.leadingAnchor, constant: -8),

            playButton.centerXAnchor.constraint(equalTo: controls.centerXAnchor), playButton.centerYAnchor.constraint(equalTo: controls.centerYAnchor),
            playButton.widthAnchor.constraint(equalToConstant: 72), playButton.heightAnchor.constraint(equalToConstant: 72),
            backButton.centerYAnchor.constraint(equalTo: playButton.centerYAnchor), backButton.trailingAnchor.constraint(equalTo: playButton.leadingAnchor, constant: -28),
            backButton.widthAnchor.constraint(equalToConstant: 56), backButton.heightAnchor.constraint(equalToConstant: 56),
            forwardButton.centerYAnchor.constraint(equalTo: playButton.centerYAnchor), forwardButton.leadingAnchor.constraint(equalTo: playButton.trailingAnchor, constant: 28),
            forwardButton.widthAnchor.constraint(equalToConstant: 56), forwardButton.heightAnchor.constraint(equalToConstant: 56),

            slider.leadingAnchor.constraint(equalTo: g.leadingAnchor, constant: 64), slider.trailingAnchor.constraint(equalTo: g.trailingAnchor, constant: -64),
            slider.bottomAnchor.constraint(equalTo: g.bottomAnchor, constant: -22),
            elapsedLabel.centerYAnchor.constraint(equalTo: slider.centerYAnchor), elapsedLabel.leadingAnchor.constraint(equalTo: g.leadingAnchor, constant: 16),
            elapsedLabel.widthAnchor.constraint(equalToConstant: 44),
            remainingLabel.centerYAnchor.constraint(equalTo: slider.centerYAnchor), remainingLabel.trailingAnchor.constraint(equalTo: g.trailingAnchor, constant: -16),
            remainingLabel.widthAnchor.constraint(equalToConstant: 48),

            messageLabel.centerXAnchor.constraint(equalTo: view.centerXAnchor), messageLabel.topAnchor.constraint(equalTo: playButton.bottomAnchor, constant: 24),
            messageLabel.leadingAnchor.constraint(greaterThanOrEqualTo: view.leadingAnchor, constant: 32), messageLabel.trailingAnchor.constraint(lessThanOrEqualTo: view.trailingAnchor, constant: -32),
            gestureHint.centerXAnchor.constraint(equalTo: view.centerXAnchor),
            gestureHint.centerYAnchor.constraint(equalTo: view.centerYAnchor),
            gestureHint.widthAnchor.constraint(greaterThanOrEqualToConstant: 120),
            gestureHint.heightAnchor.constraint(equalToConstant: 44),
        ])
        view.bringSubviewToFront(messageLabel)
    }

    // MARK: Atrium tabletop player
    private func configureTabletopShortcut() {
        // A persistent entry point, not part of the auto-hiding controls overlay.
        // Without hinge-angle access, the user must be able to reach this button.
        tableModeButton.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(tableModeButton)
        tableModeButton.backgroundColor = UIColor.black.withAlphaComponent(0.68)
        tableModeButton.layer.cornerRadius = 22
        tableModeButton.layer.borderColor = UIColor.white.withAlphaComponent(0.28).cgColor
        tableModeButton.layer.borderWidth = 1
        tableModeButton.accessibilityLabel = tr("Activate Atrium tabletop mode")
        let safe = view.safeAreaLayoutGuide
        NSLayoutConstraint.activate([
            tableModeButton.topAnchor.constraint(equalTo: safe.topAnchor, constant: 66),
            tableModeButton.trailingAnchor.constraint(equalTo: safe.trailingAnchor, constant: -16),
            tableModeButton.widthAnchor.constraint(equalToConstant: 48),
            tableModeButton.heightAnchor.constraint(equalToConstant: 44)
        ])
    }

    // MARK: iPhone Duo hinge-driven tabletop mode
    // iOS 27.1 exposes the live hinge through UIHingeInteraction. Use hinge
    // status for the posture and the active division region for fold direction.
    // A vertical book fold should NOT enter tabletop: only the horizontal
    // tabletop fold places the video above the lower interactive panel.
    private func installAutomaticTabletopDetection() {
        if #available(iOS 27.1, *) {
            let interaction = UIHingeInteraction { [weak self] _, update in
                guard let self else { return }
                guard let hinge = update.hinge else {
                    self.hingeIsAvailable = false
                    self.hingeIsPartiallyOpen = false
                    self.hingeRecheck?.cancel()
                    self.tableModeButton.isHidden = self.tabletopMode
                    return
                }
                self.hingeIsAvailable = true
                self.hingeIsPartiallyOpen = hinge.status == .partiallyOpen
                // On the iPhone Duo we don't display a redundant manual toggle
                // when the automatic hinge listener provides updates.
                self.tableModeButton.isHidden = true
                self.updateAutomaticTabletop()
                // Division geometry can update after the hinge callback.
                self.hingeRecheck?.cancel()
                let work = DispatchWorkItem { [weak self] in
                    self?.updateAutomaticTabletop()
                }
                self.hingeRecheck = work
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.2, execute: work)
            }
            view.addInteraction(interaction)
        }
    }

    private func updateAutomaticTabletop() {
        guard hingeIsAvailable, !closing else { return }
        if #available(iOS 27.1, *) {
            let divisions = view.reservedRegions(kind: .division)
            let horizontalFold = divisions.contains {
                $0.isActive && $0.frame.width > $0.frame.height &&
                $0.frame.width > view.bounds.width * 0.55
            }
            let shouldTabletop = hingeIsPartiallyOpen && horizontalFold
            if shouldTabletop != tabletopMode { setTabletop(shouldTabletop) }
        }
    }

    // Video is in the top half, our own controls in the bottom half.
    // This is a manual mode because public UIKit geometry does not expose a
    // dependable physical hinge angle. It is not VLC's built-in UI.
    private lazy var tabletopHaptic = UIImpactFeedbackGenerator(style: .light)

    @objc private func tabletopTouchDown(_ sender: UIButton) {
        // A subtle physical confirmation, synchronized with the visual press.
        tabletopHaptic.prepare()
        tabletopHaptic.impactOccurred(intensity: 0.85)
        UIView.animate(withDuration: 0.10, delay: 0, options: [.beginFromCurrentState, .allowUserInteraction]) {
            sender.backgroundColor = UIColor(red: 0.32, green: 0.40, blue: 0.54, alpha: 1)
            sender.layer.borderColor = UIColor.white.withAlphaComponent(0.48).cgColor
            sender.transform = CGAffineTransform(scaleX: 0.97, y: 0.97)
        }
    }

    @objc private func tabletopTouchUp(_ sender: UIButton) {
        // Let short taps remain visible before the tile gently fades back.
        UIView.animate(withDuration: 0.28, delay: 0.18, options: [.beginFromCurrentState, .allowUserInteraction]) {
            sender.backgroundColor = sender === self.tablePlay
                ? UIColor(red: 0.21, green: 0.24, blue: 0.31, alpha: 1)
                : UIColor(red: 0.15, green: 0.17, blue: 0.22, alpha: 1)
            sender.layer.borderColor = UIColor.white.withAlphaComponent(0.10).cgColor
            sender.transform = .identity
        }
    }

    private func buildTabletopControls() {
        // Reference-matched Duo dashboard: video above, dark tiled controls below.
        tablePanel.translatesAutoresizingMaskIntoConstraints = false
        tablePanel.backgroundColor = UIColor(red: 0.105, green: 0.121, blue: 0.158, alpha: 1)
        tablePanel.clipsToBounds = true
        tablePanel.isHidden = true
        view.addSubview(tablePanel)

        let scroll = UIScrollView()
        scroll.translatesAutoresizingMaskIntoConstraints = false
        scroll.showsVerticalScrollIndicator = false
        scroll.alwaysBounceVertical = false
        scroll.contentInsetAdjustmentBehavior = .never
        tablePanel.addSubview(scroll)
        tableScrollView = scroll
        NSLayoutConstraint.activate([
            scroll.topAnchor.constraint(equalTo: tablePanel.topAnchor, constant: 3),
            scroll.leadingAnchor.constraint(equalTo: tablePanel.leadingAnchor),
            scroll.trailingAnchor.constraint(equalTo: tablePanel.trailingAnchor),
            scroll.bottomAnchor.constraint(equalTo: tablePanel.safeAreaLayoutGuide.bottomAnchor)
        ])

        let tileColor = UIColor(red: 0.15, green: 0.17, blue: 0.22, alpha: 1)
        func tile(_ icon: String, _ label: String, _ action: Selector? = nil) -> UIButton {
            let b = UIButton(type: .system)
            b.setImage(symbol(icon, 22), for: .normal)
            b.tintColor = .white
            b.backgroundColor = tileColor
            b.layer.cornerRadius = 4
            b.layer.borderWidth = 0.6
            b.layer.borderColor = UIColor.white.withAlphaComponent(0.10).cgColor
            b.accessibilityLabel = label
            if let action { b.addTarget(self, action: action, for: .touchUpInside) }
            return b
        }
        func configureTile(_ b: UIButton, _ label: String) {
            b.tintColor = .white
            b.backgroundColor = tileColor
            b.layer.cornerRadius = 4
            b.layer.borderWidth = 0.6
            b.layer.borderColor = UIColor.white.withAlphaComponent(0.10).cgColor
            b.accessibilityLabel = label
        }
        func row(_ views: [UIView], _ height: CGFloat) -> UIStackView {
            let stack = UIStackView(arrangedSubviews: views)
            stack.axis = .horizontal
            stack.spacing = 3
            stack.distribution = .fillEqually
            stack.heightAnchor.constraint(greaterThanOrEqualToConstant: height).isActive = true
            return stack
        }

        let close = tile("xmark", tr("Close video"), #selector(closeTapped))
        let back = tile("gobackward.10", tr("Back 10 seconds"), #selector(backTapped))
        let forward = tile("goforward.10", tr("Forward 10 seconds"), #selector(forwardTapped))
        configureTile(tablePlay, tr("Play or pause"))
        tablePlay.backgroundColor = UIColor(red: 0.21, green: 0.24, blue: 0.31, alpha: 1)
        tablePlay.setImage(symbol("pause.fill", 29), for: .normal)
        tablePlay.addTarget(self, action: #selector(playTapped), for: .touchUpInside)
        configureTile(tableAudioButton, tr("Audio tracks"))
        tableAudioButton.setImage(symbol("waveform", 20), for: .normal)
        tableAudioButton.showsMenuAsPrimaryAction = true
        configureTile(tableSubtitleButton, tr("Subtitles"))
        tableSubtitleButton.setImage(symbol("captions.bubble", 20), for: .normal)
        tableSubtitleButton.showsMenuAsPrimaryAction = true
        configureTile(tableSpeedButton, tr("Playback speed"))
        tableSpeedButton.setTitle("1×", for: .normal)
        tableSpeedButton.setTitleColor(.white, for: .normal)
        tableSpeedButton.titleLabel?.font = .systemFont(ofSize: 15, weight: .semibold)
        configureTile(tableFitButton, tr("Fit or fill video"))
        tableFitButton.setImage(symbol("arrow.up.left.and.arrow.down.right", 20), for: .normal)
        tableFitButton.addTarget(self, action: #selector(fitTapped), for: .touchUpInside)

        configureTile(tableTVButton, tr("Play on TV"))
        tableTVButton.setImage(symbol("tv", 20), for: .normal)
        tableTVButton.addTarget(self, action: #selector(tvTapped(_:)), for: .touchUpInside)

        // Highlight every tabletop action, including buttons that open native menus.
        for button in [close, back, forward, tablePlay, tableAudioButton,
                       tableSubtitleButton, tableSpeedButton, tableFitButton, tableTVButton] {
            button.addTarget(self, action: #selector(tabletopTouchDown(_:)), for: .touchDown)
            button.addTarget(self, action: #selector(tabletopTouchUp(_:)),
                             for: [.touchUpInside, .touchUpOutside, .touchCancel, .touchDragExit])
        }

        let header = UIView()
        header.backgroundColor = UIColor(red: 0.13, green: 0.15, blue: 0.19, alpha: 1)
        header.heightAnchor.constraint(greaterThanOrEqualToConstant: 34).isActive = true
        let brand = UILabel()
        brand.text = "ATRIUM"
        brand.textColor = UIColor(red: 0.94, green: 0.14, blue: 0.20, alpha: 1)
        brand.font = .systemFont(ofSize: 10, weight: .heavy)
        let name = tableTitle
        name.text = titleText
        name.textColor = UIColor.white.withAlphaComponent(0.88)
        name.font = .systemFont(ofSize: 12, weight: .medium)
        name.lineBreakMode = .byTruncatingTail
        let headerRow = UIStackView(arrangedSubviews: [brand, name])
        headerRow.translatesAutoresizingMaskIntoConstraints = false
        headerRow.axis = .horizontal
        headerRow.spacing = 10
        headerRow.alignment = .center
        header.addSubview(headerRow)
        NSLayoutConstraint.activate([
            brand.widthAnchor.constraint(equalToConstant: 48),
            headerRow.leadingAnchor.constraint(equalTo: header.leadingAnchor, constant: 10),
            headerRow.trailingAnchor.constraint(equalTo: header.trailingAnchor, constant: -10),
            headerRow.centerYAnchor.constraint(equalTo: header.centerYAnchor)
        ])

        // Match the reference: large central transport tile, compact adjacent controls.
        let first = row([close, tableAudioButton, tablePlay, tableSubtitleButton, tableSpeedButton], 58)
        let second = row([back, tableFitButton, tableTVButton, forward], 48)

        tableProgress.minimumValue = 0
        tableProgress.maximumValue = 1
        tableProgress.minimumTrackTintColor = UIColor(red: 0.94, green: 0.15, blue: 0.20, alpha: 1)
        tableProgress.maximumTrackTintColor = UIColor.white.withAlphaComponent(0.22)
        tableProgress.transform = CGAffineTransform(scaleX: 1, y: 0.72)
        tableProgress.accessibilityLabel = tr("Playback progress")
        tableProgress.addTarget(self, action: #selector(tableScrubStarted), for: .touchDown)
        tableProgress.addTarget(self, action: #selector(tableScrubMoved), for: .valueChanged)
        tableProgress.addTarget(self, action: #selector(tableScrubEnded), for: [.touchUpInside, .touchUpOutside, .touchCancel])
        for label in [tableElapsed, tableRemaining] {
            label.font = .monospacedDigitSystemFont(ofSize: 10, weight: .regular)
            label.textColor = UIColor.white.withAlphaComponent(0.8)
            label.text = "0:00"
        }
        tableRemaining.textAlignment = .right
        tableElapsed.widthAnchor.constraint(equalToConstant: 45).isActive = true
        tableRemaining.widthAnchor.constraint(equalToConstant: 50).isActive = true
        let progressRow = UIStackView(arrangedSubviews: [tableElapsed, tableProgress, tableRemaining])
        progressRow.axis = .horizontal
        progressRow.spacing = 8
        progressRow.alignment = .center
        progressRow.heightAnchor.constraint(greaterThanOrEqualToConstant: 29).isActive = true

        tableBrightness.minimumValue = 0.05
        tableBrightness.maximumValue = 1
        tableBrightness.value = Float(UIScreen.main.brightness)
        tableBrightness.minimumTrackTintColor = .white
        tableBrightness.maximumTrackTintColor = UIColor.white.withAlphaComponent(0.25)
        tableBrightness.transform = CGAffineTransform(scaleX: 1, y: 0.80)
        tableBrightness.accessibilityLabel = tr("Screen brightness")
        tableBrightness.addTarget(self, action: #selector(tableBrightnessChanged), for: .valueChanged)
        tableVolume.showsVolumeSlider = true
        tableVolume.showsRouteButton = false
        tableVolume.tintColor = .white
        tableVolume.accessibilityLabel = tr("System volume")
        // MPVolumeView uses a private system slider: match its track/thumb appearance
        // only where UIKit exposes the underlying UISlider, without replacing volume APIs.
        for child in tableVolume.subviews {
            if let volumeSlider = child as? UISlider {
                volumeSlider.minimumTrackTintColor = .white
                volumeSlider.maximumTrackTintColor = UIColor.white.withAlphaComponent(0.25)
                volumeSlider.transform = CGAffineTransform(scaleX: 1, y: 0.80)
            }
        }
        func sliderTile(_ icon: String, _ control: UIView) -> UIView {
            let box = UIView()
            box.backgroundColor = tileColor
            box.layer.cornerRadius = 4
            let symbolView = UIImageView(image: symbol(icon, 17))
            symbolView.tintColor = .white
            symbolView.contentMode = .scaleAspectFit
            symbolView.translatesAutoresizingMaskIntoConstraints = false
            control.translatesAutoresizingMaskIntoConstraints = false
            box.addSubview(symbolView)
            box.addSubview(control)
            NSLayoutConstraint.activate([
                symbolView.leadingAnchor.constraint(equalTo: box.leadingAnchor, constant: 10),
                symbolView.centerYAnchor.constraint(equalTo: box.centerYAnchor),
                symbolView.widthAnchor.constraint(equalToConstant: 22),
                control.leadingAnchor.constraint(equalTo: symbolView.trailingAnchor, constant: 7),
                control.trailingAnchor.constraint(equalTo: box.trailingAnchor, constant: -8),
                // MPVolumeView positions its internal slider above its own center.
                // Compensate so volume and brightness tracks share one baseline.
                control.centerYAnchor.constraint(equalTo: box.centerYAnchor, constant: control is MPVolumeView ? 5 : 0),
                control.heightAnchor.constraint(equalToConstant: 36)
            ])
            return box
        }
        let levels = row([sliderTile("sun.max", tableBrightness), sliderTile("speaker.wave.2", tableVolume)], 46)
        let stack = UIStackView(arrangedSubviews: [header, first, second, progressRow, levels])
        stack.translatesAutoresizingMaskIntoConstraints = false
        stack.axis = .vertical
        stack.spacing = 3
        stack.distribution = .equalSpacing
        scroll.addSubview(stack)
        NSLayoutConstraint.activate([
            stack.topAnchor.constraint(equalTo: scroll.contentLayoutGuide.topAnchor, constant: 3),
            stack.bottomAnchor.constraint(equalTo: scroll.contentLayoutGuide.bottomAnchor, constant: -8),
            stack.leadingAnchor.constraint(equalTo: scroll.contentLayoutGuide.leadingAnchor, constant: 5),
            stack.trailingAnchor.constraint(equalTo: scroll.contentLayoutGuide.trailingAnchor, constant: -5),
            stack.widthAnchor.constraint(equalTo: scroll.frameLayoutGuide.widthAnchor, constant: -10),
            stack.heightAnchor.constraint(greaterThanOrEqualTo: scroll.frameLayoutGuide.heightAnchor, constant: -16)
        ])
        // Fill the full lower half instead of leaving a large unused area.
        // Proportional heights adapt to the Duo's actual fold/window size;
        // minimum touch heights remain enforced for compact windows.
        for (section, fraction) in [(header, CGFloat(0.09)),
                                    (first, CGFloat(0.25)),
                                    (second, CGFloat(0.20)),
                                    (progressRow, CGFloat(0.10)),
                                    (levels, CGFloat(0.23))] {
            let proportional = section.heightAnchor.constraint(equalTo: scroll.frameLayoutGuide.heightAnchor, multiplier: fraction)
            proportional.priority = UILayoutPriority(750)
            proportional.isActive = true
        }
        // Smaller thumb for the seek bar; keep the full slider touch area.
        let thumbSize = CGSize(width: 14, height: 14)
        let thumb = UIGraphicsImageRenderer(size: thumbSize).image { context in
            UIColor.white.setFill()
            context.cgContext.fillEllipse(in: CGRect(origin: .zero, size: thumbSize))
        }
        tableProgress.setThumbImage(thumb, for: .normal)
        tableProgress.setThumbImage(thumb, for: .highlighted)
        tableBrightness.setThumbImage(thumb, for: .normal)
        tableBrightness.setThumbImage(thumb, for: .highlighted)
        for child in tableVolume.subviews {
            if let volumeSlider = child as? UISlider {
                volumeSlider.setThumbImage(thumb, for: .normal)
                volumeSlider.setThumbImage(thumb, for: .highlighted)
            }
        }

        tablePanelTopConstraint = tablePanel.topAnchor.constraint(equalTo: videoView.bottomAnchor)
        tablePanelBottomConstraint = tablePanel.bottomAnchor.constraint(equalTo: view.bottomAnchor)
        NSLayoutConstraint.activate([
            tablePanel.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            tablePanel.trailingAnchor.constraint(equalTo: view.trailingAnchor)
        ])
        updateTabletopMediaMenus()
    }

    @objc private func tableBrightnessChanged() {
        (view.window?.screen ?? UIScreen.main).brightness = CGFloat(tableBrightness.value)
    }

    private func updateTabletopMediaMenus() {
        // Reuse the same checked actions and VLC track indexes as fullscreen.
        tableAudioButton.menu = audioButton.menu
        tableSubtitleButton.menu = subtitleButton.menu
        tableAudioButton.isEnabled = !(audioButton.menu?.children.isEmpty ?? true)
        tableSubtitleButton.isEnabled = !(subtitleButton.menu?.children.isEmpty ?? true)
        tableAudioButton.alpha = tableAudioButton.isEnabled ? 1 : 0.4
        tableSubtitleButton.alpha = tableSubtitleButton.isEnabled ? 1 : 0.4
    }

    @objc private func toggleTabletop() {
        // Backup manual toggle only applies when the hinge API isn't available.
        guard !hingeIsAvailable else { return }
        setTabletop(!tabletopMode)
    }

    private func setTabletop(_ enable: Bool) {
        guard enable != tabletopMode else { return }
        hideWork?.cancel()
        // Resolve the previous geometry before animating to the new fold layout.
        view.layoutIfNeeded()
        // Deactivate all constraints from the old mode before activating the new ones.
        // Otherwise Auto Layout may break the video height constraint when the
        // invisible lower control panel still requires a non-zero height.
        if enable {
            videoBottomConstraint.isActive = false
            videoTableHeightConstraint.isActive = true
            tablePanelTopConstraint.isActive = true
            tablePanelBottomConstraint.isActive = true
        } else {
            tablePanelTopConstraint.isActive = false
            tablePanelBottomConstraint.isActive = false
            videoTableHeightConstraint.isActive = false
            videoBottomConstraint.isActive = true
        }
        tabletopMode = enable
        // Keep the panel in the hierarchy during the fold animation to avoid a
        // one-frame flash or jump when switching between player layouts.
        if enable {
            tablePanel.alpha = 0
            tablePanel.isHidden = false
        }
        tableModeButton.isHidden = hingeIsAvailable || enable
        if enable {
            tableBrightness.value = Float(view.window?.screen.brightness ?? UIScreen.main.brightness)
            updateTabletopMediaMenus()
        }
        controls.alpha = enable ? 0 : 1
        controls.isUserInteractionEnabled = !enable
        // Apply the intended video crop immediately, rather than after the
        // animation, so playback does not visibly snap at the end.
        applyFill(force: true)
        view.setNeedsLayout()
        layoutSyncPanel()
        UIView.animate(withDuration: 0.26, delay: 0, options: [.beginFromCurrentState, .curveEaseInOut, .allowUserInteraction]) {
            self.tablePanel.alpha = enable ? 1 : 0
            self.view.layoutIfNeeded()
        } completion: { [weak self] _ in
            guard let self else { return }
            self.tablePanel.isHidden = !self.tabletopMode
            self.tablePanel.alpha = self.tabletopMode ? 1 : 0
            self.applyFill(force: true)
        }
        if !enable { showControls() }
    }

    @objc private func tableScrubStarted() { scrubbing = true; hideWork?.cancel() }
    @objc private func tableScrubMoved() {
        let duration = lengthSeconds()
        tableElapsed.text = clock(Double(tableProgress.value) * duration)
        tableRemaining.text = duration > 0 ? "-" + clock(duration * (1 - Double(tableProgress.value))) : "--:--"
    }
    @objc private func tableScrubEnded() {
        if lengthSeconds() > 0 { seek(toFraction: Double(tableProgress.value)); pictureJumped() }
        scrubbing = false
    }

    @objc private func showSystemVolume() {
        showGestureHint(tr("Use iPhone volume buttons"))
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.6) { [weak self] in self?.gestureHint.isHidden = true }
    }

    @objc private func showBrightnessHint() {
        showGestureHint(tr("Swipe up/down on video left side"))
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.6) { [weak self] in self?.gestureHint.isHidden = true }
    }

    // MARK: showing and hiding the controls

    private func toggleControls() {
        if controls.alpha > 0.5 { hideControls() } else { showControls() }
    }

    private func showControls() {
        if tabletopMode { return }
        controls.isUserInteractionEnabled = true
        UIView.animate(withDuration: 0.2) { self.controls.alpha = 1 }
        updateSkip()
        hideWork?.cancel()
        let work = DispatchWorkItem { [weak self] in
            guard let self = self, self.isRunning, !self.scrubbing else { return }
            self.hideControls()
        }
        hideWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 4, execute: work)
    }

    private func hideControls() {
        if tabletopMode || onTV { return }   // with the film on the TV the phone is the remote
        UIView.animate(withDuration: 0.25) { self.controls.alpha = 0 } completion: { finished in
            if finished && self.controls.alpha < 0.5 { self.controls.isUserInteractionEnabled = false }
        }
        updateSkip()
    }

    @objc private func doubleTapped(_ g: UITapGestureRecognizer) {
        let x = g.location(in: view).x
        jump(x < view.bounds.width / 2 ? -10 : 10)
        showControls()
    }

    // Protect all Atrium buttons, sliders and menus from the fullscreen overlay gestures.
    func gestureRecognizer(_ gestureRecognizer: UIGestureRecognizer, shouldReceive touch: UITouch) -> Bool {
        var current: UIView? = touch.view
        while let v = current {
            if v is UIControl || v is PlayerPanelView { return false }
            current = v.superview
        }
        return true
    }

    // MARK: adaptive gestures
    // UIKit reports the actual active window size even after folding/rotation.
    // This intentionally does not infer hinge angle or ambient light.
    @objc private func videoPan(_ gesture: UIPanGestureRecognizer) {
        let point = gesture.location(in: view)
        let velocity = gesture.translation(in: view)
        switch gesture.state {
        case .began:
            brightnessAtPanStart = view.window?.screen.brightness ?? UIScreen.main.brightness
        case .changed:
            let height = max(1, view.bounds.height)
            let width = max(1, view.bounds.width)
            if abs(velocity.y) > abs(velocity.x), point.x < width * 0.5 {
                let newValue = max(0.05, min(1, brightnessAtPanStart - velocity.y / height))
                (view.window?.screen ?? UIScreen.main).brightness = newValue
                showGestureHint(String(format: tr("Brightness %d%%"), Int(newValue * 100)))
            } else if abs(velocity.x) > abs(velocity.y), abs(velocity.x) > 20 {
                let seconds = Int((velocity.x / width * 90).rounded())
                showGestureHint(seconds >= 0 ? "+\(seconds)s" : "\(seconds)s")
            }
        case .ended:
            let width = max(1, view.bounds.width)
            if abs(velocity.x) > abs(velocity.y), abs(velocity.x) > 35 {
                let seconds = Int((velocity.x / width * 90).rounded())
                if seconds != 0 { jump(Double(seconds)) }
            }
            gestureHint.isHidden = true
            showControls()
        case .cancelled, .failed:
            gestureHint.isHidden = true
        default: break
        }
    }

    private func showGestureHint(_ text: String) {
        gestureHint.text = text
        gestureHint.isHidden = false
    }

    private func speedText(_ rate: Float) -> String { String(format: "%g×", rate) }

    private func setRate(_ index: Int) {
        playbackRateIndex = index
        let rate = playbackRates[index]
        if let cast { cast.setRate(Double(rate)) } else { player.rate = rate }
        speedButton.setTitle(speedText(rate), for: .normal)
        tableSpeedButton.setTitle(speedText(rate), for: .normal)
        updateSleepBadge()
        showControls()
    }

    // MARK: buttons

    @objc private func closeTapped() { finish(ended: false) }
    @objc private func playTapped() {
        if switching && (renderer != nil || cast != nil) { return }   // still connecting
        if nextAfterEnd { playNext(); return }
        run(!isRunning)
        updatePlayIcon(); showControls()
    }
    @objc private func backTapped() { jump(-10); showControls() }
    @objc private func forwardTapped() { jump(10); showControls() }
    @objc private func fitTapped() {
        fillChoices[screenShape] = !fill
        UserDefaults.standard.set(fillChoices, forKey: "atrium.player.fill")
        applyFill(force: true)
        updateFitIcons()
        showControls()
    }

    // In Fill the picture covers the whole view and its edges are cut, never stretched; VLC follows the view's size by itself.
    private func applyFill(force: Bool = false) {
        let size = renderView.bounds.size
        guard size.width > 0, size.height > 0 else { return }
        applySubtitleSize()
        let fit: VLCMediaPlayer.VideoFitMode = cropping ? .larger : .smaller
        guard force || fit != shownFit else { return }
        player.videoFitMode = fit
        shownFit = fit
    }

    // Fill enlarges the picture, and the subtitles drawn on it with it. In Fill the subtitles are made smaller
    // by the same amount, so they keep the size they have in Fit; in Fit they are VLC's normal size.
    private func applySubtitleSize() {
        var rel = 16
        let s = renderView.bounds.size
        if cropping, s.width > 0, s.height > 0 {
            var videoAspect: CGFloat = 16.0 / 9.0
            let v = player.videoSize
            if v.width > 0, v.height > 0 { videoAspect = v.width / v.height }
            let screenAspect = s.width / s.height
            let zoom = max(screenAspect / videoAspect, videoAspect / screenAspect)
            rel = min(40, max(16, Int((16 * zoom).rounded())))
        }
        guard rel != subtitleRel else { return }
        subtitleRel = rel
        player.currentSubTitleFontScale = 16 / Float(rel)
    }

    override func viewWillTransition(to size: CGSize, with coordinator: UIViewControllerTransitionCoordinator) {
        super.viewWillTransition(to: size, with: coordinator)
        coordinator.animate(alongsideTransition: nil) { [weak self] _ in self?.applyFill(force: true) }
    }
    @objc private func scrubStarted() { scrubbing = true; hideWork?.cancel() }
    @objc private func scrubMoved() {
        let len = lengthSeconds()
        elapsedLabel.text = clock(Double(slider.value) * len)
        remainingLabel.text = "-" + clock(max(0, len - Double(slider.value) * len))
    }
    @objc private func scrubEnded() {
        seek(toFraction: Double(slider.value))
        pictureJumped()
        scrubbing = false
        showControls()
    }

    private func updateFitIcons() {
        let f = fill
        shownFill = f
        fitButton.setImage(symbol(f ? "arrow.down.right.and.arrow.up.left" : "arrow.up.left.and.arrow.down.right"), for: .normal)
        fitButton.accessibilityValue = f ? tr("Fill screen") : tr("Fit full image")
        tableFitButton.setImage(symbol(f ? "arrow.down.right.and.arrow.up.left" : "arrow.up.left.and.arrow.down.right", 20), for: .normal)
        tableFitButton.accessibilityValue = f ? tr("Fill screen") : tr("Fit full image")
    }

    // MARK: Control Center, lock screen, headphones and CarPlay buttons

    private func setupRemoteCommands() {
        let c = MPRemoteCommandCenter.shared()
        func on(_ cmd: MPRemoteCommand, _ act: @escaping (MPRemoteCommandEvent) -> MPRemoteCommandHandlerStatus) {
            cmd.isEnabled = true
            remoteTargets.append((cmd, cmd.addTarget(handler: act)))
        }
        on(c.playCommand) { [weak self] _ in self?.remotePlay(true); return .success }
        on(c.pauseCommand) { [weak self] _ in self?.remotePlay(false); return .success }
        on(c.togglePlayPauseCommand) { [weak self] _ in
            guard let self else { return .commandFailed }
            if let av = self.airplayHost?.player { self.remotePlay(av.rate == 0) } else { self.remotePlay(!self.isRunning) }
            return .success
        }
        c.skipForwardCommand.preferredIntervals = [10]
        c.skipBackwardCommand.preferredIntervals = [10]
        on(c.skipForwardCommand) { [weak self] _ in self?.jump(10); self?.remoteChanged(); return .success }
        on(c.skipBackwardCommand) { [weak self] _ in self?.jump(-10); self?.remoteChanged(); return .success }
        on(c.changePlaybackPositionCommand) { [weak self] e in
            guard let self, let e = e as? MPChangePlaybackPositionCommandEvent else { return .commandFailed }
            self.seek(to: max(0, e.positionTime))
            self.remoteChanged(); return .success
        }
    }
    private func remotePlay(_ play: Bool) {
        if let av = airplayHost?.player {
            if play { av.play() } else { av.pause() }
        } else if play && nextAfterEnd {
            playNext()
        } else if !switching || (renderer == nil && cast == nil) {
            run(play)
        }
        remoteChanged()
    }
    private func remoteChanged() {
        DispatchQueue.main.async { [weak self] in self?.updatePlayIcon(); self?.updateNowPlaying(); self?.pictureJumped() }
    }
    private func updateNowPlaying() {
        guard !closing, airplayHost == nil else { return }   // AVPlayer's screen writes its own
        nowPlayingAt = Date()
        var info: [String: Any] = [MPMediaItemPropertyTitle: titleText, MPNowPlayingInfoPropertyMediaType: MPNowPlayingInfoMediaType.video.rawValue,
                                   MPNowPlayingInfoPropertyElapsedPlaybackTime: positionSeconds(),
                                   MPNowPlayingInfoPropertyPlaybackRate: isRunning ? Double(playbackRates[playbackRateIndex]) : 0.0]
        let len = lengthSeconds()
        if len > 0 { info[MPMediaItemPropertyPlaybackDuration] = len }
        MPNowPlayingInfoCenter.default().nowPlayingInfo = info
    }
    private func clearRemoteCommands() {
        remoteTargets.forEach { $0.0.removeTarget($0.1) }
        remoteTargets.removeAll()
        MPNowPlayingInfoCenter.default().nowPlayingInfo = nil
    }

    private func updatePlayIcon() {
        playButton.setImage(symbol(isRunning ? "pause.fill" : "play.fill", 40), for: .normal)
        tablePlay.setImage(symbol(isRunning ? "pause.fill" : "play.fill", 30), for: .normal)
    }

    // MARK: time

    private func rawSeconds() -> Double { cast?.position ?? Double(player.time.intValue) / 1000 }

    // The film is moved and paused through these, whether the phone or the television plays it.
    private var isRunning: Bool { cast?.isPlaying ?? player.isPlaying }
    private func run(_ on: Bool) {
        if let cast { if on { cast.play() } else { cast.pause() } } else if on { player.play() } else { player.pause() }
    }
    private func jump(_ seconds: Double) {
        if let cast { cast.seek(to: cast.position + seconds) }
        else if seconds < 0 { player.jumpBackward(-seconds) } else { player.jumpForward(seconds) }
    }
    private func seek(to seconds: Double) {
        if let cast { cast.seek(to: seconds) } else { player.time = VLCTime(int: Int32(min(seconds, 2_000_000) * 1000)) }
    }
    private func seek(toFraction f: Double) {
        if let cast { cast.seek(to: f * lengthSeconds()) } else { player.position = f }
    }

    /// Where the film is, whoever plays it. While the picture changes hands: where it was.
    private func positionSeconds() -> Double {
        if airplayHost != nil { readAirplayPosition(); return lastPos }
        if everStarted && !started { return lastPos }
        let t = rawSeconds()
        // just after a switch the new player may not be at the resume point yet
        if resumeAt > 0 || (t < resumeFloor - 15 && Date().timeIntervalSince(startedAt) < 15) { return resumeFloor }
        return t
    }
    private func lengthSeconds() -> Double {
        if let d = airplayHost?.player?.currentItem?.duration.seconds, d.isFinite, d > 0 { return d }
        if let cast { return cast.duration > 0 ? cast.duration : knownLength }
        if let m = player.media { let v = Double(m.length.intValue) / 1000; if v > 0 { return v } }
        return knownLength
    }

    private func clock(_ s: Double) -> String {
        let t = Int(max(0, s)), h = t / 3600, m = (t % 3600) / 60, x = t % 60
        return h > 0 ? String(format: "%d:%02d:%02d", h, m, x) : String(format: "%d:%02d", m, x)
    }

    private func tick() {
        guard !closing else { return }
        updateSkip()
        checkSleep()
        if airplayHost != nil { airplayTick(); return }
        if Date().timeIntervalSince(nowPlayingAt) > 5 { updateNowPlaying() }
        let len = lengthSeconds(), pos = positionSeconds()
        if len > 0 { knownLength = len }
        if !scrubbing {
            slider.value = len > 0 ? Float(min(1, pos / len)) : 0
            elapsedLabel.text = clock(pos)
            remainingLabel.text = len > 0 ? "-" + clock(max(0, len - pos)) : "--:--"
        }
        if tabletopMode && !scrubbing {
            tableProgress.value = len > 0 ? Float(min(1, pos / len)) : 0
            tableElapsed.text = clock(pos)
            tableRemaining.text = len > 0 ? "-" + clock(max(0, len - pos)) : "--:--"
        }
        updatePlayIcon()
        updatePip()
        // Clear the startup overlay as soon as playback makes measurable progress.
        if switching && cast != nil {
            // the television says when it starts
        } else if switching {
            // the new player counts as started once its time really moves
            let t = rawSeconds()
            if player.isPlaying && t > 0.15 {
                if let base = switchBaseline, t >= base {
                    if t - base >= 1 { switchSucceeded(at: t) }
                } else {
                    switchBaseline = t
                }
            }
        } else if pos > 0.15 && cast == nil && player.isPlaying && !started {
            started = true
            everStarted = true
            startedAt = Date()
            lastSent = Date()
            applyFill(force: true)
        }
        if (started || switching) && (cast != nil || player.state != .error) { refreshMessage() }
        if started, !resumeRetried, resumeFloor > 20, renderer == nil, cast == nil, Date().timeIntervalSince(startedAt) > 5 {
            resumeRetried = true
            if rawSeconds() < resumeFloor - 15 && player.isPlaying && lastPos == resumeFloor { resumeAt = resumeFloor; goToResumePoint() }
        }
        if started && pos > 1 { lastPos = pos }
        applySubtitleDelay()
        readChapters(length: len)
        tickNext(len: len, pos: pos)
        if started && cast == nil && (!pickedAudio || (!pickedSubs && !subtitleLanguages.isEmpty)) && Date().timeIntervalSince(startedAt) < 12 && Date().timeIntervalSince(startedAt) > 1 { pickLanguage(); pickSubtitles(); rebuildMenus() }
        if started && isRunning && Date().timeIntervalSince(lastSent) > 20 { send(ended: false) }
    }

    private func send(ended: Bool) {
        lastSent = Date()
        guard started else { return }
        let pos = positionSeconds()
        onProgress?(pos > 1 ? pos : lastPos, lengthSeconds(), ended)
    }

    private func reportState(_ playing: Bool) {
        guard started else { return }
        let pos = positionSeconds()
        onState?(playing, pos > 1 ? pos : lastPos, lengthSeconds())
    }

    // MARK: sound tracks and subtitles

    // The wanted language, or the other of English and French when the file does not have it. A MULTi file often starts in
    // French; commentary and audio description are never picked.
    private func pickLanguage() {
        guard !pickedAudio, let names = player.audioTrackNames as? [String], let ids = player.audioTrackIndexes as? [NSNumber], names.count == ids.count, names.count > 1 else { return }
        pickedAudio = true
        let codes: [String]
        switch language {
        case "fre", "fra", "fr": codes = ["fre", "eng"]
        case "spa", "es": codes = ["spa"]
        case "jpn", "ja": codes = ["jpn"]
        default: codes = ["eng", "fre"]
        }
        let extra = ["commentary", "commentaire", "description", "descriptive"]
        for code in codes {
            let wanted = Self.words(for: code)
            let found = names.indices.filter { i in ids[i].int32Value >= 0 && wanted.contains(where: { names[i].lowercased().contains($0) }) }
            if let i = found.first(where: { i in !extra.contains(where: { names[i].lowercased().contains($0) }) }) ?? found.first {
                if player.currentAudioTrackIndex != ids[i].int32Value { player.currentAudioTrackIndex = ids[i].int32Value }
                return
            }
        }
    }

    private static func words(for code: String) -> [String] {
        switch code {
        case "fre", "fra", "fr": return ["french", "français", "francais", "[fr", " fre", "fra"]
        case "spa", "es": return ["spanish", "español", "espanol", "castellano", "[spa", "castilian", "[es", " spa"]
        case "jpn", "ja": return ["japanese", "日本語", "[ja", " jpn"]
        default: return ["english", "anglais", "[en", " eng"]
        }
    }
    // The first wanted subtitle language that the file has (forced or signs-only tracks last).
    private func pickSubtitles() {
        guard !pickedSubs, !subtitleLanguages.isEmpty,
              let names = player.videoSubTitlesNames as? [String], let ids = player.videoSubTitlesIndexes as? [NSNumber],
              names.count == ids.count, names.count > 1 else { return }
        pickedSubs = true
        for code in subtitleLanguages {
            let wanted = Self.words(for: code)
            let matches = names.indices.filter { i in ids[i].int32Value >= 0 && wanted.contains(where: { names[i].lowercased().contains($0) }) }
            let dialogue = matches.first { i in let n = names[i].lowercased(); return !n.contains("forced") && !n.contains("sign") }
            if let i = dialogue ?? matches.first {
                subtitlesWanted = true
                player.currentVideoSubTitleIndex = ids[i].int32Value
                return
            }
        }
    }

    private func rebuildMenus() {
        var audio: [UIAction] = []
        if let names = player.audioTrackNames as? [String], let ids = player.audioTrackIndexes as? [NSNumber], names.count == ids.count {
            for (i, n) in names.enumerated() {
                let id = ids[i].int32Value
                if id < 0 { continue }
                audio.append(UIAction(title: n, state: id == player.currentAudioTrackIndex ? .on : .off) { [weak self] _ in
                    self?.player.currentAudioTrackIndex = id
                    self?.rebuildMenus()
                })
            }
        }
        audioButton.menu = UIMenu(title: tr("Sound"), children: audio)
        audioButton.isHidden = audio.count < 2

        var subs: [UIAction] = []
        if let names = player.videoSubTitlesNames as? [String], let ids = player.videoSubTitlesIndexes as? [NSNumber], names.count == ids.count {
            for (i, n) in names.enumerated() {
                let id = ids[i].int32Value
                subs.append(UIAction(title: n, state: id == player.currentVideoSubTitleIndex ? .on : .off) { [weak self] _ in
                    self?.subtitlesWanted = id >= 0
                    self?.player.currentVideoSubTitleIndex = id
                    self?.rebuildMenus()
                })
            }
        }
        var items: [UIMenuElement] = subs
        // only while VLC is the one drawing subtitles
        if subtitlesWanted && airplayHost == nil {
            let sync = UIAction(title: tr("Subtitle sync…"), image: UIImage(systemName: "timer")) { [weak self] _ in self?.openSyncPanel() }
            items.append(UIMenu(title: "", options: .displayInline, children: [sync]))
        } else {
            closeSyncPanel()
        }
        subtitleButton.menu = UIMenu(title: tr("Subtitles"), children: items)
        subtitleButton.isHidden = subs.count < 2
        updateTabletopMediaMenus()
    }

    // MARK: VLC

    func mediaPlayerStateChanged(_ newState: VLCMediaPlayerState) {
        DispatchQueue.main.async { [weak self] in
            guard let self = self, !self.closing, self.airplayHost == nil else { return }
            if newState == .opening { self.begun = true }
            guard self.begun else { return }
            // playing again after the sleep timer let the screen lock
            if newState == .playing { UIApplication.shared.isIdleTimerDisabled = true }
            if newState == .stopping || newState == .stopped { self.renderView.mediaWillChange() }
            if newState == .playing { self.goToResumePoint() }   // before the first picture
            if self.switching {
                self.switchingStateChanged(newState)
            } else {
                self.playerStateChanged(newState)
            }
            self.updatePlayIcon()
            self.updateNowPlaying()
            self.renderView.refresh()
        }
    }

    private func goToResumePoint() {
        guard resumeAt > 0 else { return }
        player.time = VLCTime(int: Int32(min(resumeAt, 2_000_000) * 1000))
        resumeAt = 0
    }

    private func playerStateChanged(_ state: VLCMediaPlayerState) {
        switch state {
        case .playing:
            if !started {
                started = true
                everStarted = true
                startedAt = Date()
                applyFill(force: true)
                lastSent = Date()   // the first report comes 20 s in, after the resume point has landed
                player.currentVideoSubTitleIndex = -1
                holdIfAway()
            }
            refreshMessage()
            // the tracks are known a moment after playing starts
            DispatchQueue.main.asyncAfter(deadline: .now() + 1.0) { [weak self] in
                guard let self, !self.closing else { return }
                self.pickLanguage()
                self.pickSubtitles()
                self.rebuildMenus()
                if self.player.isPlaying { self.reportState(true) }   // by now the length and the resume point are known
            }
        case .paused:
            send(ended: false)
            reportState(false)
        case .stopped:
            if failed || nextAfterEnd { break }   // the error, or the offer after the end, is on screen
            if started {
                let len = lengthSeconds()
                let real = len > 0 && lastPos > len - 120
                if renderer != nil && !real {
                    castFailed()
                } else if real, let next = upcoming, !nextDismissed, sleep.choice != .endOfEpisode {
                    // away from the app nobody sees a countdown, and iOS could put a silent app to sleep: at once
                    if next.auto && (!nextBox.isHidden || UIApplication.shared.applicationState != .active) {
                        playNext()
                    } else {
                        offerNext(seconds: 10, afterEnd: true)
                    }
                } else {
                    finish(ended: real)
                }
            } else {
                showPlayError()
            }
        case .error:
            failed = true
            if renderer != nil { castFailed() } else { showPlayError() }
        default:
            break
        }
    }

    // MARK: leaving

    private func finish(ended: Bool) {
        guard !closing else { return }
        closing = true
        let over = ended || nextAfterEnd   // closed from the offer: the episode was over
        clearNext()
        closeSyncPanel()
        ticker?.invalidate()
        hideWork?.cancel()
        hingeRecheck?.cancel()
        if everStarted {
            let pos = positionSeconds()
            onProgress?(pos > 1 ? pos : lastPos, lengthSeconds(), over)
        }
        clearAirplay()
        endCast()
        castBrowser.stop()
        sheetRefresh?.cancel()
        discoverers.forEach { $0.delegate = nil; $0.stop() }
        discoverers.removeAll()
        updateExternalScreen()   // closing: the picture comes back and the TV is let go
        NotificationCenter.default.removeObserver(self, name: ExternalSceneDelegate.changed, object: nil)
        clearRemoteCommands()
        renderView.detach()
        VLCEngine.retire(player)
        UIApplication.shared.isIdleTimerDisabled = false
        try? AVAudioSession.sharedInstance().setActive(false, options: .notifyOthersOnDeactivation)
        (presentingViewController ?? self).dismiss(animated: true) { [weak self] in self?.onClose?() }
    }
}

// MARK: - Subtitle sync

extension PlayerViewController {
    private func buildSyncPanel() {
        syncPanel.translatesAutoresizingMaskIntoConstraints = false
        syncPanel.isHidden = true
        syncPanel.onStep = { [weak self] steps in
            guard let self else { return }
            self.setSubtitleDelay(SubtitleSync.stepped(self.subtitleDelay, by: steps))
        }
        syncPanel.onReset = { [weak self] in self?.setSubtitleDelay(0) }
        syncPanel.onDone = { [weak self] in self?.closeSyncPanel() }
        view.addSubview(syncPanel)
        // near the top, under the top row: the subtitles at the bottom stay in sight
        let safe = view.safeAreaLayoutGuide
        syncTop = syncPanel.topAnchor.constraint(equalTo: safe.topAnchor, constant: 66)
        NSLayoutConstraint.activate([syncTop, syncPanel.centerXAnchor.constraint(equalTo: safe.centerXAnchor)])
    }

    private func layoutSyncPanel() {
        guard syncTop != nil else { return }
        syncTop.constant = tabletopMode ? 12 : 66   // tabletop has no top row over the video
        syncPanel.narrow = view.bounds.width < 500
    }

    private var delayText: String {
        SubtitleSync.text(subtitleDelay, french: Bundle.main.preferredLocalizations.first?.hasPrefix("fr") ?? false)
    }

    private func openSyncPanel() {
        guard !closing, airplayHost == nil else { return }
        layoutSyncPanel()
        syncPanel.show(delayText, announce: false)
        syncPanel.isHidden = false
        view.bringSubviewToFront(syncPanel)
        UIAccessibility.post(notification: .layoutChanged, argument: syncPanel)
    }

    private func closeSyncPanel() {
        syncPanel.stopRepeating()
        syncPanel.isHidden = true
    }

    private func setSubtitleDelay(_ value: Double) {
        subtitleDelay = value
        SubtitleSync.save(value, for: itemKey)
        syncPanel.show(delayText, announce: true)
        applySubtitleDelay()
    }

    /// VLC forgets the delay when the film is opened again or the track changes: checked at every tick.
    private func applySubtitleDelay() {
        guard started, subtitlesWanted, airplayHost == nil else { return }
        let wanted = SubtitleSync.microseconds(subtitleDelay)
        if player.currentVideoSubTitleDelay != wanted { player.currentVideoSubTitleDelay = wanted }
    }
}

// MARK: - Sleep timer

extension PlayerViewController {
    /// The speed button, and its tabletop twin, open one menu: the speeds, then the sleep timer.
    private func buildSleepMenu() {
        // built each time it opens, for the time left
        let items = UIDeferredMenuElement.uncached { [weak self] done in done(self?.speedMenuItems() ?? []) }
        let menu = UIMenu(title: "", children: [items])
        for (button, moon) in [(speedButton, sleepMoon), (tableSpeedButton, tableSleepMoon)] {
            button.menu = menu
            button.showsMenuAsPrimaryAction = true
            moon.image = UIImage(systemName: "moon.zzz.fill", withConfiguration: UIImage.SymbolConfiguration(pointSize: 10, weight: .semibold))
            moon.tintColor = .white
            moon.isHidden = true
            moon.translatesAutoresizingMaskIntoConstraints = false
            button.addSubview(moon)
            NSLayoutConstraint.activate([
                moon.topAnchor.constraint(equalTo: button.topAnchor, constant: 2),
                moon.trailingAnchor.constraint(equalTo: button.trailingAnchor, constant: -2),
            ])
        }
        updateSleepBadge()
    }

    private func speedMenuItems() -> [UIMenuElement] {
        let speeds = playbackRates.enumerated().map { i, rate in
            UIAction(title: speedText(rate), state: i == playbackRateIndex ? .on : .off) { [weak self] _ in self?.setRate(i) }
        }
        func entry(_ title: String, _ choice: SleepTimer.Choice) -> UIAction {
            UIAction(title: title, state: sleep.choice == choice ? .on : .off) { [weak self] _ in self?.chooseSleep(choice) }
        }
        var timers = [entry(tr("Off"), .off),
                      entry(tr(SleepTimer.isEpisode(itemKey) ? "End of this episode" : "End of this movie"), .endOfEpisode)]
        for length in SleepTimer.lengths {
            var title = String(format: tr("%d minutes"), length)
            if sleep.choice == .minutes(length), let left = sleep.minutesLeft() {
                title += " · " + String(format: tr("%d min left"), left)
            }
            timers.append(entry(title, .minutes(length)))
        }
        return [UIMenu(title: "", options: [.displayInline, .singleSelection], children: speeds),
                UIMenu(title: tr("Sleep timer"), options: [.displayInline, .singleSelection], children: timers)]
    }

    private func setSleep(_ choice: SleepTimer.Choice) {
        sleep.set(choice)
        updateSleepBadge()
    }

    private func chooseSleep(_ choice: SleepTimer.Choice) {
        guard !closing else { return }
        setSleep(choice)
        if choice == .endOfEpisode {
            // already over, with the next one on offer: close as at the end of the last episode
            if nextAfterEnd { finish(ended: true); return }
            clearNext()
        }
        showControls()
    }

    private func updateSleepBadge() {
        let on = sleep.choice != .off
        sleepMoon.isHidden = !on
        tableSleepMoon.isHidden = !on
        let speed = String(format: tr("%@ times"), "\(playbackRates[playbackRateIndex])")
        let value = on ? speed + ", " + tr("Sleep timer on") : speed
        speedButton.accessibilityValue = value
        tableSpeedButton.accessibilityValue = value
    }

    /// Twice a second, from the tick, which also runs in the small window, in the background and during AirPlay.
    private func checkSleep() {
        if sleep.takeWarning() { showSleepNote(tr("Pausing in 1 minute")) }
        guard sleep.isDue() else { return }
        // while something is still opening there is nothing to pause yet: at the next tick
        if let host = airplayHost {
            if !airplayShown || host.player == nil { return }
        } else if (switching || !started) && !failed {
            return
        }
        sleepNow()
    }

    private func sleepNow() {
        setSleep(.off)
        if let av = airplayHost?.player {
            // a stream being reopened already stands still: started first, so that the pause is noticed and kept
            if av.rate == 0 { av.play() }
            av.pause()
            readAirplayPosition()
            if everStarted {
                lastSent = Date()
                onProgress?(lastPos, lengthSeconds(), false)
            }
        } else {
            run(false)   // VLC reports the position when it has paused
            if nextAfterEnd {
                // the offer stays, without its countdown
                nextTimer?.invalidate()
                nextTimer = nil
                nextRing.stop()
                nextRing.isHidden = true
            } else {
                clearNext()
            }
            updatePlayIcon()
            showControls()
        }
        UIApplication.shared.isIdleTimerDisabled = false
        showSleepNote(tr("Sleep timer: paused."))
    }

    /// A few words for a few seconds, over the AirPlay screen or over the film (tabletop hides the usual message).
    private func showSleepNote(_ text: String) {
        sleepNote?.removeFromSuperview()
        guard let place: UIView = airplayHost == nil ? view : airplayHost?.contentOverlayView else { return }
        let note = UILabel()
        note.translatesAutoresizingMaskIntoConstraints = false
        note.text = "  " + text + "  "
        note.textColor = .white
        note.backgroundColor = UIColor.black.withAlphaComponent(0.78)
        note.font = .systemFont(ofSize: 16, weight: .semibold)
        note.textAlignment = .center
        note.numberOfLines = 0
        note.layer.cornerRadius = 12
        note.clipsToBounds = true
        place.addSubview(note)
        // under the top row, or under the sync panel when it is open
        let top = !syncPanel.isHidden && place === view
            ? note.topAnchor.constraint(equalTo: syncPanel.bottomAnchor, constant: 8)
            : note.topAnchor.constraint(equalTo: place.safeAreaLayoutGuide.topAnchor, constant: 72)
        NSLayoutConstraint.activate([
            top,
            note.centerXAnchor.constraint(equalTo: place.centerXAnchor),
            note.widthAnchor.constraint(lessThanOrEqualTo: place.widthAnchor, constant: -32),
            note.heightAnchor.constraint(greaterThanOrEqualToConstant: 44),
        ])
        sleepNote = note
        UIAccessibility.post(notification: .announcement, argument: text)
        DispatchQueue.main.asyncAfter(deadline: .now() + 6) { [weak note] in note?.removeFromSuperview() }
    }
}

// MARK: - Skip intro and recap

extension PlayerViewController {
    private func buildSkipButton() {
        var look = UIButton.Configuration.filled()
        look.baseBackgroundColor = UIColor.black.withAlphaComponent(0.78)
        look.baseForegroundColor = .white
        look.cornerStyle = .medium
        look.contentInsets = NSDirectionalEdgeInsets(top: 10, leading: 18, bottom: 10, trailing: 18)
        skipButton.configuration = look
        skipButton.translatesAutoresizingMaskIntoConstraints = false
        skipButton.isHidden = true
        skipButton.addTarget(self, action: #selector(skipTapped), for: .touchUpInside)
        view.addSubview(skipButton)
        let safe = view.safeAreaLayoutGuide
        // above the slider; on a folded Duo, above the lower panel too
        let low = skipButton.bottomAnchor.constraint(equalTo: safe.bottomAnchor, constant: -76)
        low.priority = .defaultHigh
        NSLayoutConstraint.activate([
            low,
            skipButton.bottomAnchor.constraint(lessThanOrEqualTo: videoView.bottomAnchor, constant: -12),
            skipButton.trailingAnchor.constraint(equalTo: safe.trailingAnchor, constant: -16),
            skipButton.heightAnchor.constraint(greaterThanOrEqualToConstant: 44),
        ])
    }

    /// VLC knows the chapters a moment after the film starts; a file may have none.
    private func readChapters(length: Double) {
        guard !chaptersRead, started, cast == nil, length > 0 else { return }
        if Date().timeIntervalSince(startedAt) > 15 { chaptersRead = true }
        let list = player.chapterDescriptions(ofTitle: player.currentTitleIndex)   // -1: the current one
        guard !list.isEmpty else { return }
        chaptersRead = true
        let chapters = list.enumerated().map { i, c -> ChapterSkips.Chapter in
            let start = Double(c.timeOffset.intValue) / 1000
            var end = start + Double(c.durationTime.intValue) / 1000
            if end <= start { end = i + 1 < list.count ? Double(list[i + 1].timeOffset.intValue) / 1000 : length }
            return (name: c.name ?? "", start: start, end: end)
        }
        segments = ChapterSkips.segments(chapters, length: length)
    }

    /// The button shows inside an intro or a recap: for 8 s by itself, then with the controls. Never with the
    /// picture on a TV, nor beside the next-episode offer.
    private func updateSkip() {
        let here = airplayHost == nil && !onTV && started && !switching && !closing
        let segment = here ? ChapterSkips.active(segments, at: positionSeconds()) : nil
        if segment != skipping {
            skipping = segment
            if let segment {
                skipSince = Date()
                let word = tr(segment.kind == .recap ? "Skip recap" : "Skip intro")
                skipButton.configuration?.title = word
                skipButton.accessibilityLabel = word
                if autoSkip && !autoSkipped.contains(segment.start) {
                    autoSkipped.append(segment.start)
                    skipTapped()
                    return
                }
            }
        }
        let show = skipping != nil && nextBox.isHidden && (tabletopMode || controls.alpha > 0.5 || Date().timeIntervalSince(skipSince) < 8)
        if skipButton.isHidden == show {
            skipButton.isHidden = !show
            if show { view.bringSubviewToFront(skipButton) }
        }
    }

    @objc private func skipTapped() {
        guard let segment = skipping, airplayHost == nil else { return }
        player.time = VLCTime(int: Int32(min(segment.end, 2_000_000) * 1000))
        lastPos = segment.end
        skipButton.isHidden = true
        pictureJumped()
    }
}

// MARK: - The next episode

extension PlayerViewController {
    /// What the page found for the end of the episode `after`.
    func setNext(_ next: NextEpisode, after: String) {
        guard !closing, !itemKey.isEmpty, after == itemKey else { return }
        upcoming = next
    }

    private func buildNextBox() {
        nextBox.translatesAutoresizingMaskIntoConstraints = false
        nextBox.backgroundColor = UIColor.black.withAlphaComponent(0.78)
        nextBox.layer.cornerRadius = 12
        nextBox.isHidden = true
        nextRing.translatesAutoresizingMaskIntoConstraints = false
        nextCount.translatesAutoresizingMaskIntoConstraints = false
        nextCount.font = .monospacedDigitSystemFont(ofSize: 15, weight: .semibold)
        nextCount.textColor = .white
        nextCount.textAlignment = .center
        nextRing.addSubview(nextCount)

        let heading = UILabel()
        heading.text = tr("Next episode")
        heading.font = .systemFont(ofSize: 14, weight: .semibold)
        heading.textColor = .white
        nextName.font = .systemFont(ofSize: 12)
        nextName.textColor = UIColor.white.withAlphaComponent(0.75)
        nextName.lineBreakMode = .byTruncatingTail
        nextName.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)   // the title gives way, not the buttons
        let words = UIStackView(arrangedSubviews: [heading, nextName])
        words.axis = .vertical
        words.spacing = 2

        var go = UIButton.Configuration.filled()
        go.title = tr("Play now")
        go.baseBackgroundColor = UIColor(red: 0.898, green: 0.035, blue: 0.078, alpha: 1)
        go.baseForegroundColor = .white
        go.cornerStyle = .small
        let now = UIButton(type: .system)
        now.configuration = go
        now.addTarget(self, action: #selector(nextTapped), for: .touchUpInside)
        var stop = UIButton.Configuration.plain()
        stop.title = tr("Cancel")
        stop.baseForegroundColor = .white
        let cancel = UIButton(type: .system)
        cancel.configuration = stop
        cancel.addTarget(self, action: #selector(nextCancelTapped), for: .touchUpInside)

        let row = UIStackView(arrangedSubviews: [nextRing, words, now, cancel])
        row.translatesAutoresizingMaskIntoConstraints = false
        row.axis = .horizontal
        row.spacing = 10
        row.alignment = .center
        nextBox.addSubview(row)
        view.addSubview(nextBox)
        let safe = view.safeAreaLayoutGuide
        NSLayoutConstraint.activate([
            nextRing.widthAnchor.constraint(equalToConstant: 40),
            nextRing.heightAnchor.constraint(equalToConstant: 40),
            nextCount.centerXAnchor.constraint(equalTo: nextRing.centerXAnchor),
            nextCount.centerYAnchor.constraint(equalTo: nextRing.centerYAnchor),
            words.widthAnchor.constraint(lessThanOrEqualToConstant: 240),
            row.leadingAnchor.constraint(equalTo: nextBox.leadingAnchor, constant: 12),
            row.trailingAnchor.constraint(equalTo: nextBox.trailingAnchor, constant: -8),
            row.topAnchor.constraint(equalTo: nextBox.topAnchor, constant: 8),
            row.bottomAnchor.constraint(equalTo: nextBox.bottomAnchor, constant: -8),
            nextBox.leadingAnchor.constraint(greaterThanOrEqualTo: safe.leadingAnchor, constant: 8),
            nextBox.trailingAnchor.constraint(equalTo: safe.trailingAnchor, constant: -16),
            nextBox.bottomAnchor.constraint(equalTo: safe.bottomAnchor, constant: -76),
        ])
    }

    /// Asks for the next episode 90 s before the end, and offers it in the last 10 s.
    private func tickNext(len: Double, pos: Double) {
        guard started, !switching, !failed, len > 120, pos > 1, cast != nil || (player.state != .stopping && player.state != .stopped) else { return }
        let paused = cast.map { !$0.isPlaying } ?? (player.state == .paused)
        let left = len - pos
        // credits that run to the end bring the offer to where they begin: the page is asked a minute before
        let credits = ChapterSkips.creditsStart(segments, length: len)
        let inCredits = credits.map { pos >= $0 } ?? false
        if !askedNext && left > 0 && (left <= 90 || (credits.map { pos >= $0 - 60 } ?? false)) && !itemKey.isEmpty {
            askedNext = true
            onNextSoon?(itemKey)
        }
        if !nextBox.isHidden {
            // went back in the episode, or paused before its end: the offer goes away until the end is near again
            if !nextAfterEnd && ((credits.map { pos < $0 - 2 } ?? (left > 12)) || paused) { clearNext() }
        } else if upcoming != nil && !nextDismissed && left > 0 && (left <= 10 || inCredits) && !paused {
            offerNext(seconds: max(1, min(10, Int(left.rounded(.up)))), afterEnd: false)
        }
    }

    private func offerNext(seconds: Int, afterEnd: Bool) {
        guard let next = upcoming, sleep.choice != .endOfEpisode else { return }
        nextAfterEnd = afterEnd
        nextLeft = seconds
        nextName.text = next.title
        nextCount.text = "\(seconds)"
        nextRing.isHidden = !next.auto   // automatic play off: the offer waits for a tap
        nextBox.isHidden = false
        view.bringSubviewToFront(nextBox)
        nextTimer?.invalidate()
        nextTimer = nil
        guard next.auto else { return }
        nextRing.run(seconds: Double(seconds))
        nextTimer = Timer.scheduledTimer(withTimeInterval: 1, repeats: true) { [weak self] _ in self?.nextTick() }
    }

    private func nextTick() {
        guard !closing, !nextBox.isHidden else { return }
        nextLeft -= 1
        nextCount.text = "\(max(0, nextLeft))"
        if nextLeft <= 0 { playNext() }
    }

    private func clearNext() {
        nextTimer?.invalidate()
        nextTimer = nil
        nextAfterEnd = false
        nextBox.isHidden = true
        nextRing.stop()
    }

    @objc private func nextTapped() { playNext() }

    /// Cancel: no more offer for this episode. If it had already ended, the player closes.
    @objc private func nextCancelTapped() {
        let ended = nextAfterEnd
        nextDismissed = true
        clearNext()
        if ended { finish(ended: true) } else { showControls() }
    }

    /// The next episode on this same screen, with a fresh player. The one that ends is reported as seen first.
    private func playNext() {
        guard !closing, airplayHost == nil, let next = upcoming else { return }
        if everStarted { onProgress?(lastPos, knownLength, true) }
        clearNext()
        upcoming = nil
        askedNext = false
        nextDismissed = false
        segments = []
        chaptersRead = false
        autoSkipped = []
        swappedAt = Date()
        heldInBackground = false
        // away from the app: time to start the new player before iOS may pause a silent app
        let task = UIApplication.shared.beginBackgroundTask(expirationHandler: nil)
        DispatchQueue.main.asyncAfter(deadline: .now() + 15) { UIApplication.shared.endBackgroundTask(task) }

        url = next.url
        titleText = next.title
        language = next.language.lowercased()
        subtitleLanguages = next.subtitles.map { $0.lowercased() }.filter { !$0.isEmpty }
        airURL = next.air
        castItems = next.cast
        itemKey = next.key
        spares = next.spares
        versionIndex = 0
        deadVersions = []
        triedAgain = false
        closeSyncPanel()
        subtitleDelay = SubtitleSync.saved(for: itemKey)
        if sleep.choice == .endOfEpisode { setSleep(.off) }   // it was for the episode that is over; minutes go on
        titleLabel.text = titleText
        tableTitle.text = titleText
        started = false
        everStarted = false
        knownLength = 0
        lastPos = max(0, next.start)
        slider.value = 0
        onSwitched?(next.key, next.url, next.title)
        if let castDevice { startCast(castDevice) } else { switchPlayback(to: renderer) }
        showControls()
    }
}

/// The episode that follows the playing one, as the page found it.
struct NextEpisode {
    let key: String
    let url: URL          // never logged
    let title: String
    let start: Double
    let language: String
    let subtitles: [String]
    let air: URL?
    let auto: Bool        // starts by itself after the countdown
    var spares: [SpareVersion] = []
    var cast: [CastItem] = []
}

/// Another version of the title that plays, for when that one cannot be played.
struct SpareVersion: Equatable {
    let url: URL          // never logged
    let air: URL?

    /// What the page sent: https addresses only, six at most.
    static func list(_ any: Any?) -> [SpareVersion] {
        let rows = (any as? [[String: Any]]) ?? []
        let all: [SpareVersion] = rows.compactMap { row in
            guard let s = row["url"] as? String, let url = URL(string: s), url.scheme == "https" else { return nil }
            var air: URL? = nil
            if let a = row["air"] as? String, let u = URL(string: a), u.scheme == "https" { air = u }
            return SpareVersion(url: url, air: air)
        }
        return Array(all.prefix(6))
    }
}

/// A ring that empties over a number of seconds (the "Next episode" countdown).
final class CountdownRing: UIView {
    private let track = CAShapeLayer()
    private let arc = CAShapeLayer()

    override init(frame: CGRect) {
        super.init(frame: frame)
        for shape in [track, arc] {
            shape.fillColor = UIColor.clear.cgColor
            shape.lineWidth = 3
            layer.addSublayer(shape)
        }
        track.strokeColor = UIColor.white.withAlphaComponent(0.25).cgColor
        arc.strokeColor = UIColor(red: 0.898, green: 0.035, blue: 0.078, alpha: 1).cgColor
        arc.lineCap = .round
        arc.strokeEnd = 0
    }
    required init?(coder: NSCoder) { fatalError("not used") }

    override func layoutSubviews() {
        super.layoutSubviews()
        let radius: CGFloat = max(1, min(bounds.width, bounds.height) / 2 - 2)
        let path = UIBezierPath(arcCenter: CGPoint(x: bounds.midX, y: bounds.midY), radius: radius,
                                startAngle: -CGFloat.pi / 2, endAngle: CGFloat.pi * 1.5, clockwise: true)
        track.path = path.cgPath
        arc.path = path.cgPath
    }

    /// Fills the ring from empty to full over `seconds`.
    func run(seconds: Double) {
        arc.removeAllAnimations()
        arc.strokeEnd = 1
        let fill = CABasicAnimation(keyPath: "strokeEnd")
        fill.fromValue = 0
        fill.toValue = 1
        fill.duration = seconds
        arc.add(fill, forKey: "fill")
    }

    func stop() {
        arc.removeAllAnimations()
        arc.strokeEnd = 0
    }
}

// MARK: - Picture in Picture

extension PlayerViewController {
    private func setupPip() {
        renderView.playerNow = { [weak self] in self?.player }
        renderView.onChange = { [weak self] open in self?.pipChanged(open) }
        let center = NotificationCenter.default
        center.addObserver(self, selector: #selector(appReturns), name: UIApplication.willEnterForegroundNotification, object: nil)
        updatePip()
    }

    /// The button shows while the small window can open; leaving the app opens it without the button.
    private func updatePip() {
        let free = !closing && airplayHost == nil && !onTV
        renderView.allowed = free
        let view = renderView
        pipButton.isHidden = !PictureView.supported || !free
        pipButton.isEnabled = view.canFloat
        pipButton.alpha = view.canFloat ? 1 : 0.4
    }

    @objc private func pipTapped() {
        renderView.toggle()
        showControls()
    }

    private func pictureJumped() {
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.4) { [weak self] in self?.renderView.refresh() }
    }

    private func pipChanged(_ open: Bool) {
        guard !closing else { return }
        pipButton.setImage(open ? AVPictureInPictureController.pictureInPictureButtonStopImage
                                : AVPictureInPictureController.pictureInPictureButtonStartImage, for: .normal)
        updatePip()
        guard !open else { return }
        // Closed with its X, away from the app: stop playing. (Its other button brings the app back, which is soon in front.)
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.8) { [weak self] in
            guard let self, !self.closing, !self.floating, self.renderer == nil, self.cast == nil,
                  Date().timeIntervalSince(self.swappedAt) > 3,   // closed by the move to the next episode, not by a person
                  UIApplication.shared.applicationState == .background else { return }
            self.heldInBackground = true
            self.player.pause()
            self.updateNowPlaying()
        }
    }
    private var floating: Bool { renderView.isFloating }

    /// The app is in front again: the picture goes back to its place.
    @objc private func appReturns() {
        heldInBackground = false
        cast?.resume()
        renderView.stopFloating()
    }

    /// Something started while the app was away and its small window closed: it waits.
    private func holdIfAway() {
        if heldInBackground && UIApplication.shared.applicationState == .background { player.pause() } else { heldInBackground = false }
    }

    func mediaPlayerTrackSelected(_ trackType: VLCMedia.TrackType, selectedId: String, unselectedId: String) {
        guard trackType == .text, !subtitlesWanted, !closing else { return }
        DispatchQueue.main.async { [weak self] in
            guard let self, !self.closing, !self.subtitlesWanted, self.player.currentVideoSubTitleIndex >= 0 else { return }
            self.player.currentVideoSubTitleIndex = -1
        }
    }
}

// MARK: - Play on TV

extension PlayerViewController: VLCRendererDiscovererDelegate {
    private var onTV: Bool { renderer != nil || cast != nil || externalWindow != nil }
    /// Fill crops the picture: only on the phone's own screen. A TV always gets the whole picture.
    private var cropping: Bool { fill && !onTV }

    // MARK: players

    private func makeMedia(at seconds: Double) -> VLCMedia? {
        guard let media = VLCMedia(url: url) else { return nil }
        media.addOption(":network-caching=3000")
        // not VLC's own start option: VLC 4 would count the time from there and could not go back before it
        resumeAt = seconds > 5 ? seconds : 0
        resumeRetried = false
        resumeFloor = resumeAt
        if renderer != nil {
            media.addOption(":sout-chromecast-show-perf-warning=0")   // there is no dialog here to answer VLC's question
        }
        return media
    }

    private func startPlayer() {
        player.delegate = self
        player.drawable = renderView
        if let item = renderer, !player.setRendererItem(item) {   // before the first play()
            castFailed()
            return
        }
        switchedAt = Date()
        begun = false
        failed = false
        subtitlesWanted = false
        guard let media = makeMedia(at: lastPos) else { showPlayError(); return }
        player.media = media
        player.play()
        applyFill(force: true)
    }

    /// Lets the current player go. Stopping runs off the main thread: a stalled stream must not freeze the screen.
    private func detachPlayer(_ done: @escaping () -> Void) {
        let old = player
        renderView.detach()
        player = VLCEngine.makePlayer()
        subtitleRel = 16
        shownFit = nil
        VLCEngine.retire(old, done: done)
    }

    private func rememberPosition() {
        guard started else { return }
        let pos = positionSeconds()
        if pos > 1 { lastPos = pos }
        let len = lengthSeconds()
        if len > 0 { knownLength = len }
    }

    /// Carries on from the same place on a Chromecast, or (nil) on the phone.
    private func switchPlayback(to item: VLCRendererItem?) {
        guard !closing, airplayHost == nil else { return }
        if nextAfterEnd { endCast(); renderer = item; playNext(); return }   // the episode is over: the next one is what moves
        clearNext()
        rememberPosition()
        endCast()
        resumeFloor = lastPos
        renderer = item
        switching = true
        switchGeneration += 1
        let generation = switchGeneration
        switchedAt = Date()
        switchBaseline = nil
        started = false
        pickedAudio = false
        pickedSubs = false
        detachPlayer { [weak self] in
            guard let self, !self.closing, generation == self.switchGeneration else { return }
            try? AVAudioSession.sharedInstance().setActive(true)   // VLC switches it off when it stops
            self.startPlayer()
        }
        updateExternalScreen()
        guard item != nil else { return }
        // A 4K film can take a while to start on a Chromecast, and VLC may not report its time there:
        // a player that says it is playing is kept, and anything else is brought back to the phone.
        DispatchQueue.main.asyncAfter(deadline: .now() + 45) { [weak self] in
            guard let self, !self.closing, generation == self.switchGeneration, self.switching else { return }
            if self.player.state == .playing || self.player.isPlaying {
                self.switchSucceeded(at: max(self.rawSeconds(), self.resumeFloor))
            } else {
                self.castFailed()
            }
        }
    }

    private func switchSucceeded(at time: Double) {
        switching = false
        started = true
        everStarted = true
        startedAt = Date()
        lastSent = Date()
        player.currentVideoSubTitleIndex = -1
        let rate = playbackRates[playbackRateIndex]
        if rate != 1 { player.rate = rate }
        if resumeFloor > 20 && time < resumeFloor - 15 {   // the start time was not taken
            player.time = VLCTime(int: Int32(min(resumeFloor, 2_000_000) * 1000))
        }
        if !deadVersions.isEmpty {
            noticeUntil = .distantPast
            onDeadVersions?(itemKey, deadVersions)
            deadVersions = []
        }
        updateModes()
    }

    private func switchingStateChanged(_ state: VLCMediaPlayerState) {
        if renderer != nil {
            let gone = state == .stopped && Date().timeIntervalSince(switchedAt) > 3
            if state == .error || gone { castFailed() }
        } else if state == .error || state == .stopped {
            let len = lengthSeconds()
            if state == .stopped && len > 0 && lastPos > len - 120 {
                finish(ended: true)
            } else {
                switching = false
                failed = true
                showPlayError()
            }
        }
    }

    /// Carries on from the same place on a Chromecast that fetches the film by itself. The phone is the remote control and may lock.
    private func startCast(_ device: CastDevice) {
        guard !closing, airplayHost == nil else { return }
        if nextAfterEnd { castDevice = device; renderer = nil; playNext(); return }
        clearNext()
        closeSyncPanel()
        rememberPosition()
        cast?.stop(leave: castDevice == device)
        resumeAt = 0
        resumeFloor = lastPos
        renderer = nil
        castDevice = device
        castPlaying = false
        switching = true
        switchGeneration += 1
        switchedAt = Date()
        started = false
        failed = false
        pickedAudio = false
        pickedSubs = false
        var items = castItems
        if items.isEmpty {       // an older page: the MP4 first, then what plays here
            items = ([airURL, url] + spares.map { $0.air ?? $0.url }).compactMap { $0 }.map { CastItem(url: $0) }
        }
        let session = CastSession(endpoint: device.endpoint, title: titleText, items: items, at: lastPos, rate: Double(playbackRates[playbackRateIndex]))
        cast = session
        let mine: (@escaping (PlayerViewController) -> Void) -> () -> Void = { [weak self, weak session] act in
            return { if let self, let session, !self.closing, self.cast === session { act(self) } }
        }
        session.onStarted = mine { me in
            me.switching = false
            me.started = true
            me.everStarted = true
            me.startedAt = Date()
            me.lastSent = Date()
            me.noticeUntil = .distantPast
            me.updateModes()
        }
        session.onChange = mine { me in
            me.updatePlayIcon()
            me.updateNowPlaying()
            guard me.started, me.castPlaying != me.isRunning else { return }
            me.castPlaying = me.isRunning
            me.reportState(me.castPlaying)
        }
        session.onFailed = mine { $0.castFailed() }
        session.onStopped = mine { $0.finish(ended: false) }
        session.onEnded = mine { me in
            let len = me.lengthSeconds()
            if len > 0 { me.lastPos = len; me.knownLength = len }
            if let next = me.upcoming, !me.nextDismissed, me.sleep.choice != .endOfEpisode {
                if next.auto && (!me.nextBox.isHidden || UIApplication.shared.applicationState != .active) { me.playNext() } else { me.offerNext(seconds: 10, afterEnd: true) }
            } else {
                me.finish(ended: true)
            }
        }
        detachPlayer {}
        updateExternalScreen()
        session.start()
    }

    private func endCast() {
        cast?.stop()
        cast = nil
        castDevice = nil
    }

    private func castFailed() {
        guard !closing, let name = castDevice?.name ?? renderer?.name else { return }
        notice = String(format: tr("Could not play on %@."), name)
        if let why = cast?.why { notice += "\n" + tr(why) }
        noticeUntil = Date().addingTimeInterval(8)
        switchPlayback(to: nil)
    }

    private func showPlayError() {
        if playAnotherVersion() { return }
        noticeUntil = .distantPast
        messageLabel.text = url.isFileURL
            ? tr("This download could not be played.\nClose, delete it and download it again.")
            : versionIndex > 0
            ? tr("No version could be played.\nCheck the connection and try again later.")
            : tr("This version could not be played.\nClose and pick another version.")
        showControls()
    }

    /// The next version of the same title, from the same place. False when there is none left.
    private func playAnotherVersion() -> Bool {
        guard !closing, !url.isFileURL, airplayHost == nil, !heldInBackground else { return false }
        if everStarted && !triedAgain {
            triedAgain = true      // it did play: most often the connection was lost for a moment
        } else {
            guard !spares.isEmpty else { return false }
            let other = spares.removeFirst()
            deadVersions.append(versionIndex)
            versionIndex += 1
            url = other.url
            airURL = other.air
            // another file may be cut differently
            segments = []
            chaptersRead = false
            autoSkipped = []
            notice = tr("This version does not play. Trying another one…")
            noticeUntil = Date().addingTimeInterval(8)
        }
        let task = UIApplication.shared.beginBackgroundTask(expirationHandler: nil)
        DispatchQueue.main.asyncAfter(deadline: .now() + 15) { UIApplication.shared.endBackgroundTask(task) }
        switchPlayback(to: renderer)
        refreshMessage()
        showControls()
        return true
    }

    private func refreshMessage() {
        if Date() < noticeUntil {
            messageLabel.text = notice
        } else if let name = castDevice?.name ?? renderer?.name {
            messageLabel.text = String(format: switching ? tr("Connecting to %@…") : tr("Playing on %@"), name)
        } else if !started {
            messageLabel.text = tr("Loading…")
        } else {
            // VLC says "playing" a little before the first picture
            let waiting = Date().timeIntervalSince(startedAt) < 15 && !player.hasVideoOut
            messageLabel.text = waiting ? tr("Loading…") : (externalWindow != nil ? tr("Playing on the TV") : "")
        }
    }

    private func updateModes() {
        guard !closing else { return }
        let red = UIColor(red: 0.9, green: 0.04, blue: 0.08, alpha: 1)
        tvButton.tintColor = renderer != nil || cast != nil ? red : .white
        tableTVButton.tintColor = tvButton.tintColor
        fitButton.isHidden = onTV
        tableFitButton.isEnabled = !onTV
        tableFitButton.alpha = onTV ? 0.4 : 1
        refreshMessage()
        applyFill(force: true)
        showControls()
    }

    // MARK: second screen (Screen Mirroring, cable)

    /// From iOS 27 the system offers the external screen only to a screen that registers for it.
    private func registerExternalDisplay() {
        if #available(iOS 27.0, *) {
            let configuration = UISceneConfiguration()
            configuration.delegateClass = ExternalSceneDelegate.self
            let accessory = UISceneAccessory.externalNonInteractive(sceneConfiguration: configuration)
            displayRegistration = registerSceneAccessory(accessory)
        }
    }

    @objc private func externalScreenChanged() { updateExternalScreen() }

    /// With a TV connected as a screen, the film alone goes there, full screen; the controls stay on the phone.
    private func updateExternalScreen() {
        let unwanted = closing || renderer != nil || cast != nil || airplayHost != nil
        let scene: UIWindowScene? = unwanted ? nil : ExternalSceneDelegate.current
        if let window = externalWindow, scene == nil || window.windowScene !== scene {
            renderView.frame = videoView.bounds
            videoView.addSubview(renderView)
            window.isHidden = true
            window.windowScene = nil
            externalWindow = nil
        }
        if let scene, externalWindow == nil {
            let window = UIWindow(windowScene: scene)
            let page = UIViewController()
            page.view.backgroundColor = .black
            page.view.frame = window.bounds
            window.rootViewController = page
            window.isHidden = false
            renderView.frame = page.view.bounds
            page.view.addSubview(renderView)
            externalWindow = window
        }
        if #available(iOS 27.0, *), let registration = displayRegistration as? UISceneAccessoryRegistration,
           registration.isEnabled == unwanted {
            registration.isEnabled = !unwanted
        }
        updateModes()
    }

    // MARK: the TV button

    @objc private func tvTapped(_ sender: UIButton) {
        hideWork?.cancel()
        startDiscovery()
        presentTVSheet(from: sender, animated: true)
    }

    /// Only on first use, so that iOS asks for the local network only then.
    private func startDiscovery() {
        guard url.isFileURL else {
            castBrowser.onChange = { [weak self] devices in
                guard let self, !self.closing, devices != self.castDevices else { return }
                self.castDevices = devices
                self.scheduleSheetRefresh()
            }
            castBrowser.start()
            return
        }
        guard discoverers.isEmpty else { return }
        for description in VLCRendererDiscoverer.list() ?? [] {
            guard let discoverer = VLCRendererDiscoverer(name: description.name) else { continue }
            discoverer.delegate = self
            if discoverer.start() { discoverers.append(discoverer) }
        }
    }

    private func presentTVSheet(from source: UIView, animated: Bool) {
        guard !closing, presentedViewController == nil else { return }
        let direct = !url.isFileURL
        let searching = (direct ? castDevices.isEmpty : renderers.isEmpty) && renderer == nil && cast == nil
        // what interrupted the last AirPlay, if anything did: a screenshot of it tells what to repair
        let report = AirplayKeeper.lastReport.map { tr("Last AirPlay, interrupted after") + "\n" + $0 }
        let sheet = UIAlertController(title: tr("Play on TV"), message: searching && report == nil ? tr("Looking for devices…") : report, preferredStyle: .actionSheet)
        if let current = castDevice?.name ?? renderer?.name {
            sheet.addAction(UIAlertAction(title: String(format: tr("Stop casting to %@"), current), style: .destructive) { [weak self] _ in
                self?.tvSheet = nil
                self?.noticeUntil = Date.distantPast
                self?.switchPlayback(to: nil)
            })
        }
        for device in castDevices where direct && device.id != castDevice?.id {
            sheet.addAction(UIAlertAction(title: device.name, style: .default) { [weak self] _ in
                self?.tvSheet = nil
                self?.noticeUntil = Date.distantPast
                self?.startCast(device)
            })
        }
        for item in renderers where !direct && item.name != renderer?.name {
            sheet.addAction(UIAlertAction(title: item.name, style: .default) { [weak self] _ in
                self?.tvSheet = nil
                self?.noticeUntil = Date.distantPast
                self?.switchPlayback(to: item)
            })
        }
        sheet.addAction(UIAlertAction(title: "AirPlay", style: .default) { [weak self] _ in
            self?.tvSheet = nil
            self?.airplayTapped()
        })
        sheet.addAction(UIAlertAction(title: tr("Cancel"), style: .cancel) { [weak self] _ in
            self?.tvSheet = nil
            self?.showControls()
        })
        sheet.popoverPresentationController?.sourceView = source
        sheet.popoverPresentationController?.sourceRect = source.bounds
        tvSheet = sheet
        tvSource = source
        present(sheet, animated: animated)
    }

    /// Devices turn up seconds later: the open sheet is replaced by a fresh one.
    private func scheduleSheetRefresh() {
        sheetRefresh?.cancel()
        let work = DispatchWorkItem { [weak self] in
            guard let self, !self.closing, let sheet = self.tvSheet, self.presentedViewController === sheet,
                  !sheet.isBeingDismissed, let source = self.tvSource else { return }
            if sheet.isBeingPresented { self.scheduleSheetRefresh(); return }
            sheet.dismiss(animated: false) { [weak self] in
                self?.tvSheet = nil
                self?.presentTVSheet(from: source, animated: false)
            }
        }
        sheetRefresh = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.4, execute: work)
    }

    func rendererDiscovererItemAdded(_ rendererDiscoverer: VLCRendererDiscoverer, item: VLCRendererItem) {
        DispatchQueue.main.async { [weak self] in
            guard let self, !self.closing else { return }
            self.renderers.removeAll { $0.name == item.name }
            self.renderers.append(item)
            self.scheduleSheetRefresh()
        }
    }

    func rendererDiscovererItemDeleted(_ rendererDiscoverer: VLCRendererDiscoverer, item: VLCRendererItem) {
        DispatchQueue.main.async { [weak self] in
            guard let self, !self.closing else { return }
            self.renderers.removeAll { $0.name == item.name }
            self.scheduleSheetRefresh()
        }
    }

    // MARK: AirPlay

    /// VLC cannot send its picture over AirPlay: VLC stops and AVPlayer plays an MP4 of the film.
    private func airplayTapped() {
        guard !closing, airplayHost == nil else { return }
        let playable = ["mp4", "m4v", "mov", "m3u8"].contains(url.pathExtension.lowercased())
        let target: URL? = playable ? url : airURL
        if let target { startAirplay(target) } else { showMirroringHelp() }
    }

    private func showMirroringHelp() {
        guard !closing else { return }
        let why = url.isFileURL
            ? tr("This download can't be sent by AirPlay directly. Open Control Center, tap Screen Mirroring and pick your TV. The film fills the TV and the controls stay here.")
            : tr("This version can't be sent by AirPlay directly. Open Control Center, tap Screen Mirroring and pick your TV. The film fills the TV and the controls stay here.")
        let alert = UIAlertController(title: tr("Use Screen Mirroring"),
                                      message: why,
                                      preferredStyle: .alert)
        alert.addAction(UIAlertAction(title: "OK", style: .default))
        present(alert, animated: true)
    }

    private func startAirplay(_ target: URL) {
        rememberPosition()
        endCast()
        let resumeAt = lastPos
        clearNext()
        closeSyncPanel()
        hideWork?.cancel()
        renderer = nil
        switching = false
        switchGeneration += 1
        noticeUntil = Date.distantPast
        started = false
        pickedAudio = false
        pickedSubs = false
        lastSent = Date()

        let host = AVPlayerViewController()
        host.allowsPictureInPicturePlayback = false   // PiP would close this screen and hand the film back to VLC
        host.modalPresentationStyle = .fullScreen
        airplayHost = host
        airplayShown = false
        detachPlayer { [weak self] in self?.openAirplay(host, target: target, resumeAt: resumeAt) }
        updateExternalScreen()
    }

    private func openAirplay(_ host: AVPlayerViewController, target: URL, resumeAt: Double) {
        guard !closing, airplayHost === host else { return }
        if presentedViewController != nil {   // the sheet is still leaving
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) { [weak self] in
                self?.openAirplay(host, target: target, resumeAt: resumeAt)
            }
            return
        }
        // VLC switches the app's sound off when it stops: on again, or iOS cuts AirPlay in the background
        try? AVAudioSession.sharedInstance().setCategory(.playback, mode: .moviePlayback)
        try? AVAudioSession.sharedInstance().setActive(true)
        let avPlayer = AVPlayer()
        let keeper = AirplayKeeper(player: avPlayer, url: target, live: false, start: resumeAt)
        keeper.gaveUp = { [weak self] why in self?.airplayFailed(why) }
        keeper.ended = { [weak self] in self?.airplayReachedEnd() }
        airplayKeeper = keeper
        host.player = avPlayer
        present(host, animated: true) { [weak self] in
            self?.airplayShown = true
            keeper.play()
        }
    }

    /// Keeps lastPos at AVPlayer's position, once it has reached the resume point.
    private func readAirplayPosition() {
        guard let t = airplayKeeper?.position else { return }
        lastPos = t
        everStarted = true
    }

    private func airplayTick() {
        guard let host = airplayHost else { return }
        if airplayShown && host.presentingViewController == nil { endAirplay(); return }
        airplayKeeper?.tick()
        readAirplayPosition()
        let playing = (host.player?.rate ?? 0) > 0
        if playing && everStarted && Date().timeIntervalSince(lastSent) > 20 {
            lastSent = Date()
            onProgress?(lastPos, lengthSeconds(), false)
        }
    }

    private func clearAirplay() {
        airplayKeeper?.stop()
        airplayKeeper = nil
        airplayHost?.player?.pause()
        airplayHost?.player = nil
        airplayHost = nil
        airplayShown = false
    }

    /// Back from the AirPlay screen: VLC takes over again, where AVPlayer was.
    private func endAirplay() {
        guard let host = airplayHost, airplayShown, host.presentingViewController == nil else { return }
        readAirplayPosition()
        let len = lengthSeconds()
        if len > 0 { knownLength = len }
        clearAirplay()
        guard !closing else { return }
        if everStarted { onProgress?(lastPos, knownLength, false) }
        switchPlayback(to: nil)
    }

    private func airplayFailed(_ why: String) {
        guard !closing, let host = airplayHost else { return }
        if host.isBeingPresented {
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) { [weak self] in self?.airplayFailed(why) }
            return
        }
        host.dismiss(animated: true) { [weak self] in
            guard let self else { return }
            let played = self.airplayKeeper?.everPlayed ?? false
            self.endAirplay()
            if !played { self.showMirroringHelp(); return }
            let alert = UIAlertController(title: tr("AirPlay stopped"), message: String(format: tr("The stream could not be reopened after several tries.\n(%@)"), why), preferredStyle: .alert)
            alert.addAction(UIAlertAction(title: "OK", style: .default))
            self.present(alert, animated: true)
        }
    }

    private func airplayReachedEnd() {
        DispatchQueue.main.async { [weak self] in
            guard let self, !self.closing, let host = self.airplayHost else { return }
            let len = self.lengthSeconds()
            if self.knownLength > 0 && len < self.knownLength - 300 {
                // a much shorter file than the film: not the end of the film
                host.dismiss(animated: true) { [weak self] in self?.endAirplay() }
            } else {
                if len > 0 { self.lastPos = len }
                self.everStarted = true
                self.finish(ended: true)
            }
        }
    }
}


/// The player's own view: a short touch that barely moves is a tap. Buttons, sliders and menus keep their touches
/// (they never pass them on), so only touches on the picture and on the empty parts of the controls get here.
final class TapView: UIView {
    var onTap: ((CGPoint) -> Void)?
    private var downAt: Date?
    private var downPoint: CGPoint = .zero

    override func touchesBegan(_ touches: Set<UITouch>, with event: UIEvent?) {
        super.touchesBegan(touches, with: event)
        guard let t = touches.first, (event?.allTouches?.count ?? 1) == 1 else { downAt = nil; return }
        downAt = Date()
        downPoint = t.location(in: self)
    }

    override func touchesMoved(_ touches: Set<UITouch>, with event: UIEvent?) {
        super.touchesMoved(touches, with: event)
        guard let t = touches.first, downAt != nil else { return }
        let p = t.location(in: self)
        let dx: CGFloat = p.x - downPoint.x
        let dy: CGFloat = p.y - downPoint.y
        if dx * dx + dy * dy > 144 { downAt = nil }   // moved more than 12 pt: a swipe, not a tap
    }

    override func touchesEnded(_ touches: Set<UITouch>, with event: UIEvent?) {
        super.touchesEnded(touches, with: event)
        guard let start = downAt else { return }
        downAt = nil
        guard Date().timeIntervalSince(start) < 0.5 else { return }
        onTap?(downPoint)
    }

    override func touchesCancelled(_ touches: Set<UITouch>, with event: UIEvent?) {
        super.touchesCancelled(touches, with: event)
        downAt = nil
    }
}
