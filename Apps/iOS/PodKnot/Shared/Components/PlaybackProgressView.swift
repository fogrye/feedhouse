import Foundation
import PodKnotCore
import SwiftUI
import UIKit

struct PlaybackProgressView: View {
    let player: PlayerProxy
    let chapters: [Chapter]

    @State private var draft: TimeInterval?
    @State private var draftIdentity: PlaybackIdentity?
    @State private var isScrubbing = false

    init(player: PlayerProxy, chapters: [Chapter] = []) {
        self.player = player
        self.chapters = chapters
    }

    var body: some View {
        Group {
            if let chapters = validChapters {
                chapterProgress(chapters)
            } else {
                plainProgress
            }
        }
        .onChange(of: player.playback.identity) { _, _ in
            draft = nil
            draftIdentity = nil
            isScrubbing = false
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

    private var plainProgress: some View {
        ZStack(alignment: .topLeading) {
            seekBar(chapters: [], height: 52)
            timeLabels
                .offset(y: 31)
        }
        .frame(height: 52)
    }

    private func chapterProgress(_ chapters: [Chapter]) -> some View {
        let index = activeChapterIndex(in: chapters)

        return ZStack(alignment: .topLeading) {
            seekBar(chapters: chapters, height: 88)

            HStack(alignment: .top) {
                Text("Chapter \(index + 1) · \(chapters[index].title)")
                    .font(.system(size: 14, weight: .medium))
                    .foregroundStyle(.primary)
                    .lineLimit(1)
                Spacer(minLength: 8)
                Text("Chapter \(index + 1) of \(chapters.count)")
                    .font(.system(size: 13, weight: .medium))
                    .foregroundStyle(.secondary)
            }
            .accessibilityElement(children: .combine)
            .allowsHitTesting(false)

            timeLabels
                .offset(y: 51)
        }
        .frame(height: 88)
    }

    private func seekBar(chapters: [Chapter], height: CGFloat) -> some View {
        ProgressSeekBar(
            duration: duration,
            position: displayedPosition,
            chapters: chapters,
            isEnabled: canSeek,
            onEditingChanged: editingChanged,
            onValueChanged: updateDraft
        )
        .frame(maxWidth: .infinity)
        .frame(height: height)
    }

    private var timeLabels: some View {
        HStack {
            Text(PlaybackProgressFormat.time(displayedPosition))
            Spacer()
            if let duration, canSeek {
                Text("-\(PlaybackProgressFormat.time(max(0, duration - displayedPosition)))")
            } else {
                Text("—")
            }
        }
        .font(.system(size: 12).monospacedDigit())
        .foregroundStyle(.secondary)
        .allowsHitTesting(false)
    }

    private var duration: TimeInterval? {
        player.playback.duration
    }

    private var canSeek: Bool {
        ProgressRules.canSeek(duration: duration)
    }

    private var validChapters: [Chapter]? {
        guard let duration,
              canSeek,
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

    private func editingChanged(_ isEditing: Bool) {
        if isEditing {
            draft = displayedPosition
            draftIdentity = player.playback.identity
            isScrubbing = true
        } else if let draft {
            isScrubbing = false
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
    let isEnabled: Bool
    let onEditingChanged: (Bool) -> Void
    let onValueChanged: (TimeInterval) -> Void
    @AppStorage(AppTheme.storageKey) private var themeRawValue = AppTheme.petrol.rawValue

    func makeCoordinator() -> Coordinator {
        Coordinator(owner: self)
    }

    func makeUIView(context: Context) -> ChapterSeekBarView {
        let seekBar = ChapterSeekBarView()
        seekBar.addTarget(context.coordinator, action: #selector(Coordinator.editingBegan(_:)), for: .editingDidBegin)
        seekBar.addTarget(context.coordinator, action: #selector(Coordinator.valueChanged(_:)), for: .valueChanged)
        seekBar.addTarget(context.coordinator, action: #selector(Coordinator.editingEnded(_:)), for: .editingDidEnd)
        return seekBar
    }

    func updateUIView(_ seekBar: ChapterSeekBarView, context: Context) {
        context.coordinator.owner = self
        seekBar.configure(
            duration: duration,
            position: position,
            chapters: chapters,
            isEnabled: isEnabled,
            accent: UIColor((AppTheme(rawValue: themeRawValue) ?? .petrol).primary)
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

        @objc func editingEnded(_ seekBar: ChapterSeekBarView) {
            owner.onEditingChanged(false)
        }
    }
}
