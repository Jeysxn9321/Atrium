import XCTest
@testable import Atrium

/// Subtitle sync and the sleep timer, without a player.
final class PlayerExtrasTests: XCTestCase {
    func testSteps() {
        XCTAssertEqual(SubtitleSync.stepped(0, by: 1), 0.25)
        XCTAssertEqual(SubtitleSync.stepped(0, by: -1), -0.25)
        XCTAssertEqual(SubtitleSync.stepped(0.5, by: -2), 0)
        XCTAssertEqual(SubtitleSync.stepped(60, by: 1), 60)
        XCTAssertEqual(SubtitleSync.stepped(-60, by: -1), -60)
        XCTAssertEqual(SubtitleSync.microseconds(-1.25), -1_250_000)
    }

    func testText() {
        XCTAssertEqual(SubtitleSync.text(0, french: false), "0.0 s")
        XCTAssertEqual(SubtitleSync.text(0.5, french: false), "+0.5 s")
        XCTAssertEqual(SubtitleSync.text(-1.25, french: false), "-1.25 s")
        XCTAssertEqual(SubtitleSync.text(60, french: false), "+60.0 s")
        XCTAssertEqual(SubtitleSync.text(-1.25, french: true), "-1,25 s")
    }

    func testStore() {
        var list: [[String: Any]] = []
        list = SubtitleSync.storing(0.5, for: "a", in: list)
        list = SubtitleSync.storing(-1, for: "b", in: list)
        XCTAssertEqual(SubtitleSync.value(for: "a", in: list), 0.5)
        XCTAssertEqual(SubtitleSync.value(for: "b", in: list), -1)
        XCTAssertEqual(SubtitleSync.value(for: "c", in: list), 0)
        list = SubtitleSync.storing(0, for: "a", in: list)
        XCTAssertEqual(list.count, 1)
        for i in 0..<60 { list = SubtitleSync.storing(1, for: "t\(i)", in: list) }
        XCTAssertEqual(list.count, 50)
        XCTAssertEqual(SubtitleSync.value(for: "b", in: list), 0)     // the oldest went
        XCTAssertEqual(SubtitleSync.value(for: "t9", in: list), 0)
        XCTAssertEqual(SubtitleSync.value(for: "t10", in: list), 1)
    }

    func testSavedForEachKey() throws {
        let name = UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: name))
        defer { defaults.removePersistentDomain(forName: name) }
        SubtitleSync.save(0.75, for: "demo:1:1", defaults: defaults)
        SubtitleSync.save(2, for: "", defaults: defaults)       // no key: nothing kept
        XCTAssertEqual(SubtitleSync.saved(for: "demo:1:1", defaults: defaults), 0.75)
        XCTAssertEqual(SubtitleSync.saved(for: "demo:1:2", defaults: defaults), 0)
        XCTAssertEqual(SubtitleSync.saved(for: "", defaults: defaults), 0)
    }

    func testSleepMinutes() {
        let now = Date(timeIntervalSince1970: 1000)
        var sleep = SleepTimer()
        XCTAssertFalse(sleep.isDue(now: now))
        XCTAssertNil(sleep.minutesLeft(now: now))
        sleep.set(.minutes(30), now: now)
        XCTAssertEqual(sleep.minutesLeft(now: now), 30)
        XCTAssertEqual(sleep.minutesLeft(now: now.addingTimeInterval(18 * 60 + 1)), 12)
        XCTAssertFalse(sleep.takeWarning(now: now.addingTimeInterval(1700)))
        XCTAssertTrue(sleep.takeWarning(now: now.addingTimeInterval(1741)))
        XCTAssertFalse(sleep.takeWarning(now: now.addingTimeInterval(1750)))     // once
        XCTAssertFalse(sleep.isDue(now: now.addingTimeInterval(1799)))
        XCTAssertTrue(sleep.isDue(now: now.addingTimeInterval(1800)))
        sleep.set(.off, now: now)
        XCTAssertFalse(sleep.isDue(now: now.addingTimeInterval(9000)))
    }

    func testSleepAtTheEndHasNoDeadline() {
        var sleep = SleepTimer()
        sleep.set(.endOfEpisode)
        XCTAssertNil(sleep.deadline)
        XCTAssertFalse(sleep.isDue(now: .distantFuture))
    }

    func testEpisodeOrFilm() {
        XCTAssertTrue(SleepTimer.isEpisode("tt0000001:1:2"))
        XCTAssertTrue(SleepTimer.isEpisode("demo:12345:3"))
        XCTAssertFalse(SleepTimer.isEpisode("tt0000001"))
        XCTAssertFalse(SleepTimer.isEpisode("demo:12345"))
        XCTAssertFalse(SleepTimer.isEpisode(""))
    }
}
