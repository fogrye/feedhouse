import SwiftUI

/// Glass capsule with a message and an Undo action (Sketch "Toast/Undo"). It dismisses itself after a few seconds;
/// with VoiceOver running it stays longer, since reaching Undo takes longer.
struct UndoToast: View {
    static let displayDuration: Duration = .seconds(5)
    static let voiceOverDisplayDuration: Duration = .seconds(12)

    let message: String
    var accessibilityIdentifier = "undoToast"
    let onUndo: () -> Void
    let onDismiss: () -> Void

    @Environment(\.accessibilityVoiceOverEnabled) private var voiceOverEnabled

    var body: some View {
        HStack(spacing: 16) {
            Text(message)
                .font(.subheadline.weight(.medium))
                .foregroundStyle(.primary)
                .multilineTextAlignment(.leading)
            Button(action: onUndo) {
                Text("Undo")
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(AppTheme.labelAccent)
                    .frame(minHeight: 44)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel("Undo")
            .accessibilityIdentifier("\(accessibilityIdentifier).undo")
        }
        .padding(.leading, 18)
        .padding(.trailing, 18)
        .frame(minHeight: 44)
        .glassEffect(.regular, in: Capsule())
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier(accessibilityIdentifier)
        .task(id: message) {
            AccessibilityNotification.Announcement(message).post()
            try? await Task.sleep(for: voiceOverEnabled ? Self.voiceOverDisplayDuration : Self.displayDuration)
            guard !Task.isCancelled else { return }
            onDismiss()
        }
    }
}

extension View {
    /// Shows an Undo toast floating above the playback dock (or the home indicator when no dock is shown) while
    /// `message` is non-nil. Undo and the timeout both clear it.
    func undoToast(
        _ message: Binding<String?>,
        accessibilityIdentifier: String = "undoToast",
        onUndo: @escaping () -> Void
    ) -> some View {
        modifier(UndoToastModifier(message: message, accessibilityIdentifier: accessibilityIdentifier, onUndo: onUndo))
    }
}

private struct UndoToastModifier: ViewModifier {
    @Binding var message: String?
    let accessibilityIdentifier: String
    let onUndo: () -> Void

    /// Height the dock covers above the bottom safe area; 0 when no dock is shown.
    @Environment(\.playbackDockHeight) private var dockHeight

    func body(content: Content) -> some View {
        content
            .overlay(alignment: .bottom) {
                // The animation is scoped to the toast: whatever changed the screen in the same update animates (or
                // not) on its own terms.
                ZStack {
                    if let text = message {
                        UndoToast(
                            message: text,
                            accessibilityIdentifier: accessibilityIdentifier,
                            onUndo: {
                                message = nil
                                onUndo()
                            },
                            onDismiss: { message = nil }
                        )
                        .padding(.bottom, dockHeight > 0 ? dockHeight + 12 : 8)
                        .transition(.move(edge: .bottom).combined(with: .opacity))
                    }
                }
                .animation(.snappy, value: message)
            }
    }
}

#if DEBUG
private struct UndoToastPreviewContent: View {
    @State private var message: String? = "Marked 3 as played"

    var body: some View {
        List(0..<8, id: \.self) { index in
            Text("Row \(index)")
        }
        .undoToast($message, onUndo: {})
        .overlay(alignment: .top) {
            Button("Show toast") { message = "Marked 3 as played" }
                .padding(.top, 8)
        }
    }
}

#Preview("Undo toast · light") {
    UndoToastPreviewContent()
}

#Preview("Undo toast · dark") {
    UndoToastPreviewContent()
        .preferredColorScheme(.dark)
}

#Preview("Undo toast · accessibility size") {
    UndoToastPreviewContent()
        .environment(\.dynamicTypeSize, .accessibility1)
}
#endif
