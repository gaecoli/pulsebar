import SwiftUI
import AppKit
import Observation
import IOKit.pwr_mgt

// MARK: - Fine-Grained @Observable Store (Zero Subprocesses, Zero Disk Churn, Unix Socket IPC)

@Observable
final class MonitorStore {
    static let shared = MonitorStore()

    // 1. Fine-grained @Observable host properties (updated in ~0.2ms via native Mach/IOKit, zero JSON / zero forks)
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
    var activeAgents: [String] = []
    var topCPUProcs: [ProcInfo] = []
    var topMemProcs: [ProcInfo] = []

    // 2. AI Token / Quota / Alert snapshots fetched over ~/.cache/pulsebar/pulsebar.sock (zero disk churn)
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
    var doctorLines: [(ok: Bool, label: String, detail: String)] = []
    var showDoctorSheet = false
    var autoGuardedBundleIDs: Set<String> = {
        if let saved = UserDefaults.standard.array(forKey: "PulseBarAutoGuardBundleIDs") as? [String] {
            return Set(saved)
        }
        return ["com.anthropic.claudefordesktop", "com.openai.chat"]
    }()
    var availableAIApps: [AIAppOption] = []

    // 4. Non-observed internal runtime machinery (@ObservationIgnored prevents spurious view tracking)
    @ObservationIgnored private let machService = MachMetricsService()
    @ObservationIgnored private let cacheDir: URL
    @ObservationIgnored private let socketPath: String
    @ObservationIgnored private var keepAwakeOwnedByAuto = false
    @ObservationIgnored private var lastAgentWorkingAt: Date?
    @ObservationIgnored private var sleepAssertionID: IOPMAssertionID = 0
    @ObservationIgnored private var displayAssertionID: IOPMAssertionID = 0
    @ObservationIgnored private var keepAwakeExpiryItem: DispatchWorkItem?
    @ObservationIgnored private var lastUpdateCheck: Date = .distantPast
    @ObservationIgnored private var lastDaemonFetch: Date = .distantPast
    @ObservationIgnored private var lastAppsScan: Date = .distantPast
    @ObservationIgnored private var notifiedVersion: String = ""
    @ObservationIgnored private var lastLiveHash = ""
    @ObservationIgnored private var lastSummaryHash = ""
    @ObservationIgnored private var seq = 0
    @ObservationIgnored private var tickCount = 0
    @ObservationIgnored private var timer: DispatchSourceTimer?
    @ObservationIgnored private var updateTimer: DispatchSourceTimer?
    @ObservationIgnored private var visiblePanels = 0
    @ObservationIgnored var menuBarMetricsActive = false {
        didSet { updateTimerLifecycle() }
    }
    @ObservationIgnored private var managedDaemonProc: Process?
    @ObservationIgnored private var toastWorkItem: DispatchWorkItem?
    @ObservationIgnored private let bgQueue = DispatchQueue(label: "dev.gaecoli.pulsebar.io", qos: .utility)

    var currentVersion: String {
        (Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String) ?? "1.0.0"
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
        let dir = FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent(".cache/pulsebar", isDirectory: true)
        self.cacheDir = dir
        self.socketPath = dir.appendingPathComponent("pulsebar.sock").path
        self.hostDeviceLabel = machService.deviceLabel
        self.hostCPUCores = machService.cpuCores
        self.hostMemTotalGB = machService.memTotalGB

        ensureDaemonRunning()
        sampleHostMetricsAsync(includeProcesses: false)
        startUpdateScheduler()

        bgQueue.async {
            let home = NSHomeDirectory()
            for legacy in [
                "\(home)/Library/Caches/dev.gaecoli.pulsebar",
                "\(home)/Library/HTTPStorages/dev.gaecoli.pulsebar",
                dir.appendingPathComponent("live.json").path,
                dir.appendingPathComponent("detail.json").path,
                dir.appendingPathComponent("latest-summary.json").path
            ] {
                try? FileManager.default.removeItem(atPath: legacy)
            }
        }
        bgQueue.asyncAfter(deadline: .now() + 0.6) { [weak self] in
            self?.fetchDaemonSnapshots(forceRefresh: false)
        }
        bgQueue.asyncAfter(deadline: .now() + 1.5) { [weak self] in
            self?.refreshInstalledAppsAsync()
        }
        bgQueue.asyncAfter(deadline: .now() + 8.0) { [weak self] in
            self?.checkForUpdates(manual: false)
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
        stopKeepAwake(silent: true)
        if let dp = managedDaemonProc {
            managedDaemonProc = nil
            if dp.isRunning {
                dp.terminate()
            }
        }
    }

    private func startUpdateScheduler() {
        let t = DispatchSource.makeTimerSource(queue: bgQueue)
        t.schedule(deadline: .now() + 900, repeating: .seconds(900), leeway: .seconds(180))
        t.setEventHandler { [weak self] in
            self?.checkForUpdates(manual: false)
        }
        t.resume()
        self.updateTimer = t
    }

    private func resolveDaemonBinary() -> String {
        if let execURL = Bundle.main.executableURL {
            let bundled = execURL.deletingLastPathComponent().appendingPathComponent("pulsebar-daemon").path
            if FileManager.default.isExecutableFile(atPath: bundled) { return bundled }
        }
        for p in ["/opt/homebrew/bin/pulsebar", "/usr/local/bin/pulsebar"] {
            if FileManager.default.isExecutableFile(atPath: p) { return p }
        }
        return "/opt/homebrew/bin/pulsebar"
    }

    private func ensureDaemonRunning() {
        bgQueue.async { [weak self] in
            guard let self else { return }
            if DaemonSocketClient.isHealthy(socketPath: self.socketPath) {
                return
            }
            let bin = self.resolveDaemonBinary()
            guard FileManager.default.isExecutableFile(atPath: bin) else { return }
            let proc = Process()
            proc.executableURL = URL(fileURLWithPath: bin)
            proc.arguments = []
            proc.standardOutput = FileHandle.nullDevice
            proc.standardError = FileHandle.nullDevice
            do {
                try proc.run()
                self.managedDaemonProc = proc
                self.bgQueue.asyncAfter(deadline: .now() + 1.2) { [weak self] in
                    self?.fetchDaemonSnapshots(forceRefresh: false)
                }
            } catch {}
        }
    }

    // Zero-wakeup idle: timer ONLY runs while a panel is open (3s live Mach tick) OR menu bar metrics are enabled (10s lightweight tick).
    func setPanelVisible(_ visible: Bool) {
        if visible {
            visiblePanels += 1
            // 1. Instant in-process Mach/IOKit sample (~0.25ms, zero subprocesses, zero blank frame!)
            sampleHostMetricsAsync(includeProcesses: true)
            // Re-anchor CPU baseline after NSHostingView creation settles (0.28s), then sample steady-state CPU at 0.85s
            bgQueue.asyncAfter(deadline: .now() + 0.28) { [weak self] in
                guard let self, self.visiblePanels > 0 else { return }
                self.machService.resetProcessCPUBaseline()
            }
            bgQueue.asyncAfter(deadline: .now() + 0.85) { [weak self] in
                guard let self, self.visiblePanels > 0 else { return }
                self.sampleHostMetricsOnQueue(includeProcesses: true)
            }
            refreshInstalledAppsAsync()
            // 2. Fetch AI tokens & quotas over Unix Domain Socket (~0.08ms, zero ps subprocess!)
            let shouldRefreshTokens = Date().timeIntervalSince(lastDaemonFetch) >= 12
            bgQueue.async { [weak self] in
                self?.fetchDaemonSnapshots(forceRefresh: shouldRefreshTokens)
            }
            if Date().timeIntervalSince(lastUpdateCheck) >= 300 {
                checkForUpdates(manual: false)
            }
        } else {
            visiblePanels = max(0, visiblePanels - 1)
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
        let intervalSec = isOpen ? 3 : 10
        let leewaySec = isOpen ? 1 : 2
        let t = DispatchSource.makeTimerSource(queue: bgQueue)
        t.schedule(deadline: .now() + .seconds(intervalSec), repeating: .seconds(intervalSec), leeway: .seconds(leewaySec))
        t.setEventHandler { [weak self] in
            guard let self else { return }
            let open = self.visiblePanels > 0
            self.sampleHostMetricsOnQueue(includeProcesses: open)
            if open {
                self.tickCount += 1
                if self.tickCount % 4 == 0 {
                    self.fetchDaemonSnapshots(forceRefresh: false)
                }
            }
        }
        t.resume()
        self.timer = t
    }

    // Backwards-compatible entry point called when toggling menu bar metrics
    func reloadFiles() {
        sampleHostMetricsAsync(includeProcesses: visiblePanels > 0)
    }

    private func sampleHostMetricsAsync(includeProcesses: Bool) {
        bgQueue.async { [weak self] in
            self?.sampleHostMetricsOnQueue(includeProcesses: includeProcesses)
        }
    }

    // Pure C/Mach/IOKit host telemetry (~0.02ms closed / ~0.22ms open, ZERO subprocesses, ZERO disk I/O).
    private func sampleHostMetricsOnQueue(includeProcesses: Bool) {
        let cpu = machService.sampleCPUPercent()
        let mem = machService.sampleMemory()
        let disk = machService.sampleFinderDisk()
        let net = machService.sampleNetSpeedKBps()

        let load1 = includeProcesses ? machService.sampleLoad1() : nil
        let bat = includeProcesses ? machService.sampleBattery() : nil
        let idleSec = includeProcesses ? machService.sampleIdleSeconds() : nil
        let procs = includeProcesses ? machService.sampleProcesses(limit: 3) : nil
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
            if abs(self.nativeNetRxKBps - net.rxKBps) >= 0.4 || abs(self.nativeNetTxKBps - net.txKBps) >= 0.4 {
                self.nativeNetRxKBps = net.rxKBps
                self.nativeNetTxKBps = net.txKBps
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

    // Pure Unix Domain Socket IPC (~0.08ms, zero URLSession/CFNetwork heap, zero disk files).
    private func fetchDaemonSnapshots(forceRefresh: Bool) {
        lastDaemonFetch = Date()
        var newLive: LiveSnapshot?
        var newSum: SummarySnapshot?

        autoreleasepool {
            let decoder = JSONDecoder()
            let sumPath = forceRefresh ? "/api/v1/summary?refresh=1" : "/api/v1/summary"
            if let sData = DaemonSocketClient.getJSON(socketPath: socketPath, path: sumPath, timeoutSec: 3),
               let parsedSum = try? decoder.decode(SummarySnapshot.self, from: sData) {
                let h = parsedSum.contentHash ?? ""
                if forceRefresh || h.isEmpty || h != lastSummaryHash {
                    lastSummaryHash = h
                    newSum = parsedSum
                }
            }
            if let lData = DaemonSocketClient.getJSON(socketPath: socketPath, path: "/api/v1/live", timeoutSec: 2),
               let parsedLive = try? decoder.decode(LiveSnapshot.self, from: lData) {
                if forceRefresh || parsedLive.contentHash != lastLiveHash {
                    lastLiveHash = parsedLive.contentHash
                    newLive = parsedLive
                }
            }
        }

        if newLive != nil || newSum != nil {
            DispatchQueue.main.async { [weak self] in
                guard let self else { return }
                if let l = newLive { self.live = l }
                if let s = newSum { self.summary = s }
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
        if netSeries.count > 24 {
            netSeries.removeFirst(netSeries.count - 24)
        }
    }

    func triggerRefresh() {
        guard !isRefreshing else { return }
        isRefreshing = true
        bgQueue.async { [weak self] in
            guard let self else { return }
            self.sampleHostMetricsOnQueue(includeProcesses: true)
            self.fetchDaemonSnapshots(forceRefresh: true)
            DispatchQueue.main.async {
                self.isRefreshing = false
            }
            self.bgQueue.asyncAfter(deadline: .now() + 2.5) { [weak self] in
                self?.fetchDaemonSnapshots(forceRefresh: false)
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
        let proc = Process()
        proc.executableURL = URL(fileURLWithPath: path)
        proc.arguments = args
        let pipe = Pipe()
        proc.standardOutput = pipe
        proc.standardError = pipe
        defer { try? pipe.fileHandleForReading.close() }
        do {
            try proc.run()
            let data = pipe.fileHandleForReading.readDataToEndOfFile()
            proc.waitUntilExit()
            return (proc.terminationStatus, String(data: data, encoding: .utf8) ?? "")
        } catch {
            return (-1, error.localizedDescription)
        }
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

    // Native IOKit IOPMAssertion Keep-Awake (zero `/usr/bin/caffeinate` subprocess, kernel auto-releases on exit!).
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
            if !silent { showToast("防休眠启动失败") }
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
            showToast("☕ 已开启防休眠 (\(label))")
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
            showToast("已关闭防休眠")
        }
    }

    func switchSurgeNode(_ node: NodeLatency) {
        let targetGroup: String = {
            if let sw = node.switchGroup, !sw.isEmpty { return sw }
            if let firstSel = summary?.network?.selected?.keys.sorted().first { return firstSel }
            return node.group
        }()
        bgQueue.async { [weak self] in
            guard let self else { return }
            let (code, _) = self.runQuickProcess(
                path: "/Applications/Surge.app/Contents/Applications/surge-cli",
                args: ["policy-group", "set", targetGroup, node.name]
            )
            if code == 0 {
                self.showToast("已切换 \(targetGroup) → \(node.name)")
                DispatchQueue.main.async { self.triggerRefresh() }
            } else {
                self.showToast("切换失败，请检查 Surge")
            }
        }
    }

    func flushDNS() {
        bgQueue.async { [weak self] in
            guard let self else { return }
            let (code, _) = self.runQuickProcess(path: "/usr/bin/dscacheutil", args: ["-flushcache"])
            let surgeCLI = "/Applications/Surge.app/Contents/Applications/surge-cli"
            var surgeOK = false
            if FileManager.default.isExecutableFile(atPath: surgeCLI) {
                let (sCode, _) = self.runQuickProcess(path: surgeCLI, args: ["flush", "dns"])
                surgeOK = (sCode == 0)
            }
            if code == 0 && surgeOK {
                self.showToast("✓ 系统 + Surge DNS 已清空")
            } else if code == 0 {
                self.showToast("✓ 系统 DNS 缓存已刷新")
            } else {
                self.showToast("DNS 刷新失败")
            }
        }
    }

    func runDoctorCheck() {
        bgQueue.async { [weak self] in
            guard let self else { return }
            let (_, out) = self.runQuickProcess(path: self.resolveDaemonBinary(), args: ["doctor"])
            var parsed: [(ok: Bool, label: String, detail: String)] = []
            for raw in out.components(separatedBy: "\n") {
                let line = raw.trimmingCharacters(in: .whitespaces)
                if line.hasPrefix("[PASS]") || line.hasPrefix("[WARN]") {
                    let isOK = line.hasPrefix("[PASS]")
                    let rest = String(line.dropFirst(6)).trimmingCharacters(in: .whitespaces)
                    let parts = rest.split(separator: " ", maxSplits: 1, omittingEmptySubsequences: true)
                    let label: String
                    let detail: String
                    if rest.count > 24 {
                        let idx = rest.index(rest.startIndex, offsetBy: 24)
                        label = String(rest[..<idx]).trimmingCharacters(in: .whitespaces)
                        detail = String(rest[idx...]).trimmingCharacters(in: .whitespaces)
                    } else if parts.count == 2 {
                        label = String(parts[0])
                        detail = String(parts[1])
                    } else {
                        label = rest
                        detail = ""
                    }
                    parsed.append((ok: isOK, label: label, detail: detail))
                }
            }
            DispatchQueue.main.async {
                self.doctorLines = parsed
                withAnimation(.easeOut(duration: 0.16)) {
                    self.showDoctorSheet = true
                }
                if parsed.isEmpty {
                    self.showToast("自检未能获取输出")
                } else {
                    let warns = parsed.filter { !$0.ok }.count
                    self.showToast(warns == 0 ? "✓ 自检全通过 (\(parsed.count)/\(parsed.count))" : "⚠ 发现 \(warns) 项告警，已展开明细")
                }
            }
        }
    }

    func copyWeeklyReport() {
        bgQueue.async { [weak self] in
            guard let self else { return }
            let (code, out) = self.runQuickProcess(path: self.resolveDaemonBinary(), args: ["report"])
            if code == 0 && !out.isEmpty {
                DispatchQueue.main.async {
                    NSPasteboard.general.clearContents()
                    NSPasteboard.general.setString(out, forType: .string)
                }
                self.showToast("✓ 已复制 7 天周报")
            }
        }
    }

    // Creates a short-lived ephemeral URLSession ONLY during GitHub release checks, then invalidates immediately (0 idle CFNetwork heap!).
    func checkForUpdates(manual: Bool) {
        if !manual && Date().timeIntervalSince(lastUpdateCheck) < 300 { return }
        lastUpdateCheck = Date()
        guard let url = URL(string: "https://github.com/gaecoli/pulsebar/releases/latest") else { return }
        var req = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalAndRemoteCacheData, timeoutInterval: 8)
        req.httpMethod = "HEAD"
        req.setValue("PulseBar/\(currentVersion)", forHTTPHeaderField: "User-Agent")

        let cfg = URLSessionConfiguration.ephemeral
        cfg.urlCache = nil
        cfg.httpCookieStorage = nil
        let oneShotSession = URLSession(configuration: cfg)
        oneShotSession.dataTask(with: req) { [weak self] _, resp, err in
            defer { oneShotSession.finishTasksAndInvalidate() }
            guard let self else { return }
            guard err == nil,
                  let finalURL = resp?.url?.absoluteString,
                  let range = finalURL.range(of: "/releases/tag/") else {
                if manual { self.showToast("检查更新失败，请检查网络") }
                return
            }
            let tag = String(finalURL[range.upperBound...]).trimmingCharacters(in: CharacterSet(charactersIn: "/ \n\r"))
            let ver = tag.trimmingCharacters(in: CharacterSet(charactersIn: "vV"))
            guard !ver.isEmpty else { return }
            let zipURL = "https://github.com/gaecoli/pulsebar/releases/download/\(tag)/PulseBar-\(tag)-arm64.zip"
            DispatchQueue.main.async {
                self.latestVersion = ver
                self.updateAssetURL = zipURL
                AppDelegate.sharedDelegate?.refreshStatusItemBadge()
                if manual {
                    if self.hasUpdate {
                        self.showToast("发现新版本 v\(ver)，点击顶部按钮一键升级")
                    } else {
                        self.showToast("已是最新版本 v\(self.currentVersion)")
                    }
                } else if self.hasUpdate && self.notifiedVersion != ver {
                    self.notifiedVersion = ver
                    self.postUpdateNotification(version: ver)
                }
            }
        }.resume()
    }

    private func postUpdateNotification(version: String) {
        bgQueue.async { [weak self] in
            let script = "display notification \"PulseBar v\(version) 已发布，点击顶部鹰头即可一键升级\" with title \"PulseBar 发现新版本\""
            _ = self?.runQuickProcess(path: "/usr/bin/osascript", args: ["-e", script])
        }
    }

    func performSelfUpgrade() {
        guard !isUpdating else { return }
        isUpdating = true
        let targetVer = latestVersion ?? "latest"
        let zipURL = updateAssetURL
        showToast("正在下载并升级至 v\(targetVer)…")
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
                        self.relaunchApp()
                        return
                    }
                }
            }
            guard let dl = zipURL, !dl.isEmpty else {
                DispatchQueue.main.async { self.isUpdating = false }
                self.showToast("未找到安装包，请手动前往 GitHub 下载")
                return
            }
            let script = """
            set -e
            TMP=$(mktemp -d)
            curl -fsSL "\(dl)" -o "$TMP/PulseBar.zip"
            ditto -xk "$TMP/PulseBar.zip" "$TMP/out"
            test -x "$TMP/out/PulseBar.app/Contents/MacOS/PulseBar"
            rm -rf /Applications/PulseBar.app
            mv "$TMP/out/PulseBar.app" /Applications/PulseBar.app
            xattr -dr com.apple.quarantine /Applications/PulseBar.app 2>/dev/null || true
            rm -rf "$TMP"
            """
            let (code, _) = self.runQuickProcess(path: "/bin/bash", args: ["-c", script])
            if code == 0 {
                self.relaunchApp()
            } else {
                DispatchQueue.main.async { self.isUpdating = false }
                self.showToast("自动升级失败，可尝试 brew upgrade --cask pulsebar")
            }
        }
    }

    private func relaunchApp() {
        showToast("✓ 升级完成，正在重启 PulseBar…")
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.6) {
            let killDaemon = Process()
            killDaemon.executableURL = URL(fileURLWithPath: "/usr/bin/pkill")
            killDaemon.arguments = ["-x", "pulsebar-daemon"]
            try? killDaemon.run()
            killDaemon.waitUntilExit()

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
            showToast("已取消自动对齐 \(app.name)")
        } else {
            autoGuardedBundleIDs.insert(app.bundleID)
            UserDefaults.standard.set(Array(autoGuardedBundleIDs), forKey: "PulseBarAutoGuardBundleIDs")
            showToast("✓ 已开启 \(app.name) 启动自动对齐 (\(currentAITZ.tz))")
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

    func isAppRunning(_ app: AIAppOption) -> Bool {
        let targetURL = URL(fileURLWithPath: app.appPath).standardizedFileURL
        return NSWorkspace.shared.runningApplications.contains {
            $0.bundleIdentifier == app.bundleID || $0.bundleURL?.standardizedFileURL == targetURL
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
            showToast("正在以 \(safeTZ) 重启 \(app.name)…")
            for r in running { r.terminate() }
        }
        bgQueue.async { [weak self] in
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
                self.showToast(wasRunning ? "已以 \(safeTZ) 重启 \(app.name)" : "已以 \(safeTZ) 启动 \(app.name)")
            } else {
                self.showToast("启动 \(app.name) 失败")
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
                    let cmd = "export TZ='\(safeTZ)' LC_ALL='\(safeLoc)'; clear; echo '🦅 PulseBar 隔离终端 (cmux) -> TZ='\"$TZ\"' ('\"$(date '+%Z %z')\"')'; echo '提示: 此工作区内 claude / codex 自动对齐出口时区，关闭即彻底清理'; echo ''"
                    let (code, _) = self.runQuickProcess(
                        path: cmuxBin,
                        args: ["new-workspace", "--name", "AI 隔离 (\(safeTZ))", "--focus", "true", "--command", cmd]
                    )
                    if code == 0 {
                        _ = self.runQuickProcess(path: "/usr/bin/open", args: ["-a", "cmux"])
                        self.showToast("已打开 cmux 隔离终端 (\(safeTZ))")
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
            echo "🦅 PulseBar 隔离终端已就绪 -> TZ=$TZ ($(date '+%Z %z'))"
            echo "提示: 此窗口内 claude / codex 等均自动对齐出口时区，关闭窗口即彻底清理"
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
                self.showToast(code == 0 ? "已打开 \(appName) 隔离终端 (\(safeTZ))" : "打开 \(appName) 失败")
            } catch {
                self.showToast("创建隔离启动脚本失败")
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
            self.showToast(code == 0 ? "已启动隔离 Chrome (\(safeTZ))" : "启动隔离 Chrome 失败")
        }
    }
}
