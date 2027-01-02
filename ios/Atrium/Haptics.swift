import UIKit

/// Every vibration of the app: the page's buttons (command "haptic") and the player's own. One setting, kept by the page.
@MainActor enum Haptics {
    enum Kind: String { case light, medium, select, success, error }
    static let key = "haptics.on"
    static var isOn: Bool {
        get { UserDefaults.standard.object(forKey: key) as? Bool ?? true }
        set { UserDefaults.standard.set(newValue, forKey: key) }
    }
    private static let light = UIImpactFeedbackGenerator(style: .light)
    private static let medium = UIImpactFeedbackGenerator(style: .medium)
    private static let select = UISelectionFeedbackGenerator()
    private static let notice = UINotificationFeedbackGenerator()
    private static var last = Date.distantPast

    static func play(_ kind: Kind) {
        // one tap can reach us twice (a button inside a card)
        guard isOn, Date().timeIntervalSince(last) > 0.05 else { return }
        last = Date()
        switch kind {
        case .light: light.impactOccurred(); light.prepare()
        case .medium: medium.impactOccurred(); medium.prepare()
        case .select: select.selectionChanged(); select.prepare()
        case .success: notice.notificationOccurred(.success)
        case .error: notice.notificationOccurred(.error)
        }
    }

    /// Every button inside this view answers the finger.
    static func attach(to view: UIView) {
        for sub in view.subviews {
            if let button = sub as? UIButton {
                button.addAction(UIAction { _ in Haptics.play(.light) }, for: .touchDown)
            }
            attach(to: sub)
        }
    }
}
