import SwiftUI
import AppKit

// MARK: - Native macOS Liquid Glass Backdrop & Components

private final class DraggableVisualEffectView: NSVisualEffectView {
    override var mouseDownCanMoveWindow: Bool { true }
    override func mouseDown(with event: NSEvent) {
        if window?.isMovableByWindowBackground == true {
            window?.performDrag(with: event)
        } else {
            super.mouseDown(with: event)
        }
    }
}

struct WindowDragArea: NSViewRepresentable {
    private final class DragNSView: NSView {
        override var mouseDownCanMoveWindow: Bool { true }
        override func mouseDown(with event: NSEvent) {
            window?.performDrag(with: event)
        }
    }
    func makeNSView(context: Context) -> NSView { DragNSView() }
    func updateNSView(_ nsView: NSView, context: Context) {}
}

struct VisualEffectBackdrop: NSViewRepresentable {
    var material: NSVisualEffectView.Material = .popover
    var blending: NSVisualEffectView.BlendingMode = .behindWindow

    func makeNSView(context: Context) -> NSVisualEffectView {
        let v = DraggableVisualEffectView()
        v.material = material
        v.blendingMode = blending
        v.state = .active
        v.isEmphasized = false
        v.wantsLayer = true
        v.layer?.cornerRadius = DS.Radius.panel
        v.layer?.cornerCurve = .continuous
        v.layer?.masksToBounds = true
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
                ZStack {
                    RoundedRectangle(cornerRadius: DS.Radius.card, style: .continuous)
                        .fill(.ultraThinMaterial)
                    RoundedRectangle(cornerRadius: DS.Radius.card, style: .continuous)
                        .fill(DS.Palette.cardFill)
                }
            )
            .overlay(
                RoundedRectangle(cornerRadius: DS.Radius.card, style: .continuous)
                    .strokeBorder(
                        LinearGradient(
                            colors: [Color.white.opacity(0.45), Color.white.opacity(0.12)],
                            startPoint: .top,
                            endPoint: .bottom
                        ),
                        lineWidth: 0.75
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
    var isACPower: Bool = false

    var body: some View {
        VStack(spacing: 3) {
            ZStack {
                Circle()
                    .stroke(Color.primary.opacity(0.1), lineWidth: DS.Size.ringStroke)
                Circle()
                    .trim(from: 0, to: min(max(pct / 100.0, 0), 1))
                    .stroke(
                        colors.last ?? DS.Palette.accent,
                        style: StrokeStyle(lineWidth: DS.Size.ringStroke, lineCap: .round)
                    )
                    .rotationEffect(.degrees(-90))

                if isACPower {
                    HStack(spacing: 1) {
                        Image(systemName: "powerplug.fill")
                            .font(.system(size: 8.5, weight: .semibold))
                            .foregroundStyle(.mint)
                        Image(systemName: "bolt.fill")
                            .font(.system(size: 10.5, weight: .bold))
                            .foregroundStyle(.yellow)
                        Image(systemName: "powerplug.fill")
                            .font(.system(size: 8.5, weight: .semibold))
                            .scaleEffect(x: -1, y: 1)
                            .foregroundStyle(.cyan)
                    }
                } else {
                    VStack(spacing: 0) {
                        if let icon {
                            Image(systemName: icon)
                                .font(.system(size: 7.5, weight: .bold))
                                .foregroundStyle(colors.last ?? .primary)
                        }
                        Text(String(format: "%.0f%%", pct))
                            .font(.system(size: 11.5, weight: .bold, design: .rounded))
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

struct ScrollBrightnessModifier: ViewModifier {
    var onScroll: (Double) -> Void
    @State private var monitor: Any?

    func body(content: Content) -> some View {
        content
            .onHover { inside in
                if inside {
                    if monitor == nil {
                        monitor = NSEvent.addLocalMonitorForEvents(matching: .scrollWheel) { event in
                            let dy = Double(event.scrollingDeltaY)
                            if abs(dy) > 0.1 {
                                onScroll(event.hasPreciseScrollingDeltas ? dy * 0.5 : dy * 2.5)
                                return nil
                            }
                            return event
                        }
                    }
                } else {
                    removeMonitor()
                }
            }
            .onDisappear { removeMonitor() }
    }

    private func removeMonitor() {
        if let m = monitor {
            NSEvent.removeMonitor(m)
            monitor = nil
        }
    }
}

