import WidgetKit
import SwiftUI
import AppIntents

// Two buttons for Control Center (iOS 18).

@available(iOS 18.0, *)
struct ResumeControl: ControlWidget {
    var body: some ControlWidgetConfiguration {
        StaticControlConfiguration(kind: "atrium.control.resume") {
            ControlWidgetButton(action: OpenScreenIntent(target: .resume)) {
                Label("Resume", systemImage: "play.fill")
            }
        }
        .displayName("Resume")
        .description("What you were watching, one tap away.")
    }
}

@available(iOS 18.0, *)
struct SomniaControl: ControlWidget {
    var body: some ControlWidgetConfiguration {
        StaticControlConfiguration(kind: "atrium.control.somnia") {
            ControlWidgetButton(action: OpenScreenIntent(target: .somnia)) {
                Label("Somnia", systemImage: "dice")
            }
        }
        .displayName("Somnia")
        .description("Opens Somnia with a new pick.")
    }
}
