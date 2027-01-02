import Foundation

/// Where a link, a shortcut, a control or a Spotlight result leads.
enum AtriumRoute: Equatable {
    case title(type: String, id: String)   // type: "movie", "series" or "anime"
    case resume
    case somnia
    case downloads
    case search(String)                    // only from a shortcut: no link makes one

    static func isTitleID(_ id: String) -> Bool {
        id.range(of: #"\A(tt[0-9]{7,8}|kitsu:[0-9]{1,9})\z"#, options: .regularExpression) != nil
    }

    /// atrium://film/tt1392214 (or series/, anime/), atrium://resume, atrium://somnia, atrium://downloads.
    /// Any app or web page can open such a link: only a plain id is accepted, and the others take nothing at all.
    static func parse(_ url: URL) -> AtriumRoute? {
        guard url.scheme == "atrium", let parts = URLComponents(url: url, resolvingAgainstBaseURL: false) else { return nil }
        let host = parts.host ?? ""
        if ["film", "series", "anime"].contains(host) {
            let id = url.lastPathComponent
            return isTitleID(id) ? .title(type: host == "film" ? "movie" : host, id: id) : nil
        }
        guard parts.path.isEmpty || parts.path == "/", parts.query == nil, parts.fragment == nil,
              parts.user == nil, parts.password == nil, parts.port == nil else { return nil }
        switch host {
        case "resume": return .resume
        case "somnia": return .somnia
        case "downloads": return .downloads
        default: return nil
        }
    }

    /// The script that takes the page there. It answers false while the page is still starting, and is then asked again.
    var script: String {
        func page(_ function: String, _ argument: String = "") -> String {
            "(function() { return typeof \(function) === 'function' ? \(function)(\(argument)) === true : false; })();"
        }
        switch self {
        case .resume: return page("AtriumResume")
        case .somnia: return page("AtriumOpenSomnia")
        case .downloads: return page("AtriumOpenDownloads")
        case .search(let text):
            // as a JSON string: whatever was said or typed stays text
            let data = (try? JSONSerialization.data(withJSONObject: [String(text.prefix(100))])) ?? Data("[\"\"]".utf8)
            return page("AtriumSearch", (String(data: data, encoding: .utf8) ?? "[\"\"]") + "[0]")
        case .title(let type, let id):
            guard AtriumRoute.isTitleID(id), ["movie", "series", "anime"].contains(type) else { return "true;" }
            return """
            (function() {
              if (!window.atriumUp || typeof openDetail !== 'function') return false;
              var known = typeof SR !== 'undefined' && SR.find(function(m) { return m.id === '\(id)'; });
              openDetail('\(type)', '\(id)', known || {});
              return true;
            })();
            """
        }
    }
}

/// A shortcut or a control can run before Atrium's screen exists: the place is kept until it does.
enum RouteInbox {
    @MainActor static var pending: AtriumRoute?
    @MainActor static var handler: (@MainActor (AtriumRoute) -> Void)?

    @MainActor static func post(_ route: AtriumRoute) {
        if let handler { handler(route) } else { pending = route }
    }
}
