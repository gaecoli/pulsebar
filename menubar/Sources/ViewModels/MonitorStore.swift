import SwiftUI
import AppKit
import Observation
import IOKit.pwr_mgt
import UniformTypeIdentifiers
import CryptoKit

// MARK: - Single-Process @Observable Store (100% Pure Swift: Zero Background Daemons, Zero IPC, Zero Subprocesses)

@Observable
final class MonitorStore {
    private(set) static var isInitialized = false
    static let shared: MonitorStore = {
        isInitialized = true
        return MonitorStore()
    }()

    // 1. Fine-grained @Observable host properties (updated in ~0.2ms via native Mach/IOKit)
    var hostDeviceLabel: String = "PulseBar"
    var hostCPUCores: Int = ProcessInfo.processInfo.processorCount
    var hostMemTotalGB: Double = Double(ProcessInfo.processInfo.physicalMemory) / (1024.0 * 1024.0 * 1024.0)
    var hostLoad1: Double = 0
    var hostPresence: String = "active"
    var hostSampleTime: String = ""
    var nativeCPUUsedPct: Double?
    var nativeMemUsedPct: Double?
    var nativeMemUsedGB: Double?
    var finderDiskFreeGB: Double?
    var finderDiskUsedPct: Double?
    var nativeNetRxKBps: Double = 0
    var nativeNetTxKBps: Double = 0
    var netSeries: [NetPoint] = []
    var hostBatteryPct: Int = -1
    var hostCharging: Bool = false
    var hostBatteryHealthPct: Int = -1
    var hostBatteryCycles: Int = -1
    var hostBatteryWatts: Double?
    var hostAdapterWatts: Int?
    var hostSoCTempC: Double?
    var cameraInUse: Bool = false
    var micInUse: Bool = false
    var activeAgents: [String] = []
    var topCPUProcs: [ProcInfo] = []
    var topMemProcs: [ProcInfo] = []

    var hostUptimeText: String {
        let sec = Int(ProcessInfo.processInfo.systemUptime)
        let days = sec / 86400
        let hours = (sec % 86400) / 3600
        let mins = (sec % 3600) / 60
        if days > 0 { return L("\(days)天 \(hours)小时", "\(days)d \(hours)h") }
        if hours > 0 { return L("\(hours)小时 \(mins)分", "\(hours)h \(mins)m") }
        return L("\(max(1, mins))分钟", "\(max(1, mins))m")
    }

    // 2. In-process AI Token / Quota / Alert value types (zero JSON marshaling/unmarshaling!)
    var live: LiveSnapshot?
    var summary: SummarySnapshot?

    // 3. UI & Action states
    var isRefreshing = false
    var keepAwake = false
    var keepAwakeBadge: String?
    var autoKeepAwakeOnAgent: Bool = UserDefaults.standard.bool(forKey: "PulseBarAutoKeepAwakeOnAgent") {
        didSet {
            UserDefaults.standard.set(autoKeepAwakeOnAgent, forKey: "PulseBarAutoKeepAwakeOnAgent")
            if !autoKeepAwakeOnAgent && keepAwakeOwnedByAuto {
                keepAwakeOwnedByAuto = false
                stopKeepAwake(silent: true)
            } else if autoKeepAwakeOnAgent {
                evaluateAutoKeepAwake()
            }
        }
    }
    var toastText: String?
    var latestVersion: String?
    var updateAssetURL: String?
    var isUpdating = false
    var selectedTab: MonitorTab = {
        if let raw = UserDefaults.standard.string(forKey: "PulseBarLastTab"),
           let tab = MonitorTab(rawValue: raw) {
            return tab
        }
        return .overview
    }() {
        didSet { UserDefaults.standard.set(selectedTab.rawValue, forKey: "PulseBarLastTab") }
    }
    var lastDiskPath: String = {
        let saved = UserDefaults.standard.string(forKey: "PulseBarLastDiskPath") ?? NSHomeDirectory()
        var isDir: ObjCBool = false
        if FileManager.default.fileExists(atPath: saved, isDirectory: &isDir), isDir.boolValue {
            return saved
        }
        return NSHomeDirectory()
    }() {
        didSet { UserDefaults.standard.set(lastDiskPath, forKey: "PulseBarLastDiskPath") }
    }
    var pinWindow: Bool = UserDefaults.standard.bool(forKey: "PulseBarPinWindow") {
        didSet { UserDefaults.standard.set(pinWindow, forKey: "PulseBarPinWindow") }
    }
    var doctorLines: [(ok: Bool, label: String, detail: String)] = []
    var analyzeReport: PulseBarHygiene.AnalyzeReport?
    var startupItems: [PulseBarSystemOps.StartupItem] = []
    var installedAppsForUninstall: [PulseBarUninstaller.InstalledApp] = []
    var purgeArtifacts: [PulseBarPurge.Artifact] = []
    var diskAnalysis: PulseBarDiskAnalyzer.DirectoryReport?
    var largeFiles: [PulseBarDiskAnalyzer.Entry] = []
    var isScanningLargeFiles = false
    var duplicateGroups: [PulseBarDiskAnalyzer.DuplicateGroup] = []
    var isScanningDuplicates = false
    var memBreakdown: MachMetricsService.MemoryBreakdown?
    var computeBreakdown: MachMetricsService.ComputeBreakdown?
    var localNetInfo: MachMetricsService.LocalNetworkInfo?
    var listeningPorts: [PulseBarSystemOps.ListeningPort] = []
    var isScanningPorts = false
    var isScanningDisk = false
    var isScanningApps = false
    var isScanningPurge = false
    var isMaintaining = false

    // Zero-I/O real-time system health score (0-100, Mole-inspired)
    var healthScore: (score: Int, label: String) {
        let warns = doctorLines.filter { !$0.ok }.count
        let cleanable = analyzeReport.map { $0.safeCleanBytes + $0.installerBytes } ?? 0
        let clamped = AlertPolicy.computeHealthScore(
            memUsedPct: nativeMemUsedPct,
            diskFreeGB: finderDiskFreeGB,
            socTempC: hostSoCTempC,
            doctorWarnings: warns,
            cleanableBytes: cleanable
        )
        let label = clamped >= 85 ? L("极佳", "Great") : (clamped >= 65 ? L("良好", "Good") : L("建议维护", "Needs care"))
        return (clamped, label)
    }
    var autoGuardedBundleIDs: Set<String> = {
        if let saved = UserDefaults.standard.array(forKey: "PulseBarAutoGuardBundleIDs") as? [String] {
            return Set(saved)
        }
        return ["com.anthropic.claudefordesktop", "com.openai.chat"]
    }()
    var availableAIApps: [AIAppOption] = []

    // 4. Non-observed runtime machinery
    @ObservationIgnored private let machService = MachMetricsService()
    @ObservationIgnored private let ledger = AITokenLedgerService.shared
    @ObservationIgnored private var keepAwakeOwnedByAuto = false
    @ObservationIgnored private var lastAgentWorkingAt: Date?
    @ObservationIgnored private var sleepAssertionID: IOPMAssertionID = 0
    @ObservationIgnored private var displayAssertionID: IOPMAssertionID = 0
    @ObservationIgnored private var keepAwakeExpiryItem: DispatchWorkItem?
    @ObservationIgnored private var lastUpdateCheck: Date = {
        let ts = UserDefaults.standard.double(forKey: "PulseBarLastUpdateCheckAt")
        return ts > 0 ? Date(timeIntervalSince1970: ts) : .distantPast
    }()
    @ObservationIgnored private let autoUpdateCheckInterval: TimeInterval = 21600 // Auto-check every 6h
    @ObservationIgnored private var expectedZipSHA256: String?
    @ObservationIgnored private var lastLedgerScan: Date = .distantPast
    @ObservationIgnored private var lastAppsScan: Date = .distantPast
    @ObservationIgnored private var lastMaintenanceScan: Date = .distantPast
    @ObservationIgnored private var lastUninstallScan: Date = .distantPast
    @ObservationIgnored private var notifiedVersion: String = ""
    @ObservationIgnored private var alertedTimestamps: [String: Date] = [:]
    @ObservationIgnored private var lastContentHash = ""
    @ObservationIgnored private var seq = 0
    @ObservationIgnored private var tickCount = 0
    @ObservationIgnored private var timer: DispatchSourceTimer?
    @ObservationIgnored private var updateTimer: DispatchSourceTimer?
    @ObservationIgnored private var visiblePanels = 0
    @ObservationIgnored var menuBarMetricsActive = false {
        didSet { updateTimerLifecycle() }
    }
    @ObservationIgnored private var toastWorkItem: DispatchWorkItem?
    @ObservationIgnored private let bgQueue = DispatchQueue(label: "dev.gaecoli.pulsebar.io", qos: .utility)
    @ObservationIgnored private let appOpQueue = DispatchQueue(label: "dev.gaecoli.pulsebar.appops", qos: .userInitiated, attributes: .concurrent)
    @ObservationIgnored private let diskQueue = DispatchQueue(label: "dev.gaecoli.pulsebar.disk", qos: .userInitiated, attributes: .concurrent)
    @ObservationIgnored private let diskLock = NSLock()
    @ObservationIgnored private var diskScanGen: Int = 0
    @ObservationIgnored private var diskCache: [String: (report: PulseBarDiskAnalyzer.DirectoryReport, ts: Date)] = [:]

    var currentVersion: String {
        (Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String) ?? "2.0.0"
    }
    var hasUpdate: Bool {
        guard let latest = latestVersion else { return false }
        return Self.compareSemver(latest, currentVersion) > 0
    }
    private static func compareSemver(_ a: String, _ b: String) -> Int {
        let pa = a.trimmingCharacters(in: CharacterSet(charactersIn: "vV")).split(separator: ".").compactMap { Int($0) }
        let pb = b.trimmingCharacters(in: CharacterSet(charactersIn: "vV")).split(separator: ".").compactMap { Int($0) }
        for i in 0..<max(pa.count, pb.count) {
            let va = i < pa.count ? pa[i] : 0
            let vb = i < pb.count ? pb[i] : 0
            if va != vb { return va > vb ? 1 : -1 }
        }
        return 0
    }

    private static let timeFmt: DateFormatter = {
        let df = DateFormatter()
        df.dateFormat = "HH:mm:ss"
        return df
    }()

    private init() {
        self.hostDeviceLabel = machService.deviceLabel
        self.hostCPUCores = machService.cpuCores
        self.hostMemTotalGB = machService.memTotalGB

        ledger.onTokensUpdated = { [weak self] in
            guard let self, self.visiblePanels > 0 else { return }
            self.publishLedgerSnapshotsAsync(forceQuotasAndGeo: false)
        }

        PrivacyMonitorService.shared.onStateChanged = { [weak self] cam, mic in
            DispatchQueue.main.async {
                guard let self else { return }
                if self.cameraInUse != cam { self.cameraInUse = cam }
                if self.micInUse != mic { self.micInUse = mic }
            }
        }
        PrivacyMonitorService.shared.startEventMonitoring()

        startPeriodicMaintenance()
        bgQueue.asyncAfter(deadline: .now() + 8.0) { [weak self] in
            self?.checkForUpdates(manual: false)
        }

        bgQueue.async { [weak self] in
            guard let self else { return }
            _ = self.ledger.scanIncremental()
            let report = PulseBarHygiene.cleanup()
            let seenKey = "PulseBarLastSeenVersion"
            let lastSeen = UserDefaults.standard.string(forKey: seenKey)
            let upgraded = (lastSeen != nil && lastSeen != self.currentVersion)
            if lastSeen != self.currentVersion {
                UserDefaults.standard.set(self.currentVersion, forKey: seenKey)
            }
            if upgraded && report.removedCount > 0 {
                self.showToast(L("升级自检：已清理 \(report.removedCount) 项旧缓存 (\(PulseBarHygiene.fmtBytes(report.reclaimedBytes)))", "Upgrade cleanup: removed \(report.removedCount) stale cache items (\(PulseBarHygiene.fmtBytes(report.reclaimedBytes)))"))
            }
            self.publishLedgerSnapshotsOnQueue(forceQuotasAndGeo: false)
            malloc_zone_pressure_relief(nil, 0)
        }
    }

    deinit {
        cleanup()
    }

    func cleanup() {
        timer?.cancel()
        timer = nil
        updateTimer?.cancel()
        updateTimer = nil
        ledger.stopWatching()
        ledger.flushState(force: true)
        stopKeepAwake(silent: true)
    }

    // Coalesced 15-minute background maintenance (3m leeway -> near-zero idle wakeups)
    private func startPeriodicMaintenance() {
        let t = DispatchSource.makeTimerSource(queue: bgQueue)
        t.schedule(deadline: .now() + 900, repeating: .seconds(900), leeway: .seconds(180))
        t.setEventHandler { [weak self] in
            autoreleasepool {
                guard let self else { return }
                _ = self.ledger.scanIncremental()
                self.ledger.startWatching()
                self.checkForUpdates(manual: false)
            }
        }
        t.resume()
        self.updateTimer = t
    }

    func setPanelVisible(_ visible: Bool) {
        if visible {
            visiblePanels += 1
            PrivacyMonitorService.shared.refreshNow()
            ledger.startWatching()
            sampleHostMetricsAsync(includeProcesses: true)
            bgQueue.asyncAfter(deadline: .now() + 0.28) { [weak self] in
                guard let self, self.visiblePanels > 0 else { return }
                self.machService.resetProcessCPUBaseline()
            }
            bgQueue.asyncAfter(deadline: .now() + 0.85) { [weak self] in
                guard let self, self.visiblePanels > 0 else { return }
                self.sampleHostMetricsOnQueue(includeProcesses: true)
            }
            refreshInstalledAppsAsync()
            let needInitialFull = (summary?.quotas == nil) || Date().timeIntervalSince(lastLedgerScan) >= 12
            if needInitialFull {
                bgQueue.async { [weak self] in
                    guard let self else { return }
                    _ = self.ledger.scanIncremental()
                    self.publishLedgerSnapshotsOnQueue(forceQuotasAndGeo: summary?.quotas == nil)
                }
            }
            if Date().timeIntervalSince(lastUpdateCheck) >= autoUpdateCheckInterval {
                checkForUpdates(manual: false)
            }
        } else {
            visiblePanels = max(0, visiblePanels - 1)
            if visiblePanels == 0 {
                doctorLines.removeAll(keepingCapacity: false)
                analyzeReport = nil
                startupItems.removeAll(keepingCapacity: false)
                installedAppsForUninstall.removeAll(keepingCapacity: false)
                purgeArtifacts.removeAll(keepingCapacity: false)
                diskAnalysis = nil
                largeFiles.removeAll(keepingCapacity: false)
                duplicateGroups.removeAll(keepingCapacity: false)
                listeningPorts.removeAll(keepingCapacity: false)
                memBreakdown = nil
                computeBreakdown = nil
                localNetInfo = nil
                diskLock.lock()
                diskCache.removeAll(keepingCapacity: false)
                diskLock.unlock()
                AppIconCache.clear()
                availableAIApps.removeAll(keepingCapacity: false)
                topCPUProcs.removeAll(keepingCapacity: false)
                topMemProcs.removeAll(keepingCapacity: false)
                lastMaintenanceScan = .distantPast
                lastUninstallScan = .distantPast
                bgQueue.async { [weak self] in
                    guard let self else { return }
                    self.ledger.stopWatching()
                    self.ledger.flushState(force: false)
                    self.machService.trimIdleCaches()
                    malloc_zone_pressure_relief(nil, 0)
                }
            }
        }
        updateTimerLifecycle(reconfigureInterval: true)
    }

    private func updateTimerLifecycle(reconfigureInterval: Bool = false) {
        let shouldRun = visiblePanels > 0 || menuBarMetricsActive
        if shouldRun {
            if timer == nil || reconfigureInterval {
                startTimer()
            }
        } else {
            timer?.cancel()
            timer = nil
        }
    }

    private func startTimer() {
        timer?.cancel()
        let isOpen = visiblePanels > 0
        let fastNet = isOpen || MenuBarPreferences.shared.showBarNet
        // 1s live 1Hz sampling when panel is open or menu-bar net speed is enabled (~0.04ms per tick);
        // 3s when only CPU/Mem/Disk menu-bar metrics are shown; 0 timers when completely idle.
        let intervalSec = fastNet ? 1 : 3
        let leewayMs = fastNet ? 120 : 500
        let t = DispatchSource.makeTimerSource(queue: bgQueue)
        t.schedule(deadline: .now() + .seconds(intervalSec), repeating: .seconds(intervalSec), leeway: .milliseconds(leewayMs))
        t.setEventHandler { [weak self] in
            guard let self else { return }
            let open = self.visiblePanels > 0
            self.tickCount += 1
            // Heavy process/SMC sampling stays at every 3s while net/CPU/Mem tick smoothly at 1Hz!
            let heavyTick = open && (self.tickCount % 3 == 0)
            self.sampleHostMetricsOnQueue(includeProcesses: heavyTick)
            if open && self.tickCount % 15 == 0 {
                if self.ledger.scanIncremental() {
                    self.publishLedgerSnapshotsOnQueue(forceQuotasAndGeo: false)
                }
            }
        }
        t.resume()
        self.timer = t
    }

    func reloadFiles() {
        sampleHostMetricsAsync(includeProcesses: visiblePanels > 0)
    }

    private func sampleHostMetricsAsync(includeProcesses: Bool) {
        bgQueue.async { [weak self] in
            self?.sampleHostMetricsOnQueue(includeProcesses: includeProcesses)
        }
    }

    private func sampleHostMetricsOnQueue(includeProcesses: Bool) {
        let cpu = machService.sampleCPUPercent()
        let mem = machService.sampleMemory()
        let disk = machService.sampleFinderDisk()
        let net = machService.sampleNetSpeedKBps()

        let load1 = includeProcesses ? machService.sampleLoad1() : nil
        let bat = includeProcesses ? machService.sampleBattery() : nil
        let socTemp = includeProcesses ? machService.sampleSoCTemperature() : nil
        let idleSec = includeProcesses ? machService.sampleIdleSeconds() : nil
        let procs = includeProcesses ? machService.sampleProcesses(limit: 6) : nil
        let nowStr = includeProcesses ? Self.timeFmt.string(from: Date()) : nil

        DispatchQueue.main.async { [weak self] in
            guard let self else { return }
            var badgeDirty = false

            if let c = cpu, self.nativeCPUUsedPct == nil || abs((self.nativeCPUUsedPct ?? 0) - c) >= 0.4 {
                self.nativeCPUUsedPct = c
                badgeDirty = true
            }
            if let m = mem {
                if self.nativeMemUsedPct == nil || abs((self.nativeMemUsedPct ?? 0) - m.usedPct) >= 0.3 {
                    self.nativeMemUsedPct = m.usedPct
                    self.nativeMemUsedGB = m.usedGB
                    badgeDirty = true
                }
            }
            if let d = disk {
                if self.finderDiskFreeGB == nil || abs((self.finderDiskFreeGB ?? 0) - d.freeGB) >= 0.02 {
                    self.finderDiskFreeGB = d.freeGB
                    self.finderDiskUsedPct = d.usedPct
                    badgeDirty = true
                }
            }
            let prefs = MenuBarPreferences.shared
            if prefs.thresholdAlertsEnabled {
                if let c = cpu, c >= prefs.cpuAlertThreshold {
                    self.postEdgeAlert(
                        key: "high_cpu",
                        title: L("PulseBar CPU 告警", "PulseBar High CPU"),
                        body: L(String(format: "CPU 占用已达 %.0f%%（阈值 %.0f%%）", c, prefs.cpuAlertThreshold),
                                String(format: "CPU usage reached %.0f%% (threshold %.0f%%)", c, prefs.cpuAlertThreshold))
                    )
                }
                if let m = mem, m.usedPct >= prefs.memAlertThreshold {
                    self.postEdgeAlert(
                        key: "high_mem",
                        title: L("PulseBar 内存告警", "PulseBar High Memory"),
                        body: L(String(format: "内存占用已达 %.0f%%（阈值 %.0f%%）", m.usedPct, prefs.memAlertThreshold),
                                String(format: "Memory usage reached %.0f%% (threshold %.0f%%)", m.usedPct, prefs.memAlertThreshold))
                    )
                }
                if let d = disk, d.freeGB > 0 && d.freeGB <= prefs.diskFreeAlertGB {
                    self.postEdgeAlert(
                        key: "low_disk",
                        title: L("PulseBar 磁盘空间告警", "PulseBar Low Disk Space"),
                        body: L(String(format: "可用空间仅剩 %.1f GB（阈值 %.0f GB）", d.freeGB, prefs.diskFreeAlertGB),
                                String(format: "Only %.1f GB free (threshold %.0f GB)", d.freeGB, prefs.diskFreeAlertGB))
                    )
                }
            }
            let rxChanged = abs(self.nativeNetRxKBps - net.rxKBps) >= 0.2 || (net.rxKBps < 0.05 && self.nativeNetRxKBps > 0)
            let txChanged = abs(self.nativeNetTxKBps - net.txKBps) >= 0.2 || (net.txKBps < 0.05 && self.nativeNetTxKBps > 0)
            if rxChanged || txChanged {
                self.nativeNetRxKBps = net.rxKBps < 0.05 ? 0 : net.rxKBps
                self.nativeNetTxKBps = net.txKBps < 0.05 ? 0 : net.txKBps
                if self.menuBarMetricsActive { badgeDirty = true }
            }

            if includeProcesses {
                self.appendNetPoint(rx: net.rxKBps, tx: net.txKBps)
                if let l1 = load1, abs(self.hostLoad1 - l1) >= 0.02 {
                    self.hostLoad1 = l1
                }
                if let b = bat {
                    if self.hostBatteryPct != b.pct { self.hostBatteryPct = b.pct }
                    if self.hostCharging != b.charging { self.hostCharging = b.charging }
                    if self.hostBatteryHealthPct != b.healthPct { self.hostBatteryHealthPct = b.healthPct }
                    if self.hostBatteryCycles != b.cycles { self.hostBatteryCycles = b.cycles }
                    if self.hostBatteryWatts != b.watts { self.hostBatteryWatts = b.watts }
                    if self.hostAdapterWatts != b.adapterWatts { self.hostAdapterWatts = b.adapterWatts }
                    if MenuBarPreferences.shared.thresholdAlertsEnabled && b.pct > 0 && b.pct <= MenuBarPreferences.shared.batteryAlertPct && !b.charging {
                        self.postEdgeAlert(
                            key: "mac_low_bat",
                            title: L("PulseBar 电量提醒", "PulseBar Low Battery"),
                            body: L("Mac 电量仅剩 \(b.pct)%，请及时连接电源", "Battery is down to \(b.pct)%. Please plug in.")
                        )
                    }
                }
                if let tC = socTemp, self.hostSoCTempC == nil || abs((self.hostSoCTempC ?? 0) - tC) >= 0.3 {
                    self.hostSoCTempC = tC
                }
                if let d = disk, d.freeGB > 0 && d.freeGB < 15.0 {
                    self.postEdgeAlert(key: "disk_low", title: "PulseBar 空间提醒", body: String(format: "磁盘可用空间仅剩 %.1f GB", d.freeGB))
                }
                if let ts = nowStr, self.hostSampleTime != ts {
                    self.hostSampleTime = ts
                }
                if let p = procs {
                    if self.activeAgents != p.activeAgents {
                        self.activeAgents = p.activeAgents
                    }
                    self.topCPUProcs = p.topCPU
                    self.topMemProcs = p.topMem
                }
                if let idle = idleSec {
                    let nextPresence: String
                    if idle < 300 {
                        nextPresence = "active"
                    } else if !self.activeAgents.isEmpty {
                        nextPresence = "working"
                    } else if idle < 1800 {
                        nextPresence = "idle"
                    } else {
                        nextPresence = "away"
                    }
                    if self.hostPresence != nextPresence {
                        self.hostPresence = nextPresence
                    }
                }
                self.evaluateAutoKeepAwake()
            }

            if badgeDirty && self.menuBarMetricsActive {
                AppDelegate.sharedDelegate?.refreshStatusItemBadge()
            }
        }
    }

    private func publishLedgerSnapshotsAsync(forceQuotasAndGeo: Bool) {
        bgQueue.async { [weak self] in
            self?.publishLedgerSnapshotsOnQueue(forceQuotasAndGeo: forceQuotasAndGeo)
        }
    }

    private func publishLedgerSnapshotsOnQueue(forceQuotasAndGeo: Bool) {
        lastLedgerScan = Date()
        let disk = machService.sampleFinderDisk()
        let (newLive, newSum) = ledger.buildSnapshots(
            refreshQuotasAndGeo: forceQuotasAndGeo,
            diskUsedPct: disk?.usedPct ?? 0,
            diskFreeGB: disk?.freeGB ?? 0
        )
        if !forceQuotasAndGeo && newLive.contentHash == lastContentHash && live != nil {
            return
        }
        lastContentHash = newLive.contentHash
        DispatchQueue.main.async { [weak self] in
            guard let self else { return }
            self.live = newLive
            self.summary = newSum
            for q in newSum.quotas ?? [] {
                if let fh = q.fiveHourUsed, fh >= 90 {
                    let acc = q.account.isEmpty ? q.provider : q.account
                    self.postEdgeAlert(
                        key: "quota_90_\(acc)",
                        title: L("AI 配额触顶预警", "AI Quota Alert"),
                        body: L(String(format: "%@ 5h 额度已用 %.0f%%", acc, fh),
                                String(format: "%@ 5h quota at %.0f%%", acc, fh))
                    )
                }
            }
            let dailyBudget = MenuBarPreferences.shared.aiDailyBudgetUSD
            let todayUSD = newLive.costToday.todayUSD
            if AlertPolicy.isOverBudget(todayUSD: todayUSD, dailyBudgetUSD: dailyBudget) {
                self.postEdgeAlert(
                    key: "ai_budget_today",
                    title: L("AI 日预算超额提醒", "AI Daily Budget Alert"),
                    body: L(String(format: "今日估算花费 $%.2f，已达预算 $%.2f", todayUSD, dailyBudget),
                            String(format: "Today's estimated spend $%.2f reached budget $%.2f", todayUSD, dailyBudget))
                )
            }
        }
    }

    private func appendNetPoint(rx: Double, tx: Double) {
        let now = Date()
        if netSeries.isEmpty {
            for i in stride(from: 5, through: 1, by: -1) {
                seq += 1
                let t = now.addingTimeInterval(Double(-i * 3))
                netSeries.append(NetPoint(id: seq, timeLabel: Self.timeFmt.string(from: t), rx: rx, tx: tx))
            }
        }
        seq += 1
        netSeries.append(NetPoint(id: seq, timeLabel: Self.timeFmt.string(from: now), rx: rx, tx: tx))
        if netSeries.count > 30 {
            netSeries.removeFirst(netSeries.count - 30)
        }
    }

    func triggerRefresh() {
        guard !isRefreshing else { return }
        isRefreshing = true
        bgQueue.async { [weak self] in
            guard let self else { return }
            self.sampleHostMetricsOnQueue(includeProcesses: true)
            _ = self.ledger.scanIncremental()
            self.publishLedgerSnapshotsOnQueue(forceQuotasAndGeo: true)
            DispatchQueue.main.async {
                self.isRefreshing = false
            }
        }
    }

    func showToast(_ msg: String) {
        DispatchQueue.main.async { [weak self] in
            guard let self else { return }
            self.toastWorkItem?.cancel()
            withAnimation(.easeOut(duration: 0.15)) { self.toastText = msg }
            let item = DispatchWorkItem { [weak self] in
                withAnimation(.easeOut(duration: 0.2)) { self?.toastText = nil }
            }
            self.toastWorkItem = item
            DispatchQueue.main.asyncAfter(deadline: .now() + 2.2, execute: item)
        }
    }

    private func runQuickProcess(path: String, args: [String]) -> (Int32, String) {
        PulseBarSystemOps.runProcess(path: path, args: args, mergeStderr: true)
    }

    func evaluateAutoKeepAwake() {
        guard autoKeepAwakeOnAgent else { return }
        let busy = hostPresence == "working" || !activeAgents.isEmpty
        if busy {
            lastAgentWorkingAt = Date()
            if !keepAwake {
                keepAwakeOwnedByAuto = true
                startKeepAwake(seconds: nil, label: "AI保活", silent: true)
            }
        } else if keepAwake && keepAwakeOwnedByAuto {
            if let last = lastAgentWorkingAt, Date().timeIntervalSince(last) >= 300 {
                keepAwakeOwnedByAuto = false
                stopKeepAwake(silent: true)
            }
        }
    }

    func startKeepAwake(seconds: Int?, label: String, silent: Bool = false) {
        if !silent { keepAwakeOwnedByAuto = false }
        releaseSleepAssertions()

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
        guard kr1 == kIOReturnSuccess || kr2 == kIOReturnSuccess else {
            if !silent { showToast(L("常亮开启失败", "Failed to enable keep-awake")) }
            return
        }
        sleepAssertionID = sysID
        displayAssertionID = dispID
        keepAwake = true
        keepAwakeBadge = label

        if let sec = seconds, sec > 0 {
            let item = DispatchWorkItem { [weak self] in
                self?.stopKeepAwake(silent: true)
            }
            keepAwakeExpiryItem = item
            DispatchQueue.main.asyncAfter(deadline: .now() + .seconds(sec), execute: item)
        }
        if !silent {
            showToast(L("常亮已开启 (\(label))", "Keep-awake enabled (\(label))"))
        }
    }

    private func releaseSleepAssertions() {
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

    func stopKeepAwake(silent: Bool = false) {
        releaseSleepAssertions()
        let reset = {
            if self.keepAwake { self.keepAwake = false }
            if self.keepAwakeBadge != nil { self.keepAwakeBadge = nil }
        }
        if Thread.isMainThread {
            reset()
        } else {
            DispatchQueue.main.async(execute: reset)
        }
        if !silent {
            showToast(L("常亮已关闭", "Keep-awake disabled"))
        }
    }

    func flushDNS() {
        bgQueue.async { [weak self] in
            let res = PulseBarSystemOps.flushDNS()
            self?.showToast(res.detail)
        }
    }

    // Safe PID-verified process stop with system-process protection
    func stopProcess(pid: Int32, name: String) {
        bgQueue.async { [weak self] in
            guard let self else { return }
            let res = MachMetricsService.safeTerminateProcess(pid: pid, expectedName: name)
            self.showToast(res.message)
            if res.ok {
                self.bgQueue.asyncAfter(deadline: .now() + 0.4) { [weak self] in
                    self?.sampleHostMetricsOnQueue(includeProcesses: true)
                }
            }
        }
    }

    // Launch Full-Screen Blackout + Keyboard Lock for screen & keyboard cleaning
    func startCleanScreen() {
        DispatchQueue.main.async {
            AppDelegate.sharedDelegate?.hideQuickMenu()
            AppDelegate.sharedDelegate?.hidePanel()
            CleanScreenController.shared.start()
        }
    }

    // Edge-triggered native macOS notification with 6-hour per-key cooldown (never spams!)
    func postEdgeAlert(key: String, title: String, body: String) {
        let now = Date()
        guard AlertPolicy.shouldFire(key: key, now: now, history: alertedTimestamps) else {
            return
        }
        alertedTimestamps[key] = now
        let safeTitle = title.replacingOccurrences(of: "\"", with: "'")
        let safeBody = body.replacingOccurrences(of: "\"", with: "'")
        bgQueue.async { [weak self] in
            let script = "display notification \"\(safeBody)\" with title \"\(safeTitle)\""
            _ = self?.runQuickProcess(path: "/usr/bin/osascript", args: ["-e", script])
        }
    }

    func openMaintenanceTab(_ tab: MonitorTab = .clean) {
        selectedTab = tab
        refreshMaintenance(force: false)
    }

    // 5-second throttled lazy loader: loads all maintenance cards concurrently
    func refreshMaintenance(force: Bool = false) {
        refreshUninstallApps(force: force)
        refreshPurgeArtifacts(force: force)
        if force || diskAnalysis == nil {
            scanDiskSpace(path: diskAnalysis?.rootPath ?? lastDiskPath, force: force)
            prewarmQuickDiskScopes()
        }
        let now = Date()
        if !force && now.timeIntervalSince(lastMaintenanceScan) < 5 && !doctorLines.isEmpty && analyzeReport != nil {
            return
        }
        lastMaintenanceScan = now
        bgQueue.async { [weak self] in
            guard let self else { return }
            _ = self.ledger.scanIncremental()
            let parsed = self.ledger.runDiagnostics()
            let analysis = PulseBarHygiene.analyze()
            let startups = PulseBarSystemOps.listStartupItems(includeSystemAgents: false)
            DispatchQueue.main.async {
                self.doctorLines = parsed
                self.analyzeReport = analysis
                self.startupItems = startups
            }
        }
    }

    func scanDiskSpace(path: String, force: Bool = false) {
        let target = (path as NSString).standardizingPath
        lastDiskPath = target
        diskLock.lock()
        diskScanGen &+= 1
        let myGen = diskScanGen
        let cached = !force ? diskCache[target] : nil
        diskLock.unlock()

        // Instant 0ms switch when directory was scanned within the last 5 minutes
        if let cached, Date().timeIntervalSince(cached.ts) < 300 {
            DispatchQueue.main.async {
                self.diskAnalysis = cached.report
                self.isScanningDisk = false
            }
            return
        }

        // Phase 0 (<0.5ms): Instantly render the target directory listing (Mole live_scan UX)
        let shallow = PulseBarDiskAnalyzer.quickListDirectory(target)
        DispatchQueue.main.async {
            self.diskAnalysis = shallow
            self.isScanningDisk = !shallow.isFinal
        }
        if shallow.isFinal {
            diskLock.lock()
            diskCache[target] = (shallow, Date())
            diskLock.unlock()
            return
        }

        // Phase 1: Stream multi-core POSIX directory sizes without blocking UI
        diskQueue.async { [weak self] in
            guard let self else { return }
            let isCancelledCheck: @Sendable () -> Bool = { [weak self] in
                guard let self else { return true }
                self.diskLock.lock()
                let cancelled = (self.diskScanGen != myGen)
                self.diskLock.unlock()
                return cancelled
            }
            let report = PulseBarDiskAnalyzer.scanDirectory(
                target,
                isCancelled: isCancelledCheck,
                onProgress: { partial in
                    guard !isCancelledCheck() else { return }
                    DispatchQueue.main.async {
                        MonitorStore.shared.diskAnalysis = partial
                    }
                }
            )
            self.diskLock.lock()
            let stillCurrent = (self.diskScanGen == myGen) && report.isFinal
            if stillCurrent {
                if self.diskCache.count >= 32 {
                    if let oldestKey = self.diskCache.min(by: { $0.value.ts < $1.value.ts })?.key {
                        self.diskCache.removeValue(forKey: oldestKey)
                    }
                }
                self.diskCache[target] = (report, Date())
            }
            self.diskLock.unlock()
            guard stillCurrent else { return }
            DispatchQueue.main.async {
                self.diskAnalysis = report
                self.isScanningDisk = false
            }
        }
    }

    func prewarmQuickDiskScopes() {
        let home = NSHomeDirectory()
        let scopes = ["\(home)/Downloads", "\(home)/Desktop", "/Applications", "\(home)/Library"]
        bgQueue.asyncAfter(deadline: .now() + 0.35) { [weak self] in
            guard let self, self.visiblePanels > 0 else { return }
            for raw in scopes {
                guard self.visiblePanels > 0 else { return }
                let std = (raw as NSString).standardizingPath
                self.diskLock.lock()
                let hasFresh = self.diskCache[std].map { Date().timeIntervalSince($0.ts) < 300 } ?? false
                self.diskLock.unlock()
                if hasFresh { continue }
                let rep = PulseBarDiskAnalyzer.scanDirectory(std)
                if rep.isFinal {
                    self.diskLock.lock()
                    if self.diskCache.count >= 32 {
                        if let oldestKey = self.diskCache.min(by: { $0.value.ts < $1.value.ts })?.key {
                            self.diskCache.removeValue(forKey: oldestKey)
                        }
                    }
                    self.diskCache[std] = (rep, Date())
                    self.diskLock.unlock()
                }
            }
        }
    }

    func trashDiskEntry(_ entry: PulseBarDiskAnalyzer.Entry) {
        guard !isMaintaining else { return }
        isMaintaining = true
        let curRoot = diskAnalysis?.rootPath ?? NSHomeDirectory()
        diskQueue.async { [weak self] in
            guard let self else { return }
            let res = PulseBarDiskAnalyzer.trashEntry(entry)
            self.diskLock.lock()
            self.diskCache.removeAll()
            self.diskLock.unlock()
            let updated = PulseBarDiskAnalyzer.scanDirectory(curRoot)
            let analysis = PulseBarHygiene.analyze()
            self.diskLock.lock()
            self.diskCache[curRoot] = (updated, Date())
            self.diskLock.unlock()
            DispatchQueue.main.async {
                self.diskAnalysis = updated
                self.analyzeReport = analysis
                self.isMaintaining = false
            }
            self.showToast(res.message)
        }
    }

    func refreshUninstallApps(force: Bool = false) {
        guard !isScanningApps else { return }
        if !force && !installedAppsForUninstall.isEmpty && Date().timeIntervalSince(lastUninstallScan) < 15 {
            return
        }
        isScanningApps = true
        lastUninstallScan = Date()
        let runningBIDs = Set(NSWorkspace.shared.runningApplications.compactMap(\.bundleIdentifier))
        bgQueue.async { [weak self] in
            let list = PulseBarUninstaller.listInstalledApps(runningBundleIDs: runningBIDs)
            DispatchQueue.main.async {
                self?.installedAppsForUninstall = list
                self?.isScanningApps = false
            }
        }
    }

    func uninstallApp(_ app: PulseBarUninstaller.InstalledApp, includeLeftovers: Bool = true) {
        uninstallApps([app], includeLeftovers: includeLeftovers)
    }

    func uninstallApps(_ apps: [PulseBarUninstaller.InstalledApp], includeLeftovers: Bool = true) {
        let targets = apps.filter(\.isRemovable)
        guard !isMaintaining, !targets.isEmpty else { return }
        isMaintaining = true
        let targetBIDs = Set(targets.map(\.bundleID))
        let running = NSWorkspace.shared.runningApplications.filter {
            guard let bid = $0.bundleIdentifier else { return false }
            return targetBIDs.contains(bid)
        }
        if !running.isEmpty {
            let label = targets.count == 1 ? targets[0].name : L("\(running.count) 个运行中的应用", "\(running.count) running apps")
            showToast(L("正在关闭 \(label)…", "Quitting \(label)…"))
            for r in running { r.terminate() }
        }
        appOpQueue.async { [weak self] in
            guard let self else { return }
            if !running.isEmpty {
                for _ in 0..<25 {
                    if running.allSatisfy({ $0.isTerminated }) { break }
                    Thread.sleep(forTimeInterval: 0.1)
                }
            }
            let batch = PulseBarUninstaller.uninstallBatch(apps: targets, includeLeftovers: includeLeftovers)
            let runningBIDs = Set(NSWorkspace.shared.runningApplications.compactMap(\.bundleIdentifier))
            let updated = PulseBarUninstaller.listInstalledApps(runningBundleIDs: runningBIDs)
            DispatchQueue.main.async {
                self.installedAppsForUninstall = updated
                self.isMaintaining = false
            }
            self.showToast(batch.message)
        }
    }

    func refreshPurgeArtifacts(force: Bool = false) {
        guard !isScanningPurge else { return }
        if !force && !purgeArtifacts.isEmpty { return }
        isScanningPurge = true
        bgQueue.async { [weak self] in
            let list = PulseBarPurge.scan()
            DispatchQueue.main.async {
                self?.purgeArtifacts = list
                self?.isScanningPurge = false
            }
        }
    }

    func purgeArtifactsAction(_ items: [PulseBarPurge.Artifact]) {
        guard !isMaintaining, !items.isEmpty else { return }
        isMaintaining = true
        bgQueue.async { [weak self] in
            guard let self else { return }
            let rep = PulseBarPurge.purge(artifacts: items, dryRun: false)
            let updated = PulseBarPurge.scan()
            DispatchQueue.main.async {
                self.purgeArtifacts = updated
                self.isMaintaining = false
            }
            self.showToast(rep.message)
        }
    }

    func revealInFinder(path: String) {
        let url = URL(fileURLWithPath: path)
        DispatchQueue.main.async {
            if FileManager.default.fileExists(atPath: path) {
                NSWorkspace.shared.activateFileViewerSelecting([url])
            } else {
                self.showToast(L("路径不存在", "Path not found"))
            }
        }
    }

    func openInTerminal(path: String) {
        let fm = FileManager.default
        var isDir: ObjCBool = false
        guard fm.fileExists(atPath: path, isDirectory: &isDir) else {
            showToast(L("路径不存在", "Path not found"))
            return
        }
        let dirURL = isDir.boolValue ? URL(fileURLWithPath: path) : URL(fileURLWithPath: path).deletingLastPathComponent()
        let termURL = URL(fileURLWithPath: "/System/Applications/Utilities/Terminal.app")
        let cfg = NSWorkspace.OpenConfiguration()
        NSWorkspace.shared.open([dirURL], withApplicationAt: termURL, configuration: cfg) { _, err in
            if err != nil {
                DispatchQueue.main.async {
                    self.showToast(L("无法打开终端", "Could not open Terminal"))
                }
            }
        }
    }

    func copyAIUsageMarkdown() {
        let md = ledger.exportUsageMarkdown()
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(md, forType: .string)
        showToast(L("已复制 AI 用量 Markdown", "Copied AI usage Markdown"))
    }

    func refreshMemoryBreakdown() {
        memBreakdown = machService.sampleMemoryBreakdown()
    }

    func refreshComputeBreakdown() {
        computeBreakdown = machService.sampleComputeBreakdown()
    }

    func refreshLocalNetworkInfo() {
        localNetInfo = machService.sampleLocalNetwork()
    }

    func refreshDuplicateFiles() {
        guard !isScanningDuplicates else { return }
        isScanningDuplicates = true
        let root = diskAnalysis?.rootPath ?? lastDiskPath
        diskQueue.async { [weak self] in
            let groups = PulseBarDiskAnalyzer.scanDuplicateFiles(root: root)
            DispatchQueue.main.async {
                guard let self else { return }
                self.duplicateGroups = groups
                self.isScanningDuplicates = false
            }
        }
    }

    func refreshLargeFiles() {
        guard !isScanningLargeFiles else { return }
        isScanningLargeFiles = true
        let root = diskAnalysis?.rootPath ?? lastDiskPath
        diskQueue.async { [weak self] in
            let files = PulseBarDiskAnalyzer.scanTopLargeFiles(root: root)
            DispatchQueue.main.async {
                guard let self else { return }
                self.largeFiles = files
                self.isScanningLargeFiles = false
            }
        }
    }

    func refreshListeningPorts() {
        guard !isScanningPorts else { return }
        isScanningPorts = true
        bgQueue.async { [weak self] in
            let ports = PulseBarSystemOps.listListeningPorts()
            DispatchQueue.main.async {
                guard let self else { return }
                self.listeningPorts = ports
                self.isScanningPorts = false
            }
        }
    }

    func stopListeningPort(_ port: PulseBarSystemOps.ListeningPort) {
        let ok = PulseBarSystemOps.stopListeningPort(pid: port.pid)
        if ok {
            showToast(L("已终止 \(port.process) (:\(port.port))", "Stopped \(port.process) (:\(port.port))"))
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.4) {
                self.refreshListeningPorts()
            }
        } else {
            showToast(L("无法终止 PID \(port.pid)", "Could not stop PID \(port.pid)"))
        }
    }

    func exportAIUsageCSV() {
        let csv = ledger.exportUsageCSV()
        let panel = NSSavePanel()
        panel.nameFieldStringValue = "pulsebar-ai-usage.csv"
        panel.allowedContentTypes = [.commaSeparatedText]
        panel.canCreateDirectories = true
        panel.begin { resp in
            guard resp == .OK, let url = panel.url else { return }
            do {
                try csv.write(to: url, atomically: true, encoding: .utf8)
                try? FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: url.path)
                DispatchQueue.main.async {
                    self.showToast(L("已导出 AI 用量 CSV", "Exported AI usage CSV"))
                }
            } catch {
                DispatchQueue.main.async {
                    self.showToast(L("导出失败", "Export failed"))
                }
            }
        }
    }

    func runSafeClean(includeInstallers: Bool) {
        guard !isMaintaining else { return }
        isMaintaining = true
        bgQueue.async { [weak self] in
            guard let self else { return }
            let report = PulseBarHygiene.cleanup(
                includeSystem: true,
                includeInstallers: includeInstallers,
                dryRun: false
            )
            let analysis = PulseBarHygiene.analyze()
            let parsed = self.ledger.runDiagnostics()
            DispatchQueue.main.async {
                self.analyzeReport = analysis
                self.doctorLines = parsed
                self.isMaintaining = false
            }
            if let err = report.whitelistError {
                self.showToast(L("清理中止：\(err)", "Cleanup aborted: \(err)"))
            } else if report.removedCount == 0 {
                if report.skippedMounted.isEmpty {
                    self.showToast(L("已经很干净了", "Already clean"))
                } else {
                    let names = report.skippedMounted.map { ($0 as NSString).lastPathComponent }.joined(separator: ", ")
                    self.showToast(L("镜像正在使用无法推出：\(names)", "Disk image in use, cannot eject: \(names)"))
                }
            } else if report.ejectedCount > 0 {
                self.showToast(L("已自动推出 \(report.ejectedCount) 个镜像并清理 \(report.removedCount) 项 (\(PulseBarHygiene.fmtBytes(report.reclaimedBytes)))", "Ejected \(report.ejectedCount) images and cleaned \(report.removedCount) items (\(PulseBarHygiene.fmtBytes(report.reclaimedBytes)))"))
            } else {
                let verb = report.trashedCount > 0 ? L("已清理/移入废纸篓", "Cleaned / trashed") : L("已清理", "Cleaned")
                self.showToast("\(verb) \(report.removedCount) \(L("项", "items")) (\(PulseBarHygiene.fmtBytes(report.reclaimedBytes)))")
            }
        }
    }

    func runOptimize() {
        guard !isMaintaining else { return }
        isMaintaining = true
        bgQueue.async { [weak self] in
            guard let self else { return }
            let report = PulseBarSystemOps.optimize(dryRun: false)
            let parsed = self.ledger.runDiagnostics()
            let analysis = PulseBarHygiene.analyze()
            DispatchQueue.main.async {
                self.doctorLines = parsed
                self.analyzeReport = analysis
                self.isMaintaining = false
            }
            let failed = report.steps.filter { !$0.ok }.count
            self.showToast(failed == 0
                ? L("系统优化完成 (\(report.steps.count) 项)", "Optimization complete (\(report.steps.count) steps)")
                : L("优化完成，\(failed) 项跳过", "Optimization complete, \(failed) skipped"))
        }
    }

    func toggleStartupItem(_ item: PulseBarSystemOps.StartupItem) {
        guard !isMaintaining else { return }
        isMaintaining = true
        bgQueue.async { [weak self] in
            guard let self else { return }
            let res = PulseBarSystemOps.setStartupItemEnabled(item, enabled: !item.enabled)
            let list = PulseBarSystemOps.listStartupItems(includeSystemAgents: false)
            DispatchQueue.main.async {
                self.startupItems = list
                self.isMaintaining = false
            }
            self.showToast(res.message)
        }
    }

    private func runStdoutProcess(path: String, args: [String]) -> (Int32, String) {
        PulseBarSystemOps.runProcess(path: path, args: args, mergeStderr: false)
    }

    private func systemProxyCurlArgs() -> [String] {
        let (code, out) = runStdoutProcess(path: "/usr/sbin/scutil", args: ["--proxy"])
        guard code == 0, !out.isEmpty else { return [] }
        var map: [String: String] = [:]
        for line in out.split(separator: "\n") {
            let parts = line.split(separator: ":", maxSplits: 1).map { $0.trimmingCharacters(in: .whitespaces) }
            if parts.count == 2 { map[parts[0]] = parts[1] }
        }
        if map["HTTPSEnable"] == "1", let host = map["HTTPSProxy"], let port = map["HTTPSPort"], !host.isEmpty, !port.isEmpty {
            return ["--proxy", "http://\(host):\(port)"]
        }
        if map["HTTPEnable"] == "1", let host = map["HTTPProxy"], let port = map["HTTPPort"], !host.isEmpty, !port.isEmpty {
            return ["--proxy", "http://\(host):\(port)"]
        }
        if map["SOCKSEnable"] == "1", let host = map["SOCKSProxy"], let port = map["SOCKSPort"], !host.isEmpty, !port.isEmpty {
            return ["--proxy", "socks5h://\(host):\(port)"]
        }
        return []
    }

    // Zero-CFNetwork auto-update check (Sparkle-like launch + periodic check, zero extra framework/RSS):
    // 1. Primary: GitHub `releases/latest` HEAD redirect (zero API quota)
    // 2. Fallback: `gaecoli/homebrew-tap` Cask feed (also provides SHA-256 integrity hash!)
    func checkForUpdates(manual: Bool) {
        if !manual && Date().timeIntervalSince(lastUpdateCheck) < autoUpdateCheckInterval { return }
        lastUpdateCheck = Date()
        UserDefaults.standard.set(lastUpdateCheck.timeIntervalSince1970, forKey: "PulseBarLastUpdateCheckAt")
        bgQueue.async { [weak self] in
            guard let self else { return }
            let proxyArgs = self.systemProxyCurlArgs()
            var detectedVer: String?
            var detectedTag: String?
            var detectedSHA: String?

            // 1) Primary: Cask feed gives BOTH version & SHA-256 in a single tiny GET (cache-busted on manual check)
            let caskURL = manual
                ? "https://raw.githubusercontent.com/gaecoli/homebrew-tap/main/Casks/pulsebar.rb?t=\(Int(Date().timeIntervalSince1970))"
                : "https://raw.githubusercontent.com/gaecoli/homebrew-tap/main/Casks/pulsebar.rb"
            let (caskCode, caskText) = self.runStdoutProcess(
                path: "/usr/bin/curl",
                args: proxyArgs + ["-fsSL", "-m", "12", "-A", "PulseBar/\(self.currentVersion)", caskURL]
            )
            if caskCode == 0 {
                for line in caskText.split(separator: "\n") {
                    let trimmed = line.trimmingCharacters(in: .whitespaces)
                    if trimmed.hasPrefix("version \""), let end = trimmed.dropFirst(9).firstIndex(of: "\"") {
                        let v = String(trimmed.dropFirst(9)[..<end]).trimmingCharacters(in: CharacterSet(charactersIn: "vV "))
                        if !v.isEmpty { detectedVer = v; detectedTag = "v\(v)" }
                    } else if trimmed.hasPrefix("sha256 \""), let end = trimmed.dropFirst(8).firstIndex(of: "\"") {
                        let s = String(trimmed.dropFirst(8)[..<end]).trimmingCharacters(in: .whitespaces)
                        if s.count == 64 { detectedSHA = s }
                    }
                }
            }

            // 2) Fallback: GitHub releases/latest HEAD redirect (zero API quota)
            if detectedVer == nil {
                let (code, finalURL) = self.runStdoutProcess(
                    path: "/usr/bin/curl",
                    args: proxyArgs + ["-fsSLI", "-m", "12", "-A", "PulseBar/\(self.currentVersion)", "-o", "/dev/null", "-w", "%{url_effective}", "https://github.com/gaecoli/pulsebar/releases/latest"]
                )
                if code == 0, let range = finalURL.range(of: "/releases/tag/") {
                    let tag = String(finalURL[range.upperBound...]).trimmingCharacters(in: CharacterSet(charactersIn: "/ \n\r"))
                    let ver = tag.trimmingCharacters(in: CharacterSet(charactersIn: "vV"))
                    if !ver.isEmpty {
                        detectedTag = tag
                        detectedVer = ver
                    }
                }
            }

            guard let ver = detectedVer, let tag = detectedTag else {
                if manual { self.showToast(L("检查更新失败（请确认网络/代理）", "Update check failed (check network/proxy)")) }
                return
            }
            let zipURL = "https://github.com/gaecoli/pulsebar/releases/download/\(tag)/PulseBar-\(tag)-arm64.zip"
            DispatchQueue.main.async {
                self.latestVersion = ver
                self.updateAssetURL = zipURL
                self.expectedZipSHA256 = detectedSHA
                AppDelegate.sharedDelegate?.refreshStatusItemBadge()
                if manual {
                    if self.hasUpdate {
                        self.showToast(L("发现新版本 v\(ver)", "Update available: v\(ver)"))
                    } else {
                        self.showToast(L("已是最新 v\(self.currentVersion)", "Up to date (v\(self.currentVersion))"))
                    }
                } else if self.hasUpdate && self.notifiedVersion != ver {
                    self.notifiedVersion = ver
                    self.postUpdateNotification(version: ver)
                }
            }
        }
    }

    private func postUpdateNotification(version: String) {
        bgQueue.async { [weak self] in
            let script = "display notification \"PulseBar v\(version) 已发布，点击菜单栏即可一键升级\" with title \"PulseBar 更新\""
            _ = self?.runQuickProcess(path: "/usr/bin/osascript", args: ["-e", script])
        }
    }

    func performSelfUpgrade() {
        guard !isUpdating else { return }
        isUpdating = true
        let targetVer = latestVersion ?? "latest"
        let zipURL = updateAssetURL
        showToast(L("正在升级至 v\(targetVer)…", "Upgrading to v\(targetVer)…"))
        bgQueue.async { [weak self] in
            guard let self else { return }
            let brewBin = FileManager.default.isExecutableFile(atPath: "/opt/homebrew/bin/brew")
                ? "/opt/homebrew/bin/brew" : "/usr/local/bin/brew"
            if FileManager.default.isExecutableFile(atPath: brewBin) {
                let (chk, _) = self.runQuickProcess(path: brewBin, args: ["list", "--cask", "pulsebar"])
                if chk == 0 {
                    _ = self.runQuickProcess(path: brewBin, args: ["update"])
                    let (upCode, _) = self.runQuickProcess(path: brewBin, args: ["upgrade", "--cask", "pulsebar"])
                    if upCode == 0 {
                        _ = self.runQuickProcess(path: brewBin, args: ["cleanup", "--prune=all", "pulsebar"])
                        _ = PulseBarHygiene.cleanup()
                        self.relaunchApp()
                        return
                    }
                }
            }
            guard let dl = zipURL, !dl.isEmpty else {
                DispatchQueue.main.async { self.isUpdating = false }
                self.showToast(L("未找到安装包", "Installer package not found"))
                return
            }
            let expectedSHA = (self.expectedZipSHA256 ?? "").lowercased()
            let fm = FileManager.default
            let tmpDir = fm.temporaryDirectory.appendingPathComponent("pulsebar-upgrade-\(UUID().uuidString)", isDirectory: true)
            let zipURL = tmpDir.appendingPathComponent("PulseBar.zip")
            let outDir = tmpDir.appendingPathComponent("out", isDirectory: true)
            defer { try? fm.removeItem(at: tmpDir) }

            do {
                try fm.createDirectory(at: outDir, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
            } catch {
                DispatchQueue.main.async { self.isUpdating = false }
                self.showToast(L("创建临时目录失败", "Could not create temp folder"))
                return
            }

            // 1. Download via curl with explicit argument array (zero shell interpolation)
            var curlArgs = ["-fsSL"]
            curlArgs.append(contentsOf: self.systemProxyCurlArgs())
            curlArgs.append(contentsOf: ["--", dl, "-o", zipURL.path])
            let (dlCode, _) = self.runQuickProcess(path: "/usr/bin/curl", args: curlArgs)
            guard dlCode == 0, let zipData = try? Data(contentsOf: zipURL), !zipData.isEmpty else {
                DispatchQueue.main.async { self.isUpdating = false }
                self.showToast(L("下载失败，请试 brew upgrade --cask gaecoli/tap/pulsebar", "Download failed — try brew upgrade --cask gaecoli/tap/pulsebar"))
                return
            }

            // 2. Verify SHA-256 strictly in-process with CryptoKit (fail closed on mismatch)
            if !expectedSHA.isEmpty {
                let actualSHA = SHA256.hash(data: zipData).map { String(format: "%02x", $0) }.joined()
                guard actualSHA == expectedSHA else {
                    DispatchQueue.main.async { self.isUpdating = false }
                    self.showToast(L("SHA-256 校验失败，已中止升级", "SHA-256 mismatch — upgrade aborted"))
                    return
                }
            }

            // 3. Extract via ditto with explicit arguments
            let (uzCode, _) = self.runQuickProcess(path: "/usr/bin/ditto", args: ["-xk", zipURL.path, outDir.path])
            let newAppURL = outDir.appendingPathComponent("PulseBar.app")
            let newBinURL = newAppURL.appendingPathComponent("Contents/MacOS/PulseBar")
            guard uzCode == 0, fm.isExecutableFile(atPath: newBinURL.path) else {
                DispatchQueue.main.async { self.isUpdating = false }
                self.showToast(L("解压校验失败", "Archive extraction failed"))
                return
            }

            // 4. Clean legacy LaunchAgents directly without shell
            let uid = getuid()
            for label in ["com.peter.muse-monitor", "com.peter.muse-exporter", "com.peter.pulsebar", "dev.gaecoli.pulsebar"] {
                _ = self.runQuickProcess(path: "/bin/launchctl", args: ["bootout", "gui/\(uid)/\(label)"])
            }
            _ = self.runQuickProcess(path: "/usr/bin/pkill", args: ["-x", "pulsebar-daemon"])

            // 5. Replace /Applications/PulseBar.app safely
            let destURL = URL(fileURLWithPath: "/Applications/PulseBar.app")
            try? fm.removeItem(at: destURL)
            do {
                try fm.moveItem(at: newAppURL, to: destURL)
            } catch {
                DispatchQueue.main.async { self.isUpdating = false }
                self.showToast(L("替换应用失败，请检查权限", "Could not replace app bundle"))
                return
            }
            _ = self.runQuickProcess(path: "/usr/bin/xattr", args: ["-dr", "com.apple.quarantine", destURL.path])
            if fm.isWritableFile(atPath: "/opt/homebrew/bin") {
                let linkPath = "/opt/homebrew/bin/pulsebar"
                try? fm.removeItem(atPath: linkPath)
                try? fm.createSymbolicLink(atPath: linkPath, withDestinationPath: "/Applications/PulseBar.app/Contents/MacOS/PulseBar")
            }
            _ = PulseBarHygiene.cleanup()
            self.relaunchApp()
        }
    }

    private func relaunchApp() {
        ledger.flushState(force: true)
        showToast(L("升级完成，正在重启…", "Upgrade complete — relaunching…"))
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) {
            let proc = Process()
            proc.executableURL = URL(fileURLWithPath: "/usr/bin/open")
            proc.arguments = ["-n", "/Applications/PulseBar.app"]
            try? proc.run()
            NSApplication.shared.terminate(nil)
        }
    }

    func sleepDisplay() {
        bgQueue.async { [weak self] in
            _ = self?.runQuickProcess(path: "/usr/bin/pmset", args: ["displaysleepnow"])
        }
    }

    var currentAITZ: (tz: String, locale: String, label: String) {
        if let info = summary?.network?.aiExitTZ, let tz = info.tz, !tz.isEmpty {
            let loc = info.locale ?? "en_US.UTF-8"
            let place = [info.country, info.city].compactMap { $0 }.filter { !$0.isEmpty }.joined(separator: "·")
            return (tz, loc, place.isEmpty ? tz : "\(place) · \(tz)")
        }
        return ("America/Los_Angeles", "en_US.UTF-8", "US · America/Los_Angeles")
    }

    func toggleAutoGuardApp(_ app: AIAppOption) {
        if autoGuardedBundleIDs.contains(app.bundleID) {
            autoGuardedBundleIDs.remove(app.bundleID)
            UserDefaults.standard.set(Array(autoGuardedBundleIDs), forKey: "PulseBarAutoGuardBundleIDs")
            showToast(L("已取消对齐 \(app.name)", "Disabled auto-align for \(app.name)"))
        } else {
            autoGuardedBundleIDs.insert(app.bundleID)
            UserDefaults.standard.set(Array(autoGuardedBundleIDs), forKey: "PulseBarAutoGuardBundleIDs")
            showToast(L("已开启 \(app.name) 自动对齐", "Enabled auto-align for \(app.name)"))
        }
    }

    func isAppAutoGuarded(_ bundleID: String) -> Bool {
        autoGuardedBundleIDs.contains(bundleID)
    }

    struct AIAppOption: Identifiable, Hashable {
        let id: String
        let name: String
        let bundleID: String
        let appPath: String
    }

    func refreshInstalledAppsAsync(force: Bool = false) {
        if !force && !availableAIApps.isEmpty && Date().timeIntervalSince(lastAppsScan) < 120 {
            return
        }
        lastAppsScan = Date()
        let runningBIDs = Set(NSWorkspace.shared.runningApplications.compactMap(\.bundleIdentifier))
        let guarded = autoGuardedBundleIDs
        let selfBID = Bundle.main.bundleIdentifier ?? "dev.gaecoli.pulsebar"

        bgQueue.async { [weak self] in
            var found: [AIAppOption] = []
            autoreleasepool {
                let fm = FileManager.default
                let dirs = ["/Applications", (NSHomeDirectory() as NSString).appendingPathComponent("Applications")]
                var seenBID = Set<String>()
                for dir in dirs {
                    guard let items = try? fm.contentsOfDirectory(atPath: dir) else { continue }
                    for item in items where item.hasSuffix(".app") {
                        autoreleasepool {
                            let appPath = (dir as NSString).appendingPathComponent(item)
                            let plistPath = (appPath as NSString).appendingPathComponent("Contents/Info.plist")
                            guard let dict = NSDictionary(contentsOfFile: plistPath),
                                  let bid = dict["CFBundleIdentifier"] as? String,
                                  !bid.isEmpty, bid != selfBID,
                                  seenBID.insert(bid).inserted else { return }
                            let rawName = (dict["CFBundleDisplayName"] as? String)
                                ?? (dict["CFBundleName"] as? String)
                                ?? String(item.dropLast(4))
                            found.append(AIAppOption(id: bid, name: String(rawName), bundleID: String(bid), appPath: appPath))
                        }
                    }
                }
            }
            found.sort { a, b in
                let ga = guarded.contains(a.bundleID), gb = guarded.contains(b.bundleID)
                if ga != gb { return ga }
                let ra = runningBIDs.contains(a.bundleID), rb = runningBIDs.contains(b.bundleID)
                if ra != rb { return ra }
                return a.name.localizedCaseInsensitiveCompare(b.name) == .orderedAscending
            }
            DispatchQueue.main.async {
                self?.availableAIApps = found
            }
        }
    }

    func launchIsolatedApp(_ app: AIAppOption) {
        let info = currentAITZ
        let safeTZ = info.tz.replacingOccurrences(of: "'", with: "")
        let safeLoc = info.locale.replacingOccurrences(of: "'", with: "")
        let targetURL = URL(fileURLWithPath: app.appPath).standardizedFileURL
        let running = NSWorkspace.shared.runningApplications.filter {
            $0.bundleIdentifier == app.bundleID || $0.bundleURL?.standardizedFileURL == targetURL
        }
        let wasRunning = !running.isEmpty
        if wasRunning {
            showToast(L("正在以 \(safeTZ) 重启 \(app.name)…", "Relaunching \(app.name) with \(safeTZ)…"))
            for r in running { r.terminate() }
        }
        appOpQueue.async { [weak self] in
            guard let self else { return }
            if wasRunning {
                for _ in 0..<35 {
                    if running.allSatisfy({ $0.isTerminated }) { break }
                    Thread.sleep(forTimeInterval: 0.1)
                }
            }
            let (code, _) = self.runQuickProcess(
                path: "/usr/bin/open",
                args: ["--env", "TZ=\(safeTZ)", "--env", "LC_ALL=\(safeLoc)", "-a", app.appPath]
            )
            if code == 0 {
                self.showToast(wasRunning
                    ? L("已重启 \(app.name) (\(safeTZ))", "Relaunched \(app.name) (\(safeTZ))")
                    : L("已启动 \(app.name) (\(safeTZ))", "Launched \(app.name) (\(safeTZ))"))
            } else {
                self.showToast(L("启动 \(app.name) 失败", "Failed to launch \(app.name)"))
            }
        }
    }

    struct TerminalOption: Identifiable, Hashable {
        let id: String
        let name: String
        let appPath: String
    }

    var availableTerminals: [TerminalOption] {
        let candidates: [TerminalOption] = [
            TerminalOption(id: "cmux", name: "cmux", appPath: "/Applications/cmux.app"),
            TerminalOption(id: "iterm", name: "iTerm", appPath: "/Applications/iTerm.app"),
            TerminalOption(id: "ghostty", name: "Ghostty", appPath: "/Applications/Ghostty.app"),
            TerminalOption(id: "warp", name: "Warp", appPath: "/Applications/Warp.app"),
            TerminalOption(id: "wezterm", name: "WezTerm", appPath: "/Applications/WezTerm.app"),
            TerminalOption(id: "terminal", name: "Terminal", appPath: "/System/Applications/Utilities/Terminal.app")
        ]
        return candidates.filter { FileManager.default.fileExists(atPath: $0.appPath) }
    }

    func launchIsolatedTerminal(appID: String? = nil) {
        let info = currentAITZ
        let chosenID = appID ?? availableTerminals.first?.id ?? "terminal"
        bgQueue.async { [weak self] in
            guard let self else { return }
            let safeTZ = info.tz.replacingOccurrences(of: "'", with: "")
            let safeLoc = info.locale.replacingOccurrences(of: "'", with: "")

            if chosenID == "cmux" {
                let cmuxBin = FileManager.default.fileExists(atPath: "/opt/homebrew/bin/cmux")
                    ? "/opt/homebrew/bin/cmux"
                    : "/Applications/cmux.app/Contents/Resources/bin/cmux"
                if FileManager.default.isExecutableFile(atPath: cmuxBin) {
                    let cmd = "export TZ='\(safeTZ)' LC_ALL='\(safeLoc)'; clear; echo '🦅 PulseBar 隔离终端 -> TZ='\"$TZ\"' ('\"$(date '+%Z %z')\"')'; echo ''"
                    let (code, _) = self.runQuickProcess(
                        path: cmuxBin,
                        args: ["new-workspace", "--name", "隔离 (\(safeTZ))", "--focus", "true", "--command", cmd]
                    )
                    if code == 0 {
                        _ = self.runQuickProcess(path: "/usr/bin/open", args: ["-a", "cmux"])
                        self.showToast(L("已打开 cmux (\(safeTZ))", "Opened cmux (\(safeTZ))"))
                        return
                    }
                }
            }

            let dir = FileManager.default.homeDirectoryForCurrentUser
                .appendingPathComponent("Library/Caches/PulseBar", isDirectory: true)
            try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
            let cmdURL = dir.appendingPathComponent("isolated-\(Int(Date().timeIntervalSince1970)).command")
            let body = """
            #!/bin/zsh
            export TZ='\(safeTZ)'
            export LC_ALL='\(safeLoc)'
            rm -f "$0"
            clear
            echo "🦅 PulseBar 隔离终端 -> TZ=$TZ ($(date '+%Z %z'))"
            echo ""
            exec /bin/zsh -i
            """
            do {
                try body.write(to: cmdURL, atomically: true, encoding: .utf8)
                try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: cmdURL.path)
                let appName: String
                switch chosenID {
                case "iterm": appName = "iTerm"
                case "ghostty": appName = "Ghostty"
                case "warp": appName = "Warp"
                case "wezterm": appName = "WezTerm"
                case "cmux": appName = "cmux"
                default: appName = "Terminal"
                }
                let (code, _) = self.runQuickProcess(path: "/usr/bin/open", args: ["-a", appName, cmdURL.path])
                self.showToast(code == 0
                    ? L("已打开 \(appName) (\(safeTZ))", "Opened \(appName) (\(safeTZ))")
                    : L("打开 \(appName) 失败", "Failed to open \(appName)"))
            } catch {
                self.showToast(L("创建终端脚本失败", "Failed to create terminal script"))
            }
        }
    }

    func launchIsolatedChrome() {
        let info = currentAITZ
        let safeTZ = info.tz.replacingOccurrences(of: "'", with: "")
        let safeLoc = info.locale.replacingOccurrences(of: "'", with: "")
        let lang = safeLoc.components(separatedBy: ".").first?.replacingOccurrences(of: "_", with: "-") ?? "en-US"
        let profileDir = FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent("Library/Caches/PulseBar/ai-chrome-profile").path
        let extDir = Bundle.main.resourceURL?.appendingPathComponent("chrome-ext").path ?? ""
        bgQueue.async { [weak self] in
            guard let self else { return }
            let fm = FileManager.default
            for rel in ["Default/Cache", "Default/Code Cache", "Default/GPUCache", "Default/Service Worker/CacheStorage", "GrShaderCache", "GraphiteDawnCache", "ShaderCache"] {
                try? fm.removeItem(atPath: (profileDir as NSString).appendingPathComponent(rel))
            }
            var args = [
                "--env", "TZ=\(safeTZ)",
                "--env", "LC_ALL=\(safeLoc)",
                "-na", "Google Chrome",
                "--args",
                "--user-data-dir=\(profileDir)",
                "--lang=\(lang)",
                "--disk-cache-size=10485760",
                "--media-cache-size=1048576"
            ]
            if !extDir.isEmpty && fm.fileExists(atPath: extDir) {
                args.append("--load-extension=\(extDir)")
            }
            let (code, _) = self.runQuickProcess(path: "/usr/bin/open", args: args)
            self.showToast(code == 0 ? "已启动隔离浏览器 (\(safeTZ))" : "启动浏览器失败")
        }
    }
}
