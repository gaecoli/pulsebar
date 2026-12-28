import SwiftUI
import AppKit
import Combine

// MARK: - Singleton Ultra-Low-Power Data Store + Safe Action Runner (Zero FD / Process Leaks)

final class MonitorStore: ObservableObject {
    static let shared = MonitorStore()

    @Published var live: LiveSnapshot?
    @Published var summary: SummarySnapshot?
    @Published var netSeries: [NetPoint] = []
    @Published var isRefreshing = false
    @Published var keepAwake = false
    @Published var keepAwakeBadge: String?
    @Published var autoKeepAwakeOnAgent: Bool = UserDefaults.standard.bool(forKey: "PulseBarAutoKeepAwakeOnAgent") {
        didSet {
            UserDefaults.standard.set(autoKeepAwakeOnAgent, forKey: "PulseBarAutoKeepAwakeOnAgent")
            if !autoKeepAwakeOnAgent && keepAwakeOwnedByAuto {
                keepAwakeOwnedByAuto = false
                stopKeepAwake(silent: true)
            } else if autoKeepAwakeOnAgent, let l = live {
                evaluateAutoKeepAwake(for: l)
            }
        }
    }
    private var keepAwakeOwnedByAuto = false
    private var lastAgentWorkingAt: Date?
    @Published var toastText: String?
    @Published var latestVersion: String?
    @Published var updateAssetURL: String?
    @Published var isUpdating = false
    @Published var doctorLines: [(ok: Bool, label: String, detail: String)] = []
    @Published var showDoctorSheet = false
    @Published var finderDiskFreeGB: Double?
    @Published var finderDiskUsedPct: Double?
    @Published var nativeCPUUsedPct: Double?
    @Published var nativeMemUsedPct: Double?
    @Published var nativeMemUsedGB: Double?

    private let machService = MachMetricsService()

    private var lastUpdateCheck: Date = .distantPast
    private var lastOpenRefresh: Date = .distantPast
    // Zero-disk-footprint ephemeral URLSession: prevents URLSession.shared from growing Cache.db-wal / httpstorages.sqlite-wal on disk.
    private let httpSession: URLSession = {
        let cfg = URLSessionConfiguration.ephemeral
        cfg.urlCache = nil
        cfg.httpCookieStorage = nil
        cfg.requestCachePolicy = .reloadIgnoringLocalAndRemoteCacheData
        return URLSession(configuration: cfg)
    }()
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

    private let cacheDir: URL
    private var lastLiveHash = ""
    private var lastSummaryHash = ""
    private var seq = 0
    private var timer: DispatchSourceTimer?
    private var updateTimer: DispatchSourceTimer?
    private var visiblePanels = 0
    var menuBarMetricsActive = false {
        didSet { updateTimerLifecycle() }
    }
    private var caffeinateProc: Process?
    private var managedDaemonProc: Process?
    private var toastWorkItem: DispatchWorkItem?
    private let bgQueue = DispatchQueue(label: "dev.gaecoli.pulsebar.io", qos: .utility)

    private init() {
        self.cacheDir = FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent(".cache/pulsebar", isDirectory: true)
        ensureDaemonRunning()
        reloadFiles()
        startUpdateScheduler()
        bgQueue.async {
            // Reclaim any legacy URLSession.shared SQLite cache directories
            let home = NSHomeDirectory()
            for dir in ["\(home)/Library/Caches/dev.gaecoli.pulsebar", "\(home)/Library/HTTPStorages/dev.gaecoli.pulsebar"] {
                try? FileManager.default.removeItem(atPath: dir)
            }
        }
        DispatchQueue.global(qos: .utility).asyncAfter(deadline: .now() + 1.5) { [weak self] in
            self?.refreshInstalledAppsAsync()
        }
        DispatchQueue.global(qos: .utility).asyncAfter(deadline: .now() + 8.0) { [weak self] in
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

    // Coalesced 15-minute background update check (3m leeway -> coalesced wakeups, zero GitHub API rate limit via releases/latest redirect)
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

    // Zero-config out-of-the-box experience: if no standalone LaunchAgent daemon is listening on 127.0.0.1:9199,
    // PulseBar automatically starts its bundled `pulsebar-daemon` and stops it cleanly on quit.
    private func ensureDaemonRunning() {
        bgQueue.async { [weak self] in
            guard let self else { return }
            let url = URL(string: "http://127.0.0.1:9199/healthz")!
            let sem = DispatchSemaphore(value: 0)
            var healthy = false
            var req = URLRequest(url: url)
            req.timeoutInterval = 0.5
            httpSession.dataTask(with: req) { _, resp, _ in
                if let http = resp as? HTTPURLResponse, http.statusCode == 200 {
                    healthy = true
                }
                sem.signal()
            }.resume()
            _ = sem.wait(timeout: .now() + 0.6)
            if healthy { return }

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
                DispatchQueue.global(qos: .utility).asyncAfter(deadline: .now() + 2.0) { [weak self] in
                    self?.reloadFiles()
                }
            } catch {}
        }
    }

    // Zero-wakeup idle: timer ONLY runs (every 10s) while a panel is open OR menu bar live metrics are enabled.
    func setPanelVisible(_ visible: Bool) {
        if visible {
            visiblePanels += 1
            // 1. Load warm cached live.json/summary immediately (~0.3ms) so panel opens in 1 frame with zero blank state.
            reloadFiles()
            refreshInstalledAppsAsync()
            // 2. Wait 1.4s for window-open Metal/SwiftUI frame burst to decay completely before running ps via HTTP refresh,
            //    eliminating self-observer CPU spike in Top Processes.
            if Date().timeIntervalSince(lastOpenRefresh) >= 8 {
                lastOpenRefresh = Date()
                bgQueue.asyncAfter(deadline: .now() + 1.4) { [weak self] in
                    guard let self, self.visiblePanels > 0 else { return }
                    self.fetchFreshOnOpen()
                }
            }
            if Date().timeIntervalSince(lastUpdateCheck) >= 300 {
                checkForUpdates(manual: false)
            }
        } else {
            visiblePanels = max(0, visiblePanels - 1)
        }
        updateTimerLifecycle()
    }

    // Immediate non-blocking HTTP refresh on panel open so net speed, active agents & top processes appear instantly (< 200ms).
    private func fetchFreshOnOpen() {
        guard let sumURL = URL(string: "http://127.0.0.1:9199/api/v1/summary?refresh=1"),
              let liveURL = URL(string: "http://127.0.0.1:9199/api/v1/live") else { return }
        var sReq = URLRequest(url: sumURL, timeoutInterval: 4)
        sReq.cachePolicy = .reloadIgnoringLocalAndRemoteCacheData
        httpSession.dataTask(with: sReq) { [weak self] data, _, _ in
            guard let self else { return }
            let decoder = JSONDecoder()
            if let d = data, let parsedSum = try? decoder.decode(SummarySnapshot.self, from: d) {
                DispatchQueue.main.async {
                    self.summary = parsedSum
                }
            }
            var lReq = URLRequest(url: liveURL, timeoutInterval: 3)
            lReq.cachePolicy = .reloadIgnoringLocalAndRemoteCacheData
            self.httpSession.dataTask(with: lReq) { [weak self] lData, _, _ in
                guard let self, let ld = lData, let parsedLive = try? decoder.decode(LiveSnapshot.self, from: ld) else { return }
                DispatchQueue.main.async {
                    self.live = parsedLive
                    self.appendNetPoint(rx: parsedLive.host.netRxKBps, tx: parsedLive.host.netTxKBps)
                    AppDelegate.sharedDelegate?.refreshStatusItemBadge()
                }
            }.resume()
        }.resume()
    }

    private func updateTimerLifecycle() {
        let shouldRun = visiblePanels > 0 || menuBarMetricsActive
        if shouldRun {
            if timer == nil {
                startTimer()
            }
        } else {
            timer?.cancel()
            timer = nil
        }
    }

    private func startTimer() {
        timer?.cancel()
        let t = DispatchSource.makeTimerSource(queue: bgQueue)
        t.schedule(deadline: .now() + 10, repeating: .seconds(10), leeway: .seconds(2))
        t.setEventHandler { [weak self] in
            guard let self else { return }
            if self.visiblePanels > 0 {
                self.fetchFreshOnOpen()
            }
            self.reloadFiles()
        }
        t.resume()
        self.timer = t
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

    func reloadFiles() {
        let panelOpen = visiblePanels > 0
        bgQueue.async { [weak self] in
            guard let self else { return }
            var newLive: LiveSnapshot?
            var newSum: SummarySnapshot?

            // When panel is closed, skip heavy 19KB JSON decoding — only run 0.01ms Mach CPU/Mem/Disk probes!
            if panelOpen || UserDefaults.standard.bool(forKey: "PulseBarMenuShowNet") {
                autoreleasepool {
                    let decoder = JSONDecoder()
                    let liveURL = self.cacheDir.appendingPathComponent("live.json")
                    if let data = try? Data(contentsOf: liveURL),
                       let parsed = try? decoder.decode(LiveSnapshot.self, from: data),
                       parsed.contentHash != self.lastLiveHash {
                        self.lastLiveHash = parsed.contentHash
                        newLive = parsed
                    }
                    if panelOpen {
                        let sumURL = self.cacheDir.appendingPathComponent("latest-summary.json")
                        if let data = try? Data(contentsOf: sumURL),
                           let parsed = try? decoder.decode(SummarySnapshot.self, from: data),
                           (parsed.contentHash ?? "") != self.lastSummaryHash {
                            self.lastSummaryHash = parsed.contentHash ?? ""
                            newSum = parsed
                        }
                    }
                }
            }

            // Read exact macOS Activity Monitor CPU%, Memory% & Finder APFS disk via MachMetricsService (~0.01ms, zero forks)
            let disk = self.machService.sampleFinderDisk()
            let machCPU = self.machService.sampleCPUPercent()
            let machMem = self.machService.sampleMemory()

            if newLive != nil || newSum != nil || disk != nil || machCPU != nil || machMem != nil {
                DispatchQueue.main.async {
                    var badgeDirty = newLive != nil
                    if let d = disk {
                        if self.finderDiskFreeGB == nil || abs((self.finderDiskFreeGB ?? 0) - d.freeGB) >= 0.02 {
                            self.finderDiskFreeGB = d.freeGB
                            self.finderDiskUsedPct = d.usedPct
                            badgeDirty = true
                        }
                    }
                    if let c = machCPU, self.nativeCPUUsedPct == nil || abs((self.nativeCPUUsedPct ?? 0) - c) >= 0.5 {
                        self.nativeCPUUsedPct = c
                        badgeDirty = true
                    }
                    if let m = machMem, self.nativeMemUsedPct == nil || abs((self.nativeMemUsedPct ?? 0) - m.usedPct) >= 0.4 {
                        self.nativeMemUsedPct = m.usedPct
                        self.nativeMemUsedGB = m.usedGB
                        badgeDirty = true
                    }
                    if let l = newLive {
                        self.live = l
                        self.appendNetPoint(rx: l.host.netRxKBps, tx: l.host.netTxKBps)
                        self.evaluateAutoKeepAwake(for: l)
                    }
                    if let s = newSum { self.summary = s }
                    if badgeDirty {
                        AppDelegate.sharedDelegate?.refreshStatusItemBadge()
                    }
                }
            }
        }
    }

    private func appendNetPoint(rx: Double, tx: Double) {
        let now = Date()
        if netSeries.isEmpty {
            for i in stride(from: 5, through: 1, by: -1) {
                seq += 1
                let t = now.addingTimeInterval(Double(-i * 15))
                netSeries.append(NetPoint(id: seq, timeLabel: Self.timeFmt.string(from: t), rx: rx, tx: tx))
            }
        }
        seq += 1
        netSeries.append(NetPoint(id: seq, timeLabel: Self.timeFmt.string(from: now), rx: rx, tx: tx))
        if netSeries.count > 24 {
            netSeries.removeFirst(netSeries.count - 24)
        }
    }

    // Non-blocking two-stage refresh: fast host+token update returns in ~150ms, then reloads async Surge/Quota results 2.5s later.
    func triggerRefresh() {
        guard !isRefreshing else { return }
        isRefreshing = true
        lastOpenRefresh = Date()
        guard let url = URL(string: "http://127.0.0.1:9199/api/v1/summary?refresh=1"),
              let liveURL = URL(string: "http://127.0.0.1:9199/api/v1/live") else {
            isRefreshing = false
            return
        }
        var req = URLRequest(url: url, timeoutInterval: 4)
        req.cachePolicy = .reloadIgnoringLocalAndRemoteCacheData
        httpSession.dataTask(with: req) { [weak self] data, _, _ in
            guard let self else { return }
            let decoder = JSONDecoder()
            if let d = data, let parsed = try? decoder.decode(SummarySnapshot.self, from: d) {
                DispatchQueue.main.async { self.summary = parsed }
            }
            self.httpSession.dataTask(with: URLRequest(url: liveURL, timeoutInterval: 3)) { [weak self] lData, _, _ in
                guard let self else { return }
                if let ld = lData, let parsedLive = try? decoder.decode(LiveSnapshot.self, from: ld) {
                    DispatchQueue.main.async {
                        self.live = parsedLive
                        self.appendNetPoint(rx: parsedLive.host.netRxKBps, tx: parsedLive.host.netTxKBps)
                        AppDelegate.sharedDelegate?.refreshStatusItemBadge()
                        self.isRefreshing = false
                    }
                } else {
                    DispatchQueue.main.async { self.isRefreshing = false }
                }
            }.resume()
            // Stage 2: reload async Surge/Quota results once background probes finish
            self.bgQueue.asyncAfter(deadline: .now() + 2.8) { [weak self] in
                guard let self, let sURL = URL(string: "http://127.0.0.1:9199/api/v1/summary") else { return }
                self.httpSession.dataTask(with: URLRequest(url: sURL, timeoutInterval: 3)) { [weak self] d2, _, _ in
                    guard let self, let d2, let parsed2 = try? JSONDecoder().decode(SummarySnapshot.self, from: d2) else { return }
                    DispatchQueue.main.async { self.summary = parsed2 }
                }.resume()
            }
        }.resume()
    }

    // Safe subprocess helper that always closes pipes (zero FD leak)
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

    // Smart AI-task keep-awake: engages caffeinate automatically while agents are working, releases after 5m idle.
    func evaluateAutoKeepAwake(for snap: LiveSnapshot) {
        guard autoKeepAwakeOnAgent else { return }
        let busy = snap.host.presence == "working" || !(snap.host.activeAgents ?? []).isEmpty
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

    // Quick Action 1: Keep Awake with selectable duration using `caffeinate -s [-t sec] -w <selfPID>`
    // Auto-exits if app terminates, and terminationHandler resets UI with zero extra timers.
    func startKeepAwake(seconds: Int?, label: String, silent: Bool = false) {
        if !silent { keepAwakeOwnedByAuto = false }
        stopKeepAwake(silent: true)
        let proc = Process()
        proc.executableURL = URL(fileURLWithPath: "/usr/bin/caffeinate")
        var args = ["-s"]
        if let sec = seconds, sec > 0 {
            args += ["-t", "\(sec)"]
        }
        args += ["-w", "\(ProcessInfo.processInfo.processIdentifier)"]
        proc.arguments = args
        proc.terminationHandler = { [weak self] finished in
            DispatchQueue.main.async {
                guard let self, self.caffeinateProc === finished else { return }
                self.caffeinateProc = nil
                self.keepAwake = false
                self.keepAwakeBadge = nil
                self.keepAwakeOwnedByAuto = false
            }
        }
        do {
            try proc.run()
            caffeinateProc = proc
            keepAwake = true
            keepAwakeBadge = label
            if !silent {
                showToast("☕ 已开启防休眠 (\(label))")
            }
        } catch {
            if !silent { showToast("防休眠启动失败") }
        }
    }

    func stopKeepAwake(silent: Bool = false) {
        if let p = caffeinateProc {
            caffeinateProc = nil
            if p.isRunning {
                p.terminate()
                p.waitUntilExit()
            }
        }
        let reset = {
            self.keepAwake = false
            self.keepAwakeBadge = nil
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

    // Quick Action 2: Dynamically switch Surge exit node using the real manual-selection group discovered from Surge's policy graph.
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

    // Quick Action 3: Flush both macOS user DNS cache & Surge internal DNS cache (zero sudo needed)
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

    // Quick Action 4: Run doctor self-check & display structured results right inside PulseBar (no terminal needed!)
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
                    // Doctor formats label padded to 24 chars followed by detail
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

    // Quick Action 5: Copy 7d Markdown weekly report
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

    // Zero-rate-limit update check via GitHub /releases/latest redirect (never hits api.github.com 60/hr limit, ignores HTTP cache).
    // Fires a one-time native macOS notification banner per new version so 24/7 Macs notify automatically.
    private var notifiedVersion: String = ""

    func checkForUpdates(manual: Bool) {
        if !manual && Date().timeIntervalSince(lastUpdateCheck) < 300 { return }
        lastUpdateCheck = Date()
        guard let url = URL(string: "https://github.com/gaecoli/pulsebar/releases/latest") else { return }
        var req = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalAndRemoteCacheData, timeoutInterval: 8)
        req.httpMethod = "HEAD"
        req.setValue("PulseBar/\(currentVersion)", forHTTPHeaderField: "User-Agent")
        httpSession.dataTask(with: req) { [weak self] _, resp, err in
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

    // One-click self-upgrade: uses Homebrew Cask if brew-managed, else downloads official release ZIP & atomically swaps /Applications/PulseBar.app
    func performSelfUpgrade() {
        guard !isUpdating else { return }
        isUpdating = true
        let targetVer = latestVersion ?? "latest"
        let zipURL = updateAssetURL
        showToast("正在下载并升级至 v\(targetVer)…")
        bgQueue.async { [weak self] in
            guard let self else { return }
            // Check if installed via Homebrew Cask
            let brewBin = FileManager.default.isExecutableFile(atPath: "/opt/homebrew/bin/brew")
                ? "/opt/homebrew/bin/brew" : "/usr/local/bin/brew"
            if FileManager.default.isExecutableFile(atPath: brewBin) {
                let (chk, _) = self.runQuickProcess(path: brewBin, args: ["list", "--cask", "pulsebar"])
                if chk == 0 {
                    _ = self.runQuickProcess(path: brewBin, args: ["update"])
                    let (upCode, _) = self.runQuickProcess(path: brewBin, args: ["upgrade", "--cask", "pulsebar"])
                    if upCode == 0 {
                        // Purge old downloaded installers so upgrades never accumulate disk space
                        _ = self.runQuickProcess(path: brewBin, args: ["cleanup", "--prune=all", "pulsebar"])
                        self.relaunchApp()
                        return
                    }
                }
            }
            // Fallback: direct GitHub Release ZIP download + atomic swap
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
            // Restart bundled daemon cleanly so the new version's daemon binary takes over immediately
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

    // Quick Action 6: Sleep display / lock screen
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

    @Published var autoGuardedBundleIDs: Set<String> = {
        if let saved = UserDefaults.standard.array(forKey: "PulseBarAutoGuardBundleIDs") as? [String] {
            return Set(saved)
        }
        return ["com.anthropic.claudefordesktop", "com.openai.chat"]
    }()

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

    @Published var availableAIApps: [AIAppOption] = []
    private var lastAppsScan: Date = .distantPast

    // Asynchronously discovers installed apps inside an autoreleasepool (0ms main-thread block, 0 lingering plist heap!).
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

    // Zero-invasion isolated Desktop AI App launcher using macOS native `open --env TZ=... --env LC_ALL=...`.
    // Child processes (agents, embedded browsers, terminals) inherit the exit TZ automatically; quitting leaves zero trace.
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

    // Zero-invasion isolated Terminal: supports cmux (native new-workspace), iTerm, Terminal, Ghostty, Warp, WezTerm.
    // Never touches ~/.zshrc or global macOS env.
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

    // Zero-invasion isolated Chrome: native `open --env TZ=...` + cache-capped profile + WebRTC shield extension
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
            // Prune heavy Chrome cache subdirs (keeps login cookies, caps disk bloat)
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

    var tooltipText: String {
        guard let l = live else { return "PulseBar (⌘⇧M)" }
        return String(format: "PulseBar · 今日 $%.2f · CPU %.0f%% · 磁盘 %.0f%% (⌘⇧M)", l.costToday.todayUSD, l.host.cpuUsedPct, l.host.diskUsedPct)
    }
}

