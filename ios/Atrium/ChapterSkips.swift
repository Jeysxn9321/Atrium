import Foundation

/// A part of the film the player can offer to jump over, or (credits) where the next episode may be offered.
struct SkipSegment: Equatable {
    enum Kind: Equatable { case intro, recap, credits }
    let kind: Kind
    let start: Double     // seconds
    let end: Double
}

/// Reads a file's own chapter names. Careful on purpose: a wrong button is worse than none.
enum ChapterSkips {
    typealias Chapter = (name: String, start: Double, end: Double)

    /// Only chapters that say what they are, at a place and of a length where that can be true. "Chapter 3",
    /// "Prologue", "Part A" and "Episode" say nothing of the kind.
    static func segments(_ chapters: [Chapter], length: Double) -> [SkipSegment] {
        guard length > 0 else { return [] }
        var out: [SkipSegment] = []
        for chapter in chapters {
            let start = max(0, chapter.start), end = min(length, chapter.end), long = end - start
            guard long > 0 else { continue }
            let intro = long >= 10 && long <= 180 && start <= length * 0.4
            let recap = long >= 10 && long <= 240 && start <= length * 0.25
            let credits = start >= length * 0.75
            let kind: SkipSegment.Kind?
            switch meaning(chapter.name) {
            case .recap: kind = recap ? .recap : nil
            case .intro: kind = intro ? .intro : nil
            case .credits: kind = credits ? .credits : nil
            case .either: kind = intro ? .intro : (credits ? .credits : nil)   // "Générique" alone: the place tells
            case nil: kind = nil
            }
            if let kind { out.append(SkipSegment(kind: kind, start: start, end: end)) }
        }
        return out
    }

    private enum Meaning { case intro, recap, credits, either }

    private static func meaning(_ name: String) -> Meaning? {
        let words = name.folding(options: [.caseInsensitive, .diacriticInsensitive], locale: Locale(identifier: "en_US_POSIX"))
            .lowercased().split { !$0.isLetter && !$0.isNumber }.map(String.init)
        guard !words.isEmpty else { return nil }
        let text = " " + words.joined(separator: " ") + " "
        func says(_ phrases: [String]) -> Bool { phrases.contains { text.contains(" \($0) ") } }
        // "avant-titre" is the film itself, before its title
        if says(["avant titre"]) { return nil }
        if says(["recap", "previously", "resume"]) { return .recap }
        if says(["end credits", "closing credits", "generique de fin", "generique fin"]) { return .credits }
        // "OP" and "ED" are too short to be trusted inside a sentence: alone, or with a number
        let short = text.range(of: #"\A (op|ed)( ?[0-9]+)? \z"#, options: .regularExpression) != nil
        if says(["intro", "opening"]) || (short && words[0].hasPrefix("op")) { return .intro }
        if says(["credits", "ending", "outro"]) || short { return .credits }
        if says(["generique de debut", "generique debut"]) { return .intro }
        if says(["generique"]) { return .either }
        return nil
    }

    /// The intro or recap to offer to skip at this moment: not once it is nearly over.
    static func active(_ segments: [SkipSegment], at position: Double) -> SkipSegment? {
        segments.first { $0.kind != .credits && position >= $0.start && $0.end - position >= 3 }
    }

    /// Where the next episode may be offered: the start of credits that run to the end of the file (20 s of grace).
    /// Anything longer after them is a scene, which is never skipped.
    static func creditsStart(_ segments: [SkipSegment], length: Double) -> Double? {
        var reached = length
        var start: Double?
        // back from the end, so that credits cut into several chapters count as one
        for segment in segments.filter({ $0.kind == .credits }).sorted(by: { $0.end > $1.end }) {
            guard reached - segment.end <= 20 else { break }
            reached = segment.start
            start = segment.start
        }
        return start
    }
}
