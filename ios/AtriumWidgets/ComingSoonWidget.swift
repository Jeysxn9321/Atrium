import WidgetKit
import SwiftUI

// The next episodes of your shows. The app saves the list the page sends; the widget works out "Today" and
// "Tomorrow" by itself, one entry at each midnight, so the words stay right for two weeks with the app closed.

struct ComingRow: Identifiable {
    let item: UpcomingItem
    let when: Date
    let label: Upcoming.Label
    var id: String { item.vid + item.date }
    var link: URL { URL(string: "atrium://\(item.type == "anime" ? "anime" : "series")/\(item.id)") ?? URL(string: "atrium://home")! }
    var number: String { "S\(item.season) : E\(item.episode)" }
    var day: String {
        switch label {
        case .outNow: return NSLocalizedString("Out now", comment: "")
        case .today: return NSLocalizedString("Today", comment: "")
        case .tomorrow: return NSLocalizedString("Tomorrow", comment: "")
        case .inDays(let n): return String(format: NSLocalizedString("In %d days", comment: ""), n)
        case .date:
            let f = DateFormatter()
            f.setLocalizedDateFormatFromTemplate("dMMM")
            return f.string(from: when)
        }
    }
}

struct ComingEntry: TimelineEntry {
    let date: Date
    let rows: [ComingRow]
    var art: [String: UIImage] = [:]
}

struct ComingProvider: TimelineProvider {
    func placeholder(in context: Context) -> ComingEntry { ComingEntry(date: .now, rows: []) }

    func getSnapshot(in context: Context, completion: @escaping (ComingEntry) -> Void) {
        Task {
            var e = entry(for: .now, items: saved())
            e.art = await art(for: e.rows)
            completion(e)
        }
    }

    func getTimeline(in context: Context, completion: @escaping (Timeline<ComingEntry>) -> Void) {
        Task {
            let calendar = Calendar.current, now = Date(), items = saved()
            var dates = [now]
            let today = calendar.startOfDay(for: now)
            for n in 1...14 { if let d = calendar.date(byAdding: .day, value: n, to: today) { dates.append(d) } }
            var entries = dates.map { entry(for: $0, items: items) }
            // one fetch for each picture, whichever days show it
            let shown = entries.flatMap { $0.rows.prefix(4) }
            let pictures = await art(for: shown)
            for i in entries.indices { entries[i].art = pictures }
            let complete = shown.allSatisfy { $0.item.art.isEmpty || pictures[$0.item.art] != nil }
            completion(Timeline(entries: entries, policy: .after(now.addingTimeInterval(complete ? 43_200 : 1800))))
        }
    }

    private func saved() -> [UpcomingItem] {
        let data = UserDefaults(suiteName: AppGroup.id)?.data(forKey: Upcoming.storeKey)
        return data.flatMap { try? JSONDecoder().decode([UpcomingItem].self, from: $0) } ?? []
    }

    private func entry(for date: Date, items: [UpcomingItem]) -> ComingEntry {
        ComingEntry(date: date, rows: Upcoming.visible(items, on: date, calendar: .current)
            .prefix(4).map { ComingRow(item: $0.item, when: $0.when, label: $0.label) })
    }

    private func art(for rows: [ComingRow]) async -> [String: UIImage] {
        var out: [String: UIImage] = [:]
        for address in Set(rows.map { $0.item.art }).filter({ !$0.isEmpty }).sorted().prefix(16) {
            if let image = await ArtCache.image(address) { out[address] = image }
        }
        return out
    }
}

private let comingRed = Color(red: 0.90, green: 0.04, blue: 0.08)

private struct ComingStill: View {
    let row: ComingRow
    let image: UIImage?
    var body: some View {
        Color.white.opacity(0.08)
            .overlay {
                if let image {
                    Image(uiImage: image).resizable().scaledToFill()
                } else {
                    Text(row.item.show).font(.system(size: 11, weight: .heavy)).multilineTextAlignment(.center)
                        .foregroundStyle(.white.opacity(0.75)).padding(6)
                }
            }
            .clipped()
    }
}

// Small: the next one, edge to edge.
private struct ComingTile: View {
    let row: ComingRow
    let image: UIImage?
    var body: some View {
        ZStack(alignment: .bottomLeading) {
            ComingStill(row: row, image: image)
            LinearGradient(colors: [.clear, .black.opacity(0.35), .black.opacity(0.94)], startPoint: .top, endPoint: .bottom)
            VStack(alignment: .leading, spacing: 3) {
                Text(row.day).font(.system(size: 11, weight: .heavy)).foregroundStyle(comingRed)
                Text(row.item.show).font(.system(size: 13, weight: .bold)).lineLimit(2)
                Text(row.number).font(.system(size: 10, weight: .medium)).foregroundStyle(.white.opacity(0.75))
            }
            .padding(.horizontal, 10).padding(.bottom, 9)
        }
        .foregroundStyle(.white)
    }
}

private struct ComingLine: View {
    let row: ComingRow
    let image: UIImage?
    let tall: Bool
    var body: some View {
        HStack(spacing: 10) {
            ComingStill(row: row, image: image)
                .frame(width: tall ? 96 : 76, height: tall ? 54 : 43)
                .clipShape(RoundedRectangle(cornerRadius: 7, style: .continuous))
            VStack(alignment: .leading, spacing: 3) {
                Text(row.item.show).font(.system(size: 13, weight: .semibold)).lineLimit(1)
                Text(row.number).font(.system(size: 11)).foregroundStyle(.white.opacity(0.6)).lineLimit(1)
            }
            Spacer(minLength: 0)
            Text(row.day).font(.system(size: 11, weight: .bold)).foregroundStyle(comingRed).lineLimit(1)
        }
        .foregroundStyle(.white)
    }
}

struct ComingSoonView: View {
    let entry: ComingEntry
    @Environment(\.widgetFamily) private var family

    private var header: some View {
        HStack(alignment: .firstTextBaseline, spacing: 8) {
            Text("ATRIUM").font(.system(size: 13, weight: .black)).tracking(0.5).foregroundStyle(comingRed)
            Text("Coming soon").font(.system(size: 12, weight: .semibold)).foregroundStyle(.white.opacity(0.7)).lineLimit(1)
            Spacer(minLength: 0)
        }
    }

    /// The next one still to come; only when there is none, the one that just came out.
    private var next: ComingRow? { entry.rows.first { $0.label != .outNow } ?? entry.rows.first }

    var body: some View {
        content
            .padding(family == .systemSmall && next != nil ? 0 : 14)
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
            .containerBackground(for: .widget) {
                LinearGradient(colors: [Color(red: 0.09, green: 0.09, blue: 0.11), Color(red: 0.043, green: 0.043, blue: 0.051)],
                               startPoint: .top, endPoint: .bottom)
            }
            .widgetURL(family == .systemSmall ? (next?.link ?? URL(string: "atrium://home")) : URL(string: "atrium://home"))
    }

    @ViewBuilder private var content: some View {
        if let next {
            if family == .systemSmall {
                ComingTile(row: next, image: entry.art[next.item.art])
            } else {
                VStack(alignment: .leading, spacing: 8) {
                    header
                    ForEach(Array(entry.rows.prefix(family == .systemLarge ? 4 : 2))) { row in
                        Link(destination: row.link) { ComingLine(row: row, image: entry.art[row.item.art], tall: family == .systemLarge) }
                    }
                    Spacer(minLength: 0)
                }
            }
        } else {
            VStack(alignment: .leading, spacing: 8) {
                header
                Spacer(minLength: 0)
                Text("Add shows to My list to see what is coming")
                    .font(.system(size: 13, weight: .medium)).foregroundStyle(.white.opacity(0.7))
                Spacer(minLength: 0)
            }
        }
    }
}

struct ComingSoonWidget: Widget {
    var body: some WidgetConfiguration {
        StaticConfiguration(kind: Upcoming.widgetKind, provider: ComingProvider()) { ComingSoonView(entry: $0) }
            .configurationDisplayName("Coming soon")
            .description("New episodes of your shows.")
            .supportedFamilies([.systemSmall, .systemMedium, .systemLarge])
            .contentMarginsDisabled()
    }
}
