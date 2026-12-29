import SwiftUI
import AppKit
import Carbon

// MARK: - App Entry + Zero-CPU Global Hotkey (⌘⇧M) + Floating Panel

// Cached Retina monochrome Eagle template icon (loaded from bundle Resources once, zero repeated disk I/O).
private let cachedEagleMenuBarIcon: NSImage = {
    if let url = Bundle.main.url(forResource: "MenuBarIcon@2x", withExtension: "png"),
       let img = NSImage(contentsOf: url) {
        img.size = NSSize(width: 20, height: 20)
        img.isTemplate = true
        return img
    }
    let fallback = NSImage(systemSymbolName: "bird.fill", accessibilityDescription: "PulseBar") ?? NSImage()
    fallback.isTemplate = true
    return fallback
}()

func makeEagleMenuBarIcon() -> NSImage {
    cachedEagleMenuBarIcon
}

@main
struct PulseBarApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) var appDelegate

    var body: some Scene {
        Settings {
            EmptyView()
        }
    }
}

final class FirstMouseHostingView<Content: View>: NSHostingView<Content> {
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
}

final class FloatingPanel: NSPanel {
    var onDismiss: (() -> Void)?
    override var canBecomeKey: Bool { true }
    override func cancelOperation(_ sender: Any?) {
        onDismiss?()
    }
}

final class AppDelegate: NSObject, NSApplicationDelegate {
    private var statusItem: NSStatusItem?
    private var panel: FloatingPanel?
    private var outsideClickMonitor: Any?
    private var hotKeyRef: EventHotKeyRef?
    private var hotKeyHandler: EventHandlerRef?
    static weak var sharedDelegate: AppDelegate?

    private static let hideDockKey = "PulseBarHideDockIcon"
    private static let autoGuardAIKey = "PulseBarAutoGuardAITZ"
    private static let mbCPUKey = "PulseBarMenuShowCPU"
    private static let mbMemKey = "PulseBarMenuShowMem"
    private static let mbDiskKey = "PulseBarMenuShowDisk"
    private static let mbNetKey = "PulseBarMenuShowNet"
    private static let mbTwoLineKey = "PulseBarMenuTwoLine"

    private var hideDockIcon: Bool {
        get { UserDefaults.standard.bool(forKey: Self.hideDockKey) }
        set { UserDefaults.standard.set(newValue, forKey: Self.hideDockKey) }
    }
    private var autoGuardAITZ: Bool {
        get {
            if UserDefaults.standard.object(forKey: Self.autoGuardAIKey) == nil { return true }
            return UserDefaults.standard.bool(forKey: Self.autoGuardAIKey)
        }
        set { UserDefaults.standard.set(newValue, forKey: Self.autoGuardAIKey) }
    }
    private var lastAutoRelaunchAt: [String: Date] = [:]
    private var showBarCPU: Bool {
        get { UserDefaults.standard.bool(forKey: Self.mbCPUKey) }
        set { UserDefaults.standard.set(newValue, forKey: Self.mbCPUKey) }
    }
    private var showBarMem: Bool {
        get { UserDefaults.standard.bool(forKey: Self.mbMemKey) }
        set { UserDefaults.standard.set(newValue, forKey: Self.mbMemKey) }
    }
    private var showBarDisk: Bool {
        get { UserDefaults.standard.bool(forKey: Self.mbDiskKey) }
        set { UserDefaults.standard.set(newValue, forKey: Self.mbDiskKey) }
    }
    private var showBarNet: Bool {
        get { UserDefaults.standard.bool(forKey: Self.mbNetKey) }
        set { UserDefaults.standard.set(newValue, forKey: Self.mbNetKey) }
    }
    private var barTwoLine: Bool {
        get {
            if UserDefaults.standard.object(forKey: Self.mbTwoLineKey) == nil { return true }
            return UserDefaults.standard.bool(forKey: Self.mbTwoLineKey)
        }
        set { UserDefaults.standard.set(newValue, forKey: Self.mbTwoLineKey) }
    }
    private var anyBarMetricEnabled: Bool {
        showBarCPU || showBarMem || showBarDisk || showBarNet
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        AppDelegate.sharedDelegate = self
        let store = MonitorStore.shared
        store.menuBarMetricsActive = anyBarMetricEnabled
        NSApp.setActivationPolicy(hideDockIcon ? .accessory : .regular)
        setupStatusItem()
        registerGlobalHotKey()
        registerAIAppLaunchGuardian()
        if CommandLine.arguments.contains("--preview") {
            togglePanel()
        }
    }

    // Zero-CPU kernel-driven observer: when Claude.app / ChatGPT.app is launched from Dock/Spotlight without exit TZ,
    // PulseBar automatically relaunches it with `open --env TZ=...` (ironclad 12s anti-loop guard).
    private func registerAIAppLaunchGuardian() {
        NSWorkspace.shared.notificationCenter.addObserver(
            self,
            selector: #selector(handleWorkspaceAppLaunched(_:)),
            name: NSWorkspace.didLaunchApplicationNotification,
            object: nil
        )
    }

    @objc private func handleWorkspaceAppLaunched(_ note: Notification) {
        guard autoGuardAITZ,
              let app = note.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication,
              let bid = app.bundleIdentifier,
              MonitorStore.shared.isAppAutoGuarded(bid),
              let appURL = app.bundleURL else { return }

        // Anti-loop cooldown: never re-trigger within 12s for the same app
        if let last = lastAutoRelaunchAt[bid], Date().timeIntervalSince(last) < 12 {
            return
        }

        let pid = app.processIdentifier
        let store = MonitorStore.shared
        let expectedTZ = store.currentAITZ.tz
        let appName = app.localizedName ?? bid

        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            guard let self else { return }
            // Check whether this launched process already has the expected TZ
            let proc = Process()
            proc.executableURL = URL(fileURLWithPath: "/bin/ps")
            proc.arguments = ["eww", "-p", "\(pid)"]
            let pipe = Pipe()
            proc.standardOutput = pipe
            proc.standardError = FileHandle.nullDevice
            defer { try? pipe.fileHandleForReading.close() }
            var hasExpectedTZ = false
            if (try? proc.run()) != nil {
                let data = pipe.fileHandleForReading.readDataToEndOfFile()
                proc.waitUntilExit()
                if let out = String(data: data, encoding: .utf8), out.contains("TZ=\(expectedTZ)") {
                    hasExpectedTZ = true
                }
            }
            if hasExpectedTZ { return }

            DispatchQueue.main.async {
                self.lastAutoRelaunchAt[bid] = Date()
                let opt = MonitorStore.AIAppOption(id: bid, name: appName, bundleID: bid, appPath: appURL.path)
                store.launchIsolatedApp(opt)
            }
        }
    }

    private func setupStatusItem() {
        let item = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
        if let btn = item.button {
            btn.image = makeEagleMenuBarIcon()
            btn.imagePosition = .imageLeading
            btn.toolTip = "PulseBar (左键面板 · 右键菜单 · ⌘⇧M)"
            btn.target = self
            btn.action = #selector(handleStatusItemClick(_:))
            btn.sendAction(on: [.leftMouseUp, .rightMouseUp])
        }
        self.statusItem = item
        refreshStatusItemBadge()
    }

    private func fmtBarSpeed(_ kbps: Double) -> String {
        if kbps >= 1024 { return String(format: "%.1fM", kbps / 1024.0) }
        return String(format: "%.0fK", max(0, kbps))
    }

    // Draws a crisp Retina template NSImage with true split alignment (label flush-left, value flush-right)
    // so numbers never shift labels and 3-item layouts form a harmonious proportional rectangle.
    private func renderMenuBarCompositeImage(hasUpdate: Bool, cpuPct: Double, memPct: Double, diskPct: Double, netRxKBps: Double, netTxKBps: Double) -> NSImage {
        let eagle = makeEagleMenuBarIcon()
        let eagleW: CGFloat = 18
        let barH: CGFloat = 22

        guard anyBarMetricEnabled else {
            if !hasUpdate { return eagle }
            let w: CGFloat = eagleW + 7
            let img = NSImage(size: NSSize(width: w, height: barH), flipped: false) { _ in
                eagle.draw(in: NSRect(x: 0, y: 2, width: eagleW, height: eagleW))
                NSColor.black.setFill()
                NSBezierPath(ovalIn: NSRect(x: eagleW + 2, y: 12, width: 4.5, height: 4.5)).fill()
                return true
            }
            img.isTemplate = true
            return img
        }

        // Collect selected metric pairs (shortTag, fullTag, value) — 100% native Mach/C values, zero JSON dependency
        var sys: [(short: String, full: String, val: String)] = []
        if showBarCPU { sys.append(("C", "CPU", String(format: "%.0f%%", cpuPct))) }
        if showBarMem { sys.append(("M", "MEM", String(format: "%.0f%%", memPct))) }
        if showBarDisk { sys.append(("D", "SSD", String(format: "%.0f%%", diskPct))) }
        let rxVal = fmtBarSpeed(netRxKBps)
        let txVal = fmtBarSpeed(netTxKBps)

        let startX: CGFloat = eagleW + (hasUpdate ? 7 : 3.5)

        func measure(_ s: String, _ f: NSFont) -> CGFloat {
            ceil(NSAttributedString(string: s, attributes: [.font: f]).size().width)
        }
        func drawText(_ s: String, _ f: NSFont, x: CGFloat, y: CGFloat, alpha: CGFloat = 1.0) {
            let attrs: [NSAttributedString.Key: Any] = [
                .font: f,
                .foregroundColor: NSColor.black.withAlphaComponent(alpha)
            ]
            NSAttributedString(string: s, attributes: attrs).draw(at: NSPoint(x: x, y: y))
        }

        if !barTwoLine {
            let f = NSFont.monospacedDigitSystemFont(ofSize: 11.5, weight: .medium)
            var parts: [String] = sys.map { "\($0.full) \($0.val)" }
            if showBarNet { parts.append("↓\(rxVal) ↑\(txVal)") }
            let text = parts.joined(separator: " · ")
            let textW = measure(text, f)
            let totalW = startX + textW + 1
            let img = NSImage(size: NSSize(width: totalW, height: barH), flipped: false) { _ in
                eagle.draw(in: NSRect(x: 0, y: 2, width: eagleW, height: eagleW))
                if hasUpdate {
                    NSColor.black.setFill()
                    NSBezierPath(ovalIn: NSRect(x: eagleW + 1.5, y: 13, width: 4, height: 4)).fill()
                }
                drawText(text, f, x: startX, y: 4.5)
                return true
            }
            img.isTemplate = true
            return img
        }

        // Unified Columnar Style (bold label + bold value, matched width & centered so top/bottom align cleanly without overhang):
        //   CPU   MEM   SSD
        //   11%   38%   26%
        let fLbl = NSFont.systemFont(ofSize: 8.8, weight: .bold)
        let fVal = NSFont.monospacedDigitSystemFont(ofSize: 10.2, weight: .bold)
        let fNet = NSFont.monospacedDigitSystemFont(ofSize: 8.6, weight: .semibold)
        let colGap: CGFloat = 5.5

        struct ColSpec {
            let width: CGFloat
            let draw: (CGFloat) -> Void
        }
        var cols: [ColSpec] = []

        for item in sys {
            let lblW = measure(item.full, fLbl)
            let valW = measure(item.val, fVal)
            let cw = max(lblW, max(measure("99%", fVal), valW))
            cols.append(ColSpec(width: cw) { ox in
                drawText(item.full, fLbl, x: ox + floor((cw - lblW) / 2.0), y: 11.8, alpha: 0.90)
                drawText(item.val, fVal, x: ox + floor((cw - valW) / 2.0), y: 1.0, alpha: 1.0)
            })
        }

        if showBarNet {
            let arrowW = measure("↓", fNet)
            let speedW = max(measure("999K", fNet), max(measure(rxVal, fNet), measure(txVal, fNet)))
            let cw = arrowW + 1.5 + speedW
            cols.append(ColSpec(width: cw) { ox in
                drawText("↓", fNet, x: ox, y: 11.4, alpha: 0.82)
                drawText(rxVal, fNet, x: ox + cw - measure(rxVal, fNet), y: 11.4)
                drawText("↑", fNet, x: ox, y: 1.4, alpha: 0.82)
                drawText(txVal, fNet, x: ox + cw - measure(txVal, fNet), y: 1.4)
            })
        }

        let blockW: CGFloat = cols.reduce(0) { $0 + $1.width } + max(0, CGFloat(cols.count - 1)) * colGap
        let drawBlock: (CGFloat) -> Void = { ox in
            var x = ox
            for (i, c) in cols.enumerated() {
                c.draw(x)
                x += c.width + (i + 1 < cols.count ? colGap : 0)
            }
        }

        let totalW = startX + blockW + 1
        let img = NSImage(size: NSSize(width: totalW, height: barH), flipped: false) { _ in
            eagle.draw(in: NSRect(x: 0, y: 2, width: eagleW, height: eagleW))
            if hasUpdate {
                NSColor.black.setFill()
                NSBezierPath(ovalIn: NSRect(x: eagleW + 1.5, y: 13, width: 4, height: 4)).fill()
            }
            drawBlock(startX)
            return true
        }
        img.isTemplate = true
        return img
    }

    func refreshStatusItemBadge() {
        guard let btn = statusItem?.button else { return }
        let store = MonitorStore.shared
        store.menuBarMetricsActive = anyBarMetricEnabled

        if store.hasUpdate, let latest = store.latestVersion {
            btn.toolTip = "PulseBar · 发现新版本 v\(latest) 可一键升级 (左键面板 · 右键菜单)"
        } else {
            btn.toolTip = "PulseBar (左键面板 · 右键菜单 · ⌘⇧M)"
        }

        let cpuPct = store.nativeCPUUsedPct ?? 0
        let memPct = store.nativeMemUsedPct ?? 0
        let diskPct = store.finderDiskUsedPct ?? 0
        btn.attributedTitle = NSAttributedString(string: "")
        btn.image = renderMenuBarCompositeImage(
            hasUpdate: store.hasUpdate,
            cpuPct: cpuPct,
            memPct: memPct,
            diskPct: diskPct,
            netRxKBps: store.nativeNetRxKBps,
            netTxKBps: store.nativeNetTxKBps
        )
    }

    @objc private func handleStatusItemClick(_ sender: NSStatusBarButton) {
        guard let event = NSApp.currentEvent else {
            togglePanel()
            return
        }
        if event.type == .rightMouseUp || event.modifierFlags.contains(.control) {
            showStatusContextMenu()
        } else {
            togglePanel()
        }
    }

    private func showStatusContextMenu() {
        let store = MonitorStore.shared
        let menu = NSMenu()

        let toggleTitle = (panel?.isVisible ?? false) ? "收起 PulseBar 面板" : "打开 PulseBar 面板"
        let toggleItem = NSMenuItem(title: toggleTitle, action: #selector(menuTogglePanel), keyEquivalent: "")
        toggleItem.target = self
        menu.addItem(toggleItem)

        let refreshItem = NSMenuItem(title: "立即刷新", action: #selector(menuRefresh), keyEquivalent: "")
        refreshItem.target = self
        menu.addItem(refreshItem)

        if store.hasUpdate, let latest = store.latestVersion {
            let upItem = NSMenuItem(title: "升级至新版本 v\(latest)…", action: #selector(menuUpgrade), keyEquivalent: "")
            upItem.target = self
            menu.addItem(upItem)
        } else {
            let chkItem = NSMenuItem(title: "检查更新 (当前 v\(store.currentVersion))", action: #selector(menuCheckUpdate), keyEquivalent: "")
            chkItem.target = self
            menu.addItem(chkItem)
        }

        menu.addItem(.separator())

        let awakeTitle = store.keepAwake ? "防休眠 (已开 · \(store.keepAwakeBadge ?? "常亮"))" : "防休眠"
        let awakeRoot = NSMenuItem(title: awakeTitle, action: nil, keyEquivalent: "")
        let awakeSub = NSMenu()
        let durations: [(String, Int?, String)] = [
            ("常亮", nil, "常亮"),
            ("30 分钟", 1800, "30m"),
            ("1 小时", 3600, "1h"),
            ("2 小时", 7200, "2h"),
            ("4 小时", 14400, "4h")
        ]
        for (idx, d) in durations.enumerated() {
            let it = NSMenuItem(title: d.0, action: #selector(menuStartKeepAwake(_:)), keyEquivalent: "")
            it.target = self
            it.tag = idx
            awakeSub.addItem(it)
        }
        if store.keepAwake {
            awakeSub.addItem(.separator())
            let off = NSMenuItem(title: "关闭防休眠", action: #selector(menuStopKeepAwake), keyEquivalent: "")
            off.target = self
            awakeSub.addItem(off)
        }
        awakeRoot.submenu = awakeSub
        menu.addItem(awakeRoot)

        let dnsItem = NSMenuItem(title: "清 DNS 缓存", action: #selector(menuFlushDNS), keyEquivalent: "")
        dnsItem.target = self
        menu.addItem(dnsItem)

        let docItem = NSMenuItem(title: "运行自检 (doctor)", action: #selector(menuDoctor), keyEquivalent: "")
        docItem.target = self
        menu.addItem(docItem)

        let guardItem = NSMenuItem(
            title: "自动守护已勾选应用时区",
            action: #selector(menuToggleAutoGuard),
            keyEquivalent: ""
        )
        guardItem.target = self
        guardItem.state = autoGuardAITZ ? .on : .off
        menu.addItem(guardItem)

        let dockItem = NSMenuItem(
            title: hideDockIcon ? "显示程序坞 (Dock) 图标" : "隐藏程序坞 (Dock) 图标",
            action: #selector(menuToggleDockIcon),
            keyEquivalent: ""
        )
        dockItem.target = self
        menu.addItem(dockItem)

        let metricsRoot = NSMenuItem(title: "菜单栏指标显示", action: nil, keyEquivalent: "")
        let metricsSub = NSMenu()
        let metricToggles: [(String, Bool, Selector)] = [
            ("显示 CPU 占用", showBarCPU, #selector(menuToggleBarCPU)),
            ("显示内存占用", showBarMem, #selector(menuToggleBarMem)),
            ("显示磁盘占用", showBarDisk, #selector(menuToggleBarDisk)),
            ("显示实时网速", showBarNet, #selector(menuToggleBarNet))
        ]
        for (title, on, sel) in metricToggles {
            let it = NSMenuItem(title: title, action: sel, keyEquivalent: "")
            it.target = self
            it.state = on ? .on : .off
            metricsSub.addItem(it)
        }
        metricsSub.addItem(.separator())
        let oneLineItem = NSMenuItem(title: "单行清爽排版", action: #selector(menuSetOneLine), keyEquivalent: "")
        oneLineItem.target = self
        oneLineItem.state = !barTwoLine ? .on : .off
        metricsSub.addItem(oneLineItem)
        let twoLineItem = NSMenuItem(title: "双行紧凑排版 (推荐)", action: #selector(menuSetTwoLine), keyEquivalent: "")
        twoLineItem.target = self
        twoLineItem.state = barTwoLine ? .on : .off
        metricsSub.addItem(twoLineItem)
        if anyBarMetricEnabled {
            metricsSub.addItem(.separator())
            let clearItem = NSMenuItem(title: "全部关闭 (仅留图标 · 0唤醒)", action: #selector(menuClearBarMetrics), keyEquivalent: "")
            clearItem.target = self
            metricsSub.addItem(clearItem)
        }
        metricsRoot.submenu = metricsSub
        menu.addItem(metricsRoot)

        menu.addItem(.separator())

        let quitItem = NSMenuItem(title: "退出 PulseBar", action: #selector(menuQuit), keyEquivalent: "q")
        quitItem.target = self
        menu.addItem(quitItem)

        statusItem?.menu = menu
        statusItem?.button?.performClick(nil)
        statusItem?.menu = nil
    }

    @objc private func menuTogglePanel() { togglePanel() }
    @objc private func menuRefresh() { MonitorStore.shared.triggerRefresh() }
    @objc private func menuUpgrade() { MonitorStore.shared.performSelfUpgrade() }
    @objc private func menuCheckUpdate() { MonitorStore.shared.checkForUpdates(manual: true) }
    @objc private func menuFlushDNS() { MonitorStore.shared.flushDNS() }
    @objc private func menuDoctor() {
        if panel == nil || !(panel?.isVisible ?? false) {
            togglePanel()
        }
        MonitorStore.shared.runDoctorCheck()
    }
    @objc private func menuToggleAutoGuard() {
        autoGuardAITZ.toggle()
    }
    @objc private func menuToggleDockIcon() {
        let nextHide = !hideDockIcon
        hideDockIcon = nextHide
        NSApp.setActivationPolicy(nextHide ? .accessory : .regular)
        if !nextHide {
            NSApp.activate(ignoringOtherApps: true)
        }
    }
    @objc private func menuToggleBarCPU() { showBarCPU.toggle(); applyBarMetricChange() }
    @objc private func menuToggleBarMem() { showBarMem.toggle(); applyBarMetricChange() }
    @objc private func menuToggleBarDisk() { showBarDisk.toggle(); applyBarMetricChange() }
    @objc private func menuToggleBarNet() { showBarNet.toggle(); applyBarMetricChange() }
    @objc private func menuSetOneLine() { barTwoLine = false; refreshStatusItemBadge() }
    @objc private func menuSetTwoLine() { barTwoLine = true; refreshStatusItemBadge() }
    @objc private func menuClearBarMetrics() {
        showBarCPU = false; showBarMem = false; showBarDisk = false; showBarNet = false
        applyBarMetricChange()
    }
    private func applyBarMetricChange() {
        MonitorStore.shared.menuBarMetricsActive = anyBarMetricEnabled
        if anyBarMetricEnabled { MonitorStore.shared.reloadFiles() }
        refreshStatusItemBadge()
    }
    @objc private func menuStopKeepAwake() { MonitorStore.shared.stopKeepAwake() }
    @objc private func menuQuit() { NSApplication.shared.terminate(nil) }
    @objc private func menuStartKeepAwake(_ sender: NSMenuItem) {
        switch sender.tag {
        case 0: MonitorStore.shared.startKeepAwake(seconds: nil, label: "常亮")
        case 1: MonitorStore.shared.startKeepAwake(seconds: 1800, label: "30m")
        case 2: MonitorStore.shared.startKeepAwake(seconds: 3600, label: "1h")
        case 3: MonitorStore.shared.startKeepAwake(seconds: 7200, label: "2h")
        case 4: MonitorStore.shared.startKeepAwake(seconds: 14400, label: "4h")
        default: break
        }
    }

    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        if panel == nil || !(panel?.isVisible ?? false) {
            togglePanel()
        }
        return true
    }

    func applicationWillTerminate(_ notification: Notification) {
        hidePanel()
        if let hk = hotKeyRef {
            UnregisterEventHotKey(hk)
            hotKeyRef = nil
        }
        if let hh = hotKeyHandler {
            RemoveEventHandler(hh)
            hotKeyHandler = nil
        }
        MonitorStore.shared.cleanup()
    }

    private func registerGlobalHotKey() {
        var eventType = EventTypeSpec(eventClass: OSType(kEventClassKeyboard), eventKind: UInt32(kEventHotKeyPressed))
        let callback: EventHandlerUPP = { _, _, _ in
            DispatchQueue.main.async {
                AppDelegate.sharedDelegate?.togglePanel()
            }
            return noErr
        }
        InstallEventHandler(GetApplicationEventTarget(), callback, 1, &eventType, nil, &hotKeyHandler)
        let hotKeyID = EventHotKeyID(signature: OSType(0x4D555345), id: 1) // 'MUSE'
        RegisterEventHotKey(UInt32(kVK_ANSI_M), UInt32(cmdKey | shiftKey), hotKeyID, GetApplicationEventTarget(), 0, &hotKeyRef)
    }

    // Releasing contentViewController + panel + global click monitor on hide frees SwiftUI/Metal caches immediately (0% CPU when closed).
    func hidePanel() {
        if let mon = outsideClickMonitor {
            NSEvent.removeMonitor(mon)
            outsideClickMonitor = nil
        }
        guard let p = panel else { return }
        p.orderOut(nil)
        p.contentViewController = nil
        self.panel = nil
        // Ask Darwin libmalloc to return freed SwiftUI/AppKit pages back to the OS immediately.
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) {
            malloc_zone_pressure_relief(nil, 0)
        }
    }

    func togglePanel() {
        if let p = panel, p.isVisible {
            hidePanel()
            return
        }
        let view = PopoverView(store: MonitorStore.shared) { [weak self] in
            self?.hidePanel()
        }
        let hostingView = FirstMouseHostingView(rootView: view)
        hostingView.wantsLayer = true
        hostingView.layer?.backgroundColor = NSColor.clear.cgColor
        hostingView.layer?.cornerRadius = DS.Radius.panel
        hostingView.layer?.cornerCurve = .continuous
        hostingView.layer?.masksToBounds = true
        let vc = NSViewController()
        vc.view = hostingView

        let p = FloatingPanel(
            contentRect: NSRect(x: 0, y: 0, width: 400, height: 600),
            styleMask: [.borderless, .nonactivatingPanel, .fullSizeContentView],
            backing: .buffered,
            defer: false
        )
        p.onDismiss = { [weak self] in self?.hidePanel() }
        p.contentViewController = vc
        p.isOpaque = false
        p.backgroundColor = .clear
        p.hasShadow = true
        p.isMovableByWindowBackground = false
        p.level = .floating
        p.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
        if let screen = NSScreen.main {
            let sf = screen.visibleFrame
            p.setFrameOrigin(NSPoint(x: sf.maxX - 420, y: sf.maxY - 620))
        }
        p.makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps: true)
        self.panel = p

        // Dismiss immediately when user clicks anywhere outside the panel (removed on hide -> 0 background cost)
        outsideClickMonitor = NSEvent.addGlobalMonitorForEvents(matching: [.leftMouseDown, .rightMouseDown]) { [weak self] _ in
            guard let self, let p = self.panel, p.isVisible else { return }
            let loc = NSEvent.mouseLocation
            if p.frame.contains(loc) { return }
            if let btn = self.statusItem?.button, let bw = btn.window {
                let btnRect = bw.convertToScreen(btn.convert(btn.bounds, to: nil))
                if btnRect.contains(loc) { return }
            }
            self.hidePanel()
        }
    }
}
