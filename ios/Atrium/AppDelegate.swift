import UIKit
import AVFoundation

/// The word in the phone's language (Localizable.xcstrings); the English text is the key.
func tr(_ key: String) -> String { NSLocalizedString(key, comment: "") }

@main
final class AppDelegate: UIResponder, UIApplicationDelegate {
    func application(_ application: UIApplication, didFinishLaunchingWithOptions launchOptions: [UIApplication.LaunchOptionsKey: Any]?) -> Bool {
        CrashReports.start()
        try? AVAudioSession.sharedInstance().setCategory(.playback, mode: .moviePlayback)   // sound with the silent switch on
        return true
    }
}
