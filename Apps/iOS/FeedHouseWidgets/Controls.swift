import AppIntents
import SwiftUI
import WidgetKit

/// Control Center / Lock Screen / Action button: play or pause the current episode.
struct PlayPauseControl: ControlWidget {
    struct Provider: ControlValueProvider {
        var previewValue: Bool { false }

        func currentValue() async throws -> Bool {
            WidgetSnapshotStore.read().nowPlaying?.isPlaying ?? false
        }
    }

    var body: some ControlWidgetConfiguration {
        StaticControlConfiguration(kind: WidgetKind.playPauseControl, provider: Provider()) { isPlaying in
            ControlWidgetButton(action: SetPlaybackIntent(play: !isPlaying)) {
                Label(isPlaying ? "Pause" : "Play", systemImage: isPlaying ? "pause.fill" : "play.fill")
            }
            .tint(AppTheme.primary)
        }
        .displayName("Play or Pause")
        .description("Plays or pauses the current episode.")
    }
}

/// Plays one chosen group; asks which group when the control is added.
struct PlayGroupControl: ControlWidget {
    struct Value: Sendable {
        /// The configured group as the snapshot has it now; nil when none is chosen or it no longer exists.
        let group: GroupEntity?
    }

    struct Provider: AppIntentControlValueProvider {
        func previewValue(configuration: SelectGroupIntent) -> Value {
            Value(group: configuration.group)
        }

        func currentValue(configuration: SelectGroupIntent) async throws -> Value {
            guard let id = configuration.group?.id,
                  let group = WidgetSnapshotStore.read().groups.first(where: { $0.id == id })
            else { return Value(group: nil) }
            return Value(group: GroupEntity(id: group.id, name: group.name))
        }
    }

    var body: some ControlWidgetConfiguration {
        AppIntentControlConfiguration(kind: WidgetKind.playGroupControl, provider: Provider()) { value in
            // The template builder takes no control flow; an unchosen group prompts for configuration instead.
            ControlWidgetButton(action: value.group.map { PlayGroupIntent(group: $0) } ?? PlayGroupIntent()) {
                Label(value.group?.name ?? "Choose Group",
                      systemImage: value.group == nil ? "rectangle.stack" : "play.circle.fill")
            }
            .tint(AppTheme.primary)
        }
        .displayName("Play Group")
        .description("Plays a group's lineup now.")
        .promptsForUserConfiguration()
    }
}
