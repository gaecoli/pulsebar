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
                            colors: [Color.white.opacity(0.68), DS.Palette.hairline],
                            startPoint: .top,
                            endPoint: .bottom
                        ),
                        lineWidth: 0.75
                    )
            )
            .shadow(color: Color.black.opacity(0.045), radius: 7, x: 0, y: 2)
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
        let startCol = colors.first ?? DS.Palette.accentSoft
        let endCol = colors.last ?? DS.Palette.accent
        return VStack(spacing: 4) {
            ZStack {
                Circle()
                    .stroke(Color.primary.opacity(0.07), lineWidth: DS.Size.ringStroke)
                Circle()
                    .trim(from: 0, to: min(max(pct / 100.0, 0), 1))
                    .stroke(
                        LinearGradient(colors: [startCol, endCol], startPoint: .topLeading, endPoint: .bottomTrailing),
                        style: StrokeStyle(lineWidth: DS.Size.ringStroke, lineCap: .round)
                    )
                    .rotationEffect(.degrees(-90))

                if isACPower {
                    Image(systemName: "bolt.fill")
                        .font(.system(size: 13, weight: .semibold))
                        .foregroundStyle(DS.Palette.success)
                } else {
                    VStack(spacing: 0) {
                        if let icon {
                            Image(systemName: icon)
                                .font(.system(size: 7.5, weight: .bold))
                                .foregroundStyle(endCol)
                        }
                        Text(String(format: "%.0f%%", pct))
                            .font(.system(size: 12, weight: .semibold, design: .rounded))
                            .monospacedDigit()
                    }
                }
            }
            .frame(width: DS.Size.ringGauge, height: DS.Size.ringGauge)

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

