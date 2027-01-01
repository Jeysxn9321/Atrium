import UIKit

final class SceneDelegate: UIResponder, UIWindowSceneDelegate {
    var window: UIWindow?

    func scene(_ scene: UIScene, willConnectTo session: UISceneSession, options connectionOptions: UIScene.ConnectionOptions) {
        guard let windowScene = scene as? UIWindowScene else { return }
        let w = UIWindow(windowScene: windowScene)
        let page = WebViewController()
        w.rootViewController = page
        w.makeKeyAndVisible()
        window = w
        if let url = connectionOptions.urlContexts.first?.url { page.openLink(url) }
        else if let url = EpisodeAlerts.pendingLink { EpisodeAlerts.pendingLink = nil; page.openLink(url) }
    }

    // A film tapped in a widget while Atrium is already running.
    func scene(_ scene: UIScene, openURLContexts URLContexts: Set<UIOpenURLContext>) {
        guard let url = URLContexts.first?.url else { return }
        (window?.rootViewController as? WebViewController)?.openLink(url)
    }
}
