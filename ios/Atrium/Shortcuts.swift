import AppIntents

// Siri, the Shortcuts app, Spotlight and the Action button. Each one opens Atrium and hands it the place to go.

@available(iOS 16.0, *)
struct ResumeIntent: AppIntent {
    static var title: LocalizedStringResource = "Resume"
    static var description = IntentDescription("Plays what you were watching, where you stopped.")
    static var openAppWhenRun: Bool = true

    @MainActor
    func perform() async throws -> some IntentResult {
        RouteInbox.post(.resume)
        return .result()
    }
}

@available(iOS 16.0, *)
struct OpenSomniaIntent: AppIntent {
    static var title: LocalizedStringResource = "What should I watch"
    static var description = IntentDescription("Opens Somnia with a new pick.")
    static var openAppWhenRun: Bool = true

    @MainActor
    func perform() async throws -> some IntentResult {
        RouteInbox.post(.somnia)
        return .result()
    }
}

@available(iOS 16.0, *)
struct OpenDownloadsIntent: AppIntent {
    static var title: LocalizedStringResource = "Open downloads"
    static var description = IntentDescription("Opens what was downloaded to watch offline.")
    static var openAppWhenRun: Bool = true

    @MainActor
    func perform() async throws -> some IntentResult {
        RouteInbox.post(.downloads)
        return .result()
    }
}

@available(iOS 16.0, *)
struct SearchAtriumIntent: AppIntent {
    static var title: LocalizedStringResource = "Search Atrium"
    static var description = IntentDescription("Opens Atrium's search with your words.")
    static var openAppWhenRun: Bool = true

    // a phrase cannot carry free text: Siri asks for it
    @Parameter(title: "Text", requestValueDialog: "What are you looking for?")
    var text: String

    @MainActor
    func perform() async throws -> some IntentResult {
        RouteInbox.post(.search(text))
        return .result()
    }
}

/// The phrases in English are here; the French ones are in fr.lproj/AppShortcuts.strings, one for each.
@available(iOS 17.0, *)
struct AtriumShortcuts: AppShortcutsProvider {
    static var appShortcuts: [AppShortcut] {
        AppShortcut(intent: ResumeIntent(), phrases: [
            "Resume in \(.applicationName)",
            "Resume \(.applicationName)",
            "Continue watching in \(.applicationName)",
        ], shortTitle: "Resume", systemImageName: "play.fill")
        AppShortcut(intent: OpenSomniaIntent(), phrases: [
            "What should I watch on \(.applicationName)",
            "Pick a film in \(.applicationName)",
        ], shortTitle: "What should I watch", systemImageName: "dice")
        AppShortcut(intent: OpenDownloadsIntent(), phrases: [
            "Open \(.applicationName) downloads",
            "Show my downloads in \(.applicationName)",
        ], shortTitle: "Downloads", systemImageName: "arrow.down.circle")
        AppShortcut(intent: SearchAtriumIntent(), phrases: [
            "Search \(.applicationName)",
            "Search in \(.applicationName)",
        ], shortTitle: "Search", systemImageName: "magnifyingglass")
    }
}
