import SwiftUI
import UIKit

struct AddPodcastCard<Content: View>: View {
    private let content: Content

    init(@ViewBuilder content: () -> Content) {
        self.content = content()
    }

    var body: some View {
        content
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(16)
            .background(
                Color(uiColor: .secondarySystemGroupedBackground),
                in: RoundedRectangle(cornerRadius: 18, style: .continuous)
            )
    }
}

struct AddPodcastPrimaryButtonStyle: ButtonStyle {
    @Environment(\.isEnabled) private var isEnabled

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.headline)
            .multilineTextAlignment(.center)
            .frame(maxWidth: .infinity, minHeight: 52)
            .padding(.horizontal, 16)
            .foregroundStyle(isEnabled ? Color.white : Color(uiColor: .secondaryLabel))
            .background {
                Capsule(style: .continuous)
                    .fill(isEnabled ? Color.accentColor : Color(uiColor: .tertiarySystemFill))
                    .opacity(configuration.isPressed && isEnabled ? 0.8 : 1)
            }
            .contentShape(Capsule())
            .accessibilityAddTraits(.isButton)
    }
}

struct AddPodcastMethodSwitch: View {
    private let title: String
    private let action: () -> Void

    init(title: String, action: @escaping () -> Void) {
        self.title = title
        self.action = action
    }

    var body: some View {
        Button(action: action) {
            Text(title)
                .font(.body.weight(.semibold))
                .multilineTextAlignment(.center)
                .frame(maxWidth: .infinity, minHeight: 44)
                .padding(.horizontal, 16)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .foregroundStyle(Color.accentColor)
        .accessibilityAddTraits(.isButton)
    }
}
