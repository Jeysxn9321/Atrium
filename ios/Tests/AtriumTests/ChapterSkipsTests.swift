import XCTest
@testable import Atrium

final class ChapterSkipsTests: XCTestCase {
    private func kinds(_ name: String, _ start: Double, _ end: Double, length: Double = 1500) -> [SkipSegment.Kind] {
        ChapterSkips.segments([(name: name, start: start, end: end)], length: length).map { $0.kind }
    }

    func testNames() {
        for name in ["Intro", "OPENING", "OP", "op1", "Opening Credits", "Générique", "generique de début"] {
            XCTAssertEqual(kinds(name, 60, 150), [.intro], name)
        }
        for name in ["Recap", "Previously", "Previously on Demo", "Résumé"] { XCTAssertEqual(kinds(name, 0, 60), [.recap], name) }
        for name in ["Credits", "Ending", "ED", "ed 2", "End Credits", "Outro", "Générique de fin"] {
            XCTAssertEqual(kinds(name, 1350, 1500), [.credits], name)
        }
        for name in ["Chapter 3", "Prologue", "Part A", "Episode", "Avant-titre", "Introspection", "Ed's room", "", "Opener"] {
            XCTAssertEqual(kinds(name, 60, 150), [], name)
        }
        XCTAssertEqual(kinds("Générique", 1350, 1500), [.credits])
    }

    func testSanity() {
        XCTAssertEqual(kinds("Intro", 60, 65), [])          // too short
        XCTAssertEqual(kinds("Intro", 60, 300), [])         // too long
        XCTAssertEqual(kinds("Intro", 700, 760), [])        // past 40 %
        XCTAssertEqual(kinds("Recap", 500, 560), [])        // past 25 %
        XCTAssertEqual(kinds("Recap", 0, 250), [])
        XCTAssertEqual(kinds("Credits", 900, 960), [])      // before the last quarter
        XCTAssertEqual(kinds("Intro", 60, 150, length: 0), [])
    }

    func testButtonTime() {
        let s = ChapterSkips.segments([(name: "Intro", start: 60, end: 150)], length: 1500)
        XCTAssertNil(ChapterSkips.active(s, at: 59))
        XCTAssertEqual(ChapterSkips.active(s, at: 60)?.end, 150)
        XCTAssertNotNil(ChapterSkips.active(s, at: 147))
        XCTAssertNil(ChapterSkips.active(s, at: 148))
    }

    func testCreditsMustReachTheEnd() {
        func start(_ list: [ChapterSkips.Chapter]) -> Double? {
            ChapterSkips.creditsStart(ChapterSkips.segments(list, length: 1500), length: 1500)
        }
        XCTAssertEqual(start([(name: "Credits", start: 1400, end: 1485)]), 1400)
        XCTAssertNil(start([(name: "Credits", start: 1300, end: 1400)]))     // a scene follows
        XCTAssertEqual(start([(name: "Ending", start: 1300, end: 1400), (name: "Credits", start: 1400, end: 1500)]), 1300)
        XCTAssertNil(start([(name: "Chapter 9", start: 1400, end: 1500)]))
    }
}
