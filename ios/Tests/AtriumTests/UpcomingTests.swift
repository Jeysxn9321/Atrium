import XCTest
@testable import Atrium

/// The notification planner and the widget's day words, with a fixed time zone and clock.
final class UpcomingTests: XCTestCase {
    private var calendar: Calendar {
        var c = Calendar(identifier: .gregorian)
        c.timeZone = TimeZone(identifier: "America/Toronto")!
        return c
    }
    private func local(_ month: Int, _ day: Int, _ hour: Int, _ minute: Int = 0) -> Date {
        calendar.date(from: DateComponents(year: 2027, month: month, day: day, hour: hour, minute: minute))!
    }
    private func item(_ date: String, id: String = "tt0000001", season: Int = 2, episode: Int = 4) -> UpcomingItem {
        UpcomingItem(id: id, vid: "\(id):\(season):\(episode)", type: "series", show: "Show", season: season, episode: episode,
                     name: "", date: date, art: "")
    }

    func testTimes() {
        // a date only: that day at 10:00, not the evening before
        XCTAssertEqual(Upcoming.announce("2027-01-05T00:00:00.000Z", calendar: calendar), local(1, 5, 10))
        XCTAssertEqual(Upcoming.announce("2027-01-05T20:00:00Z", calendar: calendar), local(1, 5, 15))
        XCTAssertEqual(Upcoming.announce("2027-01-05T08:00:00Z", calendar: calendar), local(1, 5, 9))     // 3:00
        XCTAssertEqual(Upcoming.announce("2027-01-06T03:30:00Z", calendar: calendar), local(1, 6, 9))     // 22:30
        XCTAssertEqual(Upcoming.announce("2027-01-05T14:00:00Z", calendar: calendar), local(1, 5, 9))
        XCTAssertNil(Upcoming.announce("soon", calendar: calendar))
    }

    func testPlan() {
        let items = [item("2027-01-05T00:00:00.000Z", episode: 5), item("2027-01-05T00:00:00.000Z", episode: 4),
                     item("2027-01-03T00:00:00.000Z", id: "tt0000002"), item("2026-12-01T00:00:00.000Z", id: "tt0000003")]
        let plan = EpisodeAlerts.plan(items, now: local(1, 1, 12), calendar: calendar)
        XCTAssertEqual(plan.map { $0.id }, ["atrium.episode.tt0000002.20270103", "atrium.episode.tt0000001.20270105"])
        XCTAssertEqual(plan[1].count, 2)
        XCTAssertEqual(plan[1].episode, 4)
        XCTAssertEqual(plan[1].link, "atrium://series/tt0000001")
        let many = (0..<80).map { item("2027-02-01T00:00:00.000Z", id: String(format: "tt%07d", $0)) }
        XCTAssertEqual(EpisodeAlerts.plan(many, now: local(1, 1, 12), calendar: calendar).count, 60)
    }

    func testOddItemsAreLeftOut() {
        let good: [String: Any] = ["id": "tt0000001", "vid": "tt0000001:1:1", "show": "S", "season": 1, "episode": 1,
                                   "date": "2027-01-05T00:00:00.000Z", "art": "http://example.com/a.jpg"]
        var bad = good
        bad["id"] = "../x"
        let items = EpisodeAlerts.items(from: [good, bad, "text"])
        XCTAssertEqual(items.count, 1)
        XCTAssertEqual(items[0].art, "")
    }

    func testDayWords() {
        let list = [item("2027-01-10T00:00:00.000Z")]
        func label(_ day: Int) -> Upcoming.Label? { Upcoming.visible(list, on: local(1, day, 0), calendar: calendar).first?.label }
        XCTAssertEqual(label(1), .date)
        XCTAssertEqual(label(7), .inDays(3))
        XCTAssertEqual(label(9), .tomorrow)
        XCTAssertEqual(label(10), .today)
        XCTAssertEqual(label(11), .outNow)
        XCTAssertEqual(label(12), .outNow)
        XCTAssertNil(label(13))
    }
}
