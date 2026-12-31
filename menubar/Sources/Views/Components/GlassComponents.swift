import SwiftUI
import AppKit

// MARK: - Native macOS Liquid Glass Backdrop & Components

struct WindowDragArea: NSViewRepresentable {
    private final class DragNSView: NSView {
        override var mouseDownCanMoveWindow: Bool { false }
        override func mouseDown(with event: NSEvent) {
            window?.performDrag(with: event)
        }
    }
    func makeNSView(context: Context) -> NSView { DragNSView() }
    func updateNSView(_ nsView: NSView, context: Context) {}
}

// Hides macOS legacy mouse-connected NSScroller cleanly with zero per-frame/per-scroll work.
struct ZeroScrollbarHelper: NSViewRepresentable {
    private final class HelperView: NSView {
        private var styleObserver: NSObjectProtocol?

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            hideEnclosingScrollers()
            DispatchQueue.main.async { [weak self] in
                self?.hideEnclosingScrollers()
            }
            if styleObserver == nil {
                styleObserver = NotificationCenter.default.addObserver(
                    forName: NSScroller.preferredScrollerStyleDidChangeNotification,
                    object: nil,
                    queue: .main
                ) { [weak self] _ in
                    self?.hideEnclosingScrollers()
                }
            }
        }

        deinit {
            if let obs = styleObserver {
                NotificationCenter.default.removeObserver(obs)
            }
        }

        func hideEnclosingScrollers() {
            var cur = superview
            while let v = cur {
                if let sv = v as? NSScrollView {
                    sv.scrollerStyle = .overlay
                    sv.autohidesScrollers = true
                    if sv.hasVerticalScroller { sv.hasVerticalScroller = false }
                    if sv.hasHorizontalScroller { sv.hasHorizontalScroller = false }
                    sv.verticalScroller?.isHidden = true
                    sv.verticalScroller?.alphaValue = 0
                    sv.horizontalScroller?.isHidden = true
                    sv.horizontalScroller?.alphaValue = 0
                    break
                }
                cur = v.superview
            }
        }
    }

    func makeNSView(context: Context) -> NSView {
        let v = HelperView(frame: .zero)
        v.isHidden = true
        return v
    }

    func updateNSView(_ nsView: NSView, context: Context) {
        (nsView as? HelperView)?.hideEnclosingScrollers()
    }
}

struct VisualEffectBackdrop: NSViewRepresentable {
    var material: NSVisualEffectView.Material = .popover
    var blending: NSVisualEffectView.BlendingMode = .behindWindow

    func makeNSView(context: Context) -> NSVisualEffectView {
        let v = NSVisualEffectView()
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
                RoundedRectangle(cornerRadius: DS.Radius.card, style: .continuous)
                    .fill(DS.Palette.cardFill)
            )
            .overlay(
                RoundedRectangle(cornerRadius: DS.Radius.card, style: .continuous)
                    .strokeBorder(DS.Palette.cardBorder, lineWidth: 0.5)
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
                        style: StrokeStyle(lineWidth: 4.5, lineCap: .round)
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
                            .font(.system(size: 12.5, weight: .semibold))
                            .tracking(-0.2)
                            .monospacedDigit()
                    }
                }
            }
            .frame(width: DS.Size.ringGauge, height: DS.Size.ringGauge)

            VStack(spacing: 1) {
                Text(title)
                    .font(.system(size: 10.5, weight: .semibold))
                Text(sub)
                    .font(.system(size: 9.5, weight: .regular))
                    .monospacedDigit()
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                    .minimumScaleFactor(0.8)
            }
        }
        .frame(maxWidth: .infinity)
    }
}


