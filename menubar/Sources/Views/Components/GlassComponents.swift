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
    let pad: CGFloat
    let content: Content
    init(padding: CGFloat = DS.Padding.card, @ViewBuilder content: () -> Content) {
        self.pad = padding
        self.content = content()
    }

    var body: some View {
        content
            .padding(pad)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(
                RoundedRectangle(cornerRadius: DS.Radius.card, style: .continuous)
                    .fill(DS.Palette.cardFill)
            )
            .overlay(
                RoundedRectangle(cornerRadius: DS.Radius.card, style: .continuous)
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
        VStack(spacing: 3) {
            ZStack {
                Circle()
                    .stroke(Color.primary.opacity(0.1), lineWidth: DS.Size.ringStroke)
                Circle()
                    .trim(from: 0, to: min(max(pct / 100.0, 0), 1))
                    .stroke(
                        AngularGradient(colors: colors, center: .center),
                        style: StrokeStyle(lineWidth: DS.Size.ringStroke, lineCap: .round)
                    )
                    .rotationEffect(.degrees(-90))
                    .shadow(color: colors.last?.opacity(0.35) ?? .clear, radius: 3)
                    .animation(.spring(response: 0.45, dampingFraction: 0.82), value: pct)

                if isACPower {
                    HStack(spacing: 1) {
                        Image(systemName: "powerplug.fill")
                            .font(.system(size: 8.5, weight: .semibold))
                            .foregroundStyle(.mint)
                        Image(systemName: "bolt.fill")
                            .font(.system(size: 10.5, weight: .bold))
                            .foregroundStyle(.yellow)
                            .shadow(color: Color.yellow.opacity(0.45), radius: 2.5)
                        Image(systemName: "powerplug.fill")
                            .font(.system(size: 8.5, weight: .semibold))
                            .scaleEffect(x: -1, y: 1)
                            .foregroundStyle(.cyan)
                    }
                } else if let bigIcon = centerIconOnly {
                    Image(systemName: bigIcon)
                        .font(.system(size: 15, weight: .semibold))
                        .foregroundStyle(
                            LinearGradient(colors: colors, startPoint: .topLeading, endPoint: .bottomTrailing)
                        )
                } else {
                    VStack(spacing: 0) {
                        if let icon {
                            Image(systemName: icon)
                                .font(.system(size: 7.5, weight: .bold))
                                .foregroundStyle(colors.last ?? .primary)
                        }
                        Text(centerText ?? String(format: "%.0f%%", pct))
                            .font(.system(size: centerText != nil ? 10.5 : 11.5, weight: .bold, design: .rounded))
                            .monospacedDigit()
                    }
                }
            }
            .frame(width: DS.Size.ringGauge, height: DS.Size.ringGauge)

            VStack(spacing: 0.5) {
                Text(title)
                    .font(.system(size: 10, weight: .semibold))
                Text(sub)
                    .font(.system(size: 8.5, design: .monospaced))
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                    .minimumScaleFactor(0.8)
            }
        }
        .frame(maxWidth: .infinity)
    }
}

