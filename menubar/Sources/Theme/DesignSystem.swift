import SwiftUI
import AppKit

// MARK: - Centralized Design System (Nordic Alabaster & Sapphire Glass)
// Curated, low-glare semantic palette inspired by Apple HIG, Linear, and Raycast.

enum DS {
    enum Spacing {
        static let md: CGFloat = 10
        static let lg: CGFloat = 12
    }

    enum Padding {
        static let panel: CGFloat = 12
        static let card: CGFloat = 12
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
        static let quickMenuWidth: CGFloat = 284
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
            light: NSColor(calibratedRed: 0.12, green: 0.20, blue: 0.36, alpha: 0.11),
            dark: NSColor(calibratedWhite: 1.0, alpha: 0.11)
        )
        static let controlHover = adaptive(
            light: NSColor(calibratedRed: 0.12, green: 0.20, blue: 0.36, alpha: 0.085),
            dark: NSColor(calibratedWhite: 1.0, alpha: 0.12)
        )
        static let controlHoverBorder = adaptive(
            light: NSColor(calibratedRed: 0.12, green: 0.20, blue: 0.36, alpha: 0.18),
            dark: NSColor(calibratedWhite: 1.0, alpha: 0.22)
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

        // Curated, eye-friendly semantic accents (rich in light mode, gently brightened in dark mode for crisp legibility)
        static let accent = adaptive(
            light: NSColor(calibratedRed: 0.16, green: 0.45, blue: 0.94, alpha: 1.0),
            dark: NSColor(calibratedRed: 0.34, green: 0.62, blue: 1.00, alpha: 1.0)
        ) // Refined Sapphire
        static let accentSoft = adaptive(
            light: NSColor(calibratedRed: 0.38, green: 0.63, blue: 0.98, alpha: 1.0),
            dark: NSColor(calibratedRed: 0.50, green: 0.74, blue: 1.00, alpha: 1.0)
        )
        static let indigo = adaptive(
            light: NSColor(calibratedRed: 0.37, green: 0.41, blue: 0.87, alpha: 1.0),
            dark: NSColor(calibratedRed: 0.54, green: 0.58, blue: 0.98, alpha: 1.0)
        ) // Calm Slate-Indigo (Memory)
        static let indigoSoft = adaptive(
            light: NSColor(calibratedRed: 0.55, green: 0.58, blue: 0.95, alpha: 1.0),
            dark: NSColor(calibratedRed: 0.68, green: 0.71, blue: 1.00, alpha: 1.0)
        )
        static let teal = adaptive(
            light: NSColor(calibratedRed: 0.10, green: 0.62, blue: 0.59, alpha: 1.0),
            dark: NSColor(calibratedRed: 0.22, green: 0.78, blue: 0.74, alpha: 1.0)
        ) // Calm Ocean-Teal (Disk)
        static let tealSoft = adaptive(
            light: NSColor(calibratedRed: 0.28, green: 0.76, blue: 0.72, alpha: 1.0),
            dark: NSColor(calibratedRed: 0.40, green: 0.86, blue: 0.82, alpha: 1.0)
        )
        static let success = adaptive(
            light: NSColor(calibratedRed: 0.12, green: 0.67, blue: 0.38, alpha: 1.0),
            dark: NSColor(calibratedRed: 0.22, green: 0.82, blue: 0.48, alpha: 1.0)
        ) // Refined Nordic Emerald
        // Linear / Apple macOS Usage calm quota bar spectrum (zero traffic-light glare, low cognitive load)
        static let quotaNormal = adaptive(
            light: NSColor(calibratedRed: 0.23, green: 0.51, blue: 0.96, alpha: 1.0), // Crisp macOS/Linear Sapphire
            dark: NSColor(calibratedRed: 0.38, green: 0.65, blue: 1.00, alpha: 1.0)
        )
        static let quotaLow = adaptive(
            light: NSColor(calibratedRed: 0.90, green: 0.60, blue: 0.22, alpha: 1.0), // Luminous Soft Amber
            dark: NSColor(calibratedRed: 0.96, green: 0.72, blue: 0.34, alpha: 1.0)
        )
        static let quotaLowText = adaptive(
            light: NSColor(calibratedRed: 0.72, green: 0.42, blue: 0.08, alpha: 1.0),
            dark: NSColor(calibratedRed: 0.97, green: 0.76, blue: 0.40, alpha: 1.0)
        )
        static let quotaCritical = adaptive(
            light: NSColor(calibratedRed: 0.84, green: 0.34, blue: 0.35, alpha: 1.0), // Soft Muted Coral-Rose
            dark: NSColor(calibratedRed: 0.94, green: 0.46, blue: 0.47, alpha: 1.0)
        )
        static let quotaCriticalText = adaptive(
            light: NSColor(calibratedRed: 0.76, green: 0.28, blue: 0.30, alpha: 1.0),
            dark: NSColor(calibratedRed: 0.95, green: 0.50, blue: 0.52, alpha: 1.0)
        )
        static let warning = adaptive(
            light: NSColor(calibratedRed: 0.84, green: 0.52, blue: 0.12, alpha: 1.0),
            dark: NSColor(calibratedRed: 0.96, green: 0.66, blue: 0.22, alpha: 1.0)
        ) // Rich Warm Amber
        static let danger = adaptive(
            light: NSColor(calibratedRed: 0.80, green: 0.24, blue: 0.22, alpha: 1.0),
            dark: NSColor(calibratedRed: 0.96, green: 0.39, blue: 0.36, alpha: 1.0)
        ) // Rich Crimson Red
        static let plum = adaptive(
            light: NSColor(calibratedRed: 0.56, green: 0.38, blue: 0.84, alpha: 1.0),
            dark: NSColor(calibratedRed: 0.72, green: 0.56, blue: 0.96, alpha: 1.0)
        ) // Muted Plum
        static let sky = adaptive(
            light: NSColor(calibratedRed: 0.18, green: 0.58, blue: 0.78, alpha: 1.0),
            dark: NSColor(calibratedRed: 0.34, green: 0.74, blue: 0.94, alpha: 1.0)
        ) // Steel Sky

        // Unified frosted-glass jewel palette shared across all charts (Disk Lens, AI Usage, Installed Apps)
        static let chartSeries: [Color] = [
            accent, indigo, teal, success, warning, danger, plum, sky
        ]
    }
}
