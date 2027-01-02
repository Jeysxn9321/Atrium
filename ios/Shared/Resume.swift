import Foundation

/// The head of "Continue watching", as the page sends it. Titles and pictures only: nothing secret goes in the shared folder.
struct ResumeItem: Codable, Equatable {
    var id: String         // the film or show: tt... or kitsu:...
    var vid: String        // the episode (the same as id for a film)
    var type: String       // "movie", "series" or "anime"
    var title: String
    var sub: String        // "S2 : E4 · name", or empty
    var progress: Double   // 0 to 1
    var art: String        // https, or empty
}

enum Resume {
    static let storeKey = "resume"
    static let widgetKind = "atrium.resume"

    /// nil when there is nothing to resume, or when what came is not what the page sends.
    static func parse(_ value: Any?) -> ResumeItem? {
        guard let d = value as? [String: Any] else { return nil }
        func text(_ name: String, _ length: Int) -> String { String(((d[name] as? String) ?? "").prefix(length)) }
        let id = text("id", 20), type = text("type", 10), title = text("title", 150)
        guard id.range(of: #"\A(tt[0-9]{7,8}|kitsu:[0-9]{1,9})\z"#, options: .regularExpression) != nil,
              ["movie", "series", "anime"].contains(type), !title.isEmpty else { return nil }
        let raw = (d["progress"] as? Double) ?? 0
        let art = text("art", 300)
        return ResumeItem(id: id, vid: text("vid", 60), type: type, title: title, sub: text("sub", 150),
                          progress: raw.isFinite ? min(1, max(0, raw)) : 0, art: art.hasPrefix("https://") ? art : "")
    }

    static func load() -> ResumeItem? {
        guard let data = UserDefaults(suiteName: AppGroup.id)?.data(forKey: storeKey) else { return nil }
        return try? JSONDecoder().decode(ResumeItem.self, from: data)
    }

    /// true when what is kept changed (the widgets are then to be drawn again).
    static func save(_ item: ResumeItem?, in store: UserDefaults? = UserDefaults(suiteName: AppGroup.id)) -> Bool {
        guard let store else { return false }
        let encoder = JSONEncoder()
        encoder.outputFormatting = .sortedKeys
        let data = item.flatMap { try? encoder.encode($0) }
        guard store.data(forKey: storeKey) != data else { return false }
        if let data { store.set(data, forKey: storeKey) } else { store.removeObject(forKey: storeKey) }
        return true
    }
}
