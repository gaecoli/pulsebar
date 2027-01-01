import AppKit
import Carbon
import Foundation
import IOKit.ps
import IOKit.pwr_mgt
import ServiceManagement

// MARK: - Pure-AppKit Menu Bar Micro-Host (Single-Binary Self-Spawn Architecture)
// Runs inside `PulseBar` without ever instantiating SwiftUI / Metal / CoreSVG / MonitorStore:
//   - Idle: ~11 MB Footprint / ~42 MB RSS / 0.0% CPU (identical CDHash to on-demand `--ui-*` worker!)
//   - When user clicks icon or presses hotkey: spawns ITSELF (`PulseBar --ui-panel`), which exits
//     15s after panels close so macOS reclaims 100% of SwiftUI/Metal/font/malloc memory.
//   - Because Host and UI Worker are the EXACT same binary & CDHash, macOS TCC grants (Full Disk
//     Access, Bluetooth, etc.) apply identically to both — even with ad-hoc signing!

private enum HostIPC {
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

    static func post(_ name: String) {
        let center = CFNotificationCenterGetDarwinNotifyCenter()
        CFNotificationCenterPostNotification(center, CFNotificationName(name as CFString), nil, nil, true)
    }

    static func observe(_ name: String, observer: UnsafeRawPointer, callback: @escaping CFNotificationCallback) {
        let center = CFNotificationCenterGetDarwinNotifyCenter()
        CFNotificationCenterAddObserver(center, observer, callback, name as CFString, nil, .deliverImmediately)
    }

    static func syncDefaults() {
        CFPreferencesAppSynchronize(kCFPreferencesCurrentApplication)
    }
}

private func hostIsEnglishLocale() -> Bool {
    let pref = UserDefaults.standard.string(forKey: "PulseBarLanguage") ?? "auto"
    if pref == "en" { return true }
    if pref == "zh" { return false }
    return !(Locale.preferredLanguages.first?.lowercased().hasPrefix("zh") ?? false)
}

private func HL(_ zh: String, _ en: String) -> String {
    hostIsEnglishLocale() ? en : zh
}

// MARK: - Minimal Zero-SwiftUI Mach Sampler (only active when user enables live menu-bar metrics)

private final class MicroMetricsSampler {
    private var prevCPU: (user: UInt64, sys: UInt64, idle: UInt64, nice: UInt64)?
    private var prevNet: (rx: UInt64, tx: UInt64, ts: TimeInterval)?
    private var lastDiskAt: Date = .distantPast
    private var lastBatteryAt: Date = .distantPast

    var cpuPct: Double = 0
    var memPct: Double = 0
    var diskPct: Double = 0
    var batteryPct: Int = -1
    var netRxKBps: Double = 0
    var netTxKBps: Double = 0

    func sample(needCPU: Bool, needMem: Bool, needDisk: Bool, needNet: Bool, needBattery: Bool) {
        let now = Date()
        if needCPU { cpuPct = readCPU() }
        if needMem { memPct = readMem() }
        if needDisk && now.timeIntervalSince(lastDiskAt) >= PulseBarPolicy.hostDiskCacheTTLSec {
            if let d = readDisk() {
                diskPct = d
                lastDiskAt = now
            } else {
                lastDiskAt = now.addingTimeInterval(-(PulseBarPolicy.hostDiskCacheTTLSec - PulseBarPolicy.hostMetricRetryBackoffSec))
            }
        }
        if needNet { readNet() }
        if needBattery && now.timeIntervalSince(lastBatteryAt) >= PulseBarPolicy.hostBatteryCacheTTLSec {
            if let b = readBattery() {
                batteryPct = b
                lastBatteryAt = now
            } else {
                lastBatteryAt = now.addingTimeInterval(-(PulseBarPolicy.hostBatteryCacheTTLSec - PulseBarPolicy.hostMetricRetryBackoffSec))
            }
        }
    }

    private func readCPU() -> Double {
        var count: natural_t = 0
        var infoPtr: processor_info_array_t?
        var infoCnt: mach_msg_type_number_t = 0
        let kr = host_processor_info(mach_host_self(), PROCESSOR_CPU_LOAD_INFO, &count, &infoPtr, &infoCnt)
        guard kr == KERN_SUCCESS, let info = infoPtr else { return cpuPct }
        defer {
            vm_deallocate(mach_task_self_, vm_address_t(bitPattern: info), vm_size_t(infoCnt) * vm_size_t(MemoryLayout<integer_t>.size))
        }
        var u: UInt64 = 0, s: UInt64 = 0, i: UInt64 = 0, n: UInt64 = 0
        for c in 0..<Int(count) {
            let base = c * Int(CPU_STATE_MAX)
            u &+= UInt64(UInt32(bitPattern: info[base + Int(CPU_STATE_USER)]))
            s &+= UInt64(UInt32(bitPattern: info[base + Int(CPU_STATE_SYSTEM)]))
            i &+= UInt64(UInt32(bitPattern: info[base + Int(CPU_STATE_IDLE)]))
            n &+= UInt64(UInt32(bitPattern: info[base + Int(CPU_STATE_NICE)]))
        }
        defer { prevCPU = (u, s, i, n) }
        guard let p = prevCPU else { return cpuPct }
        guard u >= p.user, s >= p.sys, i >= p.idle, n >= p.nice else { return cpuPct }
        let du = u - p.user, ds = s - p.sys, di = i - p.idle, dn = n - p.nice
        let tot = du + ds + di + dn
        guard tot > 0 else { return cpuPct }
        return min(100, max(0, Double(du + ds + dn) / Double(tot) * 100.0))
    }

    private func readMem() -> Double {
        var pageSize: vm_size_t = 0
        host_page_size(mach_host_self(), &pageSize)
        var stat = vm_statistics64()
        var cnt = mach_msg_type_number_t(MemoryLayout<vm_statistics64>.size / MemoryLayout<integer_t>.size)
        let kr = withUnsafeMutablePointer(to: &stat) {
            $0.withMemoryRebound(to: integer_t.self, capacity: Int(cnt)) {
                host_statistics64(mach_host_self(), HOST_VM_INFO64, $0, &cnt)
            }
        }
        guard kr == KERN_SUCCESS else { return memPct }
        let internalActive = PulseBarPolicy.saturatingActivePages(
            internalCount: stat.internal_page_count,
            purgeableCount: stat.purgeable_count
        )
        let used = (internalActive + UInt64(stat.wire_count) + UInt64(stat.compressor_page_count)) * UInt64(pageSize)
        let total = ProcessInfo.processInfo.physicalMemory
        guard total > 0 else { return memPct }
        return min(100, max(0, Double(used) / Double(total) * 100.0))
    }

    private func readDisk() -> Double? {
        let url = URL(fileURLWithPath: "/")
        guard let vals = try? url.resourceValues(forKeys: [.volumeTotalCapacityKey, .volumeAvailableCapacityForImportantUsageKey]),
              let total = vals.volumeTotalCapacity, total > 0 else { return nil }
        let avail = vals.volumeAvailableCapacityForImportantUsage ?? 0
        let used = max(0, Double(total) - Double(avail))
        return min(100, max(0, used / Double(total) * 100.0))
    }

    private func readNet() {
        var ifaddr: UnsafeMutablePointer<ifaddrs>?
        guard getifaddrs(&ifaddr) == 0, let first = ifaddr else { return }
        defer { freeifaddrs(ifaddr) }
        var rx: UInt64 = 0, tx: UInt64 = 0
        var ptr: UnsafeMutablePointer<ifaddrs>? = first
        while let cur = ptr {
            let name = String(cString: cur.pointee.ifa_name)
            if cur.pointee.ifa_addr?.pointee.sa_family == UInt8(AF_LINK),
               name.hasPrefix("en"),
               let data = cur.pointee.ifa_data {
                let d = data.assumingMemoryBound(to: if_data.self).pointee
                rx &+= UInt64(d.ifi_ibytes)
                tx &+= UInt64(d.ifi_obytes)
            }
            ptr = cur.pointee.ifa_next
        }
        let now = Date().timeIntervalSince1970
        if let prev = prevNet, now > prev.ts, rx >= prev.rx, tx >= prev.tx {
            let dt = now - prev.ts
            netRxKBps = Double(rx - prev.rx) / 1024.0 / dt
            netTxKBps = Double(tx - prev.tx) / 1024.0 / dt
        }
        prevNet = (rx, tx, now)
    }

    private func readBattery() -> Int? {
        guard let blob = IOPSCopyPowerSourcesInfo()?.takeRetainedValue(),
              let list = IOPSCopyPowerSourcesList(blob)?.takeRetainedValue() as? [CFTypeRef] else { return nil }
        for ps in list {
            guard let desc = IOPSGetPowerSourceDescription(blob, ps)?.takeUnretainedValue() as? [String: Any],
                  let cur = desc[kIOPSCurrentCapacityKey as String] as? Int,
                  let maxCap = desc[kIOPSMaxCapacityKey as String] as? Int,
                  maxCap > 0 else { continue }
            return min(100, max(0, Int(round(Double(cur) * 100.0 / Double(maxCap)))))
        }
        return -1
    }
}

// MARK: - HostAppDelegate

final class HostAppDelegate: NSObject, NSApplicationDelegate {
    static weak var shared: HostAppDelegate?

    private var statusItem: NSStatusItem?
    private var hiddenBarToggleItem: NSStatusItem?
    private var hiddenBarSpacerItem: NSStatusItem?
    private var hiddenBarCollapsed = false
    private var hiddenBarAutoHideWork: DispatchWorkItem?
    private var hotKeyRef: EventHotKeyRef?
    private var hotKeyHandler: EventHandlerRef?
    private var uiProcess: Process?
    private var barTimer: DispatchSourceTimer?
    private var updateCheckTimer: DispatchSourceTimer?
    private var lastBadgeSignature: String = ""
    private let sampler = MicroMetricsSampler()
    private let bgQueue = DispatchQueue(label: "dev.gaecoli.pulsebar.host.bg", qos: .utility)
    private let updateQueue = DispatchQueue(label: "dev.gaecoli.pulsebar.host.update", qos: .utility)
    private let updateStateLock = NSLock()
    private var lastUpdateFailureAt: TimeInterval = 0
    private var isTerminating = false
    private let instanceLock = PulseBarPolicy.SingleInstanceLock()

    private var sleepAssertionID: IOPMAssertionID = 0
    private var displayAssertionID: IOPMAssertionID = 0
    private var keepAwakeActive = false
    private var keepAwakeIsAuto = false
    private var keepAwakeBadge: String?
    private var keepAwakeExpiryItem: DispatchWorkItem?
    private var lastAutoRelaunchAt: [String: Date] = [:]

    private lazy var eagleIcon: NSImage = {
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

    private var selfBinaryURL: URL {
        Bundle.main.executableURL ?? URL(fileURLWithPath: CommandLine.arguments[0]).resolvingSymlinksInPath()
    }

    // MARK: - Lifecycle

    func applicationDidFinishLaunching(_ notification: Notification) {
        let args = CommandLine.arguments
        let lockPath = (NSHomeDirectory() as NSString).appendingPathComponent(".cache/pulsebar/host.lock")
        let waitSec: Double = args.contains("--relaunch") ? 3.0 : 0.0
        guard instanceLock.acquire(at: lockPath, waitUpToSeconds: waitSec) else {
            // Another PulseBar Host is already running: never create a duplicate menu bar icon.
            if args.contains("--preview") {
                HostIPC.post(HostIPC.togglePanel)
            } else if args.contains("--quick-preview") {
                HostIPC.post(HostIPC.toggleQuick)
            } else if args.contains("--finder-preview") {
                HostIPC.post(HostIPC.toggleFinder)
            }
            NSApp.terminate(nil)
            return
        }

        HostAppDelegate.shared = self
        applyDockPolicy()
        setupStatusItem()
        applyHiddenBarPolicy()
        registerGlobalHotKey()
        registerIPC()
        registerAIAppLaunchGuardian()
        clearStaleKeepAwakeDefaults()
        updateBarTimerLifecycle()
        startBackgroundUpdateTimer()
        refreshStatusItemBadge()
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.0) {
            malloc_zone_pressure_relief(nil, 0)
        }

        if args.contains("--preview") {
            launchOrSignalUI(flag: "--ui-panel", notify: HostIPC.togglePanel)
        } else if args.contains("--quick-preview") {
            launchOrSignalUI(flag: "--ui-quick", notify: HostIPC.toggleQuick)
        } else if args.contains("--finder-preview") {
            launchOrSignalUI(flag: "--ui-finder", notify: HostIPC.toggleFinder)
        }
    }

    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        launchOrSignalUI(flag: "--ui-panel", notify: HostIPC.togglePanel)
        return true
    }

    func applicationWillTerminate(_ notification: Notification) {
        // Non-blocking termination guard: never sync-wait on in-flight update curl calls (avoids up to 28s main-thread stall)
        updateStateLock.lock()
        isTerminating = true
        let pendingTimer = updateCheckTimer
        updateCheckTimer = nil
        updateStateLock.unlock()
        pendingTimer?.cancel()
        hiddenBarAutoHideWork?.cancel()
        hiddenBarAutoHideWork = nil
        stopKeepAwake(broadcast: false)
        stopBarTimer()
        if let hk = hotKeyRef {
            UnregisterEventHotKey(hk)
            hotKeyRef = nil
        }
        if let hh = hotKeyHandler {
            RemoveEventHandler(hh)
            hotKeyHandler = nil
        }
        if let proc = uiProcess, proc.isRunning {
            proc.terminate()
        }
        if let item = statusItem {
            NSStatusBar.system.removeStatusItem(item)
            statusItem = nil
        }
        if let item = hiddenBarToggleItem {
            NSStatusBar.system.removeStatusItem(item)
            hiddenBarToggleItem = nil
        }
        if let item = hiddenBarSpacerItem {
            NSStatusBar.system.removeStatusItem(item)
            hiddenBarSpacerItem = nil
        }
        instanceLock.release()
        CFNotificationCenterRemoveEveryObserver(CFNotificationCenterGetDarwinNotifyCenter(), Unmanaged.passUnretained(self).toOpaque())
    }

    // MARK: - Preferences & Policies

    private func applyDockPolicy() {
        let d = UserDefaults.standard
        let hideDock = d.object(forKey: "PulseBarHideDockIcon") == nil ? true : d.bool(forKey: "PulseBarHideDockIcon")
        let target: NSApplication.ActivationPolicy = hideDock ? .accessory : .regular
        if NSApp.activationPolicy() != target {
            NSApp.setActivationPolicy(target)
        }
    }

    private var anyBarMetricEnabled: Bool {
        let d = UserDefaults.standard
        return d.bool(forKey: "PulseBarMenuShowCPU")
            || d.bool(forKey: "PulseBarMenuShowMem")
            || d.bool(forKey: "PulseBarMenuShowDisk")
            || d.bool(forKey: "PulseBarMenuShowNet")
            || d.bool(forKey: "PulseBarMenuShowBattery")
            || d.bool(forKey: "PulseBarMenuShowAIUSD")
    }

    private var hasUpdate: Bool {
        let cur = (Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String) ?? "0"
        guard let latest = UserDefaults.standard.string(forKey: "PulseBarLatestVersion"), !latest.isEmpty else { return false }
        let a = cur.split(separator: ".").compactMap { Int($0) }
        let b = latest.split(separator: ".").compactMap { Int($0) }
        for i in 0..<max(a.count, b.count) {
            let av = i < a.count ? a[i] : 0
            let bv = i < b.count ? b[i] : 0
            if bv != av { return bv > av }
        }
        return false
    }

    private func hotKeySpec() -> (label: String, code: UInt32, mods: UInt32)? {
        let raw = UserDefaults.standard.string(forKey: "PulseBarHotKeyPreset") ?? "cmd_shift_m"
        switch raw {
        case "cmd_shift_m": return ("⌘⇧M", UInt32(kVK_ANSI_M), UInt32(cmdKey | shiftKey))
        case "opt_space": return ("⌥Space", UInt32(kVK_Space), UInt32(optionKey))
        case "ctrl_opt_m": return ("⌃⌥M", UInt32(kVK_ANSI_M), UInt32(controlKey | optionKey))
        default: return nil
        }
    }

    // MARK: - Status Item & Lightweight Rendering

    private func setupStatusItem() {
        let item = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
        if let btn = item.button {
            btn.image = eagleIcon
            btn.imagePosition = .imageLeading
            btn.target = self
            btn.action = #selector(handleStatusItemClick(_:))
            btn.sendAction(on: [.leftMouseUp, .rightMouseUp])
        }
        statusItem = item
    }

    // MARK: - Native Hidden Bar (Zero-CPU Menu Bar Collapse / Expand Separator)

    private func applyHiddenBarPolicy() {
        let d = UserDefaults.standard
        // macOS 26+ (Tahoe) clips oversized NSStatusItem spacers in Control Center; only activate spacer hack on macOS 14–15.
        let isTahoeOrLater = ProcessInfo.processInfo.operatingSystemVersion.majorVersion >= 26
        let enabled = !isTahoeOrLater && d.bool(forKey: "PulseBarHiddenBarEnabled")
        if !enabled {
            hiddenBarAutoHideWork?.cancel()
            hiddenBarAutoHideWork = nil
            if let sp = hiddenBarSpacerItem {
                NSStatusBar.system.removeStatusItem(sp)
                hiddenBarSpacerItem = nil
            }
            if let tg = hiddenBarToggleItem {
                NSStatusBar.system.removeStatusItem(tg)
                hiddenBarToggleItem = nil
            }
            hiddenBarCollapsed = false
            return
        }

        hiddenBarCollapsed = d.bool(forKey: "PulseBarHiddenBarCollapsed")

        // Create toggle chevron first, then separator spacer second so macOS places `|` to the left of `<`
        if hiddenBarToggleItem == nil {
            let tg = NSStatusBar.system.statusItem(withLength: 18)
            tg.autosaveName = "dev.gaecoli.pulsebar.hiddenbar.toggle"
            if let btn = tg.button {
                btn.target = self
                btn.action = #selector(handleHiddenBarToggleClick(_:))
                btn.sendAction(on: [.leftMouseUp, .rightMouseUp])
            }
            hiddenBarToggleItem = tg
        }
        if hiddenBarSpacerItem == nil {
            let sp = NSStatusBar.system.statusItem(withLength: 12)
            sp.autosaveName = "dev.gaecoli.pulsebar.hiddenbar.spacer"
            if let btn = sp.button {
                let sepImg = NSImage(size: NSSize(width: 6, height: 14), flipped: false) { _ in
                    NSColor.labelColor.withAlphaComponent(0.45).setFill()
                    NSBezierPath(roundedRect: NSRect(x: 2.5, y: 1, width: 1.2, height: 12), xRadius: 0.6, yRadius: 0.6).fill()
                    return true
                }
                sepImg.isTemplate = true
                btn.image = sepImg
                btn.toolTip = HL("菜单栏收纳分隔线 · 按住 ⌘ 将图标拖到此线左侧即可隐藏", "Hidden Bar separator · ⌘-drag icons to the left of this line to hide")
            }
            hiddenBarSpacerItem = sp
        }
        updateHiddenBarVisuals(scheduleAutoHide: false)
    }

    @objc private func handleHiddenBarToggleClick(_ sender: NSStatusBarButton) {
        if let event = NSApp.currentEvent,
           event.type == .rightMouseUp || event.modifierFlags.contains(.control) {
            launchOrSignalUI(flag: "--ui-finder", notify: HostIPC.toggleFinder)
            return
        }
        toggleHiddenBar()
    }

    private func toggleHiddenBar(collapsed: Bool? = nil) {
        let d = UserDefaults.standard
        guard d.bool(forKey: "PulseBarHiddenBarEnabled") else { return }
        hiddenBarCollapsed = collapsed ?? !hiddenBarCollapsed
        d.set(hiddenBarCollapsed, forKey: "PulseBarHiddenBarCollapsed")
        HostIPC.syncDefaults()
        updateHiddenBarVisuals(scheduleAutoHide: true)
        HostIPC.post(HostIPC.hiddenBarState)
    }

    private func updateHiddenBarVisuals(scheduleAutoHide: Bool) {
        hiddenBarAutoHideWork?.cancel()
        hiddenBarAutoHideWork = nil

        if let tgBtn = hiddenBarToggleItem?.button {
            let symName = hiddenBarCollapsed ? "chevron.left" : "chevron.right"
            let cfg = NSImage.SymbolConfiguration(pointSize: 10.5, weight: .semibold)
            let img = NSImage(systemSymbolName: symName, accessibilityDescription: "Hidden Bar")?.withSymbolConfiguration(cfg)
            img?.isTemplate = true
            tgBtn.image = img
            tgBtn.toolTip = hiddenBarCollapsed
                ? HL("菜单栏已收纳 · 左键展开 · 右键查找图标", "Menu bar collapsed · Left: Expand · Right: Icon Finder")
                : HL("菜单栏已展开 · 左键收纳 · 右键查找图标", "Menu bar expanded · Left: Collapse · Right: Icon Finder")
        }
        if let sp = hiddenBarSpacerItem {
            sp.length = hiddenBarCollapsed ? 10_000 : 12
            sp.button?.isHidden = hiddenBarCollapsed
        }

        let d = UserDefaults.standard
        let autoHide = d.object(forKey: "PulseBarHiddenBarAutoHide") == nil ? true : d.bool(forKey: "PulseBarHiddenBarAutoHide")
        if scheduleAutoHide && !hiddenBarCollapsed && autoHide {
            let work = DispatchWorkItem { [weak self] in
                guard let self, !self.hiddenBarCollapsed else { return }
                self.toggleHiddenBar(collapsed: true)
            }
            hiddenBarAutoHideWork = work
            DispatchQueue.main.asyncAfter(deadline: .now() + 12.0, execute: work)
        }
    }

    private func saveAnchorRect() {
        guard let btn = statusItem?.button, let bw = btn.window else { return }
        let r = bw.convertToScreen(btn.convert(btn.bounds, to: nil))
        let d = UserDefaults.standard
        d.set(Double(r.origin.x), forKey: "PulseBarAnchorX")
        d.set(Double(r.origin.y), forKey: "PulseBarAnchorY")
        d.set(Double(r.size.width), forKey: "PulseBarAnchorW")
        d.set(Double(r.size.height), forKey: "PulseBarAnchorH")
        HostIPC.syncDefaults()
    }

    @objc private func handleStatusItemClick(_ sender: NSStatusBarButton) {
        guard let event = NSApp.currentEvent else {
            launchOrSignalUI(flag: "--ui-panel", notify: HostIPC.togglePanel)
            return
        }
        if event.type == .rightMouseUp || event.modifierFlags.contains(.control) {
            launchOrSignalUI(flag: "--ui-quick", notify: HostIPC.toggleQuick)
        } else if event.modifierFlags.contains(.option) {
            if keepAwakeActive {
                stopKeepAwake(broadcast: true)
            } else {
                startKeepAwake(seconds: nil, label: "常亮", broadcast: true)
            }
            refreshStatusItemBadge()
        } else if event.modifierFlags.contains(.command) {
            bgQueue.async {
                let p1 = Process()
                p1.executableURL = URL(fileURLWithPath: "/usr/bin/dscacheutil")
                p1.arguments = ["-flushcache"]
                try? p1.run()
                p1.waitUntilExit()
                let p2 = Process()
                p2.executableURL = URL(fileURLWithPath: "/usr/bin/killall")
                p2.arguments = ["-HUP", "mDNSResponder"]
                try? p2.run()
                p2.waitUntilExit()
            }
        } else {
            launchOrSignalUI(flag: "--ui-panel", notify: HostIPC.togglePanel)
        }
    }

    private func fmtBarSpeed(_ kbps: Double) -> String {
        if kbps >= 1024 { return String(format: "%.1fM", kbps / 1024.0) }
        return String(format: "%.0fK", max(0, kbps))
    }

    private func refreshStatusItemBadge() {
        guard let btn = statusItem?.button else { return }
        let hkHint = hotKeySpec().map { " · \($0.label)" } ?? ""
        let d = UserDefaults.standard
        let aiState = PulseBarAICacheState.read(from: d).menubarValue
        let baseTooltip: String
        if hasUpdate, let latest = d.string(forKey: "PulseBarLatestVersion") {
            baseTooltip = HL("PulseBar · 新版本 v\(latest) 可升级", "PulseBar · Update v\(latest) available")
        } else {
            baseTooltip = HL("PulseBar · 左键面板 · 右键设置 · ⌥常亮 · ⌘清DNS\(hkHint)", "PulseBar · Left: Panel · Right: Settings · ⌥ Awake · ⌘ DNS\(hkHint)")
        }
        btn.toolTip = MenubarAITooltip.appendingBlockedHint(
            to: baseTooltip,
            state: aiState,
            isChinese: !hostIsEnglishLocale()
        )

        let eagleW: CGFloat = 18
        let barH: CGFloat = 22
        let updateDot = hasUpdate

        guard anyBarMetricEnabled else {
            let sig = "eagle:\(updateDot)"
            if sig == lastBadgeSignature { return }
            lastBadgeSignature = sig
            if !updateDot {
                btn.image = eagleIcon
                return
            }
            let img = NSImage(size: NSSize(width: eagleW + 7, height: barH), flipped: false) { [eagleIcon] _ in
                eagleIcon.draw(in: NSRect(x: 0, y: 2, width: eagleW, height: eagleW))
                NSColor.black.setFill()
                NSBezierPath(ovalIn: NSRect(x: eagleW + 2, y: 12, width: 4.5, height: 4.5)).fill()
                return true
            }
            img.isTemplate = true
            btn.image = img
            return
        }

        var sys: [(full: String, val: String)] = []
        if d.bool(forKey: "PulseBarMenuShowCPU") { sys.append(("CPU", String(format: "%.0f%%", sampler.cpuPct))) }
        if d.bool(forKey: "PulseBarMenuShowMem") { sys.append(("MEM", String(format: "%.0f%%", sampler.memPct))) }
        if d.bool(forKey: "PulseBarMenuShowDisk") { sys.append(("SSD", String(format: "%.0f%%", sampler.diskPct))) }
        if d.bool(forKey: "PulseBarMenuShowBattery"), sampler.batteryPct >= 0 { sys.append(("BAT", "\(sampler.batteryPct)%")) }
        if d.bool(forKey: "PulseBarMenuShowAIUSD") {
            sys.append(("AI", aiState.menuBarText))
        }
        let showNet = d.bool(forKey: "PulseBarMenuShowNet")
        let twoLine = d.object(forKey: "PulseBarMenuTwoLine") == nil ? true : d.bool(forKey: "PulseBarMenuTwoLine")
        let rxVal = fmtBarSpeed(sampler.netRxKBps)
        let txVal = fmtBarSpeed(sampler.netTxKBps)
        let sig = "bar:\(updateDot):\(twoLine):\(showNet):\(rxVal):\(txVal):ai=\(aiState.signature):" + sys.map { "\($0.full)=\($0.val)" }.joined(separator: ",")
        if sig == lastBadgeSignature { return }
        lastBadgeSignature = sig
        let startX: CGFloat = eagleW + (updateDot ? 6 : 2.5)

        func measure(_ s: String, _ f: NSFont) -> CGFloat {
            ceil(NSAttributedString(string: s, attributes: [.font: f]).size().width)
        }
        func drawText(_ s: String, _ f: NSFont, x: CGFloat, y: CGFloat, alpha: CGFloat = 1.0) {
            NSAttributedString(string: s, attributes: [
                .font: f,
                .foregroundColor: NSColor.black.withAlphaComponent(alpha)
            ]).draw(at: NSPoint(x: x, y: y))
        }

        if !twoLine {
            let f = NSFont.monospacedDigitSystemFont(ofSize: 10.5, weight: .medium)
            var parts = sys.map { "\($0.full) \($0.val)" }
            if showNet { parts.append("↓\(rxVal) ↑\(txVal)") }
            let text = parts.joined(separator: " · ")
            let totalW = startX + measure(text, f) + 1
            let img = NSImage(size: NSSize(width: totalW, height: barH), flipped: false) { [eagleIcon] _ in
                eagleIcon.draw(in: NSRect(x: 0, y: 2.5, width: eagleW, height: eagleW))
                if updateDot {
                    NSColor.black.setFill()
                    NSBezierPath(ovalIn: NSRect(x: eagleW + 1, y: 13.5, width: 3.5, height: 3.5)).fill()
                }
                drawText(text, f, x: startX, y: 5.0)
                return true
            }
            img.isTemplate = true
            btn.image = img
            return
        }

        let fLbl = NSFont.systemFont(ofSize: 7.8, weight: .bold)
        let fVal = NSFont.monospacedDigitSystemFont(ofSize: 9.4, weight: .bold)
        let fNet = NSFont.monospacedDigitSystemFont(ofSize: 8.0, weight: .semibold)
        let colGap: CGFloat = 4.0

        var cols: [(width: CGFloat, draw: (CGFloat) -> Void)] = []
        for item in sys {
            let lblW = measure(item.full, fLbl)
            let valW = measure(item.val, fVal)
            let cw = ceil(max(lblW, max(measure("99%", fVal), valW)))
            cols.append((cw, { ox in
                drawText(item.full, fLbl, x: ox + floor((cw - lblW) * 2.0) / 2.0, y: 12.0, alpha: 0.92)
                drawText(item.val, fVal, x: ox + floor((cw - valW) * 2.0) / 2.0, y: 1.0, alpha: 1.0)
            }))
        }
        if showNet {
            let arrowW = measure("↓", fNet)
            let speedW = max(measure("999K", fNet), max(measure(rxVal, fNet), measure(txVal, fNet)))
            let cw = ceil(arrowW + 1.5 + speedW)
            cols.append((cw, { ox in
                drawText("↓", fNet, x: ox, y: 11.5, alpha: 0.86)
                drawText(rxVal, fNet, x: ox + cw - measure(rxVal, fNet), y: 11.5)
                drawText("↑", fNet, x: ox, y: 1.5, alpha: 0.86)
                drawText(txVal, fNet, x: ox + cw - measure(txVal, fNet), y: 1.5)
            }))
        }
        let blockW = cols.reduce(CGFloat(0)) { $0 + $1.width } + max(0, CGFloat(cols.count - 1)) * colGap
        let totalW = startX + blockW + 1
        let img = NSImage(size: NSSize(width: totalW, height: barH), flipped: false) { [eagleIcon] _ in
            eagleIcon.draw(in: NSRect(x: 0, y: 2, width: eagleW, height: eagleW))
            if updateDot {
                NSColor.black.setFill()
                NSBezierPath(ovalIn: NSRect(x: eagleW + 1.5, y: 13, width: 4, height: 4)).fill()
            }
            var x = startX
            for (i, c) in cols.enumerated() {
                c.draw(x)
                x += c.width + (i + 1 < cols.count ? colGap : 0)
            }
            return true
        }
        img.isTemplate = true
        btn.image = img
    }

    private func updateBarTimerLifecycle() {
        if anyBarMetricEnabled {
            guard barTimer == nil else { return }
            let t = DispatchSource.makeTimerSource(queue: bgQueue)
            t.schedule(deadline: .now(), repeating: PulseBarPolicy.hostMenuBarSampleIntervalSec, leeway: .milliseconds(300))
            t.setEventHandler { [weak self] in
                guard let self else { return }
                let d = UserDefaults.standard
                self.sampler.sample(
                    needCPU: d.bool(forKey: "PulseBarMenuShowCPU"),
                    needMem: d.bool(forKey: "PulseBarMenuShowMem"),
                    needDisk: d.bool(forKey: "PulseBarMenuShowDisk"),
                    needNet: d.bool(forKey: "PulseBarMenuShowNet"),
                    needBattery: d.bool(forKey: "PulseBarMenuShowBattery")
                )
                DispatchQueue.main.async { self.refreshStatusItemBadge() }
            }
            t.resume()
            barTimer = t
        } else {
            stopBarTimer()
        }
    }

    // Low-power dynamic 6-hour background update check on dedicated queue (zero 15-min empty wakeups when healthy).
    private func startBackgroundUpdateTimer() {
        scheduleNextUpdateCheck(afterSeconds: PulseBarPolicy.hostUpdateStartupDelaySec, leewaySeconds: PulseBarPolicy.hostUpdateLeewaySec)
    }

    private func scheduleNextUpdateCheck(afterSeconds: Int, leewaySeconds: Int) {
        updateStateLock.lock()
        guard !isTerminating else {
            updateStateLock.unlock()
            return
        }
        // Create, configure, and resume inside updateStateLock so:
        // 1) a terminating Host never creates & drops a suspended DispatchSourceTimer (avoids libdispatch crash), and
        // 2) updateCheckTimer never holds an unresumed timer that applicationWillTerminate could cancel before resume.
        let t = DispatchSource.makeTimerSource(queue: updateQueue)
        t.schedule(deadline: .now() + .seconds(max(60, afterSeconds)), repeating: .never, leeway: .seconds(max(10, leewaySeconds)))
        t.setEventHandler { [weak self] in
            self?.checkForUpdatesLightweightOnQueue()
        }
        t.resume()
        let oldTimer = updateCheckTimer
        updateCheckTimer = t
        updateStateLock.unlock()
        oldTimer?.cancel()
    }

    private func isHostTerminating() -> Bool {
        updateStateLock.lock()
        let term = isTerminating
        updateStateLock.unlock()
        return term
    }

    private func checkForUpdatesLightweightOnQueue() {
        guard !isHostTerminating() else { return }
        let now = Date().timeIntervalSince1970
        let lastSuccess = UserDefaults.standard.double(forKey: "PulseBarLastUpdateCheckAt")
        switch UpdateSchedulePolicy.evaluate(now: now, lastSuccessAt: lastSuccess, lastFailureAt: lastUpdateFailureAt) {
        case .deferCheck(let afterSeconds, let leewaySeconds):
            scheduleNextUpdateCheck(afterSeconds: afterSeconds, leewaySeconds: leewaySeconds)
            return
        case .checkNow:
            break
        }

        let cur = (Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String) ?? "2.0.0"
        var detectedVer: String?

        let (code, text) = PulseBarSystemOps.runProcess(
            path: "/usr/bin/curl",
            args: ["-fsSL", "-m", "10", "-A", "PulseBar/\(cur)", "https://raw.githubusercontent.com/gaecoli/homebrew-tap/main/Casks/pulsebar.rb"],
            mergeStderr: false,
            timeoutSeconds: PulseBarPolicy.updateCheckTimeoutSec,
            maxOutputBytes: 64 * 1024
        )
        guard !isHostTerminating() else { return }
        if code == 0 {
            for line in text.split(separator: "\n") {
                let trimmed = line.trimmingCharacters(in: .whitespaces)
                if trimmed.hasPrefix("version \""), let end = trimmed.dropFirst(9).firstIndex(of: "\"") {
                    let ver = String(trimmed.dropFirst(9)[..<end]).trimmingCharacters(in: CharacterSet(charactersIn: "vV "))
                    if !ver.isEmpty { detectedVer = ver; break }
                }
            }
        }
        // Fallback: GitHub releases/latest redirect
        if detectedVer == nil {
            let (fbCode, finalURL) = PulseBarSystemOps.runProcess(
                path: "/usr/bin/curl",
                args: ["-fsSLI", "-m", "10", "-A", "PulseBar/\(cur)", "-o", "/dev/null", "-w", "%{url_effective}", "https://github.com/gaecoli/pulsebar/releases/latest"],
                mergeStderr: false,
                timeoutSeconds: PulseBarPolicy.updateCheckTimeoutSec,
                maxOutputBytes: 4096
            )
            guard !isHostTerminating() else { return }
            if fbCode == 0, let range = finalURL.range(of: "/releases/tag/") {
                let ver = String(finalURL[range.upperBound...]).trimmingCharacters(in: CharacterSet(charactersIn: "/ \n\rvV"))
                if !ver.isEmpty { detectedVer = ver }
            }
        }

        guard !isHostTerminating() else { return }
        guard let ver = detectedVer else {
            lastUpdateFailureAt = now
            let next = UpdateSchedulePolicy.nextDelay(succeeded: false)
            scheduleNextUpdateCheck(afterSeconds: next.afterSeconds, leewaySeconds: next.leewaySeconds)
            return
        }
        UserDefaults.standard.set(now, forKey: "PulseBarLastUpdateCheckAt")
        UserDefaults.standard.set(ver, forKey: "PulseBarLatestVersion")
        HostIPC.syncDefaults()
        let next = UpdateSchedulePolicy.nextDelay(succeeded: true)
        scheduleNextUpdateCheck(afterSeconds: next.afterSeconds, leewaySeconds: next.leewaySeconds)
        DispatchQueue.main.async { [weak self] in
            self?.lastBadgeSignature = ""
            self?.refreshStatusItemBadge()
        }
    }

    private func stopBarTimer() {
        barTimer?.cancel()
        barTimer = nil
    }

    // MARK: - On-Demand Self-Spawned UI Worker (identical binary & CDHash -> 100% TCC inheritance!)

    private func launchOrSignalUI(flag: String, notify: String) {
        saveAnchorRect()
        if let proc = uiProcess, proc.isRunning {
            HostIPC.post(notify)
            return
        }
        let bin = selfBinaryURL
        guard FileManager.default.isExecutableFile(atPath: bin.path) else { return }
        let proc = Process()
        proc.executableURL = bin
        proc.arguments = [flag]
        proc.terminationHandler = { [weak self] p in
            DispatchQueue.main.async {
                guard let self else { return }
                if self.uiProcess === p {
                    self.uiProcess = nil
                }
                // Release auto-owned keep-awake lease if the UI worker exits or crashes so Mac never stays awake indefinitely
                if self.keepAwakeActive && self.keepAwakeIsAuto {
                    self.stopKeepAwake(broadcast: true)
                }
            }
        }
        do {
            try proc.run()
            self.uiProcess = proc
        } catch {
            self.uiProcess = nil
        }
    }

    // MARK: - Carbon Global HotKey

    private func registerGlobalHotKey() {
        var eventType = EventTypeSpec(eventClass: OSType(kEventClassKeyboard), eventKind: UInt32(kEventHotKeyPressed))
        let callback: EventHandlerUPP = { _, _, _ in
            DispatchQueue.main.async {
                HostAppDelegate.shared?.launchOrSignalUI(flag: "--ui-panel", notify: HostIPC.togglePanel)
            }
            return noErr
        }
        InstallEventHandler(GetApplicationEventTarget(), callback, 1, &eventType, nil, &hotKeyHandler)
        reregisterGlobalHotKey()
    }

    private func reregisterGlobalHotKey() {
        if let hk = hotKeyRef {
            UnregisterEventHotKey(hk)
            hotKeyRef = nil
        }
        guard let spec = hotKeySpec() else { return }
        let hotKeyID = EventHotKeyID(signature: OSType(0x4D555345), id: 1)
        RegisterEventHotKey(spec.code, spec.mods, hotKeyID, GetApplicationEventTarget(), 0, &hotKeyRef)
    }

    // MARK: - Keep-Awake (owned by Host so it survives UI worker exit!)

    private func clearStaleKeepAwakeDefaults() {
        let d = UserDefaults.standard
        d.set(false, forKey: "PulseBarKeepAwakeActive")
        d.removeObject(forKey: "PulseBarKeepAwakeBadge")
        HostIPC.syncDefaults()
    }

    private func startKeepAwake(seconds: Int?, label: String, broadcast: Bool, isAuto: Bool = false) {
        releaseAssertions()
        var sysID: IOPMAssertionID = 0
        var dispID: IOPMAssertionID = 0
        let reason = "PulseBar KeepAwake (\(label))" as CFString
        let kr1 = IOPMAssertionCreateWithName(
            kIOPMAssertionTypePreventUserIdleSystemSleep as CFString,
            IOPMAssertionLevel(kIOPMAssertionLevelOn),
            reason,
            &sysID
        )
        let kr2 = IOPMAssertionCreateWithName(
            kIOPMAssertionTypePreventUserIdleDisplaySleep as CFString,
            IOPMAssertionLevel(kIOPMAssertionLevelOn),
            reason,
            &dispID
        )
        guard kr1 == kIOReturnSuccess || kr2 == kIOReturnSuccess else { return }
        sleepAssertionID = sysID
        displayAssertionID = dispID
        keepAwakeActive = true
        keepAwakeIsAuto = isAuto
        keepAwakeBadge = label

        let effectiveSec: Int? = isAuto ? max(60, seconds ?? PulseBarPolicy.autoKeepAwakeLeaseSec) : seconds
        if let sec = effectiveSec, sec > 0 {
            let item = DispatchWorkItem { [weak self] in
                self?.stopKeepAwake(broadcast: true)
            }
            keepAwakeExpiryItem = item
            DispatchQueue.main.asyncAfter(deadline: .now() + .seconds(sec), execute: item)
        }
        writeKeepAwakeState(broadcast: broadcast)
    }

    private func stopKeepAwake(broadcast: Bool) {
        releaseAssertions()
        keepAwakeActive = false
        keepAwakeIsAuto = false
        keepAwakeBadge = nil
        writeKeepAwakeState(broadcast: broadcast)
    }

    private func releaseAssertions() {
        keepAwakeExpiryItem?.cancel()
        keepAwakeExpiryItem = nil
        if sleepAssertionID != 0 {
            IOPMAssertionRelease(sleepAssertionID)
            sleepAssertionID = 0
        }
        if displayAssertionID != 0 {
            IOPMAssertionRelease(displayAssertionID)
            displayAssertionID = 0
        }
    }

    private func writeKeepAwakeState(broadcast: Bool) {
        let d = UserDefaults.standard
        d.set(keepAwakeActive, forKey: "PulseBarKeepAwakeActive")
        if let badge = keepAwakeBadge {
            d.set(badge, forKey: "PulseBarKeepAwakeBadge")
        } else {
            d.removeObject(forKey: "PulseBarKeepAwakeBadge")
        }
        HostIPC.syncDefaults()
        if broadcast {
            HostIPC.post(HostIPC.keepAwakeState)
        }
    }

    private func handleKeepAwakeCmd() {
        HostIPC.syncDefaults()
        guard let cmd = UserDefaults.standard.string(forKey: "PulseBarKeepAwakeCmd") else { return }
        if cmd == "stop" {
            stopKeepAwake(broadcast: true)
        } else if cmd.hasPrefix("start-auto:") {
            let parts = cmd.split(separator: ":", maxSplits: 2).map(String.init)
            if parts.count == 3 {
                let sec = Int(parts[1]) ?? PulseBarPolicy.autoKeepAwakeLeaseSec
                startKeepAwake(seconds: max(60, sec), label: parts[2], broadcast: true, isAuto: true)
            }
        } else if cmd.hasPrefix("start:") {
            let parts = cmd.split(separator: ":", maxSplits: 2).map(String.init)
            if parts.count == 3 {
                let sec = Int(parts[1]) ?? 0
                startKeepAwake(seconds: sec > 0 ? sec : nil, label: parts[2], broadcast: true, isAuto: false)
            }
        }
    }

    // MARK: - AI App Launch Guardian

    private func registerAIAppLaunchGuardian() {
        NSWorkspace.shared.notificationCenter.addObserver(
            self,
            selector: #selector(handleWorkspaceAppLaunched(_:)),
            name: NSWorkspace.didLaunchApplicationNotification,
            object: nil
        )
    }

    @objc private func handleWorkspaceAppLaunched(_ note: Notification) {
        let d = UserDefaults.standard
        let enabled = d.object(forKey: "PulseBarAutoGuardAITZ") == nil ? true : d.bool(forKey: "PulseBarAutoGuardAITZ")
        guard enabled,
              let app = note.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication,
              let bid = app.bundleIdentifier,
              let appURL = app.bundleURL else { return }

        let guarded = Set((d.array(forKey: "PulseBarAutoGuardBundleIDs") as? [String]) ?? ["com.anthropic.claudefordesktop", "com.openai.chat"])
        guard guarded.contains(bid) else { return }
        if let last = lastAutoRelaunchAt[bid], Date().timeIntervalSince(last) < 12 { return }

        let pid = app.processIdentifier
        let appName = app.localizedName ?? bid
        let expectedTZ = d.string(forKey: "PulseBarLastAITZ") ?? "America/Los_Angeles"

        bgQueue.async { [weak self] in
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
                let ui = Process()
                ui.executableURL = self.selfBinaryURL
                ui.arguments = ["--ui-guard", bid, appURL.path, appName]
                try? ui.run()
            }
        }
    }

    // MARK: - Darwin IPC Observers

    private func registerIPC() {
        let ptr = Unmanaged.passUnretained(self).toOpaque()
        HostIPC.observe(HostIPC.prefsChanged, observer: ptr) { _, observer, _, _, _ in
            guard let observer else { return }
            let me = Unmanaged<HostAppDelegate>.fromOpaque(observer).takeUnretainedValue()
            DispatchQueue.main.async {
                HostIPC.syncDefaults()
                me.applyDockPolicy()
                me.applyHiddenBarPolicy()
                me.reregisterGlobalHotKey()
                me.updateBarTimerLifecycle()
                me.refreshStatusItemBadge()
            }
        }
        HostIPC.observe(HostIPC.keepAwakeCmd, observer: ptr) { _, observer, _, _, _ in
            guard let observer else { return }
            let me = Unmanaged<HostAppDelegate>.fromOpaque(observer).takeUnretainedValue()
            DispatchQueue.main.async { me.handleKeepAwakeCmd() }
        }
        HostIPC.observe(HostIPC.hiddenBarToggle, observer: ptr) { _, observer, _, _, _ in
            guard let observer else { return }
            let me = Unmanaged<HostAppDelegate>.fromOpaque(observer).takeUnretainedValue()
            DispatchQueue.main.async {
                HostIPC.syncDefaults()
                me.toggleHiddenBar()
            }
        }
        HostIPC.observe(HostIPC.launchAtLoginCmd, observer: ptr) { _, _, _, _, _ in
            DispatchQueue.main.async {
                HostIPC.syncDefaults()
                let want = UserDefaults.standard.bool(forKey: "PulseBarWantLaunchAtLogin")
                do {
                    if want { try SMAppService.mainApp.register() }
                    else { try SMAppService.mainApp.unregister() }
                } catch {}
            }
        }
        HostIPC.observe(HostIPC.relaunchAll, observer: ptr) { _, observer, _, _, _ in
            guard let observer else { return }
            let me = Unmanaged<HostAppDelegate>.fromOpaque(observer).takeUnretainedValue()
            DispatchQueue.main.async {
                if let proc = me.uiProcess, proc.isRunning { proc.terminate() }
                if let item = me.statusItem {
                    NSStatusBar.system.removeStatusItem(item)
                    me.statusItem = nil
                }
                me.instanceLock.release()
                let appURL = Bundle.main.bundleURL
                let p = Process()
                p.executableURL = URL(fileURLWithPath: "/usr/bin/open")
                p.arguments = ["-n", "-g", appURL.path, "--args", "--relaunch"]
                try? p.run()
                NSApp.terminate(nil)
            }
        }
        HostIPC.observe(HostIPC.quitAll, observer: ptr) { _, observer, _, _, _ in
            guard let observer else { return }
            let me = Unmanaged<HostAppDelegate>.fromOpaque(observer).takeUnretainedValue()
            DispatchQueue.main.async {
                if let proc = me.uiProcess, proc.isRunning { proc.terminate() }
                NSApp.terminate(nil)
            }
        }
    }
}
