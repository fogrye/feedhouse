import FeedHouseCore
import SwiftUI

/// "Ad 0:45" with a megaphone: how much of a chapter is promotion, and what playback does with it.
struct ChapterAdLabel: View {
    struct Summary: Equatable {
        let seconds: TimeInterval
        let action: SectionAction

        var text: String { ChapterAdLabel.text(seconds: seconds, action: action) }
    }

    let summary: Summary
    var identifier: String?

    var body: some View {
        HStack(spacing: 4) {
            Image(systemName: "megaphone.fill")
                .font(.system(size: 10))
                .foregroundStyle(.orange)
            Text(summary.text)
                .font(.caption.monospacedDigit())
                .foregroundStyle(.secondary)
                .lineLimit(1)
        }
        .fixedSize()
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(summary.text)
        .modifier(OptionalIdentifier(identifier: identifier))
    }

    /// Seconds of `marks` inside `range`; overlapping marks count once.
    nonisolated static func overlap(of range: Range<TimeInterval>, marks: [AdMark]) -> TimeInterval {
        var covered = 0.0
        var reached = -TimeInterval.infinity
        for mark in marks.sorted(by: { $0.range.lowerBound < $1.range.lowerBound }) {
            let lower = max(mark.range.lowerBound, range.lowerBound, reached)
            let upper = min(mark.range.upperBound, range.upperBound)
            if upper > lower { covered += upper - lower }
            reached = max(reached, mark.range.upperBound)
        }
        return covered
    }

    /// The label for `chapters[index]`, which ends where the next chapter starts or at `duration`.
    nonisolated static func summary(
        chapters: [Chapter], index: Int, duration: TimeInterval?, marks: [AdMark]
    ) -> Summary? {
        guard !marks.isEmpty, chapters.indices.contains(index) else { return nil }
        let start = chapters[index].startTime
        let end = index + 1 < chapters.count
            ? chapters[index + 1].startTime
            : max(duration ?? 0, marks.map(\.range.upperBound).max() ?? 0)
        guard end > start else { return nil }
        let range = start ..< end
        let seconds = overlap(of: range, marks: marks)
        guard seconds >= 0.5,
              let action = marks.first(where: { $0.range.overlaps(range) })?.action
        else {
            return nil
        }
        return Summary(seconds: seconds, action: action)
    }

    nonisolated static func text(seconds: TimeInterval, action: SectionAction) -> String {
        let total = Int(min(seconds, ProgressRules.longestDuration).rounded())
        let base = "Ad \(total / 60):" + (total % 60 < 10 ? "0" : "") + "\(total % 60)"
        switch action {
        case .play: return base
        case .speedUp: return base + " · faster"
        case .skip: return base + " · skipped"
        }
    }
}

private struct OptionalIdentifier: ViewModifier {
    let identifier: String?

    @ViewBuilder
    func body(content: Content) -> some View {
        if let identifier {
            content.accessibilityIdentifier(identifier)
        } else {
            content
        }
    }
}
