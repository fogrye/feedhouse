import SwiftUI

enum AppTheme: String, CaseIterable, Identifiable {
    case ember
    case petrol
    case leaf

    static let storageKey = "podknot.theme"

    var id: String { rawValue }

    var name: String {
        switch self {
        case .ember: "Ember"
        case .petrol: "Petrol"
        case .leaf: "Leaf"
        }
    }

    var mood: String {
        switch self {
        case .ember: "Editorial and energetic"
        case .petrol: "Calm and premium"
        case .leaf: "Fresh and optimistic"
        }
    }

    var primary: Color {
        switch self {
        case .ember: Color(red: 198.0 / 255, green: 60.0 / 255, blue: 47.0 / 255)
        case .petrol: Color(red: 0, green: 111.0 / 255, blue: 104.0 / 255)
        case .leaf: Color(red: 23.0 / 255, green: 122.0 / 255, blue: 69.0 / 255)
        }
    }

    var surface: Color {
        switch self {
        case .ember: Color(red: 251.0 / 255, green: 232.0 / 255, blue: 229.0 / 255)
        case .petrol: Color(red: 226.0 / 255, green: 243.0 / 255, blue: 241.0 / 255)
        case .leaf: Color(red: 230.0 / 255, green: 244.0 / 255, blue: 234.0 / 255)
        }
    }

    var highlight: Color {
        switch self {
        case .ember: Color(red: 242.0 / 255, green: 154.0 / 255, blue: 73.0 / 255)
        case .petrol: Color(red: 39.0 / 255, green: 170.0 / 255, blue: 152.0 / 255)
        case .leaf: Color(red: 100.0 / 255, green: 185.0 / 255, blue: 106.0 / 255)
        }
    }
}
