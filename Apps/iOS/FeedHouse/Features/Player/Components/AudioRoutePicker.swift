import AVFAudio
import AVKit
import SwiftUI
import UIKit

/// The AirPlay control. Like the other action bar icons it uses the primary label color, route active or not.
/// The system picker supplies the tap target and route sheet; its own glyph is hidden.
struct AudioRoutePicker: UIViewRepresentable {
    func makeUIView(context _: Context) -> AVRoutePickerView {
        let picker = AVRoutePickerView()
        picker.accessibilityIdentifier = "player.airplay"
        picker.accessibilityLabel = "AirPlay"
        picker.tintColor = .clear
        picker.activeTintColor = .clear
        return picker
    }

    func updateUIView(_: AVRoutePickerView, context _: Context) {}
}

/// Dock control showing the current output: an icon chosen from the route's port type and its name underneath.
/// A leaf; it observes route changes itself.
struct AudioRouteDockControl: View {
    @State private var output = AudioOutput.current

    var body: some View {
        VStack(spacing: 4) {
            ZStack {
                AudioRoutePicker()
                Image(systemName: output.symbol)
                    .font(.title3)
                    .foregroundStyle(.primary)
                    .allowsHitTesting(false)
            }
            .frame(width: 44, height: 28)
            Text(output.title)
                .font(.caption2.weight(.medium))
                .foregroundStyle(Color(uiColor: .secondaryLabel))
                .lineLimit(1)
                .truncationMode(.tail)
        }
        .onReceive(NotificationCenter.default.publisher(for: AVAudioSession.routeChangeNotification)) { _ in
            let current = AudioOutput.current
            if current != output { output = current }
        }
    }
}

struct AudioOutput: Equatable {
    let symbol: String
    let title: String

    static var current: AudioOutput {
        guard let port = AVAudioSession.sharedInstance().currentRoute.outputs.first else {
            return AudioOutput(symbol: "airplayaudio", title: "AirPlay")
        }
        switch port.portType {
        case .builtInSpeaker, .builtInReceiver:
            return AudioOutput(symbol: "airplayaudio", title: "AirPlay")
        case .airPlay:
            return AudioOutput(symbol: "airplayaudio", title: port.portName)
        case .bluetoothA2DP, .bluetoothLE, .bluetoothHFP:
            return AudioOutput(symbol: "headphones", title: port.portName)
        case .headphones, .headsetMic:
            return AudioOutput(symbol: "headphones", title: port.portName)
        case .carAudio:
            return AudioOutput(symbol: "car.side", title: port.portName)
        case .HDMI, .displayPort:
            return AudioOutput(symbol: "music.note.tv", title: port.portName)
        case .usbAudio, .lineOut:
            return AudioOutput(symbol: "cable.connector.horizontal", title: port.portName)
        default:
            return AudioOutput(symbol: "hifispeaker", title: port.portName)
        }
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
