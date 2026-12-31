import SwiftUI
import AppKit
import Observation
import ServiceManagement
import Carbon

// MARK: - Single-Binary Entry Point (Headless CLI before AppKit, or Native Menu Bar GUI)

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

enum AppAppearance: String, CaseIterable, Identifiable {
    case system
    case light
    case dark

    var id: String { rawValue }

    var nsAppearance: NSAppearance? {
        switch self {
        case .system: return nil
        case .light: return NSAppearance(named: .aqua)
        case .dark: return NSAppearance(named: .darkAqua)
        }
    }
}

enum HotKeyPreset: String, CaseIterable, Identifiable {
    case cmdShiftM = "cmd_shift_m"
    case optSpace = "opt_space"
    case ctrlOptM = "ctrl_opt_m"
    case off = "off"

    var id: String { rawValue }

    var label: String {
        switch self {
        case .cmdShiftM: return "⌘⇧M"
        case .optSpace: return "⌥Space"
        case .ctrlOptM: return "⌃⌥M"
        case .off: return L("关", "Off")
        }
    }

    var keyCodeAndMods: (UInt32, UInt32)? {
        switch self {
        case .cmdShiftM: return (UInt32(kVK_ANSI_M), UInt32(cmdKey | shiftKey))
        case .optSpace: return (UInt32(kVK_Space), UInt32(optionKey))
        case .ctrlOptM: return (UInt32(kVK_ANSI_M), UInt32(controlKey | optionKey))
        case .off: return nil
        }
    }
}

enum WorkerIPC {
    static let togglePanel = "dev.gaecoli.pulsebar.togglePanel"
    static let toggleQuick = "dev.gaecoli.pulsebar.toggleQuick"
    static let toggleFinder = "dev.gaecoli.pulsebar.toggleFinder"
    static let prefsChanged = "dev.gaecoli.pulsebar.prefsChanged"
    static let keepAwakeCmd = "dev.gaecoli.pulsebar.keepAwakeCmd"
    static let keepAwakeState = "dev.gaecoli.pulsebar.keepAwakeState"
    static let launchAtLoginCmd = "dev.gaecoli.pulsebar.launchAtLoginCmd"
    static let quitAll = "dev.gaecoli.pulsebar.quit"

    static let isWorkerMode: Bool = {
        let args = CommandLine.arguments
        return args.contains("--ui-panel")
            || args.contains("--ui-quick")
            || args.contains("--ui-finder")
            || args.contains("--ui-guard")
    }()

    static func syncDefaults() {
        CFPreferencesAppSynchronize(kCFPreferencesCurrentApplication)
    }

    static func post(_ name: String) {
        syncDefaults()
        let center = CFNotificationCenterGetDarwinNotifyCenter()
        CFNotificationCenterPostNotification(center, CFNotificationName(name as CFString), nil, nil, true)
    }

    static func observe(_ name: String, observer: UnsafeRawPointer, callback: @escaping CFNotificationCallback) {
        let center = CFNotificationCenterGetDarwinNotifyCenter()
        CFNotificationCenterAddObserver(center, observer, callback, name as CFString, nil, .deliverImmediately)
    }
}

@Observable
final class MenuBarPreferences {
    static let shared = MenuBarPreferences()

    private static let hideDockKey = "PulseBarHideDockIcon"
    private static let autoGuardAIKey = "PulseBarAutoGuardAITZ"
    private static let appearanceKey = "PulseBarAppearance"
    private static let hotKeyPresetKey = "PulseBarHotKeyPreset"
    private static let mbAIUSDKey = "PulseBarMenuShowAIUSD"
    private static let mbCPUKey = "PulseBarMenuShowCPU"
    private static let mbMemKey = "PulseBarMenuShowMem"
    private static let mbDiskKey = "PulseBarMenuShowDisk"
    private static let mbNetKey = "PulseBarMenuShowNet"
    private static let mbBatteryKey = "PulseBarMenuShowBattery"
    private static let mbTwoLineKey = "PulseBarMenuTwoLine"
    private static let alertsEnabledKey = "PulseBarThresholdAlertsEnabled"
    private static let cpuAlertKey = "PulseBarCPUAlertThreshold"
    private static let memAlertKey = "PulseBarMemAlertThreshold"
    private static let diskFreeAlertKey = "PulseBarDiskFreeAlertGB"
    private static let batteryAlertKey = "PulseBarBatteryAlertPct"
    private static let aiBudgetKey = "PulseBarAIDailyBudgetUSD"

    var language: AppLanguage = Lang.current {
        didSet {
            Lang.set(language)
            if WorkerIPC.isWorkerMode { WorkerIPC.post(WorkerIPC.prefsChanged) }
            AppDelegate.sharedDelegate?.refreshStatusItemBadge()
        }
    }

    var appearance: AppAppearance = AppAppearance(rawValue: UserDefaults.standard.string(forKey: appearanceKey) ?? "system") ?? .system {
        didSet {
            UserDefaults.standard.set(appearance.rawValue, forKey: Self.appearanceKey)
            NSApp.appearance = appearance.nsAppearance
        }
    }

    func applyPreset(_ preset: String) {
        switch preset {
        case "minimal":
            showBarCPU = false; showBarMem = false; showBarDisk = false; showBarNet = false; showBarBattery = false
        case "dev":
            showBarCPU = true; showBarMem = true; showBarDisk = false; showBarNet = true; showBarBattery = false; barTwoLine = true
        case "battery":
            showBarCPU = true; showBarMem = false; showBarDisk = false; showBarNet = false; showBarBattery = true; barTwoLine = false
        default:
            break
        }
    }

    var launchAtLogin: Bool = (SMAppService.mainApp.status == .enabled) {
        didSet {
            if WorkerIPC.isWorkerMode {
                UserDefaults.standard.set(launchAtLogin, forKey: "PulseBarWantLaunchAtLogin")
                WorkerIPC.post(WorkerIPC.launchAtLoginCmd)
                return
            }
            do {
                if launchAtLogin {
                    try SMAppService.mainApp.register()
                } else {
                    try SMAppService.mainApp.unregister()
                }
            } catch {
                // Keep UI state synced with real system LoginItem state
                let actual = (SMAppService.mainApp.status == .enabled)
                if launchAtLogin != actual { launchAtLogin = actual }
            }
        }
    }

    var hideDockIcon: Bool = {
        if UserDefaults.standard.object(forKey: hideDockKey) == nil { return true }
        return UserDefaults.standard.bool(forKey: hideDockKey)
    }() {
        didSet {
            UserDefaults.standard.set(hideDockIcon, forKey: Self.hideDockKey)
            if WorkerIPC.isWorkerMode {
                WorkerIPC.post(WorkerIPC.prefsChanged)
                return
            }
            NSApp.setActivationPolicy(hideDockIcon ? .accessory : .regular)
            if !hideDockIcon {
                NSApp.activate(ignoringOtherApps: true)
            }
        }
    }

    var autoGuardAITZ: Bool = {
        if UserDefaults.standard.object(forKey: autoGuardAIKey) == nil { return true }
        return UserDefaults.standard.bool(forKey: autoGuardAIKey)
    }() {
        didSet {
            UserDefaults.standard.set(autoGuardAITZ, forKey: Self.autoGuardAIKey)
        }
    }

    var showBarCPU: Bool = UserDefaults.standard.bool(forKey: mbCPUKey) {
        didSet {
            UserDefaults.standard.set(showBarCPU, forKey: Self.mbCPUKey)
            notifyBarChanged()
        }
    }

    var showBarMem: Bool = UserDefaults.standard.bool(forKey: mbMemKey) {
        didSet {
            UserDefaults.standard.set(showBarMem, forKey: Self.mbMemKey)
            notifyBarChanged()
        }
    }

    var showBarDisk: Bool = UserDefaults.standard.bool(forKey: mbDiskKey) {
        didSet {
            UserDefaults.standard.set(showBarDisk, forKey: Self.mbDiskKey)
            notifyBarChanged()
        }
    }

    var showBarNet: Bool = UserDefaults.standard.bool(forKey: mbNetKey) {
        didSet {
            UserDefaults.standard.set(showBarNet, forKey: Self.mbNetKey)
            notifyBarChanged()
        }
    }

    var showBarBattery: Bool = UserDefaults.standard.bool(forKey: mbBatteryKey) {
        didSet {
            UserDefaults.standard.set(showBarBattery, forKey: Self.mbBatteryKey)
            notifyBarChanged()
        }
    }

    var showBarAIUSD: Bool = UserDefaults.standard.bool(forKey: mbAIUSDKey) {
        didSet {
            UserDefaults.standard.set(showBarAIUSD, forKey: Self.mbAIUSDKey)
            notifyBarChanged()
        }
    }

    var hotKeyPreset: HotKeyPreset = HotKeyPreset(rawValue: UserDefaults.standard.string(forKey: hotKeyPresetKey) ?? HotKeyPreset.cmdShiftM.rawValue) ?? .cmdShiftM {
        didSet {
            UserDefaults.standard.set(hotKeyPreset.rawValue, forKey: Self.hotKeyPresetKey)
            if WorkerIPC.isWorkerMode {
                WorkerIPC.post(WorkerIPC.prefsChanged)
            } else {
                AppDelegate.sharedDelegate?.reregisterGlobalHotKey()
            }
        }
    }

    var thresholdAlertsEnabled: Bool = {
        if UserDefaults.standard.object(forKey: alertsEnabledKey) == nil { return true }
        return UserDefaults.standard.bool(forKey: alertsEnabledKey)
    }() {
        didSet { UserDefaults.standard.set(thresholdAlertsEnabled, forKey: Self.alertsEnabledKey) }
    }

    var cpuAlertThreshold: Double = {
        let v = UserDefaults.standard.double(forKey: cpuAlertKey)
        return v > 0 ? v : 90
    }() {
        didSet { UserDefaults.standard.set(cpuAlertThreshold, forKey: Self.cpuAlertKey) }
    }

    var memAlertThreshold: Double = {
        let v = UserDefaults.standard.double(forKey: memAlertKey)
        return v > 0 ? v : 90
    }() {
        didSet { UserDefaults.standard.set(memAlertThreshold, forKey: Self.memAlertKey) }
    }

    var diskFreeAlertGB: Double = {
        let v = UserDefaults.standard.double(forKey: diskFreeAlertKey)
        return v > 0 ? v : 15
    }() {
        didSet { UserDefaults.standard.set(diskFreeAlertGB, forKey: Self.diskFreeAlertKey) }
    }

    var batteryAlertPct: Int = {
        let v = UserDefaults.standard.integer(forKey: batteryAlertKey)
        return v > 0 ? v : 15
    }() {
        didSet { UserDefaults.standard.set(batteryAlertPct, forKey: Self.batteryAlertKey) }
    }

    var aiDailyBudgetUSD: Double = UserDefaults.standard.double(forKey: aiBudgetKey) {
        didSet { UserDefaults.standard.set(aiDailyBudgetUSD, forKey: Self.aiBudgetKey) }
    }

    var barTwoLine: Bool = {
        if UserDefaults.standard.object(forKey: mbTwoLineKey) == nil { return true }
        return UserDefaults.standard.bool(forKey: mbTwoLineKey)
    }() {
        didSet {
            UserDefaults.standard.set(barTwoLine, forKey: Self.mbTwoLineKey)
            if WorkerIPC.isWorkerMode { WorkerIPC.post(WorkerIPC.prefsChanged) }
            AppDelegate.sharedDelegate?.refreshStatusItemBadge()
        }
    }

    var anyBarMetricEnabled: Bool {
        showBarCPU || showBarMem || showBarDisk || showBarNet || showBarBattery || showBarAIUSD
    }

    private func notifyBarChanged() {
        if WorkerIPC.isWorkerMode {
            WorkerIPC.post(WorkerIPC.prefsChanged)
            return
        }
        MonitorStore.shared.menuBarMetricsActive = anyBarMetricEnabled
        if anyBarMetricEnabled {
            MonitorStore.shared.reloadFiles()
        }
        AppDelegate.sharedDelegate?.refreshStatusItemBadge()
    }
}

@main
enum PulseBarEntry {
    // Keep strong reference to active delegate across pure-AppKit runloop (avoids booting SwiftUI.App scene graph at idle launch!)
    private static var retainedDelegate: NSApplicationDelegate?

    static func main() {
        // 1. Zero-AppKit Headless CLI (`pulsebar status | doctor | ai | purge | ...`) in ~6ms!
        if HeadlessCLI.runIfRequested(args: CommandLine.arguments) {
            return
        }
        let app = NSApplication.shared
        // 2. Single-Binary Self-Spawn:
        //    - Default launch: pure-AppKit `HostAppDelegate` (~11 MB Footprint / ~42 MB RSS, never touches SwiftUI)
        //    - `--ui-*` worker: `AppDelegate` renders SwiftUI panels and exits 15s after close (exact same binary & CDHash -> 100% TCC inheritance!)
        let delegate: NSApplicationDelegate = WorkerIPC.isWorkerMode ? AppDelegate() : HostAppDelegate()
        retainedDelegate = delegate
        app.delegate = delegate
        app.run()
    }
}

final class FirstMouseHostingView<Content: View>: NSHostingView<Content> {
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
    override var mouseDownCanMoveWindow: Bool { false }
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
    private var quickPanel: FloatingPanel?
    private var finderPanel: FloatingPanel?
    private var outsideClickMonitor: Any?
    private var hotKeyRef: EventHotKeyRef?
    private var hotKeyHandler: EventHandlerRef?
    private var idleExitWorkItem: DispatchWorkItem?
    private let idleExitDelay: TimeInterval = 15.0
    private var lastAutoRelaunchAt: [String: Date] = [:]
    static weak var sharedDelegate: AppDelegate?

    private var prefs: MenuBarPreferences { MenuBarPreferences.shared }

    func applicationDidFinishLaunching(_ notification: Notification) {
        AppDelegate.sharedDelegate = self
        NSApp.appearance = prefs.appearance.nsAppearance

        if WorkerIPC.isWorkerMode {
            NSApp.setActivationPolicy(.accessory)
            registerWorkerIPC()
            let args = CommandLine.arguments
            if let idx = args.firstIndex(of: "--ui-guard"), idx + 3 < args.count {
                let opt = MonitorStore.AIAppOption(id: args[idx + 1], name: args[idx + 3], bundleID: args[idx + 1], appPath: args[idx + 2])
                MonitorStore.shared.launchIsolatedApp(opt)
                DispatchQueue.main.asyncAfter(deadline: .now() + 4.0) {
                    MonitorStore.shared.cleanup()
                    NSApp.terminate(nil)
                }
                return
            }
            if args.contains("--ui-quick") {
                toggleQuickMenu()
            } else if args.contains("--ui-finder") {
                toggleMenuBarFinder()
            } else {
                togglePanel()
            }
            return
        }

        NSApp.setActivationPolicy(prefs.hideDockIcon ? .accessory : .regular)
        setupStatusItem()
        registerGlobalHotKey()
        registerAIAppLaunchGuardian()
        // Only wake MonitorStore at boot if live menu-bar metrics are active; otherwise keep idle Real Memory minimal!
        if prefs.anyBarMetricEnabled {
            let store = MonitorStore.shared
            store.menuBarMetricsActive = true
            store.reloadFiles()
        } else {
            // Schedule lightweight background update check after 60s without touching SwiftUI or CFNetwork
            DispatchQueue.global(qos: .utility).asyncAfter(deadline: .now() + 60) {
                MonitorStore.shared.checkForUpdates(manual: false)
            }
        }
        if CommandLine.arguments.contains("--preview") {
            togglePanel()
        } else if CommandLine.arguments.contains("--quick-preview") {
            toggleQuickMenu()
        }
    }

    private func registerWorkerIPC() {
        let ptr = Unmanaged.passUnretained(self).toOpaque()
        WorkerIPC.observe(WorkerIPC.togglePanel, observer: ptr) { _, observer, _, _, _ in
            guard let observer else { return }
            let me = Unmanaged<AppDelegate>.fromOpaque(observer).takeUnretainedValue()
            DispatchQueue.main.async {
                WorkerIPC.syncDefaults()
                me.togglePanel()
            }
        }
        WorkerIPC.observe(WorkerIPC.toggleQuick, observer: ptr) { _, observer, _, _, _ in
            guard let observer else { return }
            let me = Unmanaged<AppDelegate>.fromOpaque(observer).takeUnretainedValue()
            DispatchQueue.main.async {
                WorkerIPC.syncDefaults()
                me.toggleQuickMenu()
            }
        }
        WorkerIPC.observe(WorkerIPC.toggleFinder, observer: ptr) { _, observer, _, _, _ in
            guard let observer else { return }
            let me = Unmanaged<AppDelegate>.fromOpaque(observer).takeUnretainedValue()
            DispatchQueue.main.async {
                WorkerIPC.syncDefaults()
                me.toggleMenuBarFinder()
            }
        }
        WorkerIPC.observe(WorkerIPC.keepAwakeState, observer: ptr) { _, _, _, _, _ in
            DispatchQueue.main.async {
                WorkerIPC.syncDefaults()
                if MonitorStore.isInitialized {
                    MonitorStore.shared.syncKeepAwakeFromHost()
                }
            }
        }
        WorkerIPC.observe(WorkerIPC.quitAll, observer: ptr) { _, _, _, _, _ in
            DispatchQueue.main.async {
                NSApp.terminate(nil)
            }
        }
    }

    private func savedAnchorRect() -> NSRect? {
        let d = UserDefaults.standard
        let w = d.double(forKey: "PulseBarAnchorW")
        let h = d.double(forKey: "PulseBarAnchorH")
        guard w > 0, h > 0 else { return nil }
        return NSRect(x: d.double(forKey: "PulseBarAnchorX"), y: d.double(forKey: "PulseBarAnchorY"), width: w, height: h)
    }

    private func cancelIdleExit() {
        idleExitWorkItem?.cancel()
        idleExitWorkItem = nil
    }

    private func scheduleIdleExitIfNeeded() {
        guard WorkerIPC.isWorkerMode else { return }
        guard panel == nil && quickPanel == nil && finderPanel == nil else {
            cancelIdleExit()
            return
        }
        cancelIdleExit()
        let item = DispatchWorkItem { [weak self] in
            guard let self else { return }
            guard self.panel == nil && self.quickPanel == nil && self.finderPanel == nil else { return }
            if MonitorStore.isInitialized && MonitorStore.shared.isBusyWithBackgroundWork {
                self.scheduleIdleExitIfNeeded()
                return
            }
            if MonitorStore.isInitialized {
                MonitorStore.shared.cleanup()
            }
            NSApp.terminate(nil)
        }
        idleExitWorkItem = item
        DispatchQueue.main.asyncAfter(deadline: .now() + idleExitDelay, execute: item)
    }

    func quitEntireApp() {
        if WorkerIPC.isWorkerMode {
            WorkerIPC.post(WorkerIPC.quitAll)
        }
        NSApp.terminate(nil)
    }

    private func registerAIAppLaunchGuardian() {
        NSWorkspace.shared.notificationCenter.addObserver(
            self,
            selector: #selector(handleWorkspaceAppLaunched(_:)),
            name: NSWorkspace.didLaunchApplicationNotification,
            object: nil
        )
    }

    @objc private func handleWorkspaceAppLaunched(_ note: Notification) {
        guard prefs.autoGuardAITZ,
              let app = note.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication,
              let bid = app.bundleIdentifier,
              MonitorStore.shared.isAppAutoGuarded(bid),
              let appURL = app.bundleURL else { return }

        if let last = lastAutoRelaunchAt[bid], Date().timeIntervalSince(last) < 12 {
            return
        }

        let pid = app.processIdentifier
        let store = MonitorStore.shared
        let expectedTZ = store.currentAITZ.tz
        let appName = app.localizedName ?? bid

        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            guard let self else { return }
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
            btn.toolTip = "PulseBar · 左键面板 · 右键设置 · ⌥常亮 · ⌘清DNS · ⌘⇧M"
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

    private func renderMenuBarCompositeImage(hasUpdate: Bool, cpuPct: Double, memPct: Double, diskPct: Double, batteryPct: Int, aiTodayUSD: Double, netRxKBps: Double, netTxKBps: Double) -> NSImage {
        let eagle = makeEagleMenuBarIcon()
        let eagleW: CGFloat = 18
        let barH: CGFloat = 22

        guard prefs.anyBarMetricEnabled else {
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

        var sys: [(short: String, full: String, val: String)] = []
        if prefs.showBarCPU { sys.append(("C", "CPU", String(format: "%.0f%%", cpuPct))) }
        if prefs.showBarMem { sys.append(("M", "MEM", String(format: "%.0f%%", memPct))) }
        if prefs.showBarDisk { sys.append(("D", "SSD", String(format: "%.0f%%", diskPct))) }
        if prefs.showBarBattery && batteryPct >= 0 { sys.append(("B", "BAT", "\(batteryPct)%")) }
        if prefs.showBarAIUSD { sys.append(("A", "AI", String(format: "$%.2f", aiTodayUSD))) }
        let rxVal = fmtBarSpeed(netRxKBps)
        let txVal = fmtBarSpeed(netTxKBps)

        let startX: CGFloat = eagleW + (hasUpdate ? 6 : 2.5)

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

        if !prefs.barTwoLine {
            let f = NSFont.monospacedDigitSystemFont(ofSize: 10.5, weight: .medium)
            var parts: [String] = sys.map { "\($0.full) \($0.val)" }
            if prefs.showBarNet { parts.append("↓\(rxVal) ↑\(txVal)") }
            let text = parts.joined(separator: " · ")
            let textW = measure(text, f)
            let totalW = startX + textW + 1
            let img = NSImage(size: NSSize(width: totalW, height: barH), flipped: false) { _ in
                eagle.draw(in: NSRect(x: 0, y: 2.5, width: eagleW, height: eagleW))
                if hasUpdate {
                    NSColor.black.setFill()
                    NSBezierPath(ovalIn: NSRect(x: eagleW + 1, y: 13.5, width: 3.5, height: 3.5)).fill()
                }
                drawText(text, f, x: startX, y: 5.0)
                return true
            }
            img.isTemplate = true
            return img
        }

        let fLbl = NSFont.systemFont(ofSize: 7.8, weight: .bold)
        let fVal = NSFont.monospacedDigitSystemFont(ofSize: 9.4, weight: .bold)
        let fNet = NSFont.monospacedDigitSystemFont(ofSize: 8.0, weight: .semibold)
        let colGap: CGFloat = 4.0

        struct ColSpec {
            let width: CGFloat
            let draw: (CGFloat) -> Void
        }
        var cols: [ColSpec] = []

        for item in sys {
            let lblW = measure(item.full, fLbl)
            let valW = measure(item.val, fVal)
            let cw = ceil(max(lblW, max(measure("99%", fVal), valW)))
            cols.append(ColSpec(width: cw) { ox in
                drawText(item.full, fLbl, x: ox + floor((cw - lblW) * 2.0) / 2.0, y: 12.0, alpha: 0.92)
                drawText(item.val, fVal, x: ox + floor((cw - valW) * 2.0) / 2.0, y: 1.0, alpha: 1.0)
            })
        }

        if prefs.showBarNet {
            let arrowW = measure("↓", fNet)
            let speedW = max(measure("999K", fNet), max(measure(rxVal, fNet), measure(txVal, fNet)))
            let cw = ceil(arrowW + 1.5 + speedW)
            cols.append(ColSpec(width: cw) { ox in
                drawText("↓", fNet, x: ox, y: 11.5, alpha: 0.86)
                drawText(rxVal, fNet, x: ox + cw - measure(rxVal, fNet), y: 11.5)
                drawText("↑", fNet, x: ox, y: 1.5, alpha: 0.86)
                drawText(txVal, fNet, x: ox + cw - measure(txVal, fNet), y: 1.5)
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
        let hkHint = prefs.hotKeyPreset == .off ? "" : " · \(prefs.hotKeyPreset.label)"
        // Fast idle path: if no menu-bar metrics are enabled and MonitorStore hasn't been touched yet, stay 100% pure AppKit!
        if !prefs.anyBarMetricEnabled && !MonitorStore.isInitialized {
            btn.toolTip = L("PulseBar · 左键面板 · 右键设置 · ⌥常亮 · ⌘清DNS\(hkHint)", "PulseBar · Left: Panel · Right: Settings · ⌥ Awake · ⌘ DNS\(hkHint)")
            btn.attributedTitle = NSAttributedString(string: "")
            btn.image = makeEagleMenuBarIcon()
            return
        }
        let store = MonitorStore.shared
        store.menuBarMetricsActive = prefs.anyBarMetricEnabled

        if store.hasUpdate, let latest = store.latestVersion {
            btn.toolTip = L("PulseBar · 新版本 v\(latest) 可升级", "PulseBar · Update v\(latest) available")
        } else {
            btn.toolTip = L("PulseBar · 左键面板 · 右键设置 · ⌥常亮 · ⌘清DNS\(hkHint)", "PulseBar · Left: Panel · Right: Settings · ⌥ Awake · ⌘ DNS\(hkHint)")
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
            batteryPct: store.hostBatteryPct,
            aiTodayUSD: store.live?.costToday.todayUSD ?? 0,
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
            toggleQuickMenu()
        } else if event.modifierFlags.contains(.option) {
            let store = MonitorStore.shared
            if store.keepAwake {
                store.stopKeepAwake()
            } else {
                store.startKeepAwake(seconds: nil, label: "常亮")
            }
            refreshStatusItemBadge()
        } else if event.modifierFlags.contains(.command) {
            MonitorStore.shared.flushDNS()
        } else {
            togglePanel()
        }
    }

    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        if panel == nil || !(panel?.isVisible ?? false) {
            togglePanel()
        }
        return true
    }

    func applicationWillTerminate(_ notification: Notification) {
        cancelIdleExit()
        hideFinderPanel()
        hideQuickMenu()
        hidePanel()
        if let hk = hotKeyRef {
            UnregisterEventHotKey(hk)
            hotKeyRef = nil
        }
        if let hh = hotKeyHandler {
            RemoveEventHandler(hh)
            hotKeyHandler = nil
        }
        CFNotificationCenterRemoveEveryObserver(CFNotificationCenterGetDarwinNotifyCenter(), Unmanaged.passUnretained(self).toOpaque())
        if MonitorStore.isInitialized {
            MonitorStore.shared.cleanup()
        }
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
        reregisterGlobalHotKey()
    }

    func reregisterGlobalHotKey() {
        if let hk = hotKeyRef {
            UnregisterEventHotKey(hk)
            hotKeyRef = nil
        }
        guard let (code, mods) = prefs.hotKeyPreset.keyCodeAndMods else { return }
        let hotKeyID = EventHotKeyID(signature: OSType(0x4D555345), id: 1)
        RegisterEventHotKey(code, mods, hotKeyID, GetApplicationEventTarget(), 0, &hotKeyRef)
    }

    private static let systemAlertOwners: Set<String> = [
        "UserNotificationCenter",
        "CoreServicesUIAgent",
        "SecurityAgent",
        "universalAccessAuthWarn",
        "NotificationCenter"
    ]

    // Detect clicks on macOS system permission/TCC dialogs (e.g. Bluetooth / Local Network Allow)
    // so approving a system prompt keeps the PulseBar panel open instead of dismissing it.
    private func isClickInSystemPermissionDialog(_ appKitPoint: NSPoint) -> Bool {
        let primaryMaxY = NSScreen.screens.first?.frame.maxY ?? (NSScreen.main?.frame.maxY ?? 0)
        guard primaryMaxY > 0 else { return false }
        let cgPt = CGPoint(x: appKitPoint.x, y: primaryMaxY - appKitPoint.y)
        guard let list = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID) as? [[String: Any]] else {
            return false
        }
        for info in list {
            guard let boundsDict = info[kCGWindowBounds as String] as? NSDictionary,
                  let rect = CGRect(dictionaryRepresentation: boundsDict),
                  rect.contains(cgPt) else { continue }
            if let owner = info[kCGWindowOwnerName as String] as? String {
                return Self.systemAlertOwners.contains(owner)
            }
            return false
        }
        return false
    }

    private func installOutsideClickMonitor() {
        if let mon = outsideClickMonitor {
            NSEvent.removeMonitor(mon)
            outsideClickMonitor = nil
        }
        guard (panel?.isVisible ?? false) || (quickPanel?.isVisible ?? false) || (finderPanel?.isVisible ?? false) else { return }
        outsideClickMonitor = NSEvent.addGlobalMonitorForEvents(matching: [.leftMouseDown, .rightMouseDown]) { [weak self] _ in
            guard let self else { return }
            let loc = NSEvent.mouseLocation
            if let btn = self.statusItem?.button, let bw = btn.window {
                let btnRect = bw.convertToScreen(btn.convert(btn.bounds, to: nil))
                if btnRect.contains(loc) { return }
            } else if WorkerIPC.isWorkerMode, let anchor = self.savedAnchorRect(), anchor.insetBy(dx: -4, dy: -4).contains(loc) {
                return
            }
            if let qp = self.quickPanel, qp.isVisible, qp.frame.contains(loc) { return }
            if let fp = self.finderPanel, fp.isVisible, fp.frame.contains(loc) { return }
            if let mp = self.panel, mp.isVisible, mp.frame.contains(loc) { return }
            if self.isClickInSystemPermissionDialog(loc) {
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.18) { [weak self] in
                    guard let self, let mp = self.panel, mp.isVisible else { return }
                    mp.makeKeyAndOrderFront(nil)
                    if MonitorStore.shared.selectedTab == .devices {
                        HardwareController.shared.refreshOnOpen()
                    }
                }
                return
            }
            self.hideFinderPanel()
            self.hideQuickMenu()
            if !MonitorStore.shared.pinWindow {
                self.hidePanel()
            }
        }
    }

    func hideFinderPanel() {
        guard let fp = finderPanel else { return }
        fp.orderOut(nil)
        fp.contentViewController = nil
        self.finderPanel = nil
        installOutsideClickMonitor()
        scheduleIdleExitIfNeeded()
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.25) {
            malloc_zone_pressure_relief(nil, 0)
        }
    }

    func toggleMenuBarFinder() {
        if let fp = finderPanel, fp.isVisible {
            hideFinderPanel()
            return
        }
        cancelIdleExit()
        hideQuickMenu()
        hidePanel()
        let view = MenuBarFinderView(onClose: { [weak self] in self?.hideFinderPanel() })
        let hosting = FirstMouseHostingView(rootView: view)
        hosting.wantsLayer = true
        hosting.layer?.backgroundColor = NSColor.clear.cgColor
        hosting.layer?.cornerRadius = 16
        hosting.layer?.cornerCurve = .continuous
        hosting.layer?.masksToBounds = true
        let vc = NSViewController()
        vc.view = hosting

        let w: CGFloat = 320
        let h: CGFloat = 420
        let fp = FloatingPanel(
            contentRect: NSRect(x: 0, y: 0, width: w, height: h),
            styleMask: [.borderless, .nonactivatingPanel, .fullSizeContentView],
            backing: .buffered,
            defer: false
        )
        fp.onDismiss = { [weak self] in self?.hideFinderPanel() }
        fp.contentViewController = vc
        fp.isOpaque = false
        fp.backgroundColor = .clear
        fp.hasShadow = true
        fp.level = .floating
        fp.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
        if let sf = NSScreen.main?.visibleFrame {
            fp.setFrameOrigin(NSPoint(x: sf.midX - w / 2, y: sf.maxY - h - 24))
        }
        fp.makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps: true)
        self.finderPanel = fp
        installOutsideClickMonitor()
    }

    func hideQuickMenu() {
        guard let qp = quickPanel else { return }
        qp.orderOut(nil)
        qp.contentViewController = nil
        self.quickPanel = nil
        installOutsideClickMonitor()
        scheduleIdleExitIfNeeded()
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.25) {
            malloc_zone_pressure_relief(nil, 0)
        }
    }

    func toggleQuickMenu() {
        if let qp = quickPanel, qp.isVisible {
            hideQuickMenu()
            return
        }
        cancelIdleExit()
        hidePanel()
        prefs.launchAtLogin = (SMAppService.mainApp.status == .enabled)

        let view = QuickMenuView(
            store: MonitorStore.shared,
            prefs: prefs,
            onOpenMain: { [weak self] in self?.togglePanel() },
            onOpenMaintenance: { [weak self] in
                MonitorStore.shared.openMaintenanceTab()
                self?.togglePanel()
            },
            onClose: { [weak self] in self?.hideQuickMenu() }
        )
        let hostingView = FirstMouseHostingView(rootView: view)
        hostingView.wantsLayer = true
        hostingView.layer?.backgroundColor = NSColor.clear.cgColor
        hostingView.layer?.cornerRadius = 16
        hostingView.layer?.cornerCurve = .continuous
        hostingView.layer?.masksToBounds = true
        let vc = NSViewController()
        vc.view = hostingView

        let size = hostingView.fittingSize
        let w: CGFloat = 276
        let h: CGFloat = max(230, size.height)

        let qp = FloatingPanel(
            contentRect: NSRect(x: 0, y: 0, width: w, height: h),
            styleMask: [.borderless, .nonactivatingPanel, .fullSizeContentView],
            backing: .buffered,
            defer: false
        )
        qp.onDismiss = { [weak self] in self?.hideQuickMenu() }
        qp.contentViewController = vc
        qp.isOpaque = false
        qp.backgroundColor = .clear
        qp.hasShadow = true
        qp.level = .popUpMenu
        qp.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]

        if let btn = statusItem?.button, let bw = btn.window, let screen = bw.screen ?? NSScreen.main {
            let btnRect = bw.convertToScreen(btn.convert(btn.bounds, to: nil))
            let sf = screen.visibleFrame
            let x = min(max(btnRect.midX - w / 2, sf.minX + 8), sf.maxX - w - 8)
            let y = btnRect.minY - h - 6
            qp.setFrameOrigin(NSPoint(x: x, y: y))
        } else if let anchor = savedAnchorRect(),
                  let screen = NSScreen.screens.first(where: { $0.frame.contains(NSPoint(x: anchor.midX, y: anchor.midY)) }) ?? NSScreen.main {
            let sf = screen.visibleFrame
            let x = min(max(anchor.midX - w / 2, sf.minX + 8), sf.maxX - w - 8)
            let y = anchor.minY - h - 6
            qp.setFrameOrigin(NSPoint(x: x, y: y))
        } else if let screen = NSScreen.main {
            let sf = screen.visibleFrame
            qp.setFrameOrigin(NSPoint(x: sf.maxX - w - 16, y: sf.maxY - h - 10))
        }

        qp.makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps: true)
        self.quickPanel = qp
        installOutsideClickMonitor()
    }

    func hidePanel() {
        guard let p = panel else { return }
        p.orderOut(nil)
        p.contentViewController = nil
        self.panel = nil
        installOutsideClickMonitor()
        scheduleIdleExitIfNeeded()
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) {
            malloc_zone_pressure_relief(nil, 0)
        }
    }

    func togglePanel() {
        if let p = panel, p.isVisible {
            hidePanel()
            return
        }
        cancelIdleExit()
        hideQuickMenu()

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

        let screen = statusItem?.button?.window?.screen ?? NSScreen.main
        let sf = screen?.visibleFrame ?? NSRect(x: 0, y: 0, width: 1280, height: 800)
        let panelW: CGFloat = min(DS.Size.panelWidth, max(620, sf.width - 40))
        let panelH: CGFloat = min(DS.Size.panelHeight, max(480, sf.height - 60))

        let p = FloatingPanel(
            contentRect: NSRect(x: 0, y: 0, width: panelW, height: panelH),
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

        // Center on screen (Mole desktop feel) and freely draggable anywhere
        let cx = sf.minX + floor((sf.width - panelW) / 2)
        let cy = sf.minY + floor((sf.height - panelH) / 2) + 12
        p.setFrameOrigin(NSPoint(x: cx, y: min(cy, sf.maxY - panelH - 12)))

        p.makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps: true)
        self.panel = p
        installOutsideClickMonitor()
    }
}
