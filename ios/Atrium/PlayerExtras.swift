import UIKit

// The player's subtitle sync and sleep timer: what can be worked out without a player (tested), and the sync panel.

/// How much later (or, below zero, earlier) the subtitles show, in seconds.
enum SubtitleSync {
    static let step = 0.25
    static let limit = 60.0
    static let kept = 50                                  // how many titles are remembered
    static let defaultsKey = "atrium.player.subdelay"

    static func stepped(_ value: Double, by steps: Int) -> Double {
        let next = ((value / step).rounded() + Double(steps)) * step
        return min(limit, max(-limit, next))
    }

    /// "0.0 s", "+0.5 s", "-1.25 s"; a decimal comma in French.
    static func text(_ value: Double, french: Bool) -> String {
        var number = String(format: "%.2f", abs(value))
        if number.hasSuffix("0") { number.removeLast() }
        if french { number = number.replacingOccurrences(of: ".", with: ",") }
        let sign = value > 0 ? "+" : (value < 0 ? "-" : "")
        return sign + number + " s"
    }

    /// VLC counts the delay in microseconds.
    static func microseconds(_ value: Double) -> Int { Int((value * 1_000_000).rounded()) }

    static func value(for key: String, in list: [[String: Any]]) -> Double {
        let found = list.last { ($0["key"] as? String) == key }
        return min(limit, max(-limit, (found?["delay"] as? Double) ?? 0))
    }

    /// The list with this title's delay put last (the newest); no delay means no entry.
    static func storing(_ value: Double, for key: String, in list: [[String: Any]]) -> [[String: Any]] {
        var out = list.filter { ($0["key"] as? String) != key }
        if value != 0 { out.append(["key": key, "delay": value]) }
        return Array(out.suffix(kept))
    }

    static func saved(for key: String, defaults: UserDefaults = .standard) -> Double {
        guard !key.isEmpty else { return 0 }
        return value(for: key, in: (defaults.array(forKey: defaultsKey) as? [[String: Any]]) ?? [])
    }

    static func save(_ value: Double, for key: String, defaults: UserDefaults = .standard) {
        guard !key.isEmpty else { return }
        let list = (defaults.array(forKey: defaultsKey) as? [[String: Any]]) ?? []
        defaults.set(storing(value, for: key, in: list), forKey: defaultsKey)
    }
}

/// When the player is to pause by itself.
struct SleepTimer {
    enum Choice: Equatable {
        case off, endOfEpisode
        case minutes(Int)
    }
    static let lengths = [30, 60]

    private(set) var choice = Choice.off
    private(set) var deadline: Date?      // the clock on the wall: time goes by while the app is away too
    private var warned = false

    mutating func set(_ new: Choice, now: Date = Date()) {
        choice = new
        warned = false
        if case .minutes(let m) = new { deadline = now.addingTimeInterval(Double(m) * 60) } else { deadline = nil }
    }

    func isDue(now: Date = Date()) -> Bool {
        guard let deadline else { return false }
        return now >= deadline
    }

    /// True once, in the last minute.
    mutating func takeWarning(now: Date = Date()) -> Bool {
        guard let deadline, !warned else { return false }
        let left = deadline.timeIntervalSince(now)
        guard left > 0, left <= 60 else { return false }
        warned = true
        return true
    }

    /// Whole minutes left, never less than 1 while the timer runs.
    func minutesLeft(now: Date = Date()) -> Int? {
        guard let deadline else { return nil }
        return max(1, Int((deadline.timeIntervalSince(now) / 60).rounded(.up)))
    }

    /// Stremio names an episode "title:season:episode"; a film has its title's id alone.
    static func isEpisode(_ key: String) -> Bool {
        key.range(of: ":[0-9]+:[0-9]+$", options: .regularExpression) != nil
    }
}

/// A panel over the video: its touches stay in it, so that none counts as a tap on the picture.
class PlayerPanelView: UIView {
    override func touchesBegan(_ touches: Set<UITouch>, with event: UIEvent?) {}
    override func touchesMoved(_ touches: Set<UITouch>, with event: UIEvent?) {}
    override func touchesEnded(_ touches: Set<UITouch>, with event: UIEvent?) {}
    override func touchesCancelled(_ touches: Set<UITouch>, with event: UIEvent?) {}
}

/// Minus, the delay, plus, Reset and Done: one row where there is room, two in a narrow window.
final class SubtitleSyncPanel: PlayerPanelView {
    var onStep: ((Int) -> Void)?
    var onReset: (() -> Void)?
    var onDone: (() -> Void)?
    var narrow = false { didSet { rows.axis = narrow ? .vertical : .horizontal } }

    private let rows = UIStackView()
    private let valueLabel = UILabel()
    private let minus = UIButton(type: .system)
    private let plus = UIButton(type: .system)
    private var repeating: Timer?
    private var repeats = 0
    private var direction = 0
    private var pressed = false      // the finger going down already made the first step

    override init(frame: CGRect) {
        super.init(frame: frame)
        backgroundColor = UIColor.black.withAlphaComponent(0.78)
        layer.cornerRadius = 12

        let symbols = UIImage.SymbolConfiguration(pointSize: 20, weight: .semibold)
        for (button, icon, label) in [(minus, "minus", tr("Subtitles earlier")), (plus, "plus", tr("Subtitles later"))] {
            button.setImage(UIImage(systemName: icon, withConfiguration: symbols), for: .normal)
            button.tintColor = .white
            button.accessibilityLabel = label
            button.addTarget(self, action: #selector(down(_:)), for: .touchDown)
            button.addTarget(self, action: #selector(tapped(_:)), for: .touchUpInside)
            button.addTarget(self, action: #selector(stopRepeating), for: [.touchUpOutside, .touchCancel, .touchDragExit])
        }
        valueLabel.textColor = .white
        valueLabel.font = .monospacedDigitSystemFont(ofSize: 17, weight: .semibold)
        valueLabel.textAlignment = .center
        valueLabel.accessibilityLabel = tr("Subtitle delay")

        let reset = UIButton(type: .system)
        reset.setTitle(tr("Reset"), for: .normal)
        reset.addTarget(self, action: #selector(resetTapped), for: .touchUpInside)
        let done = UIButton(type: .system)
        done.setTitle(tr("Done"), for: .normal)
        done.addTarget(self, action: #selector(doneTapped), for: .touchUpInside)
        for button in [reset, done] {
            button.setTitleColor(.white, for: .normal)
            button.titleLabel?.font = .systemFont(ofSize: 15, weight: .semibold)
        }

        let stepper = UIStackView(arrangedSubviews: [minus, valueLabel, plus])
        stepper.spacing = 8
        let actions = UIStackView(arrangedSubviews: [reset, done])
        actions.spacing = 8
        actions.distribution = .fillEqually
        rows.addArrangedSubview(stepper)
        rows.addArrangedSubview(actions)
        rows.spacing = 8
        rows.alignment = .center
        rows.translatesAutoresizingMaskIntoConstraints = false
        addSubview(rows)
        NSLayoutConstraint.activate([
            rows.topAnchor.constraint(equalTo: topAnchor, constant: 8),
            rows.bottomAnchor.constraint(equalTo: bottomAnchor, constant: -8),
            rows.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 8),
            rows.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -8),
            minus.widthAnchor.constraint(equalToConstant: 44), minus.heightAnchor.constraint(equalToConstant: 44),
            plus.widthAnchor.constraint(equalToConstant: 44), plus.heightAnchor.constraint(equalToConstant: 44),
            valueLabel.widthAnchor.constraint(equalToConstant: 84),
            reset.widthAnchor.constraint(greaterThanOrEqualToConstant: 72), reset.heightAnchor.constraint(equalToConstant: 44),
            done.heightAnchor.constraint(equalToConstant: 44),
        ])
    }
    required init?(coder: NSCoder) { fatalError("not used") }

    func show(_ text: String, announce: Bool) {
        valueLabel.text = text
        valueLabel.accessibilityValue = text
        if announce { UIAccessibility.post(notification: .announcement, argument: text) }
    }

    @objc private func down(_ sender: UIButton) {
        stopRepeating()
        pressed = true
        direction = sender === plus ? 1 : -1
        onStep?(direction)
        schedule(after: 0.45)
    }

    /// VoiceOver may send only this one: then it makes the step.
    @objc private func tapped(_ sender: UIButton) {
        if !pressed { onStep?(sender === plus ? 1 : -1) }
        stopRepeating()
    }

    // held down: again and again, faster after a while
    private func schedule(after delay: TimeInterval) {
        let timer = Timer(timeInterval: delay, repeats: false) { [weak self] _ in
            guard let self, self.window != nil, !self.isHidden else { return }
            self.repeats += 1
            self.onStep?(self.direction)
            self.schedule(after: self.repeats < 8 ? 0.2 : 0.06)
        }
        RunLoop.main.add(timer, forMode: .common)
        repeating = timer
    }

    @objc func stopRepeating() {
        repeating?.invalidate()
        repeating = nil
        repeats = 0
        pressed = false
    }

    @objc private func resetTapped() { onReset?() }
    @objc private func doneTapped() { onDone?() }
}
