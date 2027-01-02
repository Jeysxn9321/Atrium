import UIKit
import CoreSpotlight

final class SceneDelegate: UIResponder, UIWindowSceneDelegate {
    var window: UIWindow?

    func scene(_ scene: UIScene, willConnectTo session: UISceneSession, options connectionOptions: UIScene.ConnectionOptions) {
        guard let windowScene = scene as? UIWindowScene else { return }
        let w = UIWindow(windowScene: windowScene)
        let page = WebViewController()
        w.rootViewController = page
        w.makeKeyAndVisible()
        window = w
        // shortcuts and controls hand their place here, before or after this
        RouteInbox.handler = { [weak page] route in page?.open(route) }
        if let route = RouteInbox.pending { RouteInbox.pending = nil; page.open(route) }
        if let url = connectionOptions.urlContexts.first?.url { page.openLink(url) }
        else if let url = EpisodeAlerts.pendingLink { EpisodeAlerts.pendingLink = nil; page.openLink(url) }
        // a Spotlight result that started the app
        if let activity = connectionOptions.userActivities.first { open(activity) }
    }

    // A film tapped in a widget while Atrium is already running.
    func scene(_ scene: UIScene, openURLContexts URLContexts: Set<UIOpenURLContext>) {
        guard let url = URLContexts.first?.url else { return }
        (window?.rootViewController as? WebViewController)?.openLink(url)
    }

    // A Spotlight result tapped while Atrium is already running.
    func scene(_ scene: UIScene, continue userActivity: NSUserActivity) {
        open(userActivity)
    }

    private func open(_ activity: NSUserActivity) {
        guard activity.activityType == CSSearchableItemActionType,
              let identifier = activity.userInfo?[CSSearchableItemActivityIdentifier] as? String,
              let route = Spotlight.route(identifier) else { return }
        (window?.rootViewController as? WebViewController)?.open(route)
    }
}
