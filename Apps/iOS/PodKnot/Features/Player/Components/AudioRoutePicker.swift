import AVKit
import SwiftUI
import UIKit

struct AudioRoutePicker: UIViewRepresentable {
    func makeUIView(context _: Context) -> AVRoutePickerView {
        let picker = AVRoutePickerView()
        picker.accessibilityIdentifier = "player.airplay"
        picker.accessibilityLabel = "AirPlay"
        return picker
    }

    func updateUIView(_ picker: AVRoutePickerView, context _: Context) {
        picker.tintColor = .label
        picker.activeTintColor = AppTheme.glyphAccentUIColor
    }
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
