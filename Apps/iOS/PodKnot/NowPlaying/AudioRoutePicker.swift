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
        let tint = UIColor(AppTheme.petrol.primary)
        picker.tintColor = tint
        picker.activeTintColor = tint
    }
}
