import UIKit
import WebKit
import AVFoundation
import WidgetKit
import Network

/// The Atrium page, full screen. The page is the one hosted on GitHub, so every update to it arrives by itself.
/// What the page cannot do, this app does: play a video with VLC's engine (any format, any sound track), and
/// hand links to other apps.
final class WebViewController: UIViewController, WKNavigationDelegate, WKUIDelegate, WKScriptMessageHandler {
    static let home = URL(string: "https://jeysxn9321.github.io/Atrium/")!
    static let host = "jeysxn9321.github.io"

    /// The TestFlight build may carry the owner's Stremio sign-in (a file the build adds from a repository secret, never in the
    /// code or in the public download), so that testers need no account. The page takes it up only where nobody is signed in.
    static func sharedSignIn(from url: URL? = Bundle.main.url(forResource: "shared-signin", withExtension: "txt")) -> String? {
        guard let url, let text = try? String(contentsOf: url, encoding: .utf8) else { return nil }
        let key = text.trimmingCharacters(in: .whitespacesAndNewlines)
        // letters, digits and + / = _ - only: it goes inside a script
        guard key.range(of: #"\A[A-Za-z0-9+/=_-]{8,2000}\z"#, options: .regularExpression) != nil else { return nil }
        return "if (location.host === '\(host)') window.AtriumShared = '\(key)';"
    }

    static let okSchemes: Set<String> = ["https", "http", "vlc-x-callback", "infuse", "shareddocuments"]
    private var web: WKWebView!
    private weak var player: PlayerViewController?
    private var widgetMessagesReceived = 0
    private var widgetLastCounts = [String: Int]()
    private var widgetLastSaveSucceeded = false
    private var pendingRoute: AtriumRoute?
    private var startupAudioPlayed = false
    private var startupAudioEngine: AVAudioEngine?
    private var startupAudioNode: AVAudioPlayerNode?
    private var preparedStartupBuffer: AVAudioPCMBuffer?
    // Without the network, or with the site down, the copy of the page that came with the app is shown.
    private var showingCopy = false
    private var copyNavigation: WKNavigation?
    private var answerTimeout: DispatchWorkItem?
    private let offlineBanner = UIStackView()
    private let failedScreen = UIView()
    private var retryButtons: [UIButton] = []
    private let network = NWPathMonitor()
    private var networkWasDown = false
    private var returnWanted = false     // the network is back, and the online page waits for a quiet moment
    private var probing = false
    private var firstPath = true         // the first word from the network monitor: is there a network at launch?
    private var answered = false         // a page is on the screen
    private var sentArt: Set<String> = []   // download pictures this page has already
    private let startupAudioQueue = DispatchQueue(label: "atrium.intro.audio", qos: .userInitiated)

    override var preferredStatusBarStyle: UIStatusBarStyle { .lightContent }
    override var prefersHomeIndicatorAutoHidden: Bool { false }

    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = UIColor(red: 0.043, green: 0.043, blue: 0.051, alpha: 1)

        let config = WKWebViewConfiguration()
        config.allowsInlineMediaPlayback = true
        config.mediaTypesRequiringUserActionForPlayback = []
        config.applicationNameForUserAgent = "Version/18.0 Mobile/15E148 Safari/604.1 AtriumApp/1"
        config.userContentController.add(WeakHandler(self), name: "atrium")
        // tells the page what this version of the app can do, so that it offers nothing more
        config.userContentController.addUserScript(WKUserScript(source: "window.AtriumFeatures = ['next', 'report', 'downloads', 'webget', 'skips', 'alerts', 'resume', 'index', 'photo', 'haptics'];",
                                                                injectionTime: .atDocumentStart, forMainFrameOnly: true))
        if let script = Self.sharedSignIn() {
            config.userContentController.addUserScript(WKUserScript(source: script, injectionTime: .atDocumentStart, forMainFrameOnly: true))
        }
        // Read only visible catalogue titles from the trusted Atrium page.
        // No credentials, account tokens, or playback URLs are sent to widgets.
        let widgetSync = """
        (function() {
          if (window.__atriumWidgetSync) return;
          window.__atriumWidgetSync = true;
          function collect() {
            if (location.hostname !== 'jeysxn9321.github.io') return;
            var rows = Array.from(document.querySelectorAll('#rows .row'));
            if (!rows.length) return;
            function cards(row, max) {
              if (!row) return [];
              return Array.from(row.querySelectorAll('.card')).slice(0,max).map(function(card, i) {
                var titleNode = card.querySelector('.cap b') || card.querySelector('.fallback');
                var image = card.querySelector('img:not(.tl)');
                var title = (titleNode && titleNode.textContent || image && image.alt || '').trim().slice(0,120);
                var subtitle = card.querySelector('.cap span');
                var progress = card.querySelector('.bar i');
                var value = progress ? parseFloat(progress.style.width) / 100 : null;
                return {id: String(i) + ':' + title,
                  title: title,
                  subtitle: subtitle ? subtitle.textContent.trim().slice(0,100) : '',
                  progress: value !== null && isFinite(value) ? value : null,
                  image: image && /^https:/.test(image.currentSrc || image.src || '') ? (image.currentSrc || image.src) : null,
                  url: 'atrium://home'};
              }).filter(function(x) { return x.title; });
            }
            function byTitle(name) {
              return rows.find(function(row) {
                // data-k keeps the English name when the page is in French
                var heading = row.querySelector('h2,h3,.rowtitle,.row-title');
                var text = row.dataset.k || (heading && heading.textContent.trim().toLowerCase()) || '';
                return text.startsWith(name);
              });
            }
            var snapshot = {
              continueWatching: cards(document.getElementById('contRow') || byTitle('continue watching'), 8),
              discover: cards(byTitle('popular movies') || byTitle('trending') || rows.find(function(r){return r.id !== 'contRow';}), 8),
              library: cards(byTitle('my list'), 8)
            };
            if (!snapshot.continueWatching.length && !snapshot.discover.length && !snapshot.library.length) return;
            try { window.webkit.messageHandlers.atrium.postMessage({cmd:'widgets', snapshot:snapshot}); } catch(e) {}
          }
          // The whole Somnia list, once per page load: its widget picks three films a day from it.
          function sendSomnia() {
            if (location.hostname !== 'jeysxn9321.github.io') return;
            try {
              if (typeof SR === 'undefined' || !SR.length) return;
              var films = SR.map(function(m) { return {id: m.id, name: m.name, year: String(m.year), genre: m.genre}; });
              window.webkit.messageHandlers.atrium.postMessage({cmd:'somnia', films:films});
            } catch(e) {}
          }
          var pending;
          var observer = new MutationObserver(function() {
            clearTimeout(pending);
            pending = setTimeout(collect, 500);
          });
          function start() {
            if (!document.body) return;
            observer.observe(document.body, {childList:true,subtree:true});
            setTimeout(collect, 3000);
            setTimeout(sendSomnia, 3000);
            setInterval(collect, 15000);
          }
          if (document.readyState === 'loading') document.addEventListener('DOMContentLoaded', start);
          else start();
        })();
        """
        config.userContentController.addUserScript(WKUserScript(source: widgetSync, injectionTime: .atDocumentEnd, forMainFrameOnly: true))

        web = WKWebView(frame: .zero, configuration: config)
        web.translatesAutoresizingMaskIntoConstraints = false
        web.navigationDelegate = self
        web.uiDelegate = self
        web.isOpaque = false
        web.backgroundColor = view.backgroundColor
        web.scrollView.backgroundColor = view.backgroundColor
        web.scrollView.contentInsetAdjustmentBehavior = .never
        web.allowsBackForwardNavigationGestures = false
        if #available(iOS 16.4, *) { web.isInspectable = true }
        view.addSubview(web)
        let widgetDiagnosticGesture = UILongPressGestureRecognizer(target: self, action: #selector(showWidgetDiagnostics(_:)))
        widgetDiagnosticGesture.numberOfTouchesRequired = 2
        widgetDiagnosticGesture.minimumPressDuration = 1.5
        widgetDiagnosticGesture.cancelsTouchesInView = false
        web.addGestureRecognizer(widgetDiagnosticGesture)
        NSLayoutConstraint.activate([
            web.topAnchor.constraint(equalTo: view.topAnchor),
            web.bottomAnchor.constraint(equalTo: view.bottomAnchor),
            web.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            web.trailingAnchor.constraint(equalTo: view.trailingAnchor),
        ])
        buildOfflineViews()
        watchNetwork()
        prepareStartupAudio()
        Downloads.shared.onChange = { [weak self] in self?.pushDownloads() }
        Downloads.shared.onArt = { [weak self] key in self?.sentArt.remove(key); self?.sendArt(key) }
        loadOnline()
    }

    // MARK: the online page, and the copy for when it cannot be reached

    private func loadOnline() {
        answerTimeout?.cancel()
        let work = DispatchWorkItem { [weak self] in
            self?.web.stopLoading()
            self?.loadFailed()
        }
        answerTimeout = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 12, execute: work)
        web.load(URLRequest(url: WebViewController.home))
    }

    /// The copy is loaded with the site's own address as its base: the same origin, so the sign-in and everything else
    /// kept in localStorage is there, and messages come from the same host as always (the check is unchanged).
    private func loadFailed() {
        answerTimeout?.cancel()
        if let file = Bundle.main.url(forResource: "index", withExtension: "html"),
           let html = try? String(contentsOf: file, encoding: .utf8) {
            showingCopy = true
            copyNavigation = web.loadHTMLString(html, baseURL: WebViewController.home)
            failedScreen.isHidden = true
            offlineBanner.isHidden = false
            view.bringSubviewToFront(offlineBanner)
        } else {
            showingCopy = false
            offlineBanner.isHidden = true
            failedScreen.isHidden = false
            view.bringSubviewToFront(failedScreen)
        }
    }

    private var needsRetry: Bool { showingCopy || !failedScreen.isHidden }

    private func retryButton() -> UIButton {
        var look = UIButton.Configuration.filled()
        look.title = tr("Retry")
        look.baseBackgroundColor = UIColor(red: 0.898, green: 0.035, blue: 0.078, alpha: 1)
        look.baseForegroundColor = .white
        look.cornerStyle = .capsule
        let button = UIButton(type: .system)
        button.configuration = look
        button.addTarget(self, action: #selector(retryTapped), for: .touchUpInside)
        retryButtons.append(button)
        return button
    }

    private func buildOfflineViews() {
        let word = UILabel()
        word.text = tr("Offline copy")
        word.textColor = .white
        word.font = .systemFont(ofSize: 14, weight: .semibold)
        offlineBanner.addArrangedSubview(word)
        offlineBanner.addArrangedSubview(retryButton())
        offlineBanner.axis = .horizontal
        offlineBanner.spacing = 12
        offlineBanner.alignment = .center
        offlineBanner.isLayoutMarginsRelativeArrangement = true
        offlineBanner.directionalLayoutMargins = NSDirectionalEdgeInsets(top: 6, leading: 16, bottom: 6, trailing: 6)
        offlineBanner.backgroundColor = UIColor(white: 0.12, alpha: 0.96)
        offlineBanner.layer.cornerRadius = 24
        offlineBanner.translatesAutoresizingMaskIntoConstraints = false
        offlineBanner.isHidden = true
        view.addSubview(offlineBanner)

        let title = UILabel()
        title.text = tr("Atrium can't be reached")
        title.textColor = .white
        title.font = .systemFont(ofSize: 20, weight: .bold)
        let hint = UILabel()
        hint.text = tr("Check the connection and try again.")
        hint.textColor = UIColor.white.withAlphaComponent(0.7)
        hint.font = .systemFont(ofSize: 15)
        for label in [title, hint] { label.numberOfLines = 0; label.textAlignment = .center }
        let stack = UIStackView(arrangedSubviews: [title, hint, retryButton()])
        stack.axis = .vertical
        stack.spacing = 14
        stack.alignment = .center
        stack.translatesAutoresizingMaskIntoConstraints = false
        failedScreen.backgroundColor = view.backgroundColor
        failedScreen.translatesAutoresizingMaskIntoConstraints = false
        failedScreen.isHidden = true
        failedScreen.addSubview(stack)
        view.addSubview(failedScreen)
        NSLayoutConstraint.activate([
            failedScreen.topAnchor.constraint(equalTo: view.topAnchor), failedScreen.bottomAnchor.constraint(equalTo: view.bottomAnchor),
            failedScreen.leadingAnchor.constraint(equalTo: view.leadingAnchor), failedScreen.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            stack.centerYAnchor.constraint(equalTo: failedScreen.centerYAnchor),
            stack.leadingAnchor.constraint(equalTo: failedScreen.leadingAnchor, constant: 32),
            stack.trailingAnchor.constraint(equalTo: failedScreen.trailingAnchor, constant: -32),
            // above the page's tab bar
            offlineBanner.centerXAnchor.constraint(equalTo: view.centerXAnchor),
            offlineBanner.bottomAnchor.constraint(equalTo: view.safeAreaLayoutGuide.bottomAnchor, constant: -64),
        ])
    }

    private func watchNetwork() {
        network.pathUpdateHandler = { [weak self] path in
            let up = path.status == .satisfied
            DispatchQueue.main.async {
                guard let self else { return }
                if self.firstPath {
                    self.firstPath = false
                    // launched with no network: the copy at once, without waiting for the site
                    if !up && !self.answered && !self.needsRetry {
                        self.web.stopLoading()
                        self.loadFailed()
                    }
                }
                if !up {
                    self.networkWasDown = true
                } else if self.networkWasDown {
                    self.networkWasDown = false
                    if self.needsRetry {
                        self.returnWanted = true   // a moment later: names do not resolve the instant the network is back
                        DispatchQueue.main.asyncAfter(deadline: .now() + 2) { self.returnWhenQuiet() }
                    }
                }
            }
        }
        network.start(queue: DispatchQueue(label: "atrium.network"))
    }

    /// By itself only when nothing is playing and no sheet is open; otherwise it looks again a little later.
    private func returnWhenQuiet() {
        guard returnWanted, needsRetry else { returnWanted = false; return }
        let later = { [weak self] in
            DispatchQueue.main.asyncAfter(deadline: .now() + 10) { self?.returnWhenQuiet() }
        }
        guard player == nil, presentedViewController == nil else { later(); return }
        if !failedScreen.isHidden { retry(); returnWanted = false; return }
        // the page's info sheet, settings (not the first sign-in), its own player, the starting screen, any playing video
        let busy = "!!(document.querySelector('#veil.on, #setup:not([data-first]), #vp, #launch.on') || " +
            "Array.from(document.querySelectorAll('video')).some(function (v) { return !v.paused; }))"
        web.evaluateJavaScript(busy) { [weak self] result, _ in
            guard let self, self.returnWanted else { return }
            if result as? Bool == true || self.player != nil { later(); return }
            self.returnWanted = false
            self.retry()
        }
    }

    @objc private func retryTapped() { retry() }

    /// Asks the site first, so that the copy stays on screen when it still cannot be reached.
    private func retry() {
        guard !probing else { return }
        probing = true
        retryButtons.forEach { $0.isEnabled = false }
        var ask = URLRequest(url: WebViewController.home, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 12)
        ask.httpMethod = "HEAD"
        URLSession.shared.dataTask(with: ask) { [weak self] _, response, _ in
            let status = (response as? HTTPURLResponse)?.statusCode ?? 0
            DispatchQueue.main.async {
                guard let self else { return }
                self.probing = false
                self.retryButtons.forEach { $0.isEnabled = true }
                guard (200..<400).contains(status), self.player == nil else { return }
                self.showingCopy = false
                self.offlineBanner.isHidden = true
                self.failedScreen.isHidden = true
                self.loadOnline()
            }
        }.resume()
    }

    func webView(_ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: Error) {
        let e = error as NSError
        // cancelled: another load took its place; 102: a navigation this app turned down
        if e.domain == NSURLErrorDomain && e.code == NSURLErrorCancelled { return }
        if e.domain == "WebKitErrorDomain" && e.code == 102 { return }
        loadFailed()
    }

    func webView(_ webView: WKWebView, decidePolicyFor navigationResponse: WKNavigationResponse, decisionHandler: @escaping (WKNavigationResponsePolicy) -> Void) {
        if navigationResponse.isForMainFrame, let http = navigationResponse.response as? HTTPURLResponse,
           http.url?.host == WebViewController.host, http.statusCode >= 500 || http.statusCode == 404 {
            decisionHandler(.cancel)
            loadFailed()
            return
        }
        decisionHandler(.allow)
    }

    // MARK: messages from the page

    @objc private func showWidgetDiagnostics(_ gesture: UILongPressGestureRecognizer) {
        guard gesture.state == .began else { return }
        let groupContainer = FileManager.default.containerURL(forSecurityApplicationGroupIdentifier: AppGroup.id)
        let defaults = UserDefaults(suiteName: AppGroup.id)
        let probeKey = "atrium.widget.diagnostic.probe"
        let probe = UUID().uuidString
        defaults?.set(probe, forKey: probeKey)
        let roundTrip = defaults?.string(forKey: probeKey) == probe
        defaults?.removeObject(forKey: probeKey)
        let saved = defaults?.data(forKey: "snapshot")
        let decoded = saved.flatMap { (try? JSONSerialization.jsonObject(with: $0)) as? [String: Any] }
        let keys = ["continueWatching", "discover", "library"]
        let counts = keys.map { key in
            "\(key): \((decoded?[key] as? [Any])?.count ?? 0)"
        }.joined(separator: "\\n")
        let received = keys.map { key in
            "\(key): \(widgetLastCounts[key] ?? 0)"
        }.joined(separator: "\\n")
        let message = """
        Messages Web reçus : \(widgetMessagesReceived)
        Dernière collecte :
        \(received)

        Conteneur App Group : \(groupContainer != nil ? "accessible" : "INACCESSIBLE")
        UserDefaults suite : \(defaults != nil ? "accessible" : "inaccessible")
        Test écriture/lecture : \(roundTrip ? "réussi" : "échoué")
        Dernier enregistrement : \(widgetLastSaveSucceeded ? "réussi" : "non confirmé")
        Données relues :
        \(counts)

        Ce diagnostic vérifie le côté application, pas la lecture par l'extension WidgetKit.
        """
        let alert = UIAlertController(title: "Diagnostic des widgets Atrium", message: message, preferredStyle: .alert)
        alert.addAction(UIAlertAction(title: "Fermer", style: .default))
        present(alert, animated: true)
    }

    func userContentController(_ userContentController: WKUserContentController, didReceive message: WKScriptMessage) {
        // only the Atrium page itself may ask for things, not a frame inside it (a trailer, an ad)
        guard message.frameInfo.isMainFrame, message.frameInfo.securityOrigin.host == WebViewController.host else { return }
        guard let body = message.body as? [String: Any], let cmd = body["cmd"] as? String else { return }
        switch cmd {
        case "widgets":
            widgetMessagesReceived += 1
            if let snapshot = body["snapshot"] as? [String: Any],
               JSONSerialization.isValidJSONObject(snapshot),
               let data = try? JSONSerialization.data(withJSONObject: snapshot),
               data.count < 200_000 {
                widgetLastCounts = ["continueWatching", "discover", "library"].reduce(into: [String: Int]()) { result, key in
                    result[key] = (snapshot[key] as? [Any])?.count ?? 0
                }
                let store = UserDefaults(suiteName: AppGroup.id)
                var merged = snapshot
                if let previous = store?.data(forKey: "snapshot"),
                   let old = (try? JSONSerialization.jsonObject(with: previous)) as? [String: Any] {
                    if let now = old["nowPlaying"] { merged["nowPlaying"] = now }
                    // The web catalogue loads asynchronously and tabs replace its rows.
                    // Never erase a previously populated collection with a transient empty row.
                    for key in ["continueWatching", "discover", "library"] {
                        if let incoming = merged[key] as? [Any], incoming.isEmpty,
                           let previousItems = old[key] as? [Any], !previousItems.isEmpty {
                            merged[key] = previousItems
                        }
                    }
                }
                if let updated = try? JSONSerialization.data(withJSONObject: merged) {
                    store?.set(updated, forKey: "snapshot")
                    widgetLastSaveSucceeded = store?.data(forKey: "snapshot") == updated
                    WidgetCenter.shared.reloadAllTimelines()
                }
            }
        case "somnia":
            guard let films = body["films"] as? [[String: String]], !films.isEmpty,
                  let data = try? JSONSerialization.data(withJSONObject: films, options: .sortedKeys), data.count < 1_000_000,
                  let store = UserDefaults(suiteName: AppGroup.id), store.data(forKey: "somnia") != data else { return }
            store.set(data, forKey: "somnia")
            WidgetCenter.shared.reloadTimelines(ofKind: "atrium.somnia")
        case "play":
            guard player == nil, let s = body["url"] as? String, let url = URL(string: s), url.scheme == "https" else { return }
            var air: URL? = nil   // an MP4 of the same title, for AirPlay
            if let a = body["air"] as? String, let u = URL(string: a), u.scheme == "https" { air = u }
            openPlayer(url: url, body: body, air: air)
        case "playfile":
            // the page names a download; where its file is comes from this app's own index
            guard player == nil, let key = body["key"] as? String else { return }
            guard let file = Downloads.shared.fileURL(key) else { tell("playfailed", ["key": key]); return }
            Downloads.shared.playing = key
            openPlayer(url: file, body: body, air: nil)
        case "dl":
            guard let key = body["key"] as? String, let s = body["url"] as? String, let url = URL(string: s), url.scheme == "https" else { return }
            let text = { (name: String, length: Int) -> String in String(((body[name] as? String) ?? "").prefix(length)) }
            var item = DownloadItem(key: key)
            item.type = text("type", 10)
            item.root = text("root", 80)
            item.title = text("title", 150)
            item.sub = text("sub", 150)
            item.q = text("q", 60)
            item.lang = text("lang", 8)
            item.subs = text("subs", 20)
            item.season = (body["season"] as? Int) ?? 0
            item.episode = (body["episode"] as? Int) ?? 0
            item.cell = (body["cell"] as? Bool) ?? false
            if !Downloads.shared.add(item, from: url, art: URL(string: text("art", 500))) { pushDownloads() }
        case "dlremove":
            guard let key = body["key"] as? String else { return }
            if Downloads.shared.remove(key) { sentArt.remove(key) } else { pushDownloads() }
        case "dllist":
            pushDownloads()
        case "next":
            guard let player, let key = body["key"] as? String, let after = body["after"] as? String else { return }
            // a downloaded next episode is named, not addressed
            var next: URL? = nil
            if let f = body["file"] as? String { next = Downloads.shared.fileURL(f) }
            else if let s = body["url"] as? String, let u = URL(string: s), u.scheme == "https" { next = u }
            guard let url = next else { return }
            let subs = ((body["subs"] as? String) ?? "").split(separator: ",").map { String($0).trimmingCharacters(in: .whitespaces) }
            var air: URL? = nil
            if let a = body["air"] as? String, let u = URL(string: a), u.scheme == "https" { air = u }
            player.setNext(NextEpisode(key: key, url: url, title: (body["title"] as? String) ?? "",
                                       start: (body["start"] as? Double) ?? 0, language: (body["lang"] as? String) ?? "eng",
                                       subtitles: subs, air: air, auto: (body["auto"] as? Bool) ?? true,
                                       spares: SpareVersion.list(body["more"]), cast: CastItem.list(body["cast"])), after: after)
        case "report":
            if presentedViewController == nil { CrashReports.share(from: self, source: nil) }
        case "webget":
            // what may be asked for is decided in WebBridge, not by the page
            guard let id = body["id"] as? String, id.count <= 40, let s = body["url"] as? String, let url = URL(string: s) else { return }
            WebBridge.fetch(url, method: (body["method"] as? String) ?? "GET", headers: (body["headers"] as? [String: Any]) ?? [:],
                            body: (body["body"] as? String) ?? "") { [weak self] answer in
                self?.call("webgot", [id, answer])
            }
        case "resume":
            // null: nothing to resume
            if Resume.save(Resume.parse(body["item"])) { WidgetCenter.shared.reloadTimelines(ofKind: Resume.widgetKind) }
        case "index":
            Spotlight.replace(Spotlight.entries(from: (body["items"] as? [Any]) ?? []))
        case "upcoming":
            EpisodeAlerts.receive(EpisodeAlerts.items(from: (body["items"] as? [Any]) ?? []))
        case "alerts":
            // with "on", the setting was switched; without, the page only asks how things stand
            let answer: (Bool, Bool) -> Void = { [weak self] on, denied in self?.call("alerts", [["on": on, "denied": denied]]) }
            if let on = body["on"] as? Bool { EpisodeAlerts.set(on, done: answer) } else { EpisodeAlerts.status(answer) }
        case "appsettings":
            if let url = URL(string: UIApplication.openSettingsURLString) { UIApplication.shared.open(url) }
        case "haptic":
            // with "on", the setting; else one tap of the page
            if let on = body["on"] as? Bool { Haptics.isOn = on }
            else if let kind = Haptics.Kind(rawValue: (body["kind"] as? String) ?? "") { Haptics.play(kind) }
        case "open":
            if let s = body["url"] as? String, let url = URL(string: s), Self.okSchemes.contains(url.scheme ?? "") { UIApplication.shared.open(url) }
        default:
            break
        }
    }

    /// The player, for a stream or for a downloaded file.
    private func openPlayer(url: URL, body: [String: Any], air: URL?) {
        let title = (body["title"] as? String) ?? ""
        let start = (body["start"] as? Double) ?? 0
        let lang = (body["lang"] as? String) ?? "eng"
        let key = (body["key"] as? String) ?? ""
        showNowPlaying(key: key, title: title)
        let subs = ((body["subs"] as? String) ?? "").split(separator: ",").map { String($0).trimmingCharacters(in: .whitespaces) }
        let p = PlayerViewController(url: url, title: title, start: start, audioLanguage: lang, subtitleLanguages: subs, airURL: air)
        p.itemKey = key
        p.spares = SpareVersion.list(body["more"])
        p.castItems = CastItem.list(body["cast"])
        p.onDeadVersions = { [weak self] key, dead in self?.tell("dead", ["key": key, "n": dead]) }
        p.autoSkip = (body["skip"] as? Bool) ?? false
        p.onNextSoon = { [weak self] key in self?.tell("nextsoon", ["key": key]) }
        p.onSwitched = { [weak self] key, address, name in
            Downloads.shared.playing = address.isFileURL ? key : nil
            self?.showNowPlaying(key: key, title: name)
            self?.tell("switched", ["key": key])
        }
        p.onProgress = { [weak self, weak p] pos, dur, ended in
            if let key = p?.itemKey { Downloads.shared.setPosition(key, pos: pos, dur: dur, ended: ended) }
            self?.tell("progress", ["pos": pos, "dur": dur, "ended": ended])
        }
        p.onState = { [weak self] playing, pos, dur in self?.tell("state", ["playing": playing, "pos": pos, "dur": dur]) }
        p.onClose = { [weak self] in
            Downloads.shared.playing = nil
            self?.tell("closed", [:])
            if let store = UserDefaults(suiteName: AppGroup.id),
               let data = store.data(forKey: "snapshot"),
               var snapshot = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] {
                snapshot.removeValue(forKey: "nowPlaying")
                if let updated = try? JSONSerialization.data(withJSONObject: snapshot) {
                    store.set(updated, forKey: "snapshot")
                    WidgetCenter.shared.reloadAllTimelines()
                }
            }
        }
        p.modalPresentationStyle = .fullScreen
        player = p
        web.pauseAllMediaPlayback { }
        present(p, animated: true)
    }

    // MARK: downloads

    /// window.AtriumNative.downloads(items, free): its own function, because `on` belongs to the player while one is open.
    private func pushDownloads() {
        call("downloads", [Downloads.shared.list(), Downloads.shared.freeSpace ?? 0])
        for key in Downloads.shared.items.keys { sendArt(key) }
    }

    /// A download's picture, once per page: window.AtriumNative.dlart(key, dataAddress)
    private func sendArt(_ key: String) {
        guard !sentArt.contains(key), let data = Downloads.shared.art(key) else { return }
        sentArt.insert(key)
        call("dlart", [key, "data:image/jpeg;base64," + data.base64EncodedString()])
    }

    private func call(_ function: String, _ arguments: [Any]) {
        guard JSONSerialization.isValidJSONObject(arguments), let json = try? JSONSerialization.data(withJSONObject: arguments),
              let text = String(data: json, encoding: .utf8) else { return }
        let js = "window.AtriumNative && window.AtriumNative.\(function) && window.AtriumNative.\(function).apply(null, \(text));"
        DispatchQueue.main.async { self.web.evaluateJavaScript(js, completionHandler: nil) }
    }

    private func showNowPlaying(key: String, title: String) {
        let store = UserDefaults(suiteName: AppGroup.id)
        var snapshot = store?.data(forKey: "snapshot").flatMap {
            (try? JSONSerialization.jsonObject(with: $0)) as? [String: Any]
        } ?? [:]
        snapshot["nowPlaying"] = ["id": key.isEmpty ? title : key, "title": title, "subtitle": tr("Playing in Atrium")]
        if let data = try? JSONSerialization.data(withJSONObject: snapshot) {
            store?.set(data, forKey: "snapshot")
            WidgetCenter.shared.reloadAllTimelines()
        }
    }

    /// Tells the page something happened: window.AtriumNative.<event>(data)
    private func tell(_ event: String, _ data: [String: Any]) {
        guard let json = try? JSONSerialization.data(withJSONObject: data), let text = String(data: json, encoding: .utf8) else { return }
        let js = "window.AtriumNative && window.AtriumNative.on && window.AtriumNative.on('\(event)', \(text));"
        DispatchQueue.main.async { self.web.evaluateJavaScript(js, completionHandler: nil) }
    }

    // MARK: links from the widgets, shortcuts, controls and Spotlight

    /// Any app can open an atrium: link: AtriumRoute accepts only a plain title id, or a place that takes nothing.
    func openLink(_ url: URL) {
        if let route = AtriumRoute.parse(url) { open(route) }
    }

    func open(_ route: AtriumRoute) {
        // something is already playing: "resume" has nothing to do
        if route == .resume && player != nil { return }
        pendingRoute = route
        show(route, triesLeft: 80)
    }

    /// The page may still be loading (the tap started Atrium): asks every half second until it is up.
    private func show(_ route: AtriumRoute, triesLeft: Int) {
        guard pendingRoute == route, triesLeft > 0 else { return }
        if route == .resume && player != nil { pendingRoute = nil; return }
        let again = { [weak self] in
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) { self?.show(route, triesLeft: triesLeft - 1) }
        }
        guard let web = web, web.url?.host == Self.host else { again(); return }
        web.evaluateJavaScript(route.script) { [weak self] result, _ in
            if result as? Bool == true { if self?.pendingRoute == route { self?.pendingRoute = nil } } else { again() }
        }
    }

    // MARK: native intro sound
    // This original sonic logo is synthesized locally: there is no audio file
    // in the Web app. Native playback avoids WebKit's autoplay restrictions.
    func webView(_ webView: WKWebView, didCommit navigation: WKNavigation!) {
        answerTimeout?.cancel()   // the site (or the copy) answered
        answered = true
        sentArt.removeAll()       // a new page has none of the pictures
        // any other page than the copy comes from the site: the page reloading itself can bring it back too
        if showingCopy && navigation !== copyNavigation {
            showingCopy = false
            offlineBanner.isHidden = true
        }
        guard !startupAudioPlayed,
              webView.url?.host == Self.host else { return }
        startupAudioPlayed = true
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) { [weak self] in
            self?.playStartupSound()
        }
    }

    // Generate the 1.5-second sonic logo off the main thread. WebKit is
    // simultaneously decoding and painting its opening frames; synthesis on
    // the main queue previously caused visible startup frame drops.
    private func prepareStartupAudio() {
        startupAudioQueue.async { [weak self] in
            let sampleRate: Double = 44_100
            let duration: Double = 1.5
            let count = AVAudioFrameCount(sampleRate * duration)
            guard let format = AVAudioFormat(standardFormatWithSampleRate: sampleRate, channels: 2),
                  let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: count),
                  let channels = buffer.floatChannelData else { return }
            buffer.frameLength = count
            for frame in 0..<Int(count) {
                let t = Double(frame) / sampleRate
                let attack = min(1.0, t / 0.055)
                let release = min(1.0, max(0.0, (duration - t) / 0.5))
                let envelope = attack * release
                let low = sin(2 * .pi * 220 * t) * exp(-3.5 * t)
                let midTime = max(0, t - 0.27)
                let mid = (t >= 0.27 ? sin(2 * .pi * 329.63 * midTime) * exp(-2.5 * midTime) : 0)
                let highTime = max(0, t - 0.54)
                let high = (t >= 0.54 ? sin(2 * .pi * 440 * highTime) * exp(-2.3 * highTime) : 0)
                let shimmer = sin(2 * .pi * 880 * t) * 0.07 * exp(-3 * t)
                let sample = Float((low * 0.19 + mid * 0.15 + high * 0.13 + shimmer) * envelope)
                for channel in 0..<Int(format.channelCount) { channels[channel][frame] = sample }
            }
            DispatchQueue.main.async { [weak self] in
                self?.preparedStartupBuffer = buffer
            }
        }
    }

    private func playStartupSound() {
        // Never generate thousands of samples during the first WebKit paint.
        // If preparation is not complete, defer playback until it is ready.
        guard let buffer = preparedStartupBuffer else {
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.08) { [weak self] in
                self?.playStartupSound()
            }
            return
        }
        preparedStartupBuffer = nil
        let engine = AVAudioEngine()
        let node = AVAudioPlayerNode()
        engine.attach(node)
        engine.connect(node, to: engine.mainMixerNode, format: buffer.format)
        do {
            try AVAudioSession.sharedInstance().setActive(true)
            try engine.start()
            startupAudioEngine = engine
            startupAudioNode = node
            node.scheduleBuffer(buffer, at: nil, options: []) { [weak self] in
                DispatchQueue.main.async {
                    self?.startupAudioNode?.stop()
                    self?.startupAudioEngine?.stop()
                    self?.startupAudioNode = nil
                    self?.startupAudioEngine = nil
                }
            }
            node.play()
        } catch {
            NSLog("Atrium startup sound unavailable: %@", error.localizedDescription)
            engine.stop()
            startupAudioEngine = nil
            startupAudioNode = nil
        }
    }

    // MARK: navigation

    func webView(_ webView: WKWebView, decidePolicyFor navigationAction: WKNavigationAction, decisionHandler: @escaping (WKNavigationActionPolicy) -> Void) {
        guard let url = navigationAction.request.url else { decisionHandler(.allow); return }
        let scheme = url.scheme ?? ""
        if scheme == "about" || scheme == "data" || scheme == "blob" { decisionHandler(.allow); return }
        if scheme == "https" || scheme == "http" {
            // Atrium's own address stays here; a link in a frame (a trailer) stays where it is; a link away from Atrium opens in Safari
            if url.host == WebViewController.host || navigationAction.targetFrame?.isMainFrame == false { decisionHandler(.allow); return }
            UIApplication.shared.open(url)
            decisionHandler(.cancel)
            return
        }
        // vlc-x-callback:, infuse:, shareddocuments: belong to other apps, and only when a person tapped (main frame)
        if Self.okSchemes.contains(scheme) && navigationAction.targetFrame?.isMainFrame != false { UIApplication.shared.open(url) }
        decisionHandler(.cancel)
    }

    func webView(_ webView: WKWebView, createWebViewWith configuration: WKWebViewConfiguration, for navigationAction: WKNavigationAction, windowFeatures: WKWindowFeatures) -> WKWebView? {
        if let url = navigationAction.request.url {
            if url.host == WebViewController.host { webView.load(navigationAction.request) } else { UIApplication.shared.open(url) }
        }
        return nil
    }

    func webViewWebContentProcessDidTerminate(_ webView: WKWebView) {
        if webView.url == nil { webView.load(URLRequest(url: WebViewController.home)) } else { webView.reload() }
    }
}

/// WKUserContentController keeps its handler alive; this keeps the page's controller from being held by it.
final class WeakHandler: NSObject, WKScriptMessageHandler {
    private weak var target: WKScriptMessageHandler?
    init(_ target: WKScriptMessageHandler) { self.target = target }
    func userContentController(_ userContentController: WKUserContentController, didReceive message: WKScriptMessage) {
        target?.userContentController(userContentController, didReceive: message)
    }
}
