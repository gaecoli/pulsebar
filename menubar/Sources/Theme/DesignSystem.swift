import SwiftUI
import AppKit

// MARK: - Centralized Design System (Nordic Alabaster & Sapphire Glass)
// Curated, low-glare semantic palette inspired by Apple HIG, Linear, and Raycast.

enum DS {
    enum Spacing {
        static let md: CGFloat = 9
        static let lg: CGFloat = 12
    }

    enum Padding {
        static let panel: CGFloat = 12
        static let card: CGFloat = 11
        static let pillH: CGFloat = 8
    }

    enum Radius {
        static let panel: CGFloat = 20
        static let card: CGFloat = 13
        static let item: CGFloat = 9
        static let bar: CGFloat = 2.5
    }

    enum Size {
        static let panelWidth: CGFloat = 736
        static let panelHeight: CGFloat = 568
        static let sidebarWidth: CGFloat = 172
        static let ringGauge: CGFloat = 50
        static let ringStroke: CGFloat = 4.0
    }

    enum Palette {
        // Adaptive cool pearl-porcelain light surfaces + deep slate dark surfaces (zero muddy gray)
        private static func adaptive(light: NSColor, dark: NSColor) -> Color {
            Color(nsColor: NSColor(name: nil) { appearance in
                appearance.bestMatch(from: [.darkAqua, .vibrantDark, .aqua, .vibrantLight]) == .darkAqua
                    || appearance.bestMatch(from: [.darkAqua, .vibrantDark, .aqua, .vibrantLight]) == .vibrantDark
                    ? dark : light
            })
        }

        static let windowScrim = adaptive(
            light: NSColor(calibratedRed: 0.972, green: 0.980, blue: 0.992, alpha: 0.80),
            dark: NSColor(calibratedRed: 0.11, green: 0.12, blue: 0.15, alpha: 0.72)
        )
        static let sidebarFill = adaptive(
            light: NSColor(calibratedRed: 0.925, green: 0.942, blue: 0.968, alpha: 0.84),
            dark: NSColor(calibratedRed: 0.085, green: 0.095, blue: 0.12, alpha: 0.82)
        )
        static let cardFill = adaptive(
            light: NSColor(calibratedRed: 1.0, green: 1.0, blue: 1.0, alpha: 0.90),
            dark: NSColor(calibratedRed: 0.16, green: 0.175, blue: 0.21, alpha: 0.74)
        )
        static let cardBorder = adaptive(
            light: NSColor(calibratedRed: 0.16, green: 0.26, blue: 0.44, alpha: 0.09),
            dark: NSColor(calibratedWhite: 1.0, alpha: 0.10)
        )
        static let cardShadow = adaptive(
            light: NSColor(calibratedRed: 0.12, green: 0.20, blue: 0.38, alpha: 0.06),
            dark: NSColor(calibratedWhite: 0.0, alpha: 0.28)
        )
        static let surfaceSubtle = adaptive(
            light: NSColor(calibratedRed: 0.16, green: 0.26, blue: 0.44, alpha: 0.048),
            dark: NSColor(calibratedWhite: 1.0, alpha: 0.065)
        )
        static let hairline = adaptive(
            light: NSColor(calibratedRed: 0.16, green: 0.26, blue: 0.44, alpha: 0.10),
            dark: NSColor(calibratedWhite: 1.0, alpha: 0.10)
        )

        // Curated, eye-friendly semantic accents (no harsh neon)
        static let accent = Color(red: 0.16, green: 0.45, blue: 0.94)       // Refined Sapphire
        static let accentSoft = Color(red: 0.38, green: 0.63, blue: 0.98)
        static let indigo = Color(red: 0.37, green: 0.41, blue: 0.87)       // Calm Slate-Indigo (Memory)
        static let indigoSoft = Color(red: 0.55, green: 0.58, blue: 0.95)
        static let teal = Color(red: 0.10, green: 0.62, blue: 0.59)         // Calm Ocean-Teal (Disk)
        static let tealSoft = Color(red: 0.28, green: 0.76, blue: 0.72)
        static let success = Color(red: 0.12, green: 0.56, blue: 0.40)      // Calm Nordic Sage-Emerald
        static let warning = Color(red: 0.86, green: 0.55, blue: 0.14)      // Warm Amber
        static let danger = Color(red: 0.86, green: 0.28, blue: 0.29)       // Soft Coral Red
    }
}
