import WidgetKit
import SwiftUI

// Three films a day from the Somnia list. The app saves the page's list in the shared folder whenever it
// changes; the widget picks from it by itself, so the films change at midnight without opening Atrium.

struct SomniaFilm: Codable, Identifiable {
    let id: String      // IMDb id, tt...
    let name: String
    let year: String
    let genre: String
    var poster: String { "https://images.metahub.space/poster/medium/\(id)/img" }
    var still: String { "https://images.metahub.space/background/small/\(id)/img" }
    var link: URL { URL(string: "atrium://film/\(id)") ?? URL(string: "atrium://home")! }
}

enum SomniaPick {
    static let perDay = 3

    /// Whole days since 1 January 2001, by the date shown on the phone.
    static func day(_ date: Date, calendar: Calendar = Calendar(identifier: .gregorian)) -> Int {
        let origin = calendar.date(from: DateComponents(year: 2001, month: 1, day: 1)) ?? Date(timeIntervalSinceReferenceDate: 0)
        return calendar.dateComponents([.day], from: origin, to: calendar.startOfDay(for: date)).day ?? 0
    }

    /// The list is put in a new order each time it has been used up, and each day takes the next three:
    /// no film comes back before the others have had their turn.
    static func films(from list: [SomniaFilm], day: Int) -> [SomniaFilm] {
        guard list.count > perDay else { return list }
        let days = list.count / perDay
        let round = day / days, slot = day % days
        let order = list.map { (key: rank("\(round):\($0.id)"), film: $0) }
            .sorted { $0.key != $1.key ? $0.key < $1.key : $0.film.id < $1.film.id }
        return order[(slot * perDay)..<((slot + 1) * perDay)].map { $0.film }
    }

    /// The same number for the same text every time (Swift's own hash changes at every launch).
    static func rank(_ text: String) -> UInt64 {
        var h: UInt64 = 0xcbf29ce484222325
        for byte in text.utf8 { h = (h ^ UInt64(byte)) &* 0x100000001b3 }
        h = (h ^ (h >> 30)) &* 0xbf58476d1ce4e5b9
        h = (h ^ (h >> 27)) &* 0x94d049bb133111eb
        return h ^ (h >> 31)
    }
}

struct SomniaEntry: TimelineEntry {
    let date: Date
    let films: [SomniaFilm]
    var art: [String: UIImage] = [:]
}

struct SomniaProvider: TimelineProvider {
    func placeholder(in context: Context) -> SomniaEntry { SomniaEntry(date: .now, films: []) }

    func getSnapshot(in context: Context, completion: @escaping (SomniaEntry) -> Void) {
        Task { completion(await entry(for: .now, family: context.family)) }
    }

    // Today and tomorrow are both prepared, so the change at midnight needs no network.
    func getTimeline(in context: Context, completion: @escaping (Timeline<SomniaEntry>) -> Void) {
        Task {
            let calendar = Calendar.current, now = Date()
            let midnight = calendar.date(byAdding: .day, value: 1, to: calendar.startOfDay(for: now)) ?? now.addingTimeInterval(86_400)
            let today = await entry(for: now, family: context.family)
            let tomorrow = await entry(for: midnight, family: context.family)
            let complete = [today, tomorrow].allSatisfy { !$0.films.isEmpty && $0.art.count == $0.films.count }
            // a picture is missing (no connection): try again soon
            let next = complete ? midnight : min(midnight, now.addingTimeInterval(1800))
            completion(Timeline(entries: [today, tomorrow], policy: .after(next)))
        }
    }

    private func entry(for date: Date, family: WidgetFamily) async -> SomniaEntry {
        let saved = UserDefaults(suiteName: AppGroup.id)?.data(forKey: "somnia")
        let list = saved.flatMap { try? JSONDecoder().decode([SomniaFilm].self, from: $0) } ?? []
        var e = SomniaEntry(date: date, films: SomniaPick.films(from: list, day: SomniaPick.day(date)))
        for film in e.films {
            if let image = await ArtCache.image(family == .systemLarge ? film.still : film.poster) { e.art[film.id] = image }
        }
        return e
    }
}

private let somniaRed = Color(red: 0.90, green: 0.04, blue: 0.08)

private struct SomniaArt: View {
    let film: SomniaFilm
    let image: UIImage?
    var body: some View {
        Color.white.opacity(0.08)
            .overlay(alignment: .top) {
                if let image { Image(uiImage: image).resizable().scaledToFill() }
            }
            .clipped()
    }
}

// Medium: a poster with the title over a shade.
private struct SomniaPoster: View {
    let film: SomniaFilm
    let image: UIImage?
    var body: some View {
        ZStack(alignment: .bottomLeading) {
            SomniaArt(film: film, image: image)
            LinearGradient(colors: [.clear, .black.opacity(0.3), .black.opacity(0.95)], startPoint: .top, endPoint: .bottom)
            Text(film.name).font(.system(size: 11, weight: .bold)).lineLimit(2).minimumScaleFactor(0.85)
                .padding(.horizontal, 7).padding(.bottom, 6)
        }
        .foregroundStyle(.white)
        .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
    }
}

// Large: a wide still on the left, the words on the right.
private struct SomniaRow: View {
    let film: SomniaFilm
    let image: UIImage?
    var body: some View {
        HStack(spacing: 12) {
            SomniaArt(film: film, image: image)
                .aspectRatio(16 / 9, contentMode: .fit)
                .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
            VStack(alignment: .leading, spacing: 4) {
                Text(film.name).font(.system(size: 15, weight: .bold)).lineLimit(3).minimumScaleFactor(0.85)
                Text("\(film.year) · \(film.genre)").font(.system(size: 11, weight: .medium))
                    .foregroundStyle(.white.opacity(0.65)).lineLimit(1)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .foregroundStyle(.white)
    }
}

struct SomniaWidgetView: View {
    let entry: SomniaEntry
    @Environment(\.widgetFamily) private var family

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                Text("ATRIUM").font(.system(size: 13, weight: .black)).tracking(0.5).foregroundStyle(somniaRed)
                Text("Somnia · 3 for today").font(.system(size: 12, weight: .semibold)).foregroundStyle(.white.opacity(0.7)).lineLimit(1)
                Spacer(minLength: 0)
            }
            if entry.films.isEmpty {
                Spacer(minLength: 0)
                Text("Open Atrium once to get your Somnia films.")
                    .font(.system(size: 13, weight: .medium)).foregroundStyle(.white.opacity(0.7))
                Spacer(minLength: 0)
            } else if family == .systemLarge {
                VStack(spacing: 10) {
                    ForEach(entry.films) { film in
                        Link(destination: film.link) { SomniaRow(film: film, image: entry.art[film.id]) }
                            .frame(maxHeight: .infinity)
                    }
                }
            } else {
                HStack(spacing: 8) {
                    ForEach(entry.films) { film in
                        Link(destination: film.link) { SomniaPoster(film: film, image: entry.art[film.id]) }
                    }
                }
            }
        }
        .padding(14)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .containerBackground(for: .widget) {
            LinearGradient(colors: [Color(red: 0.09, green: 0.09, blue: 0.11), Color(red: 0.043, green: 0.043, blue: 0.051)],
                           startPoint: .top, endPoint: .bottom)
        }
        .widgetURL(URL(string: "atrium://home"))
    }
}

struct SomniaWidget: Widget {
    static let kind = "atrium.somnia"
    var body: some WidgetConfiguration {
        StaticConfiguration(kind: Self.kind, provider: SomniaProvider()) { SomniaWidgetView(entry: $0) }
            .configurationDisplayName("Somnia")
            .description("Three films from Somnia, new every day.")
            .supportedFamilies([.systemMedium, .systemLarge])
            .contentMarginsDisabled()
    }
}
