import AppKit

// MARK: - Full-Screen Dead Pixel & Uniformity Test Overlay (Pure AppKit View, Zero Overhead When Idle)

final class DeadPixelTestController {
    static let shared = DeadPixelTestController()

    fileprivate struct TestPattern {
        let name: String
        let hint: String
        let color: NSColor
        let isGrid: Bool
    }

    fileprivate static let patterns: [TestPattern] = [
        TestPattern(name: L("纯黑", "Black"), hint: L("检测亮点 / 漏光", "Bright pixels / bleed"), color: .black, isGrid: false),
        TestPattern(name: L("纯白", "White"), hint: L("检测暗点 / 坏点 / 偏色", "Dark pixels / tint"), color: .white, isGrid: false),
        TestPattern(name: L("纯红", "Red"), hint: L("检测红色子像素", "Red subpixels"), color: NSColor(srgbRed: 1, green: 0, blue: 0, alpha: 1), isGrid: false),
        TestPattern(name: L("纯绿", "Green"), hint: L("检测绿色子像素", "Green subpixels"), color: NSColor(srgbRed: 0, green: 1, blue: 0, alpha: 1), isGrid: false),
        TestPattern(name: L("纯蓝", "Blue"), hint: L("检测蓝色子像素", "Blue subpixels"), color: NSColor(srgbRed: 0, green: 0, blue: 1, alpha: 1), isGrid: false),
        TestPattern(name: L("50% 灰阶", "50% Gray"), hint: L("检测均匀度 / 残影", "Uniformity / burn-in"), color: NSColor(srgbRed: 0.5, green: 0.5, blue: 0.5, alpha: 1), isGrid: false),
        TestPattern(name: L("校准网格", "Grid"), hint: L("检测边缘与清晰度", "Edges & sharpness"), color: .black, isGrid: true),
    ]

    private var window: DeadPixelWindow?

    func start(on displayID: CGDirectDisplayID) {
        stop()
        let screen = NSScreen.screens.first { s in
            (s.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber)?.uint32Value == displayID
        } ?? NSScreen.main ?? NSScreen.screens.first
        guard let targetScreen = screen else { return }

        let win = DeadPixelWindow(
            contentRect: targetScreen.frame,
            styleMask: [.borderless],
            backing: .buffered,
            defer: false,
            screen: targetScreen
        )
        win.level = .screenSaver
        win.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
        win.isOpaque = true
        win.hasShadow = false
        win.backgroundColor = .black

        let view = DeadPixelCanvasView(frame: NSRect(origin: .zero, size: targetScreen.frame.size))
        view.onClose = { [weak self] in self?.stop() }
        win.contentView = view
        win.setFrame(targetScreen.frame, display: true)
        win.makeKeyAndOrderFront(nil)
        win.makeFirstResponder(view)
        NSApp.activate(ignoringOtherApps: true)
        self.window = win
    }

    func stop() {
        window?.orderOut(nil)
        window?.contentView = nil
        window = nil
    }
}

private final class DeadPixelWindow: NSWindow {
    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { true }
}

private final class DeadPixelCanvasView: NSView {
    var onClose: (() -> Void)?
    private var idx = 0
    private var showHUD = true
    private var hudWorkItem: DispatchWorkItem?

    override var acceptsFirstResponder: Bool { true }

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        scheduleHUDFade()
    }

    required init?(coder: NSCoder) { fatalError() }

    private func scheduleHUDFade() {
        hudWorkItem?.cancel()
        showHUD = true
        needsDisplay = true
        let item = DispatchWorkItem { [weak self] in
            self?.showHUD = false
            self?.needsDisplay = true
        }
        hudWorkItem = item
        DispatchQueue.main.asyncAfter(deadline: .now() + 2.6, execute: item)
    }

    private func step(_ delta: Int) {
        let count = DeadPixelTestController.patterns.count
        idx = (idx + delta + count) % count
        scheduleHUDFade()
    }

    override func mouseDown(with event: NSEvent) { step(1) }
    override func rightMouseDown(with event: NSEvent) { onClose?() }

    override func keyDown(with event: NSEvent) {
        switch event.keyCode {
        case 53: onClose?()
        case 123: step(-1)
        case 49, 124, 36: step(1)
        default: break
        }
    }

    override func draw(_ dirtyRect: NSRect) {
        let p = DeadPixelTestController.patterns[idx]
        p.color.setFill()
        bounds.fill()

        if p.isGrid {
            NSColor.white.withAlphaComponent(0.35).setStroke()
            let path = NSBezierPath()
            path.lineWidth = 1
            let stepPx: CGFloat = 64
            var x: CGFloat = 0
            while x <= bounds.width {
                path.move(to: NSPoint(x: x, y: 0))
                path.line(to: NSPoint(x: x, y: bounds.height))
                x += stepPx
            }
            var y: CGFloat = 0
            while y <= bounds.height {
                path.move(to: NSPoint(x: 0, y: y))
                path.line(to: NSPoint(x: bounds.width, y: y))
                y += stepPx
            }
            path.stroke()
            NSColor.white.withAlphaComponent(0.8).setStroke()
            NSBezierPath(rect: bounds.insetBy(dx: 1, dy: 1)).stroke()
        }

        if showHUD {
            let text = L(
                "\(idx + 1)/\(DeadPixelTestController.patterns.count)  \(p.name)（\(p.hint)）  ·  左键/空格切换  ·  右键/ESC 退出",
                "\(idx + 1)/\(DeadPixelTestController.patterns.count)  \(p.name) (\(p.hint))  ·  Click/Space next  ·  Right-click/ESC exit"
            )
            let attrs: [NSAttributedString.Key: Any] = [
                .font: NSFont.systemFont(ofSize: 13, weight: .semibold),
                .foregroundColor: NSColor.white
            ]
            let attrStr = NSAttributedString(string: text, attributes: attrs)
            let sz = attrStr.size()
            let pillW = sz.width + 28
            let pillH = sz.height + 14
            let rect = NSRect(x: (bounds.width - pillW) / 2, y: 48, width: pillW, height: pillH)
            NSColor.black.withAlphaComponent(0.72).setFill()
            NSBezierPath(roundedRect: rect, xRadius: pillH / 2, yRadius: pillH / 2).fill()
            attrStr.draw(at: NSPoint(x: rect.minX + 14, y: rect.minY + 7))
        }
    }
}
