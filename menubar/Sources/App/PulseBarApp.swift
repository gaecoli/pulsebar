import SwiftUI
import AppKit
import Darwin
import Observation
import ServiceManagement
import Carbon

// MARK: - Single-Binary Entry Point (Headless CLI, Pure-AppKit Menu Bar Host, or On-Demand SwiftUI Worker)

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
    static let hiddenBarToggle = "dev.gaecoli.pulsebar.hiddenBarToggle"
    static let hiddenBarState = "dev.gaecoli.pulsebar.hiddenBarState"
    static let relaunchAll = "dev.gaecoli.pulsebar.relaunch"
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
    private static let hiddenBarEnabledKey = "PulseBarHiddenBarEnabled"
    private static let hiddenBarCollapsedKey = "PulseBarHiddenBarCollapsed"
    private static let hiddenBarAutoHideKey = "PulseBarHiddenBarAutoHide"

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
            if WorkerIPC.isWorkerMode { WorkerIPC.post(WorkerIPC.prefsChanged) }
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

    var hiddenBarEnabled: Bool = UserDefaults.standard.bool(forKey: hiddenBarEnabledKey) {
        didSet {
            UserDefaults.standard.set(hiddenBarEnabled, forKey: Self.hiddenBarEnabledKey)
            if !hiddenBarEnabled {
                hiddenBarCollapsed = false
                UserDefaults.standard.set(false, forKey: Self.hiddenBarCollapsedKey)
            }
            if WorkerIPC.isWorkerMode { WorkerIPC.post(WorkerIPC.prefsChanged) }
        }
    }

    var hiddenBarAutoHide: Bool = {
        if UserDefaults.standard.object(forKey: hiddenBarAutoHideKey) == nil { return true }
        return UserDefaults.standard.bool(forKey: hiddenBarAutoHideKey)
    }() {
        didSet {
            UserDefaults.standard.set(hiddenBarAutoHide, forKey: Self.hiddenBarAutoHideKey)
            if WorkerIPC.isWorkerMode { WorkerIPC.post(WorkerIPC.prefsChanged) }
        }
    }

    var hiddenBarCollapsed: Bool = UserDefaults.standard.bool(forKey: hiddenBarCollapsedKey)

    func toggleHiddenBar() {
        guard hiddenBarEnabled else { return }
        hiddenBarCollapsed.toggle()
        if WorkerIPC.isWorkerMode {
            WorkerIPC.post(WorkerIPC.hiddenBarToggle)
        }
    }

    func syncHiddenBarFromHost() {
        let en = UserDefaults.standard.bool(forKey: Self.hiddenBarEnabledKey)
        let col = UserDefaults.standard.bool(forKey: Self.hiddenBarCollapsedKey)
        if hiddenBarEnabled != en { hiddenBarEnabled = en }
        if hiddenBarCollapsed != col { hiddenBarCollapsed = col }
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
        if let exitCode = HeadlessCLI.runIfRequested(args: CommandLine.arguments) {
            if exitCode != 0 {
                fflush(stdout)
                fflush(stderr)
                exit(exitCode)
            }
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
    private var panel: FloatingPanel?
    private var quickPanel: FloatingPanel?
    private var finderPanel: FloatingPanel?
    private var outsideClickMonitor: Any?
    private var idleExitWorkItem: DispatchWorkItem?
    private let idleExitDelay: TimeInterval = PulseBarPolicy.workerIdleExitDelaySec
    static weak var sharedDelegate: AppDelegate?

    private var prefs: MenuBarPreferences { MenuBarPreferences.shared }

    func applicationDidFinishLaunching(_ notification: Notification) {
        AppDelegate.sharedDelegate = self
        NSApp.appearance = prefs.appearance.nsAppearance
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
        WorkerIPC.observe(WorkerIPC.hiddenBarState, observer: ptr) { _, _, _, _, _ in
            DispatchQueue.main.async {
                WorkerIPC.syncDefaults()
                MenuBarPreferences.shared.syncHiddenBarFromHost()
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

    func refreshStatusItemBadge() {
        if WorkerIPC.isWorkerMode {
            WorkerIPC.post(WorkerIPC.prefsChanged)
        }
    }

    func applicationWillTerminate(_ notification: Notification) {
        cancelIdleExit()
        hideFinderPanel()
        hideQuickMenu()
        hidePanel()
        CFNotificationCenterRemoveEveryObserver(CFNotificationCenterGetDarwinNotifyCenter(), Unmanaged.passUnretained(self).toOpaque())
        if MonitorStore.isInitialized {
            MonitorStore.shared.cleanup()
        }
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
            if MenuBarFinderService.isReorderingOrCoolingDown { return }
            let loc = NSEvent.mouseLocation
            if let anchor = self.savedAnchorRect(), anchor.insetBy(dx: -4, dy: -4).contains(loc) {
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

        let w: CGFloat = 440
        let h: CGFloat = 500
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
        prefs.syncHiddenBarFromHost()

        let w = QuickMenuView.width
        let anchor = savedAnchorRect()
        let targetScreen: NSScreen? = anchor.flatMap { a in
            NSScreen.screens.first(where: { $0.frame.contains(NSPoint(x: a.midX, y: a.midY)) })
        } ?? NSScreen.main
        let bounds = targetScreen?.visibleFrame.insetBy(dx: 8, dy: 8) ?? NSRect(x: 8, y: 8, width: 1424, height: 860)
        let targetTopY: CGFloat = {
            if let a = anchor {
                return min(a.minY - 6, bounds.maxY)
            }
            return bounds.maxY - 2
        }()
        let targetX: CGFloat = {
            if let a = anchor {
                return min(max(a.midX - w / 2, bounds.minX), bounds.maxX - w)
            }
            return bounds.maxX - w - 8
        }()

        let view = QuickMenuView(
            onHeight: { [weak self] height in
                guard let qp = self?.quickPanel else { return }
                let maxAvail = max(180, targetTopY - bounds.minY)
                let h = min(ceil(height), maxAvail)
                guard h > 0 else { return }
                let desired = NSRect(x: targetX, y: targetTopY - h, width: w, height: h)
                if abs(qp.frame.height - desired.height) >= 0.5
                    || abs(qp.frame.maxY - desired.maxY) >= 0.5
                    || abs(qp.frame.minX - desired.minX) >= 0.5 {
                    qp.setFrame(desired, display: true)
                }
            },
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

        let maxAvailH = max(230, targetTopY - bounds.minY)
        let initialH = min(max(420, hostingView.fittingSize.height), maxAvailH)

        let qp = FloatingPanel(
            contentRect: NSRect(x: targetX, y: targetTopY - initialH, width: w, height: initialH),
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

        // Apply exact frame AFTER attaching contentViewController so ScrollView sizing never drifts origin downward.
        qp.setFrame(NSRect(x: targetX, y: targetTopY - initialH, width: w, height: initialH), display: false)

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

        let screen = savedAnchorRect().flatMap { anchor in
            NSScreen.screens.first(where: { $0.frame.contains(NSPoint(x: anchor.midX, y: anchor.midY)) })
        } ?? NSScreen.main
        let sf = screen?.visibleFrame ?? NSRect(x: 0, y: 0, width: 1440, height: 900)
        let idealW = max(DS.Size.panelMinWidth, min(DS.Size.panelWidth, floor(sf.width * 0.62)))
        let idealH = max(DS.Size.panelMinHeight, min(DS.Size.panelHeight, floor(sf.height * 0.82)))
        let panelW: CGFloat = min(idealW, max(DS.Size.panelMinWidth, sf.width - 36))
        let panelH: CGFloat = min(idealH, max(DS.Size.panelMinHeight, sf.height - 48))

        let p = FloatingPanel(
            contentRect: NSRect(x: 0, y: 0, width: panelW, height: panelH),
            styleMask: [.borderless, .nonactivatingPanel, .fullSizeContentView, .resizable],
            backing: .buffered,
            defer: false
        )
        p.minSize = NSSize(width: DS.Size.panelMinWidth, height: DS.Size.panelMinHeight)
        p.maxSize = NSSize(width: min(1240, sf.width - 24), height: min(980, sf.height - 32))
        p.onDismiss = { [weak self] in self?.hidePanel() }
        p.contentViewController = vc
        // Set explicit content size AFTER assigning contentViewController (AppKit otherwise shrinks NSPanel to NSHostingView's minWidth/minHeight!)
        p.setContentSize(NSSize(width: panelW, height: panelH))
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
