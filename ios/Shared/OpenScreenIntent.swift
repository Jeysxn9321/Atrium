import AppIntents

// The buttons of Control Center (and the Lock Screen and Action button when a control is put there). The system
// wants an OpenIntent that belongs to both the app and the widgets; it then runs in the app.

@available(iOS 16.0, *)
enum AtriumScreen: String, AppEnum {
    case resume
    case somnia

    static var typeDisplayRepresentation: TypeDisplayRepresentation = "Atrium screen"
    static var caseDisplayRepresentations: [AtriumScreen: DisplayRepresentation] = [
        .resume: "Resume",
        .somnia: "Somnia",
    ]
}

@available(iOS 16.0, *)
struct OpenScreenIntent: OpenIntent {
    static var title: LocalizedStringResource = "Open Atrium"
    // not offered on its own in Shortcuts: the shortcuts of the app say the same things better
    static var isDiscoverable: Bool = false

    @Parameter(title: "Screen")
    var target: AtriumScreen

    init() {}
    init(target: AtriumScreen) {
        self.target = target
    }

    @MainActor
    func perform() async throws -> some IntentResult {
        RouteInbox.post(target == .somnia ? .somnia : .resume)
        return .result()
    }
}
