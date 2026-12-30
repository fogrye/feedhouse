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
            AudioOutputLabel(output: output)
        }
        .onReceive(NotificationCenter.default.publisher(for: AVAudioSession.routeChangeNotification)) { _ in
            let current = AudioOutput.current
            if current != output { output = current }
        }
    }
}

/// The output's name under its icon, never cut mid-word: when even the short name doesn't fit (large text sizes),
/// the kind of output stands in. VoiceOver reads the full name.
struct AudioOutputLabel: View {
    let output: AudioOutput

    var body: some View {
        ViewThatFits(in: .horizontal) {
            Text(output.title)
            Text(output.kind)
                .minimumScaleFactor(0.5)
        }
        .font(.caption2.weight(.medium))
        .foregroundStyle(Color(uiColor: .secondaryLabel))
        .lineLimit(1)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(output.name)
    }
}

struct AudioOutput: Equatable {
    let symbol: String
    /// What the output is, in a word; shown when its name can't be shortened well.
    let kind: String
    /// The device's full name.
    let name: String
    /// The name as the dock shows it.
    let title: String

    init(symbol: String, kind: String, name: String? = nil) {
        self.symbol = symbol
        self.kind = kind
        self.name = name ?? kind
        title = Self.shortTitle(self.name, kind: kind)
    }

    static var current: AudioOutput {
        guard let port = AVAudioSession.sharedInstance().currentRoute.outputs.first else {
            return AudioOutput(symbol: "airplayaudio", kind: "AirPlay")
        }
        switch port.portType {
        case .builtInSpeaker, .builtInReceiver:
            return AudioOutput(symbol: "airplayaudio", kind: "AirPlay")
        case .airPlay:
            return AudioOutput(symbol: "airplayaudio", kind: "AirPlay", name: port.portName)
        case .bluetoothA2DP, .bluetoothLE, .bluetoothHFP:
            return AudioOutput(symbol: "headphones", kind: "Bluetooth", name: port.portName)
        case .headphones, .headsetMic:
            return AudioOutput(symbol: "headphones", kind: "Headphones", name: port.portName)
        case .carAudio:
            return AudioOutput(symbol: "car.side", kind: "Car", name: port.portName)
        case .HDMI, .displayPort:
            return AudioOutput(symbol: "music.note.tv", kind: "TV", name: port.portName)
        case .usbAudio, .lineOut:
            return AudioOutput(symbol: "cable.connector.horizontal", kind: "Wired", name: port.portName)
        default:
            return AudioOutput(symbol: "hifispeaker", kind: "Speaker", name: port.portName)
        }
    }

    /// About as wide as the dock's own labels allow without looking heavier than them.
    private static let maxTitleLength = 14

    /// `name` cut to whole words. A name that is too long first loses what doesn't identify the device: a note in
    /// brackets, "Find My", and its owner ("Yurii’s AirPods Pro", "Yurii – AirPods Pro"). `kind` stands in when not
    /// even one word fits.
    static func shortTitle(_ name: String, kind: String) -> String {
        var title = name.trimmingCharacters(in: .whitespacesAndNewlines)
        if title.count <= maxTitleLength { return title.isEmpty ? kind : title }
        title.replace(/\s*[(\[].*?[)\]]/, with: "")
        title.replace(/\s+[-–—|]\s+Find My$/, with: "")
        if let device = title.split(separator: /\s+[-–—|]\s+/).last { title = String(device) }
        title.replace(/^.*?\S['’]s\s+/, with: "")

        var short = ""
        for word in title.split(whereSeparator: \.isWhitespace) {
            let longer = short.isEmpty ? String(word) : "\(short) \(word)"
            guard longer.count <= maxTitleLength else { break }
            short = longer
        }
        // "Kitchen & Dining Room" stops at "Kitchen", not "Kitchen &".
        short.replace(/\s+(?:&|\+|and|of|the)$/, with: "")
        return short.isEmpty ? kind : short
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
