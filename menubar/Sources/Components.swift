import SwiftUI
import AppKit

// MARK: - Native macOS Liquid Glass Backdrop & Components

struct VisualEffectBackdrop: NSViewRepresentable {
    var material: NSVisualEffectView.Material = .popover
    var blending: NSVisualEffectView.BlendingMode = .behindWindow

    func makeNSView(context: Context) -> NSVisualEffectView {
        let v = NSVisualEffectView()
        v.material = material
        v.blendingMode = blending
        v.state = .active
        v.isEmphasized = true
        return v
    }

    func updateNSView(_ nsView: NSVisualEffectView, context: Context) {
        nsView.material = material
        nsView.blendingMode = blending
    }
}

struct LiquidGlassCard<Content: View>: View {
    let content: Content
    init(@ViewBuilder content: () -> Content) { self.content = content() }

    var body: some View {
        content
            .padding(10)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(
                RoundedRectangle(cornerRadius: 16, style: .continuous)
                    .fill(Color(nsColor: .controlBackgroundColor).opacity(0.36))
            )
            .overlay(
                RoundedRectangle(cornerRadius: 16, style: .continuous)
                    .strokeBorder(
                        LinearGradient(
                            colors: [Color.white.opacity(0.42), Color.white.opacity(0.10), Color.white.opacity(0.22)],
                            startPoint: .topLeading,
                            endPoint: .bottomTrailing
                        ),
                        lineWidth: 0.85
                    )
            )
    }
}

struct CompactRingGauge: View {
    let title: String
    let pct: Double
    let sub: String
    let icon: String?
    let colors: [Color]
    var centerText: String? = nil
    var centerIconOnly: String? = nil
    var isACPower: Bool = false

    var body: some View {
        VStack(spacing: 5) {
            ZStack {
                Circle()
                    .stroke(Color.primary.opacity(0.1), lineWidth: 5.5)
                Circle()
                    .trim(from: 0, to: min(max(pct / 100.0, 0), 1))
                    .stroke(
                        AngularGradient(colors: colors, center: .center),
                        style: StrokeStyle(lineWidth: 5.5, lineCap: .round)
                    )
                    .rotationEffect(.degrees(-90))
                    .shadow(color: colors.last?.opacity(0.35) ?? .clear, radius: 4)
                    .animation(.spring(response: 0.45, dampingFraction: 0.82), value: pct)

                if isACPower {
                    HStack(spacing: 1.5) {
                        Image(systemName: "powerplug.fill")
                            .font(.system(size: 9.5, weight: .semibold))
                            .foregroundStyle(.mint)
                        Image(systemName: "bolt.fill")
                            .font(.system(size: 12, weight: .bold))
                            .foregroundStyle(.yellow)
                            .shadow(color: Color.yellow.opacity(0.45), radius: 3)
                        Image(systemName: "powerplug.fill")
                            .font(.system(size: 9.5, weight: .semibold))
                            .scaleEffect(x: -1, y: 1)
                            .foregroundStyle(.cyan)
                    }
                } else if let bigIcon = centerIconOnly {
                    Image(systemName: bigIcon)
                        .font(.system(size: 18, weight: .semibold))
                        .foregroundStyle(
                            LinearGradient(colors: colors, startPoint: .topLeading, endPoint: .bottomTrailing)
                        )
                } else {
                    VStack(spacing: 0) {
                        if let icon {
                            Image(systemName: icon)
                                .font(.system(size: 8.5, weight: .bold))
                                .foregroundStyle(colors.last ?? .primary)
                        }
                        Text(centerText ?? String(format: "%.0f%%", pct))
                            .font(.system(size: centerText != nil ? 11.5 : 13, weight: .bold, design: .rounded))
                            .monospacedDigit()
                    }
                }
            }
            .frame(width: 54, height: 54)

            VStack(spacing: 1) {
                Text(title)
                    .font(.system(size: 10.5, weight: .semibold))
                Text(sub)
                    .font(.system(size: 9, design: .monospaced))
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                    .minimumScaleFactor(0.8)
            }
        }
        .frame(maxWidth: .infinity)
    }
}

