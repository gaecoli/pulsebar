import SwiftUI
import AppKit

// MARK: - Centralized Design System (Zero Magic Padding / Radius / Color Numbers in Views)

enum DS {
    enum Spacing {
        static let md: CGFloat = 7
        static let lg: CGFloat = 10
    }

    enum Padding {
        static let panel: CGFloat = 12
        static let card: CGFloat = 9
        static let pillH: CGFloat = 7
    }

    enum Radius {
        static let panel: CGFloat = 22
        static let card: CGFloat = 14
        static let item: CGFloat = 9
        static let bar: CGFloat = 2.5
    }

    enum Size {
        static let panelWidth: CGFloat = 736
        static let panelHeight: CGFloat = 568
        static let sidebarWidth: CGFloat = 172
        static let ringGauge: CGFloat = 48
        static let ringStroke: CGFloat = 4.5
    }

    enum Palette {
        static let windowScrim = Color(nsColor: .windowBackgroundColor).opacity(0.14)
        static let cardFill = Color(nsColor: .controlBackgroundColor).opacity(0.26)
        static let surfaceSubtle = Color.primary.opacity(0.05)
        static let accent = Color.blue
        static let success = Color.green
        static let warning = Color.orange
        static let danger = Color.red
    }
}
