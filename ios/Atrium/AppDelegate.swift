import UIKit
import AVFoundation
import UserNotifications

/// The word in the phone's language (Localizable.xcstrings); the English text is the key.
func tr(_ key: String) -> String { NSLocalizedString(key, comment: "") }

@main
final class AppDelegate: UIResponder, UIApplicationDelegate, UNUserNotificationCenterDelegate {
    func application(_ application: UIApplication, didFinishLaunchingWithOptions launchOptions: [UIApplication.LaunchOptionsKey: Any]?) -> Bool {
        CrashReports.start()
        UNUserNotificationCenter.current().delegate = self   // before launch ends, so that the tap that started the app arrives
        _ = Downloads.shared   // takes back the downloads that went on without the app
        try? AVAudioSession.sharedInstance().setCategory(.playback, mode: .moviePlayback)   // sound with the silent switch on
        return true
    }

    // with Atrium open, a new episode still shows as a banner
    func userNotificationCenter(_ center: UNUserNotificationCenter, willPresent notification: UNNotification,
                                withCompletionHandler completionHandler: @escaping (UNNotificationPresentationOptions) -> Void) {
        completionHandler([.banner, .list, .sound])
    }

    func userNotificationCenter(_ center: UNUserNotificationCenter, didReceive response: UNNotificationResponse,
                                withCompletionHandler completionHandler: @escaping () -> Void) {
        let link = response.notification.request.content.userInfo["link"] as? String
        DispatchQueue.main.async {
            if let link, let url = URL(string: link) { EpisodeAlerts.open(url) }
            completionHandler()
        }
    }

    func application(_ application: UIApplication, handleEventsForBackgroundURLSession identifier: String, completionHandler: @escaping () -> Void) {
        guard identifier == Downloads.identifier else { completionHandler(); return }
        Downloads.shared.backgroundDone = completionHandler
    }
}
