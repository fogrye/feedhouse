import AVKit
import SwiftUI
import UIKit

struct AudioRoutePicker: UIViewRepresentable {
    @AppStorage(AppTheme.storageKey) private var themeRawValue = AppTheme.petrol.rawValue
    func makeUIView(context _: Context) -> AVRoutePickerView {
        let picker = AVRoutePickerView()
        picker.accessibilityIdentifier = "player.airplay"
        picker.accessibilityLabel = "AirPlay"
        return picker
    }

    func updateUIView(_ picker: AVRoutePickerView, context _: Context) {
        let tint = UIColor((AppTheme(rawValue: themeRawValue) ?? .petrol).primary)
        picker.tintColor = tint
        picker.activeTintColor = tint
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
