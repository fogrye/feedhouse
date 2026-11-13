import Foundation
import FeedHouseCore
import SwiftUI
import UIKit

struct PlaybackProgressView: View {
    let player: PlayerProxy
    let chapters: [Chapter]
    let onOpenChapters: (() -> Void)?
    let showsChapterHeading: Bool
    @AppStorage(PlaybackPreferences.showTotalDurationKey) private var showTotalDuration = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    @State private var draft: TimeInterval?
    @State private var draftIdentity: PlaybackIdentity?
    @State private var isScrubbing = false
    @State private var shimmerDragPosition: TimeInterval?
    @State private var scrubStage = SeekScrubStage.full

    init(
        player: PlayerProxy,
        chapters: [Chapter] = [],
        showsChapterHeading: Bool = true,
        onOpenChapters: (() -> Void)? = nil
    ) {
        self.player = player
        self.chapters = chapters
        self.showsChapterHeading = showsChapterHeading
        self.onOpenChapters = onOpenChapters
    }

    var body: some View {
        Group {
            if let chapters = validChapters {
                chapterProgress(chapters)
            } else {
                plainProgress(chapters: [])
            }
        }
        .onChange(of: player.playback.identity) { _, _ in
            draft = nil
            draftIdentity = nil
            isScrubbing = false
            shimmerDragPosition = nil
        }
        .onChange(of: player.playback.isWaiting) { _, isWaiting in
            if !isWaiting { shimmerDragPosition = nil }
        }
        .onChange(of: player.clock.position) { _, position in
            guard !isScrubbing,
                  let draft,
                  draftIdentity == player.clock.identity,
                  abs(position - draft) < 0.25
            else {
                return
            }
            self.draft = nil
            draftIdentity = nil
        }
    }

    private func plainProgress(chapters: [Chapter]) -> some View {
        ZStack(alignment: .topLeading) {
            seekBar(chapters: chapters, showsChapterHeading: false)
            timeLabels
                .offset(y: 31)
        }
        .frame(height: 52)
    }

    /// One structure with or without the heading, so toggling it moves the same
    /// seek bar and labels by the heading's height rather than swapping views.
    private func chapterProgress(_ chapters: [Chapter]) -> some View {
        let index = activeChapterIndex(in: chapters)
        let headingHeight: CGFloat = showsChapterHeading ? 20 : 0

        return ZStack(alignment: .topLeading) {
            seekBar(chapters: chapters, showsChapterHeading: false)
                .offset(y: headingHeight)

            // Kept in the tree so it travels with the seek bar while fading.
            chapterHeading(chapters, index: index)
                .animation(showsChapterHeading ? PlayerPanelFade.in : PlayerPanelFade.out) {
                    $0.opacity(showsChapterHeading ? 1 : 0)
                }
                .allowsHitTesting(showsChapterHeading)
                .accessibilityHidden(!showsChapterHeading)

            timeLabels
                .offset(y: 31 + headingHeight)
        }
        .frame(height: showsChapterHeading ? 88 : 52, alignment: .top)
    }

    private func chapterHeading(_ chapters: [Chapter], index: Int) -> some View {
        HStack(alignment: .top) {
            Text(chapters[index].title)
                .font(.system(size: 14, weight: .medium))
                .foregroundStyle(.primary)
                .lineLimit(1)
            Spacer(minLength: 8)
            if let onOpenChapters {
                Button(action: onOpenChapters) {
                    HStack(spacing: 4) {
                        Text("Chapter \(index + 1) of \(chapters.count)")
                        Image(systemName: "chevron.up")
                            .font(.system(size: 9, weight: .semibold))
                    }
                    .font(.system(size: 13, weight: .medium))
                    .foregroundStyle(AppTheme.labelAccent)
                    .padding(.trailing, 4)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityIdentifier("player.chapters")
                .accessibilityLabel("Chapters, \(index + 1) of \(chapters.count)")
                .accessibilityHint("Opens the chapter picker.")
            } else {
                Text("Chapter \(index + 1) of \(chapters.count)")
                    .font(.system(size: 13, weight: .medium))
                    .foregroundStyle(.secondary)
            }
        }
        .accessibilityElement(children: .contain)
    }

    private func seekBar(chapters: [Chapter], showsChapterHeading: Bool) -> some View {
        ProgressSeekBar(
            duration: duration,
            position: displayedPosition,
            chapters: chapters,
            showsChapterHeading: showsChapterHeading,
            isEnabled: canSeek,
            opensChaptersOnTap: onOpenChapters != nil,
            onEditingChanged: editingChanged,
            onValueChanged: updateDraft,
            onScrubStageChanged: { scrubStage = $0 },
            onThumbTap: thumbTapped
        )
        .frame(maxWidth: .infinity)
        .frame(height: showsChapterHeading ? 88 : 52)
        .overlay(alignment: .topLeading) {
            if player.playback.isWaiting,
               let duration, canSeek {
                let starts = ChapterSeekBarView.visualChapterStarts(chapters: chapters, duration: duration)
                GeometryReader { geometry in
                    WaitingProgressShimmer(
                        fraction: CGFloat(min(1, max(0, (shimmerDragPosition ?? displayedPosition) / duration))),
                        color: AppTheme.glyphAccent,
                        chapterFractions: starts.dropFirst().map { CGFloat($0 / duration) },
                        leadingClearance: 11,
                        holdsAtEnd: isScrubbing,
                        thumbFraction: shimmerDragPosition != nil ? CGFloat(displayedPosition / duration) : nil,
                        onPassCompleted: {
                            if !isScrubbing { shimmerDragPosition = nil }
                        }
                    )
                    .frame(width: max(0, geometry.size.width - 22), height: 6)
                    .offset(x: 11, y: showsChapterHeading && starts.count > 1 ? 30 : 10)
                }
                .allowsHitTesting(false)
            }
        }
    }

    private var timeLabels: some View {
        HStack {
            Text(PlaybackProgressFormat.time(displayedPosition))
            Spacer()
            Button {
                showTotalDuration.toggle()
            } label: {
                if let duration, canSeek {
                    Text(showTotalDuration
                         ? PlaybackProgressFormat.time(duration)
                         : "-\(PlaybackProgressFormat.time(max(0, duration - displayedPosition)))")
                } else {
                    Text("—")
                }
            }
            .buttonStyle(.plain)
            .accessibilityIdentifier("player.timeRemaining")
            .accessibilityLabel(showTotalDuration ? "Total duration" : "Time remaining")
            .accessibilityValue(duration.map { PlaybackProgressFormat.time(
                showTotalDuration ? $0 : max(0, $0 - displayedPosition)
            ) } ?? "Unavailable")
            .accessibilityHint("Double tap to show \(showTotalDuration ? "time remaining" : "total duration").")
        }
        .overlay {
            if let transientStatus {
                Text(transientStatus)
                    .lineLimit(1)
                    .accessibilityIdentifier("player.status")
            } else if isScrubbing, let scrubLabel = scrubStage.label {
                Text(scrubLabel)
                    .lineLimit(1)
                    .accessibilityIdentifier("player.scrubSpeed")
            }
        }
        .font(.system(size: 12).monospacedDigit())
        .foregroundStyle(.secondary)
    }

    /// Playing and paused show on the transport button and waiting pulses the seek bar; only failure needs words.
    private var transientStatus: String? {
        player.playback.state == .failed ? "Unable to play" : nil
    }

    private var duration: TimeInterval? {
        player.playback.duration
    }

    private var canSeek: Bool {
        ProgressRules.canSeek(duration: duration)
    }

    private var validChapters: [Chapter]? {
        Self.availableChapters(chapters, duration: duration)
    }

    static func availableChapters(_ chapters: [Chapter], duration: TimeInterval?) -> [Chapter]? {
        guard let duration,
              ProgressRules.canSeek(duration: duration),
              chapters.count >= 2,
              chapters.allSatisfy({ $0.startTime.isFinite && $0.startTime >= 0 && $0.startTime < duration })
        else {
            return nil
        }

        var normalized = chapters
        normalized[0] = Chapter(title: normalized[0].title, startTime: 0)

        guard zip(normalized, normalized.dropFirst()).allSatisfy({ $0.startTime < $1.startTime }) else {
            return nil
        }
        return normalized
    }

    private var displayedPosition: TimeInterval {
        let position = draft ?? player.clock.position
        guard let duration, canSeek else { return max(0, position) }
        return min(max(0, position), duration)
    }

    private func activeChapterIndex(in chapters: [Chapter]) -> Int {
        chapters.lastIndex(where: { $0.startTime <= displayedPosition }) ?? 0
    }

    private func updateDraft(_ position: TimeInterval) {
        guard let duration, canSeek else { return }
        draft = min(max(position, 0), duration)
    }

    /// A tap on the thumb opens the chapter panel without seeking; the draft is dropped so ending the edit does not seek.
    private func thumbTapped() {
        guard isScrubbing, validChapters != nil else { return }
        draft = nil
        draftIdentity = nil
        isScrubbing = false
        shimmerDragPosition = nil
        onOpenChapters?()
    }

    private func editingChanged(_ isEditing: Bool) {
        if isEditing {
            shimmerDragPosition = shimmerDragPosition ?? displayedPosition
            draft = displayedPosition
            draftIdentity = player.playback.identity
            isScrubbing = true
        } else if let draft {
            isScrubbing = false
            if !player.playback.isWaiting || reduceMotion {
                shimmerDragPosition = nil
            }
            player.seek(to: draft)
            if draftIdentity == player.clock.identity, draft == player.clock.position {
                self.draft = nil
                draftIdentity = nil
            }
        }
    }
}

private struct ProgressSeekBar: UIViewRepresentable {
    let duration: TimeInterval?
    let position: TimeInterval
    let chapters: [Chapter]
    let showsChapterHeading: Bool
    let isEnabled: Bool
    let opensChaptersOnTap: Bool
    let onEditingChanged: (Bool) -> Void
    let onValueChanged: (TimeInterval) -> Void
    let onScrubStageChanged: (SeekScrubStage) -> Void
    let onThumbTap: () -> Void
    func makeCoordinator() -> Coordinator {
        Coordinator(owner: self)
    }

    func makeUIView(context: Context) -> ChapterSeekBarView {
        let seekBar = ChapterSeekBarView()
        seekBar.addTarget(context.coordinator, action: #selector(Coordinator.editingBegan(_:)), for: .editingDidBegin)
        seekBar.addTarget(context.coordinator, action: #selector(Coordinator.valueChanged(_:)), for: .valueChanged)
        seekBar.addTarget(context.coordinator, action: #selector(Coordinator.scrubStageChanged(_:)), for: ChapterSeekBarView.scrubStageChanged)
        seekBar.addTarget(context.coordinator, action: #selector(Coordinator.thumbTapped(_:)), for: ChapterSeekBarView.thumbTapped)
        seekBar.addTarget(context.coordinator, action: #selector(Coordinator.editingEnded(_:)), for: .editingDidEnd)
        return seekBar
    }

    func updateUIView(_ seekBar: ChapterSeekBarView, context: Context) {
        context.coordinator.owner = self
        seekBar.configure(
            duration: duration,
            position: position,
            chapters: chapters,
            showsChapterHeading: showsChapterHeading,
            isEnabled: isEnabled,
            accent: AppTheme.glyphAccentUIColor,
            opensChaptersOnTap: opensChaptersOnTap
        )
    }

    func sizeThatFits(
        _ proposal: ProposedViewSize,
        uiView: ChapterSeekBarView,
        context: Context
    ) -> CGSize? {
        guard let width = proposal.width, let height = proposal.height else { return nil }
        return CGSize(width: width, height: height)
    }

    @MainActor
    final class Coordinator: NSObject {
        var owner: ProgressSeekBar

        init(owner: ProgressSeekBar) {
            self.owner = owner
        }

        @objc func editingBegan(_ seekBar: ChapterSeekBarView) {
            owner.onEditingChanged(true)
        }

        @objc func valueChanged(_ seekBar: ChapterSeekBarView) {
            owner.onValueChanged(seekBar.position)
        }

        @objc func scrubStageChanged(_ seekBar: ChapterSeekBarView) {
            owner.onScrubStageChanged(seekBar.scrubStage)
        }

        @objc func thumbTapped(_ seekBar: ChapterSeekBarView) {
            owner.onThumbTap()
        }

        @objc func editingEnded(_ seekBar: ChapterSeekBarView) {
            owner.onEditingChanged(false)
        }
    }
}

#if DEBUG
#Preview("Progress · chapters") {
    @Previewable @State var showingChapters = false
    PreviewHost(.paused) { context in
        PlaybackProgressView(
            player: context.player,
            chapters: context.episode.chapters,
            onOpenChapters: { showingChapters = true }
        )
        .padding()
        .alert("Chapters", isPresented: $showingChapters) {
            Button("Close", role: .cancel) {}
        }
    }
}

#Preview("Progress · buffering without heading") {
    PreviewHost(.buffering) { context in
        PlaybackProgressView(
            player: context.player,
            chapters: context.episode.chapters,
            showsChapterHeading: false
        )
        .padding()
    }
}
#endif
