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
        static let panelWidth: CGFloat = 940
        static let panelHeight: CGFloat = 760
        static let panelMinWidth: CGFloat = 700
        static let panelMinHeight: CGFloat = 560
        static let sidebarWidth: CGFloat = 176
        static let ringGauge: CGFloat = 50
        static let ringStroke: CGFloat = 4.0
    }

    // Swiss / Apple HIG semantic typography scale:
    // Use SF Pro (.default) + .monospacedDigit() for all UI metrics & CJK+numeral text;
    // reserve SF Mono (.monospaced) strictly for version/shortcut/code metadata.
    enum Typography {
        static let brand       = Font.system(size: 14, weight: .bold)
        static let heroMetric  = Font.system(size: 28, weight: .bold)
        static let kpiValue    = Font.system(size: 15, weight: .semibold)
        static let sectionTitle = Font.system(size: 12, weight: .semibold)
        static let itemTitle   = Font.system(size: 11, weight: .medium)
        static let metricInline = Font.system(size: 11, weight: .semibold)
        static let meta        = Font.system(size: 10, weight: .regular)
        static let micro       = Font.system(size: 9, weight: .medium)
        static let code        = Font.system(size: 9.5, weight: .regular, design: .monospaced)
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
            light: NSColor(calibratedRed: 0.958, green: 0.966, blue: 0.980, alpha: 0.92),
            dark: NSColor(calibratedRed: 0.095, green: 0.105, blue: 0.13, alpha: 0.90)
        )
        static let sidebarFill = adaptive(
            light: NSColor(calibratedRed: 0.918, green: 0.933, blue: 0.960, alpha: 0.94),
            dark: NSColor(calibratedRed: 0.075, green: 0.084, blue: 0.108, alpha: 0.94)
        )
        static let cardFill = adaptive(
            light: NSColor(calibratedRed: 1.0, green: 1.0, blue: 1.0, alpha: 0.98),
            dark: NSColor(calibratedRed: 0.145, green: 0.160, blue: 0.195, alpha: 0.94)
        )
        static let cardBorder = adaptive(
            light: NSColor(calibratedRed: 0.12, green: 0.20, blue: 0.36, alpha: 0.13),
            dark: NSColor(calibratedWhite: 1.0, alpha: 0.12)
        )
        static let cardShadow = adaptive(
            light: NSColor(calibratedRed: 0.10, green: 0.18, blue: 0.34, alpha: 0.055),
            dark: NSColor(calibratedWhite: 0.0, alpha: 0.30)
        )
        static let surfaceSubtle = adaptive(
            light: NSColor(calibratedRed: 0.12, green: 0.20, blue: 0.36, alpha: 0.052),
            dark: NSColor(calibratedWhite: 1.0, alpha: 0.07)
        )
        static let hairline = adaptive(
            light: NSColor(calibratedRed: 0.12, green: 0.20, blue: 0.36, alpha: 0.12),
            dark: NSColor(calibratedWhite: 1.0, alpha: 0.11)
        )
        static let trackBg = adaptive(
            light: NSColor(calibratedRed: 0.14, green: 0.22, blue: 0.36, alpha: 0.10),
            dark: NSColor(calibratedWhite: 1.0, alpha: 0.13)
        )

        // Curated, eye-friendly semantic accents (rich, legible, zero neon)
        static let accent = Color(red: 0.16, green: 0.45, blue: 0.94)       // Refined Sapphire
        static let accentSoft = Color(red: 0.38, green: 0.63, blue: 0.98)
        static let indigo = Color(red: 0.37, green: 0.41, blue: 0.87)       // Calm Slate-Indigo (Memory)
        static let indigoSoft = Color(red: 0.55, green: 0.58, blue: 0.95)
        static let teal = Color(red: 0.10, green: 0.62, blue: 0.59)         // Calm Ocean-Teal (Disk)
        static let tealSoft = Color(red: 0.28, green: 0.76, blue: 0.72)
        static let success = adaptive(
            light: NSColor(calibratedRed: 0.15, green: 0.78, blue: 0.37, alpha: 1.0),
            dark: NSColor(calibratedRed: 0.19, green: 0.82, blue: 0.35, alpha: 1.0)
        ) // Crisp Apple-native vibrant green
        static let warning = Color(red: 0.84, green: 0.52, blue: 0.12)      // Rich Warm Amber
        static let danger = Color(red: 0.80, green: 0.24, blue: 0.22)       // Rich Crimson Red
        static let plum = Color(red: 0.56, green: 0.38, blue: 0.84)         // Muted Plum
        static let sky = Color(red: 0.18, green: 0.58, blue: 0.78)          // Steel Sky

        // Unified frosted-glass jewel palette shared across all charts (Disk Lens, AI Usage, Installed Apps)
        static let chartSeries: [Color] = [
            accent, indigo, teal, success, warning, danger, plum, sky
        ]
    }
}
