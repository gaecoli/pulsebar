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

    // Previous Mach CPU tick counters for exact Activity Monitor CPU% delta (zero subprocesses)
    private var prevCPUTicks: (user: UInt64, sys: UInt64, idle: UInt64, nice: UInt64)?

    private var lastUpdateCheck: Date = .distantPast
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
            .appendingPathComponent(".cache/mac-muse-exporter", isDirectory: true)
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
        for p in ["/opt/homebrew/bin/pulsebar", "/opt/homebrew/bin/mac-muse-exporter", "/usr/local/bin/pulsebar"] {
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
            reloadFiles()
            if Date().timeIntervalSince(lastUpdateCheck) >= 300 {
                checkForUpdates(manual: false)
            }
        } else {
            visiblePanels = max(0, visiblePanels - 1)
        }
        updateTimerLifecycle()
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
        t.setEventHandler { [weak self] in self?.reloadFiles() }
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
        bgQueue.async { [weak self] in
            guard let self else { return }
            let decoder = JSONDecoder()

            let liveURL = self.cacheDir.appendingPathComponent("live.json")
            var newLive: LiveSnapshot?
            if let data = try? Data(contentsOf: liveURL),
               let parsed = try? decoder.decode(LiveSnapshot.self, from: data),
               parsed.contentHash != self.lastLiveHash {
                self.lastLiveHash = parsed.contentHash
                newLive = parsed
            }

            let sumURL = self.cacheDir.appendingPathComponent("latest-summary.json")
            var newSum: SummarySnapshot?
            if let data = try? Data(contentsOf: sumURL),
               let parsed = try? decoder.decode(SummarySnapshot.self, from: data),
               (parsed.contentHash ?? "") != self.lastSummaryHash {
                self.lastSummaryHash = parsed.contentHash ?? ""
                newSum = parsed
            }

            // Read macOS Finder/System Settings exact available disk (includes APFS purgeable space)
            var fFree: Double?
            var fPct: Double?
            if let rv = try? URL(fileURLWithPath: "/").resourceValues(forKeys: [.volumeTotalCapacityKey, .volumeAvailableCapacityForImportantUsageKey]),
               let tot = rv.volumeTotalCapacity, tot > 0,
               let avail = rv.volumeAvailableCapacityForImportantUsage, avail >= 0 {
                let totGB = Double(tot) / 1_000_000_000.0
                let avGB = Double(avail) / 1_000_000_000.0
                fFree = avGB
                fPct = max(0, min(100, (totGB - avGB) * 100.0 / totGB))
            }

            // Read exact macOS Activity Monitor CPU% & Memory% via native Mach kernel calls (~0.01ms, zero forks)
            let machCPU = self.sampleMachCPUPercent()
            let machMem = self.sampleMachMemory()

            if newLive != nil || newSum != nil || fFree != nil || machCPU != nil || machMem != nil {
                DispatchQueue.main.async {
                    if let ff = fFree, let fp = fPct {
                        self.finderDiskFreeGB = ff
                        self.finderDiskUsedPct = fp
                    }
                    if let c = machCPU { self.nativeCPUUsedPct = c }
                    if let m = machMem {
                        self.nativeMemUsedPct = m.pct
                        self.nativeMemUsedGB = m.usedGB
                    }
                    if let l = newLive {
                        self.live = l
                        self.appendNetPoint(rx: l.host.netRxKBps, tx: l.host.netTxKBps)
                    }
                    if let s = newSum { self.summary = s }
                    if newLive != nil || machCPU != nil || machMem != nil {
                        AppDelegate.sharedDelegate?.refreshStatusItemBadge()
                    }
                }
            }
        }
    }

    // Native Mach host_processor_info delta: matches macOS Activity Monitor CPU% (user + sys + nice)
    private func sampleMachCPUPercent() -> Double? {
        var cpuCount: natural_t = 0
        var cpuInfo: processor_info_array_t?
        var numCPUInfo: mach_msg_type_number_t = 0
        let kr = host_processor_info(mach_host_self(), PROCESSOR_CPU_LOAD_INFO, &cpuCount, &cpuInfo, &numCPUInfo)
        guard kr == KERN_SUCCESS, let info = cpuInfo else { return nil }
        defer {
            let size = vm_size_t(numCPUInfo) * vm_size_t(MemoryLayout<integer_t>.stride)
            vm_deallocate(mach_task_self_, vm_address_t(bitPattern: info), size)
        }
        var u: UInt64 = 0, s: UInt64 = 0, i: UInt64 = 0, n: UInt64 = 0
        let stride = Int(CPU_STATE_MAX)
        for core in 0..<Int(cpuCount) {
            let base = core * stride
            u += UInt64(bitPattern: Int64(info[base + Int(CPU_STATE_USER)]))
            s += UInt64(bitPattern: Int64(info[base + Int(CPU_STATE_SYSTEM)]))
            i += UInt64(bitPattern: Int64(info[base + Int(CPU_STATE_IDLE)]))
            n += UInt64(bitPattern: Int64(info[base + Int(CPU_STATE_NICE)]))
        }
        defer { prevCPUTicks = (u, s, i, n) }
        guard let prev = prevCPUTicks else { return nil }
        let du = u >= prev.user ? u - prev.user : 0
        let ds = s >= prev.sys ? s - prev.sys : 0
        let di = i >= prev.idle ? i - prev.idle : 0
        let dn = n >= prev.nice ? n - prev.nice : 0
        let total = du + ds + di + dn
        guard total > 0 else { return nil }
        return min(100, max(0, Double(du + ds + dn) * 100.0 / Double(total)))
    }

    // Native Mach host_statistics64: matches macOS Activity Monitor "Memory Used"
    // = App Memory (internal - purgeable) + Wired + Compressed
    private func sampleMachMemory() -> (usedGB: Double, pct: Double)? {
        var vm = vm_statistics64()
        var count = mach_msg_type_number_t(MemoryLayout<vm_statistics64_data_t>.stride / MemoryLayout<integer_t>.stride)
        let kr = withUnsafeMutablePointer(to: &vm) { ptr in
            ptr.withMemoryRebound(to: integer_t.self, capacity: Int(count)) { iptr in
                host_statistics64(mach_host_self(), HOST_VM_INFO64, iptr, &count)
            }
        }
        guard kr == KERN_SUCCESS else { return nil }
        let pageSize = UInt64(vm_kernel_page_size)
        let totalBytes = ProcessInfo.processInfo.physicalMemory
        guard totalBytes > 0 else { return nil }
        let internalPages = UInt64(vm.internal_page_count)
        let purgeablePages = UInt64(vm.purgeable_count)
        let appPages = internalPages >= purgeablePages ? (internalPages - purgeablePages) : 0
        let usedBytes = (appPages + UInt64(vm.wire_count) + UInt64(vm.compressor_page_count)) * pageSize
        let usedGB = Double(usedBytes) / (1024.0 * 1024.0 * 1024.0)
        let pct = min(100, max(0, Double(usedBytes) * 100.0 / Double(totalBytes)))
        return (usedGB, pct)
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
        guard let url = URL(string: "http://127.0.0.1:9199/api/v1/summary?refresh=1") else {
            isRefreshing = false
            return
        }
        var req = URLRequest(url: url)
        req.timeoutInterval = 4
        httpSession.dataTask(with: req) { [weak self] _, _, _ in
            guard let self else { return }
            self.bgQueue.async {
                self.lastLiveHash = ""
                self.lastSummaryHash = ""
                self.reloadFiles()
                DispatchQueue.main.async { self.isRefreshing = false }
            }
            self.bgQueue.asyncAfter(deadline: .now() + 2.5) { [weak self] in
                self?.reloadFiles()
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

    // Quick Action 1: Keep Awake with selectable duration using `caffeinate -s [-t sec] -w <selfPID>`
    // Auto-exits if app terminates, and terminationHandler resets UI with zero extra timers.
    func startKeepAwake(seconds: Int?, label: String) {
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
            }
        }
        do {
            try proc.run()
            caffeinateProc = proc
            keepAwake = true
            keepAwakeBadge = label
            showToast("☕ 已开启防休眠 (\(label))")
        } catch {
            showToast("防休眠启动失败")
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

    // Quick Action 2: Switch Surge policy group exit node (supports both custom & generic Surge profiles)
    func switchSurgeNode(_ node: NodeLatency) {
        let targetGroup: String
        if node.group == "US自动" {
            targetGroup = "US家宽"
        } else if node.group == "TW自动" {
            targetGroup = "TW家宽"
        } else if let sel = summary?.network?.selected, sel["Proxies"] != nil {
            targetGroup = "Proxies"
        } else if let sel = summary?.network?.selected, sel["Proxy"] != nil {
            targetGroup = "Proxy"
        } else {
            targetGroup = node.group
        }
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

    var availableAIApps: [AIAppOption] {
        let candidates: [AIAppOption] = [
            AIAppOption(id: "orca", name: "Orca", bundleID: "com.stablyai.orca", appPath: "/Applications/Orca.app"),
            AIAppOption(id: "cindy", name: "Cindy", bundleID: "com.xd.cindy", appPath: "/Applications/Cindy.app"),
            AIAppOption(id: "claude", name: "Claude", bundleID: "com.anthropic.claudefordesktop", appPath: "/Applications/Claude.app"),
            AIAppOption(id: "chatgpt", name: "ChatGPT", bundleID: "com.openai.chat", appPath: "/Applications/ChatGPT.app"),
            AIAppOption(id: "antigravity", name: "Antigravity", bundleID: "com.google.antigravity", appPath: "/Applications/Antigravity.app"),
            AIAppOption(id: "cursor", name: "Cursor", bundleID: "com.todesktop.230313mzl4w4u92", appPath: "/Applications/Cursor.app"),
            AIAppOption(id: "windsurf", name: "Windsurf", bundleID: "com.exafunction.windsurf", appPath: "/Applications/Windsurf.app"),
            AIAppOption(id: "cmux", name: "cmux", bundleID: "com.cmuxterm.app", appPath: "/Applications/cmux.app"),
            AIAppOption(id: "iterm", name: "iTerm", bundleID: "com.googlecode.iterm2", appPath: "/Applications/iTerm.app")
        ]
        return candidates.filter { FileManager.default.fileExists(atPath: $0.appPath) }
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

