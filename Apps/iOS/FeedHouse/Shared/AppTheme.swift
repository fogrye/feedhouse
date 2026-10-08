import SwiftUI

/// The app's accent palette (the design system's Petrol accent).
enum AppTheme {
    static let primary = Color(red: 0, green: 111.0 / 255, blue: 104.0 / 255)
    static let surface = Color(red: 226.0 / 255, green: 243.0 / 255, blue: 241.0 / 255)
    static let highlight = Color(red: 39.0 / 255, green: 170.0 / 255, blue: 152.0 / 255)

    /// Accent for glyphs drawn without a backing fill: `primary` in light mode, `highlight` in dark, where
    /// `primary` is too dark to read. Filled shapes such as the Play button keep `primary` in both.
    static let glyphAccentUIColor = UIColor { traits in
        traits.userInterfaceStyle == .dark ? UIColor(highlight) : UIColor(primary)
    }

    static let glyphAccent = Color(uiColor: glyphAccentUIColor)

    /// Accent for text: `primary` in light mode, the design's Accent/Dark/Label Strong in dark.
    static let labelAccent = Color(uiColor: UIColor { traits in
        traits.userInterfaceStyle == .dark
            ? UIColor(red: 43.0 / 255, green: 187.0 / 255, blue: 167.0 / 255, alpha: 1)
            : UIColor(primary)
    })

    /// Soft selection fill: Accent/Soft 12% in light mode, Accent/Dark/Soft 20% in dark.
    static let softFill = Color(uiColor: UIColor { traits in
        traits.userInterfaceStyle == .dark
            ? UIColor(highlight).withAlphaComponent(0.20)
            : UIColor(primary).withAlphaComponent(0.12)
    })
}
