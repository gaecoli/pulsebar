import AppKit
import CoreGraphics

// MARK: - Full-Screen Blackout + Keyboard/Trackpad Lock for Screen & Keyboard Cleaning (0 KB Idle Cost)
// Hold ESC for 1.5 seconds to unlock and exit safely.

final class CleanScreenController {
    static let shared = CleanScreenController()

    private var windows: [CleanScreenWindow] = []
    private var eventTap: CFMachPort?
    private var runLoopSource: CFRunLoopSource?
    private var escDownAt: Date?
    private var holdTimer: DispatchSourceTimer?
    private var safetyTimer: DispatchWorkItem?
    private var cursorHidden = false

    var isActive: Bool { !windows.isEmpty }

    func start() {
        stop()
        let screens = NSScreen.screens
        guard !screens.isEmpty else { return }

        for (idx, scr) in screens.enumerated() {
            let win = CleanScreenWindow(
                contentRect: scr.frame,
                styleMask: [.borderless],
                backing: .buffered,
                defer: false,
                screen: scr
            )
            win.level = .screenSaver
            win.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
            win.isOpaque = true
            win.hasShadow = false
            win.backgroundColor = .black

            let view = CleanScreenCanvasView(
                frame: NSRect(origin: .zero, size: scr.frame.size),
                showHint: idx == 0
            )
            view.onEscPressed = { [weak self] down in self?.handleEscState(down: down) }
            win.contentView = view
            win.setFrame(scr.frame, display: true)
            win.makeKeyAndOrderFront(nil)
            if idx == 0 {
                win.makeFirstResponder(view)
            }
            windows.append(win)
        }

        NSApp.activate(ignoringOtherApps: true)
        NSCursor.hide()
        cursorHidden = true
        installEventTapIfPermitted()

        // 15-minute auto-unlock safety guard
        let guardItem = DispatchWorkItem { [weak self] in self?.stop() }
        safetyTimer = guardItem
        DispatchQueue.main.asyncAfter(deadline: .now() + 900, execute: guardItem)
    }

    func stop() {
        safetyTimer?.cancel()
        safetyTimer = nil
        cancelEscHold()

        if let src = runLoopSource {
            CFRunLoopRemoveSource(CFRunLoopGetMain(), src, .commonModes)
            runLoopSource = nil
        }
        if let tap = eventTap {
            CGEvent.tapEnable(tap: tap, enable: false)
            eventTap = nil
        }
        if cursorHidden {
            NSCursor.unhide()
            cursorHidden = false
        }
        for w in windows {
            w.orderOut(nil)
            w.contentView = nil
        }
        windows.removeAll()
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.2) {
            malloc_zone_pressure_relief(nil, 0)
        }
    }

    fileprivate func handleEscState(down: Bool) {
        if down {
            guard escDownAt == nil else { return }
            escDownAt = Date()
            updateCanvasProgress(0.05)

            let t = DispatchSource.makeTimerSource(queue: .main)
            t.schedule(deadline: .now() + 0.05, repeating: 0.05)
            t.setEventHandler { [weak self] in
                guard let self, let started = self.escDownAt else { return }
                let frac = min(1.0, Date().timeIntervalSince(started) / 1.5)
                self.updateCanvasProgress(frac)
                if frac >= 1.0 {
                    self.stop()
                }
            }
            t.resume()
            holdTimer = t
        } else {
            cancelEscHold()
            updateCanvasProgress(0)
        }
    }

    private func cancelEscHold() {
        escDownAt = nil
        holdTimer?.cancel()
        holdTimer = nil
    }

    private func updateCanvasProgress(_ p: Double) {
        for w in windows {
            (w.contentView as? CleanScreenCanvasView)?.holdProgress = p
        }
    }

    private func installEventTapIfPermitted() {
        let mask: CGEventMask =
            (1 << CGEventType.keyDown.rawValue) |
            (1 << CGEventType.keyUp.rawValue) |
            (1 << CGEventType.flagsChanged.rawValue) |
            (1 << CGEventType.leftMouseDown.rawValue) |
            (1 << CGEventType.leftMouseUp.rawValue) |
            (1 << CGEventType.rightMouseDown.rawValue) |
            (1 << CGEventType.rightMouseUp.rawValue) |
            (1 << CGEventType.scrollWheel.rawValue)

        let callback: CGEventTapCallBack = { _, type, event, refcon in
            guard let refcon else { return nil }
            let ctrl = Unmanaged<CleanScreenController>.fromOpaque(refcon).takeUnretainedValue()
            if type == .tapDisabledByTimeout || type == .tapDisabledByUserInput {
                if let tap = ctrl.eventTap {
                    CGEvent.tapEnable(tap: tap, enable: true)
                }
                return nil
            }
            if type == .keyDown || type == .keyUp {
                let keyCode = event.getIntegerValueField(.keyboardEventKeycode)
                if keyCode == 53 { // ESC
                    let isDown = (type == .keyDown)
                    DispatchQueue.main.async { ctrl.handleEscState(down: isDown) }
                }
            }
            return nil // Swallow all input while cleaning!
        }

        let selfPtr = Unmanaged.passUnretained(self).toOpaque()
        if let tap = CGEvent.tapCreate(
            tap: .cgSessionEventTap,
            place: .headInsertEventTap,
            options: .defaultTap,
            eventsOfInterest: mask,
            callback: callback,
            userInfo: selfPtr
        ) {
            eventTap = tap
            let src = CFMachPortCreateRunLoopSource(kCFAllocatorDefault, tap, 0)
            runLoopSource = src
            CFRunLoopAddSource(CFRunLoopGetMain(), src, .commonModes)
            CGEvent.tapEnable(tap: tap, enable: true)
        }
    }
}

private final class CleanScreenWindow: NSWindow {
    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { true }
}

private final class CleanScreenCanvasView: NSView {
    var onEscPressed: ((Bool) -> Void)?
    private let showHint: Bool
    var holdProgress: Double = 0 {
        didSet { needsDisplay = true }
    }

    override var acceptsFirstResponder: Bool { true }

    init(frame: NSRect, showHint: Bool) {
        self.showHint = showHint
        super.init(frame: frame)
    }

    required init?(coder: NSCoder) { fatalError() }

    override func mouseDown(with event: NSEvent) {}
    override func rightMouseDown(with event: NSEvent) {}

    override func keyDown(with event: NSEvent) {
        if event.keyCode == 53 && !event.isARepeat {
            onEscPressed?(true)
        }
    }

    override func keyUp(with event: NSEvent) {
        if event.keyCode == 53 {
            onEscPressed?(false)
        }
    }

    override func draw(_ dirtyRect: NSRect) {
        NSColor.black.setFill()
        bounds.fill()
        guard showHint else { return }

        let label = holdProgress > 0
            ? String(format: L("继续按住 ESC 解锁… %.0f%%", "Hold ESC to unlock… %.0f%%"), holdProgress * 100)
            : L("清洁模式（键盘已锁定） · 长按 ESC 1.5 秒退出", "Clean Mode (Keyboard Locked) · Hold ESC 1.5s to exit")
        let alpha: CGFloat = holdProgress > 0 ? 0.88 : 0.42
        let attrs: [NSAttributedString.Key: Any] = [
            .font: NSFont.monospacedDigitSystemFont(ofSize: 13, weight: .medium),
            .foregroundColor: NSColor.white.withAlphaComponent(alpha)
        ]
        let str = NSAttributedString(string: label, attributes: attrs)
        let sz = str.size()
        let pillW = sz.width + 32
        let pillH = sz.height + 16
        let rect = NSRect(x: (bounds.width - pillW) / 2, y: 54, width: pillW, height: pillH)

        NSColor.white.withAlphaComponent(0.06).setFill()
        NSBezierPath(roundedRect: rect, xRadius: pillH / 2, yRadius: pillH / 2).fill()

        if holdProgress > 0 {
            let fillRect = NSRect(x: rect.minX, y: rect.minY, width: rect.width * CGFloat(holdProgress), height: rect.height)
            NSColor.systemBlue.withAlphaComponent(0.32).setFill()
            NSBezierPath(roundedRect: fillRect, xRadius: pillH / 2, yRadius: pillH / 2).fill()
        }

        str.draw(at: NSPoint(x: rect.minX + 16, y: rect.minY + 8))
    }
}
