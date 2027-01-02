import SwiftUI
import AppKit
import Observation
import Security
import IOKit.pwr_mgt
import UniformTypeIdentifiers
import CryptoKit

// MARK: - Native @Observable Store (Pure Swift: Zero Background Daemons, Bounded Direct-Argv Subprocesses)

@Observable
final class MonitorStore {
    private(set) static var isInitialized = false
    static let shared: MonitorStore = {
        isInitialized = true
        return MonitorStore()
    }()

    // 1. Fine-grained @Observable host properties (updated in ~0.2ms via native Mach/IOKit)
    var hostDeviceLabel: String = "PulseBar"
    var hostSpecText: String = ""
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
    var hostBatteryPct: Int = -1
    var hostCharging: Bool = false
    var hostOnAC: Bool = false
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
    var systemProcessStatus: SystemProcessStatus = .localOnly

    private static func readHostSpecText() -> String {
        var size = 0
        sysctlbyname("machdep.cpu.brand_string", nil, &size, nil, 0)
        var chip = ""
        if size > 0 {
            var buf = [CChar](repeating: 0, count: size)
            if sysctlbyname("machdep.cpu.brand_string", &buf, &size, nil, 0) == 0 {
                chip = String(cString: buf).trimmingCharacters(in: .whitespacesAndNewlines)
            }
        }
        let ramGB = Int(round(Double(ProcessInfo.processInfo.physicalMemory) / (1024.0 * 1024.0 * 1024.0)))
        if !chip.isEmpty {
            return "\(chip) · \(ramGB) GB"
        }
        return "\(ramGB) GB"
    }

    var hostUptimeText: String {
        var tv = timeval()
        var size = MemoryLayout<timeval>.size
        let sec: Int
        if sysctlbyname("kern.boottime", &tv, &size, nil, 0) == 0, tv.tv_sec > 0 {
            sec = max(0, Int(Date().timeIntervalSince1970) - Int(tv.tv_sec))
        } else {
            sec = Int(ProcessInfo.processInfo.systemUptime)
        }
        let days = sec / 86400
        let hours = (sec % 86400) / 3600
        let mins = (sec % 3600) / 60
        if days > 0 { return L("\(days)天 \(hours)小时 \(mins)分", "\(days)d \(hours)h \(mins)m") }
        if hours > 0 { return L("\(hours)小时 \(mins)分", "\(hours)h \(mins)m") }
        return L("\(max(1, mins))分钟", "\(max(1, mins))m")
    }

    // 2. In-process AI Token / Quota / Alert value types (zero JSON marshaling/unmarshaling!)
    var live: LiveSnapshot?
    var summary: SummarySnapshot?
    var ledgerWriteStatus: AITokenLedgerService.LedgerWriteStatus?
    var aiProjectUsages: [AIProjectUsage] = []
    var aiProjectUsagesRange: TokenRange?
    var isScanningAIProjects: Bool = false
    private var projectRequests = ProjectUsageRequests()
    private let projectScanQueue = DispatchQueue(label: "dev.gaecoli.pulsebar.ai-projects", qos: .utility)

    func refreshAIProjectUsage(range: TokenRange, force: Bool = false) {
        let request = projectRequests.begin(range, force: force, now: Date())
        if let cached = request.cached {
            aiProjectUsages = cached
            aiProjectUsagesRange = range
            isScanningAIProjects = false
            return
        }
        let sessionGen = panelSessionGen
        isScanningAIProjects = true
        let tz = ledger.ledgerTimeZone
        projectScanQueue.async { [weak self] in
            let items = AIProjectAttributionService.scan(range: range, timeZone: tz)
            DispatchQueue.main.async {
                guard let self, self.panelSessionGen == sessionGen,
                      self.projectRequests.complete(request, items: items, now: Date()) else { return }
                self.aiProjectUsages = items
                self.aiProjectUsagesRange = range
                self.isScanningAIProjects = false
            }
        }
    }

    // 3. UI & Action states
    var isRefreshing = false
    var keepAwake = false
    var keepAwakeBadge: String?
    var autoKeepAwakeOnAgent: Bool = UserDefaults.standard.bool(forKey: "PulseBarAutoKeepAwakeOnAgent") {
        didSet {
            UserDefaults.standard.set(autoKeepAwakeOnAgent, forKey: "PulseBarAutoKeepAwakeOnAgent")
            let shouldStop = autoKeepAwakeMachine.setEnabled(autoKeepAwakeOnAgent)
            if shouldStop {
                stopKeepAwake(silent: true)
                updateTimerLifecycle()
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
        didSet {
            UserDefaults.standard.set(selectedTab.rawValue, forKey: "PulseBarLastTab")
            if oldValue != selectedTab {
                visibilityLock.lock()
                _overviewSelected = selectedTab == .overview
                _overviewGeneration &+= 1
                visibilityLock.unlock()
                if oldValue == .overview {
                    topCPUProcs.removeAll(keepingCapacity: false)
                    topMemProcs.removeAll(keepingCapacity: false)
                    systemProcessStatus = .localOnly
                    metricsQueue.async { [weak self] in
                        guard let self else { return }
                        self.lastSystemAttempt = 0
                        self.systemSampleTime = 0
                        self.systemSample.removeAll(keepingCapacity: false)
                        self.systemSampleFailed = false
                        self.latestProcessSample = nil
                        self.latestProcessGeneration = nil
                    }
                }
            }
            if selectedTab == .overview && visiblePanels > 0 {
                sampleHostMetricsAsync(includeProcesses: true)
            }
        }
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
    var showAllListeningPorts = false
    var chromeShieldStatus: ChromeShieldService.ShieldStatus = ChromeShieldService.status()
    var isScanningPorts = false
    var isScanningDisk = false
    var hasCompletedInitialMaintenance = false
    var isScanningApps = false
    var isScanningPurge = false
    var isMaintaining = false
    var hasFullDiskAccess: Bool = PulseBarDiskAnalyzer.hasFullDiskAccess()
    var fdaBannerDismissed: Bool = false
    let isAdHocSigned: Bool = MonitorStore.detectIsAdHocSigned()

    private static func detectIsAdHocSigned() -> Bool {
        var code: SecCode?
        guard SecCodeCopySelf([], &code) == errSecSuccess, let code else { return true }
        var staticCode: SecStaticCode?
        guard SecCodeCopyStaticCode(code, [], &staticCode) == errSecSuccess, let staticCode else { return true }
        var infoCF: CFDictionary?
        guard SecCodeCopySigningInformation(staticCode, SecCSFlags(rawValue: kSecCSSigningInformation), &infoCF) == errSecSuccess,
              let dict = infoCF as? [String: Any] else { return true }
        if let certs = dict[kSecCodeInfoCertificates as String] as? [Any], !certs.isEmpty {
            return false
        }
        return true
    }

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
    @ObservationIgnored private let finderDiskCache = FinderDiskCache()
    @ObservationIgnored private var cpuFilter = MetricSmoother(weight: 0.35, threshold: 0.8)
    @ObservationIgnored private var memFilter = MetricSmoother(weight: 0.30, threshold: 0.5)
    @ObservationIgnored private let processQueue = DispatchQueue(label: "dev.gaecoli.pulsebar.native-processes", qos: .userInitiated)
    @ObservationIgnored private let temperatureQueue = DispatchQueue(label: "dev.gaecoli.pulsebar.temperature", qos: .utility)
    @ObservationIgnored private var processBusy = false
    @ObservationIgnored private var temperatureBusy = false
    @ObservationIgnored let machService = MachMetricsService()
    @ObservationIgnored let ledger = AITokenLedgerService.shared
    @ObservationIgnored var autoKeepAwakeMachine = AutoKeepAwakeMachine()
    @ObservationIgnored var keepAwakeOwnedByAuto: Bool { autoKeepAwakeMachine.ownedByAuto }
    @ObservationIgnored private var _panelSessionGen: UInt64 = 0
    @ObservationIgnored var panelSessionGen: UInt64 {
        get {
            visibilityLock.lock()
            let g = _panelSessionGen
            visibilityLock.unlock()
            return g
        }
        set {
            visibilityLock.lock()
            _panelSessionGen = newValue
            visibilityLock.unlock()
        }
    }
    @ObservationIgnored var isPrewarmingDisk = false
    @ObservationIgnored var stoppingPortIDs = Set<String>()
    @ObservationIgnored var sleepAssertionID: IOPMAssertionID = 0
    @ObservationIgnored var displayAssertionID: IOPMAssertionID = 0
    @ObservationIgnored var keepAwakeExpiryItem: DispatchWorkItem?
    @ObservationIgnored var lastUpdateCheck: Date = {
        let ts = UserDefaults.standard.double(forKey: "PulseBarLastUpdateCheckAt")
        return ts > 0 ? Date(timeIntervalSince1970: ts) : .distantPast
    }()
    @ObservationIgnored let autoUpdateCheckInterval: TimeInterval = PulseBarPolicy.autoUpdateCheckIntervalSec
    @ObservationIgnored var expectedZipSHA256: String?
    @ObservationIgnored var lastLedgerScan: Date = .distantPast
    @ObservationIgnored var lastAppsScan: Date = .distantPast
    @ObservationIgnored var lastMaintenanceScan: Date = .distantPast
    @ObservationIgnored var lastUninstallScan: Date = .distantPast
    @ObservationIgnored var notifiedVersion: String = ""
    @ObservationIgnored var alertedTimestamps: [String: Date] = [:]
    @ObservationIgnored var lastPublishedLive: LiveSnapshot?
    @ObservationIgnored var lastPublishedSummary: SummarySnapshot?
    @ObservationIgnored var tickCount = 0
    @ObservationIgnored var timer: DispatchSourceTimer?
    @ObservationIgnored var updateTimer: DispatchSourceTimer?
    @ObservationIgnored let visibilityLock = NSLock()
    @ObservationIgnored private var _visiblePanelsCount = 0
    @ObservationIgnored private var _overviewSelected = false
    @ObservationIgnored private var _overviewGeneration: UInt64 = 0
    @ObservationIgnored private var overviewState: (active: Bool, generation: UInt64) {
        visibilityLock.lock()
        defer { visibilityLock.unlock() }
        return (_visiblePanelsCount > 0 && _overviewSelected, _overviewGeneration)
    }
    @ObservationIgnored var visiblePanels: Int {
        get {
            visibilityLock.lock()
            let v = _visiblePanelsCount
            visibilityLock.unlock()
            return v
        }
        set {
            visibilityLock.lock()
            _visiblePanelsCount = newValue
            visibilityLock.unlock()
        }
    }
    var isPanelVisibleThreadSafe: Bool { visiblePanels > 0 }
    @ObservationIgnored var menuBarMetricsActive = false {
        didSet { updateTimerLifecycle() }
    }
    @ObservationIgnored var toastWorkItem: DispatchWorkItem?
    // Keep host/process sampling separate from SQLite and other background I/O.
    @ObservationIgnored let metricsQueue = DispatchQueue(label: "dev.gaecoli.pulsebar.metrics", qos: .userInitiated)
    @ObservationIgnored private let systemProcessQueue = DispatchQueue(label: "dev.gaecoli.pulsebar.system-processes", qos: .utility)
    // The following fields are confined to metricsQueue.
    @ObservationIgnored private var lastSystemAttempt: TimeInterval = 0
    @ObservationIgnored private var systemSampleTime: TimeInterval = 0
    @ObservationIgnored private var systemSample: [ProcInfo] = []
    @ObservationIgnored private var systemSampleInFlight = false
    @ObservationIgnored private var systemSampleFailed = false
    @ObservationIgnored private var latestProcessSample: MachMetricsService.ProcessScanSample?
    @ObservationIgnored private var latestProcessGeneration: UInt64?
    @ObservationIgnored let bgQueue = DispatchQueue(label: "dev.gaecoli.pulsebar.io", qos: .utility)
    @ObservationIgnored let updateQueue = DispatchQueue(label: "dev.gaecoli.pulsebar.update", qos: .utility)
    @ObservationIgnored let appOpQueue = DispatchQueue(label: "dev.gaecoli.pulsebar.appops", qos: .userInitiated, attributes: .concurrent)
    @ObservationIgnored let diskQueue = DispatchQueue(label: "dev.gaecoli.pulsebar.disk", qos: .userInitiated, attributes: .concurrent)
    @ObservationIgnored let diskLock = NSLock()
    @ObservationIgnored var diskScanGen: Int = 0
    @ObservationIgnored var diskCache: [String: (report: PulseBarDiskAnalyzer.DirectoryReport, ts: Date)] = [:]

    var currentVersion: String {
        (Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String) ?? "2.0.0"
    }
    var hasUpdate: Bool {
        guard let latest = latestVersion else { return false }
        return Self.compareSemver(latest, currentVersion) > 0
    }
    static func compareSemver(_ a: String, _ b: String) -> Int {
        let pa = a.trimmingCharacters(in: CharacterSet(charactersIn: "vV")).split(separator: ".").compactMap { Int($0) }
        let pb = b.trimmingCharacters(in: CharacterSet(charactersIn: "vV")).split(separator: ".").compactMap { Int($0) }
        for i in 0..<max(pa.count, pb.count) {
            let va = i < pa.count ? pa[i] : 0
            let vb = i < pb.count ? pb[i] : 0
            if va != vb { return va > vb ? 1 : -1 }
        }
        return 0
    }

    static let timeFmt: DateFormatter = {
        let df = DateFormatter()
        df.dateFormat = "HH:mm:ss"
        return df
    }()

    private init() {
        _overviewSelected = selectedTab == .overview
        self.hostDeviceLabel = machService.deviceLabel
        self.hostSpecText = Self.readHostSpecText()
        self.hostCPUCores = machService.cpuCores
        self.hostMemTotalGB = machService.memTotalGB
        // Populate inexpensive initial host metrics; process sampling runs on metricsQueue.
        _ = machService.sampleCPUPercent()
        if let initMem = machService.sampleMemory() {
            self.nativeMemUsedPct = memFilter.push(initMem.usedPct)
            self.nativeMemUsedGB = initMem.usedGB
        }
        self.hostLoad1 = machService.sampleLoad1()
        self.localNetInfo = machService.sampleLocalNetwork()
        if WorkerIPC.isWorkerMode {
            syncKeepAwakeFromHost()
        }

        ledger.onWriteStatusChanged = { [weak self] _ in
            DispatchQueue.main.async { [weak self] in
                guard let self else { return }
                let status = self.ledger.writeStatusSnapshot()
                if self.ledgerWriteStatus != status {
                    self.ledgerWriteStatus = status
                }
            }
        }
        ledgerWriteStatus = ledger.writeStatusSnapshot()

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
        // Start CoreAudio privacy listener off main thread so open latency stays <2ms
        bgQueue.async {
            PrivacyMonitorService.shared.startEventMonitoring()
        }

        startPeriodicMaintenance()
        bgQueue.asyncAfter(deadline: .now() + 8.0) { [weak self] in
            self?.checkForUpdates(manual: false)
        }

        // Immediately hydrate battery, SoC temp, and Finder purgeable disk on dedicated high-priority metricsQueue (0ms wait!)
        metricsQueue.async { [weak self] in
            self?.sampleHostMetricsOnQueue(includeProcesses: true)
        }

        bgQueue.async { [weak self] in
            guard let self else { return }
            // Phase 0 (~1ms): Immediately publish cached binary ledger + persisted quota/egress caches (zero subprocess/network wait!)
            self.publishLedgerSnapshotsOnQueue(forceQuotasAndGeo: false, allowExternalRefresh: false)
            // Phase 1: Incremental token log scan + refresh stale quotas/egress seamlessly in background
            _ = self.ledger.scanIncremental()
            let seenKey = "PulseBarLastSeenVersion"
            let lastSeen = UserDefaults.standard.string(forKey: seenKey)
            let upgraded = (lastSeen != nil && lastSeen != self.currentVersion)
            if lastSeen != self.currentVersion {
                UserDefaults.standard.set(self.currentVersion, forKey: seenKey)
            }
            if upgraded {
                let report = PulseBarHygiene.cleanup()
                if report.removedCount > 0 {
                    self.showToast(L("升级自检：已清理 \(report.removedCount) 项旧缓存 (\(PulseBarHygiene.fmtBytes(report.reclaimedBytes)))", "Upgrade cleanup: removed \(report.removedCount) stale cache items (\(PulseBarHygiene.fmtBytes(report.reclaimedBytes)))"))
                }
            }
            self.publishLedgerSnapshotsOnQueue(forceQuotasAndGeo: false, allowExternalRefresh: true)
            malloc_zone_pressure_relief(nil, 0)
        }
    }

    deinit {
        cleanup()
    }

    var isBusyWithBackgroundWork: Bool {
        isUpdating || isMaintaining || isScanningApps || isScanningDisk || isScanningLargeFiles || isScanningDuplicates || isScanningPurge || (keepAwake && keepAwakeOwnedByAuto)
    }

    func syncKeepAwakeFromHost() {
        let d = UserDefaults.standard
        let active = d.bool(forKey: "PulseBarKeepAwakeActive")
        let badge = d.string(forKey: "PulseBarKeepAwakeBadge")
        if self.keepAwake != active { self.keepAwake = active }
        if self.keepAwakeBadge != badge { self.keepAwakeBadge = active ? badge : nil }
        if !active && autoKeepAwakeMachine.syncHostInactive() {
            self.updateTimerLifecycle()
        }
    }

    func refreshFullDiskAccessAndRescan() {
        let granted = PulseBarDiskAnalyzer.hasFullDiskAccess()
        self.hasFullDiskAccess = granted
        diskLock.lock()
        diskCache.removeAll()
        diskLock.unlock()
        scanDiskSpace(path: diskAnalysis?.rootPath ?? lastDiskPath, force: true)
        refreshMaintenance(force: true)
        if granted {
            showToast(L("已获取完全磁盘访问权限", "Full Disk Access granted"))
        } else {
            showToast(L("尚未开启完全磁盘访问，请在系统设置中勾选 PulseBar", "Full Disk Access not enabled yet — toggle PulseBar on in System Settings"))
        }
    }

    func openFullDiskAccessSettings() {
        if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_AllFiles") {
            NSWorkspace.shared.open(url)
        }
    }

    /// Cleanly relaunches PulseBar so newly toggled macOS Full Disk Access permissions take effect immediately.
    func relaunchForPermissions() {
        if WorkerIPC.isWorkerMode {
            WorkerIPC.post(WorkerIPC.relaunchAll)
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.15) {
                NSApp.terminate(nil)
            }
        } else {
            let p = Process()
            p.executableURL = URL(fileURLWithPath: "/usr/bin/open")
            p.arguments = ["-n", "-g", Bundle.main.bundleURL.path]
            try? p.run()
            NSApp.terminate(nil)
        }
    }

    func cleanup() {
        timer?.cancel()
        timer = nil
        updateTimer?.cancel()
        updateTimer = nil
        PrivacyMonitorService.shared.stopEventMonitoring()
        ledger.stopWatching()
        ledger.flushState(force: true)
        HardwareController.shared.trimIdleResources()
        if WorkerIPC.isWorkerMode {
            releaseSleepAssertions()
        } else {
            stopKeepAwake(silent: true)
        }
    }

    // Coalesced 15-minute background maintenance (3m leeway -> near-zero idle wakeups; never re-opens kqueue FDs while closed!)
    func startPeriodicMaintenance() {
        let t = DispatchSource.makeTimerSource(queue: bgQueue)
        t.schedule(
            deadline: .now() + .seconds(PulseBarPolicy.periodicMaintenanceIntervalSec),
            repeating: .seconds(PulseBarPolicy.periodicMaintenanceIntervalSec),
            leeway: .seconds(PulseBarPolicy.periodicMaintenanceLeewaySec)
        )
        t.setEventHandler { [weak self] in
            autoreleasepool {
                guard let self else { return }
                if self.ledger.scanIncremental() {
                    self.ledger.flushState(force: false)
                }
                if self.visiblePanels > 0 {
                    self.ledger.startWatching()
                }
                self.checkForUpdates(manual: false)
            }
        }
        t.resume()
        self.updateTimer = t
    }

    func setPanelVisible(_ visible: Bool) {
        if visible {
            visiblePanels += 1
            if localNetInfo == nil {
                localNetInfo = machService.sampleLocalNetwork()
            }
            // Sample live metrics and processes on the dedicated metrics queue.
            sampleHostMetricsAsync(includeProcesses: true)
            // Quick 100ms delta follow-up so CPU% delta (needs >=80ms window) settles immediately after open
            metricsQueue.asyncAfter(deadline: .now() + 0.10) { [weak self] in
                guard let self, self.visiblePanels > 0 else { return }
                self.sampleHostMetricsOnQueue(includeProcesses: true)
            }

            // Off-main-thread FDA check, privacy refresh, and watcher activation (0ms impact on open paint)
            bgQueue.async { [weak self] in
                guard let self, self.visiblePanels > 0 else { return }
                let fda = PulseBarDiskAnalyzer.hasFullDiskAccess()
                DispatchQueue.main.async {
                    if self.hasFullDiskAccess != fda { self.hasFullDiskAccess = fda }
                }
                PrivacyMonitorService.shared.refreshNow()
                self.ledger.startWatching()
            }
            let needInitialFull = (summary?.quotas == nil) || Date().timeIntervalSince(lastLedgerScan) >= PulseBarPolicy.ledgerRefreshThrottleSec
            if needInitialFull {
                bgQueue.asyncAfter(deadline: .now() + 0.25) { [weak self] in
                    guard let self, self.visiblePanels > 0 else { return }
                    _ = self.ledger.scanIncremental()
                    self.publishLedgerSnapshotsOnQueue(forceQuotasAndGeo: false)
                }
            }
            bgQueue.asyncAfter(deadline: .now() + 0.45) { [weak self] in
                guard let self, self.visiblePanels > 0 else { return }
                self.refreshInstalledAppsAsync()
            }
            if Date().timeIntervalSince(lastUpdateCheck) >= autoUpdateCheckInterval {
                bgQueue.asyncAfter(deadline: .now() + 3.0) { [weak self] in
                    guard let self, self.visiblePanels > 0 else { return }
                    self.checkForUpdates(manual: false)
                }
            }
        } else {
            visiblePanels = max(0, visiblePanels - 1)
            if visiblePanels == 0 {
                panelSessionGen &+= 1
                // Immediately cancel any in-flight disk analysis / prewarm before releasing UI buffers
                diskLock.lock()
                diskScanGen &+= 1
                diskCache.removeAll(keepingCapacity: false)
                diskLock.unlock()
                isScanningDisk = false
                hasCompletedInitialMaintenance = false
                isScanningApps = false
                isScanningPurge = false
                isScanningLargeFiles = false
                isScanningDuplicates = false
                isScanningPorts = false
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
                AppIconCache.clear()
                AIProjectAttributionService.clearCache()
                aiProjectUsages.removeAll(keepingCapacity: false)
                aiProjectUsagesRange = nil
                projectRequests.clear()
                isScanningAIProjects = false
                availableAIApps.removeAll(keepingCapacity: false)
                topCPUProcs.removeAll(keepingCapacity: false)
                topMemProcs.removeAll(keepingCapacity: false)
                systemProcessStatus = .localOnly
                lastMaintenanceScan = .distantPast
                lastUninstallScan = .distantPast
                metricsQueue.async { [weak self] in
                    guard let self else { return }
                    self.processQueue.async { self.machService.trimIdleCaches() }
                    self.lastSystemAttempt = 0
                    self.systemSampleTime = 0
                    self.systemSample.removeAll(keepingCapacity: false)
                    self.systemSampleInFlight = false
                    self.systemSampleFailed = false
                    self.latestProcessSample = nil
                    self.latestProcessGeneration = nil
                }
                bgQueue.async { [weak self] in
                    guard let self else { return }
                    self.ledger.stopWatching()
                    self.ledger.flushState(force: false)
                    HardwareController.shared.trimIdleResources()
                    malloc_zone_pressure_relief(nil, 0)
                }
            }
        }
        updateTimerLifecycle(reconfigureInterval: true)
    }

    func updateTimerLifecycle(reconfigureInterval: Bool = false) {
        let shouldRun = visiblePanels > 0 || menuBarMetricsActive || (keepAwake && keepAwakeOwnedByAuto)
        if shouldRun {
            if timer == nil || reconfigureInterval {
                startTimer()
            }
        } else {
            timer?.cancel()
            timer = nil
        }
    }

    func startTimer() {
        timer?.cancel()
        let isOpen = visiblePanels > 0
        let fastNet = isOpen || MenuBarPreferences.shared.showBarNet
        let intervalSec = fastNet ? PulseBarPolicy.panelTickOpenSec : PulseBarPolicy.panelTickIdleSec
        let leewayMs = fastNet ? PulseBarPolicy.panelTickOpenLeewayMs : PulseBarPolicy.panelTickIdleLeewayMs
        let t = DispatchSource.makeTimerSource(queue: metricsQueue)
        t.schedule(deadline: .now() + .seconds(intervalSec), repeating: .seconds(intervalSec), leeway: .milliseconds(leewayMs))
        t.setEventHandler { [weak self] in
            guard let self else { return }
            let open = self.visiblePanels > 0
            self.tickCount += 1
            // Heavy process/SMC sampling runs every 4s when panel is open, or every 6s when maintaining auto keep-awake
            let heavyTick = (open && self.tickCount % 2 == 0) || (!open && self.keepAwakeOwnedByAuto && self.tickCount % 2 == 0)
            self.sampleHostMetricsOnQueue(includeProcesses: heavyTick)
            if open && self.tickCount % 8 == 0 {
                self.bgQueue.async { [weak self] in
                    guard let self, self.visiblePanels > 0 else { return }
                    if self.ledger.scanIncremental() {
                        self.publishLedgerSnapshotsOnQueue(forceQuotasAndGeo: false)
                    }
                }
            }
        }
        t.resume()
        self.timer = t
    }

    func reloadFiles() {
        sampleHostMetricsAsync(includeProcesses: visiblePanels > 0)
    }

    func sampleHostMetricsAsync(includeProcesses: Bool) {
        metricsQueue.async { [weak self] in
            self?.sampleHostMetricsOnQueue(includeProcesses: includeProcesses)
        }
    }

    private func publishTopProcesses(_ sample: MachMetricsService.ProcessScanSample, session: UInt64, overviewGeneration: UInt64) {
        let state = overviewState
        guard state.active, state.generation == overviewGeneration else { return }
        let age = ProcessInfo.processInfo.systemUptime - systemSampleTime
        let usable = systemSampleTime > 0 && age <= 20 ? systemSample : []
        let allowed = Set(sample.unavailablePIDs)
        let valid = SystemProcessSampler.validatedSupplementary(
            usable, allowedPIDs: allowed, currentStarts: sample.unavailableStarts
        )
        let cpu = SystemProcessSampler.merge(
            native: sample.topCPU, supplementary: valid, allowedPIDs: allowed,
            currentStarts: sample.unavailableStarts, limit: 6, byMemory: false
        )
        let mem = SystemProcessSampler.merge(
            native: sample.topMem, supplementary: valid, allowedPIDs: allowed,
            currentStarts: sample.unavailableStarts, limit: 6, byMemory: true
        )
        let status = SystemProcessSampler.systemStatus(
            sample: sample,
            systemSampleFailed: systemSampleFailed,
            systemSampleInFlight: systemSampleInFlight,
            hasValidatedSupplementary: !valid.isEmpty
        )
        DispatchQueue.main.async { [weak self] in
            guard let self, self.panelSessionGen == session else { return }
            let current = self.overviewState
            guard current.active, current.generation == overviewGeneration else { return }
            self.topCPUProcs = cpu
            self.topMemProcs = mem
            self.systemProcessStatus = status
        }
    }

    private func scheduleSystemProcessSample(_ sample: MachMetricsService.ProcessScanSample, session: UInt64, overviewGeneration: UInt64) {
        let state = overviewState
        guard state.active, state.generation == overviewGeneration, !sample.unavailablePIDs.isEmpty else { return }
        let now = ProcessInfo.processInfo.systemUptime
        guard !systemSampleInFlight, lastSystemAttempt == 0 || now - lastSystemAttempt >= 8 else { return }
        systemSampleInFlight = true
        systemSampleFailed = false
        lastSystemAttempt = now
        let pids = sample.unavailablePIDs
        systemProcessQueue.async { [weak self] in
            guard let self else { return }
            let result = SystemProcessSampler.sample(pids: pids, expectedStarts: sample.unavailableStarts) {
                let current = self.overviewState
                return !current.active || current.generation != overviewGeneration || self.panelSessionGen != session
            }
            self.metricsQueue.async { [weak self] in
                guard let self, self.panelSessionGen == session else { return }
                self.systemSampleInFlight = false
                let current = self.overviewState
                guard current.active, current.generation == overviewGeneration else {
                    self.lastSystemAttempt = 0
                    if current.active, self.latestProcessGeneration == current.generation,
                       let latest = self.latestProcessSample {
                        self.scheduleSystemProcessSample(latest, session: session, overviewGeneration: current.generation)
                        self.publishTopProcesses(latest, session: session, overviewGeneration: current.generation)
                    }
                    return
                }
                switch result {
                case .success(let processes, _):
                    self.systemSample = processes
                    self.systemSampleTime = ProcessInfo.processInfo.systemUptime
                case .failure:
                    self.systemSample.removeAll(keepingCapacity: false)
                    self.systemSampleTime = 0
                    self.systemSampleFailed = true
                case .cancelled:
                    self.lastSystemAttempt = 0
                }
                if self.latestProcessGeneration == overviewGeneration, let latest = self.latestProcessSample {
                    self.publishTopProcesses(latest, session: session, overviewGeneration: overviewGeneration)
                }
            }
        }
    }

    private func publishDisk(_ disk: MachMetricsService.DiskSample?) {
        if finderDiskFreeGB != disk?.freeGB || finderDiskUsedPct != disk?.usedPct {
            finderDiskFreeGB = disk?.freeGB
            finderDiskUsedPct = disk?.usedPct
            if menuBarMetricsActive { AppDelegate.sharedDelegate?.refreshStatusItemBadge() }
        }
        let prefs = MenuBarPreferences.shared
        if let d = disk, prefs.thresholdAlertsEnabled, d.freeGB <= prefs.diskFreeAlertGB {
            postEdgeAlert(key: "low_disk", title: L("PulseBar 磁盘空间告警", "PulseBar Low Disk Space"),
                          body: L(String(format: "可用空间仅剩 %.1f GB（阈值 %.0f GB）", d.freeGB, prefs.diskFreeAlertGB),
                                  String(format: "Only %.1f GB free (threshold %.0f GB)", d.freeGB, prefs.diskFreeAlertGB)))
        }
    }

    private func scheduleHeavyMetrics() {
        let session = panelSessionGen
        let overview = overviewState
        if !temperatureBusy {
            temperatureBusy = true
            temperatureQueue.async { [weak self] in
                guard let self else { return }
                let value = self.machService.sampleSoCTemperature()
                self.metricsQueue.async {
                    self.temperatureBusy = false
                    DispatchQueue.main.async {
                        guard self.panelSessionGen == session else { return }
                        if let value, let old = self.hostSoCTempC, abs(old - value) < 0.3 { return }
                        self.hostSoCTempC = value
                    }
                }
            }
        }
        guard !processBusy else { return }
        processBusy = true
        processQueue.async { [weak self] in
            guard let self else { return }
            let procs = self.machService.sampleProcesses(limit: 6)
            self.metricsQueue.async {
                self.processBusy = false
                guard self.panelSessionGen == session else { return }
                if overview.active, self.overviewState.generation == overview.generation {
                    self.latestProcessSample = procs
                    self.latestProcessGeneration = overview.generation
                    self.scheduleSystemProcessSample(procs, session: session, overviewGeneration: overview.generation)
                    self.publishTopProcesses(procs, session: session, overviewGeneration: overview.generation)
                }
                DispatchQueue.main.async {
                    guard self.panelSessionGen == session else { return }
                    if self.activeAgents != procs.activeAgents { self.activeAgents = procs.activeAgents }
                    self.evaluateAutoKeepAwake()
                }
            }
        }
    }

    private func sampleHostMetricsOnQueue(includeProcesses: Bool) {
        dispatchPrecondition(condition: .onQueue(metricsQueue))
        let cpu = machService.sampleCPUPercent()
        let mem = machService.sampleMemory()
        let session = panelSessionGen
        finderDiskCache.request(on: metricsQueue) { [weak self] disk in
            DispatchQueue.main.async { [weak self] in
                guard let self, self.panelSessionGen == session else { return }
                self.publishDisk(disk)
            }
        }
        let net = machService.sampleNetSpeedKBps()

        let load1 = includeProcesses ? machService.sampleLoad1() : nil
        let bat = includeProcesses ? machService.sampleBattery() : nil
        let idleSec = includeProcesses ? machService.sampleIdleSeconds() : nil
        if includeProcesses { scheduleHeavyMetrics() }
        let nowStr = includeProcesses ? Self.timeFmt.string(from: Date()) : nil
        DispatchQueue.main.async { [weak self] in
            guard let self else { return }
            var badgeDirty = false

            if let c = cpu, let value = self.cpuFilter.push(c) {
                self.nativeCPUUsedPct = value
                badgeDirty = true
            }
            if let m = mem, let value = self.memFilter.push(m.usedPct) {
                self.nativeMemUsedPct = value
                self.nativeMemUsedGB = m.totalGB * value / 100
                badgeDirty = true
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
            }
            let rxVal = net.rxKBps < 0.05 ? 0 : net.rxKBps
            let txVal = net.txKBps < 0.05 ? 0 : net.txKBps
            let rxChanged = abs(self.nativeNetRxKBps - rxVal) >= 0.5 || (rxVal == 0 && self.nativeNetRxKBps > 0)
            let txChanged = abs(self.nativeNetTxKBps - txVal) >= 0.5 || (txVal == 0 && self.nativeNetTxKBps > 0)
            if rxChanged || txChanged {
                self.nativeNetRxKBps = rxVal
                self.nativeNetTxKBps = txVal
                if self.menuBarMetricsActive { badgeDirty = true }
            }

            if includeProcesses {
                if let l1 = load1, abs(self.hostLoad1 - l1) >= 0.02 {
                    self.hostLoad1 = l1
                }
                if let b = bat {
                    if self.hostBatteryPct != b.pct { self.hostBatteryPct = b.pct }
                    if self.hostCharging != b.charging { self.hostCharging = b.charging }
                    if self.hostOnAC != b.onAC { self.hostOnAC = b.onAC }
                    if self.hostBatteryHealthPct != b.healthPct { self.hostBatteryHealthPct = b.healthPct }
                    if self.hostBatteryCycles != b.cycles { self.hostBatteryCycles = b.cycles }
                    if self.hostBatteryWatts != b.watts { self.hostBatteryWatts = b.watts }
                    if self.hostAdapterWatts != b.adapterWatts { self.hostAdapterWatts = b.adapterWatts }
                    if MenuBarPreferences.shared.thresholdAlertsEnabled
                        && AlertPolicy.shouldAlertLowBattery(
                            pct: b.pct,
                            threshold: MenuBarPreferences.shared.batteryAlertPct,
                            charging: b.charging,
                            onAC: b.onAC
                        ) {
                        self.postEdgeAlert(
                            key: "mac_low_bat",
                            title: L("PulseBar 电量提醒", "PulseBar Low Battery"),
                            body: L("Mac 电量仅剩 \(b.pct)%，请及时连接电源", "Battery is down to \(b.pct)%. Please plug in.")
                        )
                    }
                }
                if let ts = nowStr, self.hostSampleTime != ts {
                    self.hostSampleTime = ts
                }
                if let idle = idleSec {
                    let nextPresence: String
                    if idle < PulseBarPolicy.presenceIdleSec {
                        nextPresence = "active"
                    } else if !self.activeAgents.isEmpty {
                        nextPresence = "working"
                    } else if idle < PulseBarPolicy.presenceAwaySec {
                        nextPresence = "idle"
                    } else {
                        nextPresence = "away"
                    }
                    if self.hostPresence != nextPresence {
                        self.hostPresence = nextPresence
                    }
                }
            }

            if badgeDirty && self.menuBarMetricsActive {
                AppDelegate.sharedDelegate?.refreshStatusItemBadge()
            }
        }
    }

    func publishLedgerSnapshotsAsync(forceQuotasAndGeo: Bool) {
        bgQueue.async { [weak self] in
            self?.publishLedgerSnapshotsOnQueue(forceQuotasAndGeo: forceQuotasAndGeo)
        }
    }

    func publishLedgerSnapshotsOnQueue(forceQuotasAndGeo: Bool, allowExternalRefresh: Bool = true) {
        let defaults = UserDefaults.standard
        if ledger.ledgerRecoveryBlocked {
            // Never call buildSnapshots() against the blocked placeholder state: it would fabricate a
            // $0.00 snapshot, overwrite the last cached USD, and evaluate quota/budget alerts from empty data.
            let decision = LedgerCachePublishDecision.forSnapshot(blocked: true, usd: 0)
            PulseBarAICacheWriter.apply(decision, to: defaults)
            CFPreferencesAppSynchronize(kCFPreferencesCurrentApplication)
            // Invalidate in-memory publish memory so recovery always republishes even for identical content.
            lastPublishedLive = nil
            lastPublishedSummary = nil
            if allowExternalRefresh {
                lastLedgerScan = Date()
            }
            return
        }
        if allowExternalRefresh {
            lastLedgerScan = Date()
        }
        let disk = MachMetricsService.sampleFastDiskStatFS()
        let (newLive, newSum) = ledger.buildSnapshots(
            refreshQuotasAndGeo: forceQuotasAndGeo,
            allowExternalRefresh: allowExternalRefresh,
            diskUsedPct: disk?.usedPct ?? 0,
            diskFreeGB: disk?.freeGB ?? 0
        )
        let decision = LedgerCachePublishDecision.forSnapshot(blocked: false, usd: newLive.costToday.todayUSD)
        guard decision.shouldPublishStore else { return }
        let priorCache = PulseBarAICacheState.read(from: defaults)
        let sameContent = !forceQuotasAndGeo
            && lastPublishedLive != nil && lastPublishedSummary != nil
            && newLive.hasSameContent(as: lastPublishedLive!)
            && newSum.hasSameContent(as: lastPublishedSummary!)
        if LedgerCachePublishDecision.shouldSkipUnchangedPublish(
            forceQuotasAndGeo: forceQuotasAndGeo,
            hasSameContent: sameContent,
            priorBlocked: priorCache.blocked,
            priorValid: priorCache.valid
        ) {
            return
        }
        // Publish USD/valid/blocked flags before any early return path; blocked->valid recovery always lands here.
        PulseBarAICacheWriter.apply(decision, to: defaults)
        CFPreferencesAppSynchronize(kCFPreferencesCurrentApplication)
        lastPublishedLive = newLive
        lastPublishedSummary = newSum
        DispatchQueue.main.async { [weak self] in
            guard let self else { return }
            self.live = newLive
            self.summary = newSum
            if let tz = newSum.network?.aiExitTZ?.tz, !tz.isEmpty {
                UserDefaults.standard.set(tz, forKey: "PulseBarLastAITZ")
            }
            if !decision.suppressAlerts && MenuBarPreferences.shared.thresholdAlertsEnabled {
                for q in newSum.quotas ?? [] {
                    if let fh = q.fiveHourUsed, fh >= AlertPolicy.quotaNotify {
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
    }

    func triggerRefresh() {
        guard !isRefreshing else { return }
        isRefreshing = true
        metricsQueue.async { [weak self] in
            self?.sampleHostMetricsOnQueue(includeProcesses: true)
        }
        bgQueue.async { [weak self] in
            guard let self else { return }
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
            DispatchQueue.main.asyncAfter(deadline: .now() + PulseBarPolicy.toastDurationSec, execute: item)
        }
    }

    func runQuickProcess(path: String, args: [String], timeoutSeconds: TimeInterval = PulseBarPolicy.defaultProcessTimeoutSec) -> (Int32, String) {
        PulseBarSystemOps.runProcess(path: path, args: args, mergeStderr: true, timeoutSeconds: timeoutSeconds)
    }

    func evaluateAutoKeepAwake() {
        let busy = hostPresence == "working" || !activeAgents.isEmpty
        let action = autoKeepAwakeMachine.evaluate(
            enabled: autoKeepAwakeOnAgent,
            busy: busy,
            keepAwakeActive: keepAwake,
            now: Date()
        )
        switch action {
        case .none:
            break
        case .renew:
            startKeepAwake(seconds: PulseBarPolicy.autoKeepAwakeLeaseSec, label: "AI保活", silent: true, isAuto: true)
        case .stop:
            stopKeepAwake(silent: true)
            updateTimerLifecycle()
        }
    }

    func startKeepAwake(seconds: Int?, label: String, silent: Bool = false, isAuto: Bool = false) {
        if !silent && !isAuto { autoKeepAwakeMachine.markManualOverride() }
        if WorkerIPC.isWorkerMode {
            let sec = seconds ?? (isAuto ? PulseBarPolicy.autoKeepAwakeLeaseSec : 0)
            let prefix = isAuto ? "start-auto" : "start"
            UserDefaults.standard.set("\(prefix):\(sec):\(label)", forKey: "PulseBarKeepAwakeCmd")
            WorkerIPC.post(WorkerIPC.keepAwakeCmd)
            keepAwake = true
            keepAwakeBadge = label
            if !silent {
                showToast(L("常亮已开启 (\(label))", "Keep-awake enabled (\(label))"))
            }
            return
        }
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

    func releaseSleepAssertions() {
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
        if WorkerIPC.isWorkerMode {
            UserDefaults.standard.set("stop", forKey: "PulseBarKeepAwakeCmd")
            WorkerIPC.post(WorkerIPC.keepAwakeCmd)
            let reset = {
                if self.keepAwake { self.keepAwake = false }
                if self.keepAwakeBadge != nil { self.keepAwakeBadge = nil }
            }
            if Thread.isMainThread { reset() } else { DispatchQueue.main.async(execute: reset) }
            if !silent {
                showToast(L("常亮已关闭", "Keep-awake disabled"))
            }
            return
        }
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

    // Cancel is the default; do not mutate application state until confirmed.
    func confirmAction(_ action: String, detail: String) -> Bool {
        let alert = NSAlert()
        alert.alertStyle = .warning
        alert.messageText = action
        alert.informativeText = detail
        alert.addButton(withTitle: L("取消", "Cancel")).keyEquivalent = "\r"
        alert.addButton(withTitle: L("继续", "Continue")).keyEquivalent = ""
        alert.window.level = .popUpMenu
        return alert.runModal() == .alertSecondButtonReturn
    }

    // Safe PID-verified process stop with system-process protection
    func stopProcess(pid: Int32, name: String, startTimeSec: UInt64?, startTimeUsec: UInt64? = nil) {
        guard confirmAction(L("停止 \(name)（PID \(pid)）？", "Stop \(name) (PID \(pid))?"),
                            detail: L("未保存的工作可能丢失。", "Unsaved changes may be lost.")) else { return }
        bgQueue.async { [weak self] in
            guard let self else { return }
            let res = MachMetricsService.safeTerminateProcess(
                pid: pid, expectedName: name,
                expectedStartTimeSec: startTimeSec ?? 0,
                expectedStartTimeUsec: startTimeUsec
            )
            self.showToast(res.message)
            if res.ok {
                self.bgQueue.asyncAfter(deadline: .now() + 0.4) { [weak self] in
                    self?.sampleHostMetricsAsync(includeProcesses: true)
                }
            }
        }
    }

    // Launch Full-Screen Blackout + Keyboard Lock for screen & keyboard cleaning
    func startCleanScreen() {
        guard confirmAction(L("开始清洁屏幕？", "Start screen cleaning?"),
                            detail: L("屏幕将变黑，键盘将暂时锁定。", "The display will go dark and the keyboard will lock temporarily.")) else { return }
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

}
