import UIKit
import UserNotifications
import WidgetKit

/// New episodes: the list the page sends goes to the widget, and, when asked for, becomes local notifications.
enum EpisodeAlerts {
    static let prefix = "atrium.episode."
    static let limit = 60            // iOS keeps 64 waiting
    private static let onKey = "atrium.alerts.on"

    struct Alert: Equatable {
        let id: String
        let show: String
        let season: Int       // of the first of that day
        let episode: Int
        let count: Int        // episodes of the show that day
        let fire: Date
        let link: String
    }

    /// One notification per show and day, the past left out, the soonest 60.
    static func plan(_ items: [UpcomingItem], now: Date, calendar: Calendar) -> [Alert] {
        var days: [String: [(item: UpcomingItem, when: Date)]] = [:]
        for item in items {
            guard let when = Upcoming.announce(item.date, calendar: calendar) else { continue }
            let d = calendar.dateComponents([.year, .month, .day], from: when)
            let key = String(format: "%@%@.%04d%02d%02d", prefix, item.id, d.year ?? 0, d.month ?? 0, d.day ?? 0)
            if days[key]?.contains(where: { $0.item.vid == item.vid }) == true { continue }
            days[key, default: []].append((item, when))
        }
        let all = days.compactMap { key, list -> Alert? in
            let sorted = list.sorted { ($0.item.season, $0.item.episode) < ($1.item.season, $1.item.episode) }
            guard let first = sorted.first, let fire = list.map({ $0.when }).min(), fire > now else { return nil }
            let type = first.item.type == "anime" ? "anime" : "series"
            return Alert(id: key, show: first.item.show, season: first.item.season, episode: first.item.episode,
                         count: sorted.count, fire: fire, link: "atrium://\(type)/\(first.item.id)")
        }
        return Array(all.sorted { $0.fire != $1.fire ? $0.fire < $1.fire : $0.id < $1.id }.prefix(limit))
    }

    /// What the page sent, with anything odd left out.
    static func items(from raw: [Any]) -> [UpcomingItem] {
        raw.prefix(limit).compactMap { value -> UpcomingItem? in
            guard let d = value as? [String: Any] else { return nil }
            func text(_ name: String, _ length: Int) -> String { String(((d[name] as? String) ?? "").prefix(length)) }
            let id = text("id", 20)
            guard id.range(of: #"\A(tt[0-9]{7,8}|kitsu:[0-9]{1,9})\z"#, options: .regularExpression) != nil,
                  Upcoming.parse(text("date", 40)) != nil, !text("show", 150).isEmpty else { return nil }
            let art = text("art", 300)
            return UpcomingItem(id: id, vid: text("vid", 40), type: text("type", 10) == "anime" ? "anime" : "series",
                                show: text("show", 150), season: (d["season"] as? Int) ?? 1, episode: (d["episode"] as? Int) ?? 0,
                                name: text("name", 150), date: text("date", 40), art: art.hasPrefix("https://") ? art : "")
        }
    }

    // MARK: the widget and the phone

    static var isOn: Bool { UserDefaults.standard.bool(forKey: onKey) }

    private static var stored: [UpcomingItem] {
        guard let data = UserDefaults(suiteName: AppGroup.id)?.data(forKey: Upcoming.storeKey) else { return [] }
        return (try? JSONDecoder().decode([UpcomingItem].self, from: data)) ?? []
    }

    /// The widget gets the list whether or not alerts are on.
    static func receive(_ items: [UpcomingItem]) {
        let encoder = JSONEncoder()
        encoder.outputFormatting = .sortedKeys
        if let data = try? encoder.encode(items), let store = UserDefaults(suiteName: AppGroup.id),
           store.data(forKey: Upcoming.storeKey) != data {
            store.set(data, forKey: Upcoming.storeKey)
            WidgetCenter.shared.reloadTimelines(ofKind: Upcoming.widgetKind)
        }
        reschedule()
    }

    /// `done` (main queue): whether alerts are on, and whether iOS refuses them.
    static func status(_ done: @escaping (Bool, Bool) -> Void) {
        UNUserNotificationCenter.current().getNotificationSettings { settings in
            let denied = settings.authorizationStatus == .denied
            DispatchQueue.main.async { done(isOn && !denied, denied) }
        }
    }

    static func set(_ on: Bool, done: @escaping (Bool, Bool) -> Void) {
        guard on else {
            UserDefaults.standard.set(false, forKey: onKey)
            reschedule()
            status(done)
            return
        }
        UNUserNotificationCenter.current().requestAuthorization(options: [.alert, .sound]) { granted, _ in
            DispatchQueue.main.async {
                UserDefaults.standard.set(granted, forKey: onKey)
                reschedule()
                status(done)
            }
        }
    }

    private static var turn = 0

    /// Replaces everything of ours that is waiting. Main queue.
    private static func reschedule() {
        turn += 1
        let mine = turn
        let center = UNUserNotificationCenter.current()
        center.getPendingNotificationRequests { waiting in
            DispatchQueue.main.async {
                guard mine == turn else { return }   // a newer list is on its way
                center.removePendingNotificationRequests(withIdentifiers: waiting.map { $0.identifier }.filter { $0.hasPrefix(prefix) })
                guard isOn else { return }
                let calendar = Calendar.current
                for alert in plan(stored, now: Date(), calendar: calendar) {
                    let content = UNMutableNotificationContent()
                    content.title = alert.show
                    content.body = alert.count > 1 ? String(format: tr("%d new episodes are out today"), alert.count)
                        : String(format: tr("S%d : E%d is out today"), alert.season, alert.episode)
                    content.sound = .default
                    content.userInfo = ["link": alert.link]
                    let when = calendar.dateComponents([.year, .month, .day, .hour, .minute], from: alert.fire)
                    let trigger = UNCalendarNotificationTrigger(dateMatching: when, repeats: false)
                    center.add(UNNotificationRequest(identifier: alert.id, content: content, trigger: trigger))
                }
            }
        }
    }

    // MARK: a tapped notification

    /// Kept until the page's screen exists (a tap can start the app).
    static var pendingLink: URL?

    static func open(_ link: URL) {
        let page = UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }
            .flatMap { $0.windows }.compactMap { $0.rootViewController as? WebViewController }.first
        if let page { page.openLink(link) } else { pendingLink = link }
    }
}
