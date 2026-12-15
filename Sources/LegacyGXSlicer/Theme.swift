import AppKit
import SwiftUI

/// Legacy GX Slicer's own palette: a calm teal accent on neutral greys.
enum Theme {
    static let accent = Color(red: 0.07, green: 0.62, blue: 0.56)
    static let warning = Color(red: 0.93, green: 0.36, blue: 0.24)

    struct SceneColors {
        let background: NSColor
        let plate: NSColor
        let gridMinor: NSColor
        let gridMajor: NSColor
        let volume: NSColor
        let model: NSColor
        /// Models that aren't selected, when there are several.
        let modelOther: NSColor
        let modelOutside: NSColor
    }

    static func scene(dark: Bool) -> SceneColors {
        dark
            ? SceneColors(
                background: NSColor(srgbRed: 0.10, green: 0.11, blue: 0.12, alpha: 1),
                plate: NSColor(srgbRed: 0.19, green: 0.20, blue: 0.22, alpha: 1),
                gridMinor: NSColor(srgbRed: 0.26, green: 0.28, blue: 0.30, alpha: 1),
                gridMajor: NSColor(srgbRed: 0.36, green: 0.38, blue: 0.41, alpha: 1),
                volume: NSColor(srgbRed: 0.42, green: 0.45, blue: 0.48, alpha: 1),
                model: NSColor(srgbRed: 0.20, green: 0.74, blue: 0.67, alpha: 1),
                modelOther: NSColor(srgbRed: 0.42, green: 0.58, blue: 0.56, alpha: 1),
                modelOutside: NSColor(srgbRed: 0.93, green: 0.38, blue: 0.27, alpha: 1))
            : SceneColors(
                background: NSColor(srgbRed: 0.93, green: 0.94, blue: 0.95, alpha: 1),
                plate: NSColor(srgbRed: 0.98, green: 0.98, blue: 0.99, alpha: 1),
                gridMinor: NSColor(srgbRed: 0.86, green: 0.87, blue: 0.89, alpha: 1),
                gridMajor: NSColor(srgbRed: 0.74, green: 0.76, blue: 0.79, alpha: 1),
                volume: NSColor(srgbRed: 0.62, green: 0.65, blue: 0.69, alpha: 1),
                model: NSColor(srgbRed: 0.07, green: 0.62, blue: 0.56, alpha: 1),
                modelOther: NSColor(srgbRed: 0.50, green: 0.66, blue: 0.64, alpha: 1),
                modelOutside: NSColor(srgbRed: 0.90, green: 0.33, blue: 0.22, alpha: 1))
    }
}
