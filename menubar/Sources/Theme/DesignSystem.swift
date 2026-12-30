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
        // Luminous neutral surfaces (bright airy frost in Light, deep calm slate in Dark)
        static let windowScrim = Color(nsColor: .windowBackgroundColor).opacity(0.26)
        static let cardFill = Color(nsColor: .controlBackgroundColor).opacity(0.62)
        static let surfaceSubtle = Color.primary.opacity(0.045)
        static let hairline = Color.primary.opacity(0.08)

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
