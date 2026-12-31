import UIKit

/// A TV connected as a second screen (Screen Mirroring, cable). No window is made here, so iOS keeps plain
/// mirroring until the player puts the film on that screen by itself.
final class ExternalSceneDelegate: UIResponder, UIWindowSceneDelegate {
    static weak var current: UIWindowScene?
    static let changed = Notification.Name("atrium.externalScreen")

    func scene(_ scene: UIScene, willConnectTo session: UISceneSession, options connectionOptions: UIScene.ConnectionOptions) {
        guard let windowScene = scene as? UIWindowScene else { return }
        Self.current = windowScene
        NotificationCenter.default.post(name: Self.changed, object: nil)
    }

    func sceneDidDisconnect(_ scene: UIScene) {
        if Self.current === scene { Self.current = nil }
        NotificationCenter.default.post(name: Self.changed, object: nil)
    }
}
