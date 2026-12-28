import SwiftUI
import AppKit

// MARK: - Centralized Design System (Zero Magic Padding / Radius / Color Numbers in Views)

enum DS {
    enum Spacing {
        static let xs: CGFloat = 4
        static let sm: CGFloat = 6
        static let md: CGFloat = 7
        static let lg: CGFloat = 10
        static let xl: CGFloat = 12
    }

    enum Padding {
        static let panel: CGFloat = 12
        static let card: CGFloat = 9
        static let cardCompact: CGFloat = 8
        static let cardTight: CGFloat = 7
        static let pillH: CGFloat = 7
        static let pillV: CGFloat = 2.5
    }

    enum Radius {
        static let panel: CGFloat = 22
        static let card: CGFloat = 14
        static let item: CGFloat = 9
        static let bar: CGFloat = 2.5
    }

    enum Size {
        static let panelWidth: CGFloat = 400
        static let panelHeight: CGFloat = 600
        static let ringGauge: CGFloat = 44
        static let ringStroke: CGFloat = 4.5
        static let netChartHeight: CGFloat = 42
    }

    enum Palette {
        static let windowScrim = Color(nsColor: .windowBackgroundColor).opacity(0.50)
        static let cardFill = Color(nsColor: .controlBackgroundColor).opacity(0.50)
        static let surfaceSubtle = Color.primary.opacity(0.06)
        static let surfaceHover = Color.primary.opacity(0.10)
        static let accent = Color.blue
        static let success = Color.green
        static let warning = Color.orange
        static let danger = Color.red
        static let highlight = Color.purple
    }
}
