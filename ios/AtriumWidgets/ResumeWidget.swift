import WidgetKit
import SwiftUI

// What you were watching, on the Lock Screen. The app saves it when the page says it changed; a tap resumes.

struct ResumeEntry: TimelineEntry {
    let date: Date
    let item: ResumeItem?
}

struct ResumeProvider: TimelineProvider {
    func placeholder(in context: Context) -> ResumeEntry { ResumeEntry(date: .now, item: nil) }
    func getSnapshot(in context: Context, completion: @escaping (ResumeEntry) -> Void) {
        completion(ResumeEntry(date: .now, item: Resume.load()))
    }
    func getTimeline(in context: Context, completion: @escaping (Timeline<ResumeEntry>) -> Void) {
        completion(Timeline(entries: [ResumeEntry(date: .now, item: Resume.load())], policy: .never))
    }
}

// The titles are marked private: they are hidden on a locked phone when the owner chose that.
struct ResumeView: View {
    let entry: ResumeEntry
    @Environment(\.widgetFamily) private var family

    var body: some View {
        content
            .containerBackground(for: .widget) { Color.clear }
            .widgetURL(URL(string: "atrium://resume"))
    }

    @ViewBuilder private var content: some View {
        switch family {
        case .accessoryCircular:
            ZStack {
                AccessoryWidgetBackground()
                Gauge(value: entry.item?.progress ?? 0) {
                    Image(systemName: "play.fill")
                } currentValueLabel: {
                    Image(systemName: "play.fill").widgetAccentable()
                }
                .gaugeStyle(.accessoryCircularCapacity)
            }
            .accessibilityLabel(entry.item == nil ? Text("Nothing to resume") : Text("Resume"))
        case .accessoryInline:
            if let item = entry.item {
                Label(item.title, systemImage: "play.fill").privacySensitive()
            } else {
                Label("Nothing to resume", systemImage: "play.slash")
            }
        default:
            if let item = entry.item {
                VStack(alignment: .leading, spacing: 2) {
                    HStack(spacing: 4) {
                        Image(systemName: "play.fill").font(.caption2)
                        Text(item.title).font(.headline).lineLimit(1).privacySensitive()
                    }
                    .widgetAccentable()
                    if !item.sub.isEmpty {
                        Text(item.sub).font(.caption).lineLimit(1).privacySensitive()
                    }
                    ProgressView(value: item.progress).progressViewStyle(.linear)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            } else {
                Label("Nothing to resume", systemImage: "play.slash").font(.headline)
            }
        }
    }
}

struct ResumeWidget: Widget {
    var body: some WidgetConfiguration {
        StaticConfiguration(kind: Resume.widgetKind, provider: ResumeProvider()) { ResumeView(entry: $0) }
            .configurationDisplayName("Resume")
            .description("What you were watching, one tap away.")
            .supportedFamilies([.accessoryRectangular, .accessoryCircular, .accessoryInline])
    }
}
