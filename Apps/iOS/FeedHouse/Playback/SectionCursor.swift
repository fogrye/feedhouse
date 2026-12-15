import Foundation
import FeedHouseCore

/// What the engine plays around: the sections of one file and what to do in each.
struct PlaybackSectionPlan: Equatable, Sendable {
    /// Promotions on the ad-free timeline; never `.play`.
    var sections: [PlaybackSection] = []
    /// What to do with the ads a Megaphone session has inserted.
    var insertedAds: SectionAction = .skip
    var speedUpRate: Double = 2
}

/// Decides what playback does at the sections of a file: skip to a section's end, speed up inside it, or leave it
/// alone. It holds no player; the engine tells it where playback is (in the file's own seconds) and does what it
/// answers.
///
/// Rules:
/// - Playback acts on a section when it reaches it naturally, never by polling: the engine asks at each boundary
///   time (`boundaries`) through `reached(at:)`.
/// - A seek that lands inside a section is the listener's choice: that section is left alone until a later seek
///   lands elsewhere or playback passes its end (`landed(at:)`).
/// - A skip is the engine's own move, not a seek, and tells the cursor nothing.
struct SectionCursor: Equatable, Sendable {
    struct Entry: Equatable, Sendable {
        let range: Range<TimeInterval>
        /// `.skip` or `.speedUp`.
        let action: SectionAction
    }

    /// What the engine does after asking.
    struct Reaction: Equatable, Sendable {
        /// Where to seek to, as the engine's own skip.
        var skipTo: TimeInterval?
        /// Whether playback runs at the speed-up rate from here.
        var speedUp = false

        static let none = Reaction()
    }

    /// Playback that reaches a section this close to its start counts as in it, and one this close to its end as
    /// out of it: boundary callbacks come slightly off the exact time.
    static let tolerance: TimeInterval = 0.25

    /// Sorted by start; empty sections and `.play` are dropped.
    private(set) var entries: [Entry]
    /// Sections the listener seeked into; left alone until playback is out of them.
    private var suppressed: Set<Int> = []

    init(entries: [Entry]) {
        self.entries = entries
            .filter { $0.action != .play && !$0.range.isEmpty }
            .sorted { $0.range.lowerBound < $1.range.lowerBound }
    }

    /// The times to be told about: each section's start (the start of the file is handled by `landed`) and the end
    /// of each section that speeds up, where the speed goes back.
    var boundaries: [TimeInterval] {
        var times = Set<TimeInterval>()
        for entry in entries {
            if entry.range.lowerBound > 0 { times.insert(entry.range.lowerBound) }
            if entry.action == .speedUp { times.insert(entry.range.upperBound) }
        }
        return times.sorted()
    }

    /// Playback was placed at `time` by a seek or by starting there. A section it lands inside is the listener's
    /// own choice and is left alone. The start of the file is an arrival, not a choice: a section that opens the
    /// file applies at once.
    mutating func landed(at time: TimeInterval) -> Reaction {
        guard time > 0 else {
            suppressed = []
            return reaction(at: time)
        }
        suppressed = Set(entries.indices.filter { entries[$0].range.contains(time) })
        return .none
    }

    /// Playback reached a boundary at `time`.
    mutating func reached(at time: TimeInterval) -> Reaction {
        suppressed = suppressed.filter { entries[$0].range.contains(time) }
        return reaction(at: time)
    }

    private func reaction(at time: TimeInterval) -> Reaction {
        var time = time
        var skipTo: TimeInterval?
        // A skip can end where another section starts; follow them on.
        while let index = entries.indices.first(where: {
            entries[$0].action == .skip && !suppressed.contains($0) && covers(entries[$0], time)
        }) {
            time = entries[index].range.upperBound
            skipTo = time
        }
        let speedUp = entries.indices.contains {
            entries[$0].action == .speedUp && !suppressed.contains($0) && covers(entries[$0], time)
        }
        return Reaction(skipTo: skipTo, speedUp: speedUp)
    }

    /// Whether playback at `time` is at the entry's start or inside it. The end counts as left a little early, so a
    /// callback that comes slightly before the exact end already sees the section as over.
    private func covers(_ entry: Entry, _ time: TimeInterval) -> Bool {
        let length = entry.range.upperBound - entry.range.lowerBound
        return time >= entry.range.lowerBound - Self.tolerance
            && time < entry.range.upperBound - min(Self.tolerance, length / 2)
    }
}
