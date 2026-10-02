import AVKit
import SwiftUI
import UIKit

/// The AirPlay control. It stays gray whether or not a route is active.
struct AudioRoutePicker: UIViewRepresentable {
    func makeUIView(context _: Context) -> AVRoutePickerView {
        let picker = AVRoutePickerView()
        picker.accessibilityIdentifier = "player.airplay"
        picker.accessibilityLabel = "AirPlay"
        picker.tintColor = .secondaryLabel
        picker.activeTintColor = .secondaryLabel
        return picker
    }

    func updateUIView(_: AVRoutePickerView, context _: Context) {}
}

#if DEBUG
#Preview("Audio Route Picker") {
    VStack(spacing: 12) {
        AudioRoutePicker()
            .frame(width: 44, height: 44)
        Text("AirPlay")
            .font(.caption)
    }
    .padding()
}
#endif
