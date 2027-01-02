import CoreSpotlight
import UniformTypeIdentifiers
import UIKit

/// My list and "Continue watching" in the phone's search. The page sends the whole list; it replaces ours.
enum Spotlight {
    static let domain = "atrium.titles"
    static let prefix = "atrium.title."
    static let limit = 500
    static let pictures = 60

    struct Entry: Equatable {
        let id: String
        let type: String    // "movie", "series" or "anime"
        let title: String
        let year: String
        let art: String
    }

    /// What the page sent, with anything odd left out and each title once.
    static func entries(from raw: [Any]) -> [Entry] {
        var seen = Set<String>()
        return raw.prefix(limit).compactMap { value -> Entry? in
            guard let d = value as? [String: Any] else { return nil }
            func text(_ name: String, _ length: Int) -> String { String(((d[name] as? String) ?? "").prefix(length)) }
            let id = text("id", 20), type = text("type", 10), title = text("title", 150)
            guard AtriumRoute.isTitleID(id), ["movie", "series", "anime"].contains(type), !title.isEmpty,
                  seen.insert(id).inserted else { return nil }
            // pictures from the catalogue's picture server only
            let art = text("art", 300)
            return Entry(id: id, type: type, title: title, year: text("year", 12),
                         art: art.hasPrefix("https://images.metahub.space/") ? art : "")
        }
    }

    static func identifier(_ entry: Entry) -> String { "\(prefix)\(entry.type).\(entry.id)" }

    /// The page of the title behind a tapped result.
    static func route(_ identifier: String) -> AtriumRoute? {
        guard identifier.hasPrefix(prefix) else { return nil }
        let parts = identifier.dropFirst(prefix.count).split(separator: ".", maxSplits: 1).map(String.init)
        guard parts.count == 2, ["movie", "series", "anime"].contains(parts[0]), AtriumRoute.isTitleID(parts[1]) else { return nil }
        return .title(type: parts[0], id: parts[1])
    }

    static func line(_ entry: Entry) -> String {
        let kind = entry.type == "movie" ? tr("Movie") : tr("TV show")
        return entry.year.isEmpty ? kind : "\(kind) · \(entry.year)"
    }

    private static var turn = 0

    /// Main queue. An empty list (signed out) removes everything.
    static func replace(_ entries: [Entry]) {
        guard CSSearchableIndex.isIndexingAvailable() else { return }
        turn += 1
        let mine = turn
        CSSearchableIndex.default().deleteSearchableItems(withDomainIdentifiers: [domain]) { _ in
            DispatchQueue.main.async {
                guard mine == turn, !entries.isEmpty else { return }   // a newer list is on its way
                index(entries.enumerated().map { item($0.element, picture: $0.offset < pictures ? cached($0.element.art) : nil) })
                fetch(Array(entries.prefix(pictures)).filter { !$0.art.isEmpty && cached($0.art) == nil }, turn: mine)
            }
        }
    }

    private static func index(_ items: [CSSearchableItem]) {
        CSSearchableIndex.default().indexSearchableItems(items, completionHandler: nil)
    }

    private static func item(_ entry: Entry, picture: Data?) -> CSSearchableItem {
        let set = CSSearchableItemAttributeSet(contentType: entry.type == "movie" ? UTType.movie : UTType.audiovisualContent)
        set.title = entry.title
        set.displayName = entry.title
        set.contentDescription = line(entry)
        set.thumbnailData = picture
        let item = CSSearchableItem(uniqueIdentifier: identifier(entry), domainIdentifier: domain, attributeSet: set)
        item.expirationDate = .distantFuture   // otherwise gone after a month
        return item
    }

    private static func file(_ address: String) -> URL? {
        guard let url = URL(string: address), let base = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask).first else { return nil }
        let dir = base.appendingPathComponent("spotlight-art", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let name = url.path.map { $0.isLetter || $0.isNumber ? String($0) : "-" }.joined()
        return dir.appendingPathComponent(String(name.suffix(120)))
    }

    private static func cached(_ address: String) -> Data? {
        file(address).flatMap { try? Data(contentsOf: $0) }
    }

    /// One after the other, quietly: a picture that does not come is simply not there.
    private static func fetch(_ missing: [Entry], turn mine: Int) {
        guard mine == turn, let entry = missing.first else { return }
        let next = Array(missing.dropFirst())
        guard let url = URL(string: entry.art) else { fetch(next, turn: mine); return }
        var request = URLRequest(url: url)
        request.timeoutInterval = 8
        URLSession.shared.dataTask(with: request) { data, response, _ in
            DispatchQueue.main.async {
                guard mine == turn else { return }
                if (response as? HTTPURLResponse)?.statusCode == 200, let data, data.count < 300_000, UIImage(data: data) != nil {
                    if let file = file(entry.art) { try? data.write(to: file) }
                    index([item(entry, picture: data)])
                }
                fetch(next, turn: mine)
            }
        }.resume()
    }
}
