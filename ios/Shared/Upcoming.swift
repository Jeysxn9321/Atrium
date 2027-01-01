import Foundation

/// An episode that is coming, as the page found it. Titles and pictures only: nothing secret goes in the shared folder.
struct UpcomingItem: Codable, Equatable {
    var id: String        // the show: tt... or kitsu:...
    var vid: String
    var type: String      // "series" or "anime", to open its page
    var show: String
    var season: Int
    var episode: Int
    var name: String
    var date: String      // ISO 8601
    var art: String       // https, or empty
}

/// The dates, read the same way by the notifications and by the widget.
enum Upcoming {
    static let storeKey = "upcoming"
    static let widgetKind = "atrium.upcoming"

    enum Label: Equatable { case outNow, today, tomorrow, inDays(Int), date }

    static func parse(_ text: String) -> Date? {
        let f = ISO8601DateFormatter()
        f.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        if let d = f.date(from: text) { return d }
        f.formatOptions = [.withInternetDateTime]
        return f.date(from: text)
    }

    /// When the episode is announced, in local time. Exactly midnight UTC is a date with no time: 10:00 that day.
    /// A real time at night (22:00 to 9:00) waits for 9:00.
    static func announce(_ text: String, calendar: Calendar) -> Date? {
        guard let date = parse(text) else { return nil }
        var utc = Calendar(identifier: .gregorian)
        utc.timeZone = TimeZone(secondsFromGMT: 0) ?? utc.timeZone
        let u = utc.dateComponents([.year, .month, .day, .hour, .minute, .second], from: date)
        if u.hour == 0 && u.minute == 0 && u.second == 0 {
            return calendar.date(from: DateComponents(year: u.year, month: u.month, day: u.day, hour: 10))
        }
        let hour = calendar.component(.hour, from: date)
        if hour >= 9 && hour < 22 { return date }
        let day = hour >= 22 ? (calendar.date(byAdding: .day, value: 1, to: date) ?? date) : date
        return calendar.date(bySettingHour: 9, minute: 0, second: 0, of: day)
    }

    /// Whole days from today to that day (negative: it has passed).
    static func days(from now: Date, to then: Date, calendar: Calendar) -> Int {
        calendar.dateComponents([.day], from: calendar.startOfDay(for: now), to: calendar.startOfDay(for: then)).day ?? 0
    }

    /// nil: it has been out for more than two days and goes.
    static func label(days: Int) -> Label? {
        switch days {
        case ..<(-2): return nil
        case ..<0: return .outNow
        case 0: return .today
        case 1: return .tomorrow
        case 2...6: return .inDays(days)
        default: return .date
        }
    }

    /// What the widget shows on the day of `now`, soonest first.
    static func visible(_ items: [UpcomingItem], on now: Date, calendar: Calendar) -> [(item: UpcomingItem, when: Date, label: Label)] {
        items.compactMap { item -> (item: UpcomingItem, when: Date, label: Label)? in
            guard let when = announce(item.date, calendar: calendar),
                  let label = label(days: days(from: now, to: when, calendar: calendar)) else { return nil }
            return (item, when, label)
        }.sorted { $0.when != $1.when ? $0.when < $1.when : $0.item.vid < $1.item.vid }
    }
}
