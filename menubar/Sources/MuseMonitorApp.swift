import SwiftUI
import AppKit
import Charts
import Carbon
import Combine

// MARK: - Schema v2 Read-Only DTOs

struct LiveSnapshot: Decodable {
    let schemaVersion: Int
    let contentHash: String
    let ts: String
    let host: HostStatus
    let today: DaySummary
    let todayByModel: [ModelUsageItem]?
    let costToday: CostTodayDTO
    let alerts: [AlertItem]?
    let watchMode: String?
    let watchedFds: Int?

    enum CodingKeys: String, CodingKey {
        case schemaVersion = "schema_version"
        case contentHash = "content_hash"
        case ts, host, today
        case todayByModel = "today_by_model"
        case costToday = "cost_today"
        case alerts
        case watchMode = "watch_mode"
        case watchedFds = "watched_fds"
    }
}

struct SummarySnapshot: Decodable {
    let schemaVersion: Int
    let contentHash: String?
    let host: HostStatus
    let quotas: [QuotaInfo]?
    let network: NetSnapshot?
    let cost: CostSummary?
    let alerts: [AlertItem]?
    let grandTotal: TokenBucket
    let today: DaySummary
    let todayByModel: [ModelUsageItem]?
    let allByModel: [ModelUsageItem]?
    let last7Days: [DaySummary]?
    let last30Days: [DaySummary]?

    enum CodingKeys: String, CodingKey {
        case schemaVersion = "schema_version"
        case contentHash = "content_hash"
        case host, quotas, network, cost, alerts, today
        case grandTotal = "grand_total"
        case todayByModel = "today_by_model"
        case allByModel = "all_by_model"
        case last7Days = "last_7_days"
        case last30Days = "last_30_days"
    }
}

struct ProcInfo: Decodable, Identifiable {
    var id: String { name }
    let name: String
    let cpuPct: Double
    let memMB: Double

    enum CodingKeys: String, CodingKey {
        case name
        case cpuPct = "cpu_pct"
        case memMB = "mem_mb"
    }
}

struct HostStatus: Decodable {
    let deviceLabel: String
    let presence: String
    let screenLocked: Bool?
    let idleSeconds: Int64
    let cpuCores: Int
    let cpuUsedPct: Double
    let load1: Double
    let memUsedPct: Double
    let memTotalGB: Double
    let diskUsedGB: Double
    let diskFreeGB: Double
    let diskTotalGB: Double
    let diskUsedPct: Double
    let netRxKBps: Double
    let netTxKBps: Double
    let topProcs: [ProcInfo]?
    let topMemProcs: [ProcInfo]?
    let batteryPct: Int
    let charging: Bool
    let batteryHealthPct: Int
    let batteryCycles: Int
    let activeAgents: [String]?
    let exporterRSSMB: Double

    enum CodingKeys: String, CodingKey {
        case deviceLabel = "device_label"
        case presence
        case screenLocked = "screen_locked"
        case idleSeconds = "idle_seconds"
        case cpuCores = "cpu_cores"
        case cpuUsedPct = "cpu_used_pct"
        case load1 = "load_1m"
        case memUsedPct = "mem_used_pct"
        case memTotalGB = "mem_total_gb"
        case diskUsedGB = "disk_used_gb"
        case diskFreeGB = "disk_free_gb"
        case diskTotalGB = "disk_total_gb"
        case diskUsedPct = "disk_used_pct"
        case netRxKBps = "net_rx_kbps"
        case netTxKBps = "net_tx_kbps"
        case topProcs = "top_procs"
        case topMemProcs = "top_mem_procs"
        case batteryPct = "battery_pct"
        case charging
        case batteryHealthPct = "battery_health_pct"
        case batteryCycles = "battery_cycles"
        case activeAgents = "active_agents"
        case exporterRSSMB = "exporter_rss_mb"
    }
}

struct TokenBucket: Decodable {
    let input: Int64
    let output: Int64
    let cacheRead: Int64
    let cacheWrite: Int64?
    let events: Int64

    var total: Int64 { input + output + cacheRead + (cacheWrite ?? 0) }
    var cacheHitPct: Double {
        let denom = input + cacheRead
        return denom > 0 ? Double(cacheRead) * 100.0 / Double(denom) : 0
    }

    enum CodingKeys: String, CodingKey {
        case input, output, events
        case cacheRead = "cache_read"
        case cacheWrite = "cache_write"
    }
}

struct DaySummary: Decodable, Identifiable {
    var id: String { date }
    let date: String
    let total: TokenBucket
    let cacheHitRatePct: Double

    var shortDate: String {
        date.count >= 10 ? String(date.suffix(5)) : date
    }

    enum CodingKeys: String, CodingKey {
        case date, total
        case cacheHitRatePct = "cache_hit_rate_pct"
    }
}

struct CostTodayDTO: Decodable {
    let todayUSD: Double
    let todayCacheSavedUSD: Double

    enum CodingKeys: String, CodingKey {
        case todayUSD = "today_usd"
        case todayCacheSavedUSD = "today_cache_saved_usd"
    }
}

struct CostSummary: Decodable {
    let todayUSD: Double
    let todayCacheSavedUSD: Double
    let last30dUSD: Double
    let last30dCacheSavedUSD: Double
    let grandUSD: Double
    let grandCacheSavedUSD: Double

    enum CodingKeys: String, CodingKey {
        case todayUSD = "today_usd"
        case todayCacheSavedUSD = "today_cache_saved_usd"
        case last30dUSD = "last_30d_usd"
        case last30dCacheSavedUSD = "last_30d_cache_saved_usd"
        case grandUSD = "grand_usd"
        case grandCacheSavedUSD = "grand_cache_saved_usd"
    }
}

struct ModelUsageItem: Decodable, Identifiable {
    var id: String { "\(tool):\(model)" }
    let tool: String
    let model: String
    let input: Int64
    let output: Int64
    let cacheRead: Int64
    let events: Int64
    let cacheHitRatePct: Double
    let usd: Double
    let cacheSavedUSD: Double

    var totalTokens: Int64 { input + output + cacheRead }

    enum CodingKeys: String, CodingKey {
        case tool, model, input, output, events, usd
        case cacheRead = "cache_read"
        case cacheHitRatePct = "cache_hit_rate_pct"
        case cacheSavedUSD = "cache_saved_usd"
    }
}

struct AlertItem: Decodable, Identifiable {
    var id: String { "\(category):\(message)" }
    let level: String
    let category: String
    let message: String
}

struct QuotaInfo: Decodable, Identifiable {
    var id: String { "\(provider):\(account)" }
    let provider: String
    let account: String
    let planType: String?
    let status: String
    let fiveHourUsed: Double?
    let weeklyUsed: Double?
    let burnRatePctHr: Double?
    let estExhaustMins: Int?
    let buckets: [String: Double]?
    let balanceCNY: Double?
    let spentTodayCNY: Double?
    let spent7dCNY: Double?

    enum CodingKeys: String, CodingKey {
        case provider, account, status, buckets
        case planType = "plan_type"
        case fiveHourUsed = "five_hour_used_pct"
        case weeklyUsed = "weekly_used_pct"
        case burnRatePctHr = "burn_rate_pct_hr"
        case estExhaustMins = "est_exhaust_mins"
        case balanceCNY = "balance_cny"
        case spentTodayCNY = "spent_today_cny"
        case spent7dCNY = "spent_7d_cny"
    }
}

struct NodeLatency: Decodable, Identifiable {
    var id: String { name }
    let name: String
    let group: String
    let ok: Bool
    let level: String
    let rttMs: Int?
    let tcpMs: Int?
    let error: String?
    let slots24h: String?
    let uptime24hPct: Double?

    enum CodingKeys: String, CodingKey {
        case name, group, ok, level, error
        case rttMs = "rtt_ms"
        case tcpMs = "tcp_ms"
        case slots24h = "slots_24h"
        case uptime24hPct = "uptime_24h_pct"
    }
}

struct EgressTZInfo: Decodable {
    let node: String?
    let country: String?
    let city: String?
    let tz: String?
    let locale: String?
}

struct NetSnapshot: Decodable {
    let surgeRunning: Bool
    let groups: [String: String]?
    let selected: [String: String]?
    let nodes: [NodeLatency]?
    let aiExitTZ: EgressTZInfo?
    let checkedAt: String?

    enum CodingKeys: String, CodingKey {
        case surgeRunning = "surge_running"
        case groups, selected, nodes
        case aiExitTZ = "ai_exit_tz"
        case checkedAt = "checked_at"
    }
}

struct NetPoint: Identifiable {
    let id: Int
    let timeLabel: String
    let rx: Double
    let tx: Double
}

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

    private var lastUpdateCheck: Date = .distantPast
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
            URLSession.shared.dataTask(with: req) { _, resp, _ in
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

    private func showToast(_ msg: String) {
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

            if newLive != nil || newSum != nil || fFree != nil {
                DispatchQueue.main.async {
                    if let ff = fFree, let fp = fPct {
                        self.finderDiskFreeGB = ff
                        self.finderDiskUsedPct = fp
                    }
                    if let l = newLive {
                        self.live = l
                        self.appendNetPoint(rx: l.host.netRxKBps, tx: l.host.netTxKBps)
                        AppDelegate.sharedDelegate?.refreshStatusItemBadge()
                    }
                    if let s = newSum { self.summary = s }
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
        guard let url = URL(string: "http://127.0.0.1:9199/api/v1/summary?refresh=1") else {
            isRefreshing = false
            return
        }
        var req = URLRequest(url: url)
        req.timeoutInterval = 4
        URLSession.shared.dataTask(with: req) { [weak self] _, _, _ in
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
        URLSession.shared.dataTask(with: req) { [weak self] _, resp, err in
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

// MARK: - Native macOS Liquid Glass Backdrop & Components

struct VisualEffectBackdrop: NSViewRepresentable {
    var material: NSVisualEffectView.Material = .popover
    var blending: NSVisualEffectView.BlendingMode = .behindWindow

    func makeNSView(context: Context) -> NSVisualEffectView {
        let v = NSVisualEffectView()
        v.material = material
        v.blendingMode = blending
        v.state = .active
        v.isEmphasized = true
        return v
    }

    func updateNSView(_ nsView: NSVisualEffectView, context: Context) {
        nsView.material = material
        nsView.blendingMode = blending
    }
}

struct LiquidGlassCard<Content: View>: View {
    let content: Content
    init(@ViewBuilder content: () -> Content) { self.content = content() }

    var body: some View {
        content
            .padding(10)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(
                RoundedRectangle(cornerRadius: 16, style: .continuous)
                    .fill(Color(nsColor: .controlBackgroundColor).opacity(0.36))
            )
            .overlay(
                RoundedRectangle(cornerRadius: 16, style: .continuous)
                    .strokeBorder(
                        LinearGradient(
                            colors: [Color.white.opacity(0.42), Color.white.opacity(0.10), Color.white.opacity(0.22)],
                            startPoint: .topLeading,
                            endPoint: .bottomTrailing
                        ),
                        lineWidth: 0.85
                    )
            )
    }
}

struct CompactRingGauge: View {
    let title: String
    let pct: Double
    let sub: String
    let icon: String?
    let colors: [Color]
    var centerText: String? = nil
    var centerIconOnly: String? = nil

    var body: some View {
        VStack(spacing: 5) {
            ZStack {
                Circle()
                    .stroke(Color.primary.opacity(0.1), lineWidth: 5.5)
                Circle()
                    .trim(from: 0, to: min(max(pct / 100.0, 0), 1))
                    .stroke(
                        AngularGradient(colors: colors, center: .center),
                        style: StrokeStyle(lineWidth: 5.5, lineCap: .round)
                    )
                    .rotationEffect(.degrees(-90))
                    .shadow(color: colors.last?.opacity(0.35) ?? .clear, radius: 4)
                    .animation(.spring(response: 0.45, dampingFraction: 0.82), value: pct)

                if let bigIcon = centerIconOnly {
                    Image(systemName: bigIcon)
                        .font(.system(size: 18, weight: .semibold))
                        .foregroundStyle(
                            LinearGradient(colors: colors, startPoint: .topLeading, endPoint: .bottomTrailing)
                        )
                } else {
                    VStack(spacing: 0) {
                        if let icon {
                            Image(systemName: icon)
                                .font(.system(size: 8.5, weight: .bold))
                                .foregroundStyle(colors.last ?? .primary)
                        }
                        Text(centerText ?? String(format: "%.0f%%", pct))
                            .font(.system(size: centerText != nil ? 11.5 : 13, weight: .bold, design: .rounded))
                            .monospacedDigit()
                    }
                }
            }
            .frame(width: 54, height: 54)

            VStack(spacing: 1) {
                Text(title)
                    .font(.system(size: 10.5, weight: .semibold))
                Text(sub)
                    .font(.system(size: 9, design: .monospaced))
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                    .minimumScaleFactor(0.8)
            }
        }
        .frame(maxWidth: .infinity)
    }
}

// MARK: - Main Liquid Glass Dashboard

enum MonitorTab: String, CaseIterable {
    case overview = "概览"
    case ai = "AI 算力"
    case network = "网络"

    var icon: String {
        switch self {
        case .overview: return "gauge.with.dots.needle.33percent"
        case .ai: return "sparkles"
        case .network: return "dot.radiowaves.left.and.right"
        }
    }
}

enum TokenRange: String, CaseIterable {
    case today = "今日"
    case d7 = "7天"
    case d30 = "30天"
    case all = "累计"
}

enum ProcSort {
    case cpu
    case mem
}

struct PopoverView: View {
    @ObservedObject var store: MonitorStore
    var onClose: (() -> Void)? = nil
    @State private var tab: MonitorTab = .overview
    @State private var range: TokenRange = .today
    @State private var procSort: ProcSort = .cpu
    @State private var selectedNodeName: String?
    @State private var hoveredNetID: Int?
    @State private var hoveredDayDate: String?
    @State private var hoveredHour: Int?
    @Namespace private var tabNS

    var body: some View {
        ZStack(alignment: .bottom) {
            VisualEffectBackdrop(material: .hudWindow, blending: .behindWindow)
                .ignoresSafeArea()
            Color(nsColor: .windowBackgroundColor)
                .opacity(0.42)
                .ignoresSafeArea()

            VStack(spacing: 8) {
                headerBar
                if store.hasUpdate, let latest = store.latestVersion {
                    Button(action: { store.performSelfUpgrade() }) {
                        HStack(spacing: 6) {
                            Image(systemName: store.isUpdating ? "arrow.triangle.2.circlepath" : "arrow.down.circle.fill")
                                .font(.system(size: 11, weight: .bold))
                            Text(store.isUpdating ? "正在升级至 v\(latest)…" : "发现新版本 v\(latest) · 点击一键升级")
                                .font(.system(size: 11, weight: .semibold))
                            Spacer()
                            Text("v\(store.currentVersion) → v\(latest)")
                                .font(.system(size: 9.5, design: .monospaced))
                                .opacity(0.85)
                        }
                        .foregroundStyle(.cyan)
                        .padding(.horizontal, 10)
                        .padding(.vertical, 6)
                        .background(Color.cyan.opacity(0.16), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
                        .overlay(RoundedRectangle(cornerRadius: 10, style: .continuous).strokeBorder(Color.cyan.opacity(0.4), lineWidth: 0.8))
                        .contentShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
                    }
                    .buttonStyle(.plain)
                    .disabled(store.isUpdating)
                }
                glassTabBar

                if tab == .ai {
                    aiRangeBar
                }

                ScrollView(.vertical, showsIndicators: true) {
                    Group {
                        switch tab {
                        case .overview: overviewTab
                        case .ai: aiTab
                        case .network: networkTab
                        }
                    }
                    .padding(.vertical, 2)
                    .padding(.trailing, 2)
                }
                .frame(height: tab == .ai ? 441 : 475)

                footerBar
            }
            .padding(12)

            if store.showDoctorSheet {
                doctorOverlayView
                    .transition(.opacity.combined(with: .scale(scale: 0.96)))
            }

            if let toast = store.toastText {
                Text(toast)
                    .font(.system(size: 11, weight: .semibold))
                    .padding(.horizontal, 12)
                    .padding(.vertical, 6)
                    .background(.ultraThinMaterial, in: Capsule())
                    .overlay(Capsule().strokeBorder(Color.white.opacity(0.35), lineWidth: 0.8))
                    .shadow(color: Color.black.opacity(0.18), radius: 8, y: 3)
                    .padding(.bottom, 42)
                    .transition(.move(edge: .bottom).combined(with: .opacity))
            }
        }
        .frame(width: 400)
        .clipShape(RoundedRectangle(cornerRadius: 22, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 22, style: .continuous)
                .strokeBorder(
                    LinearGradient(
                        colors: [Color.white.opacity(0.55), Color.white.opacity(0.12), Color.white.opacity(0.3)],
                        startPoint: .topLeading,
                        endPoint: .bottomTrailing
                    ),
                    lineWidth: 1.0
                )
        )
        .onAppear { store.setPanelVisible(true) }
        .onDisappear { store.setPanelVisible(false) }
    }

    private var doctorOverlayView: some View {
        let warns = store.doctorLines.filter { !$0.ok }.count
        return ZStack {
            Color.black.opacity(0.38)
                .ignoresSafeArea()
                .onTapGesture {
                    withAnimation(.easeOut(duration: 0.14)) { store.showDoctorSheet = false }
                }

            VStack(alignment: .leading, spacing: 8) {
                HStack {
                    Image(systemName: warns == 0 ? "checkmark.shield.fill" : "exclamationmark.triangle.fill")
                        .foregroundStyle(warns == 0 ? .mint : .orange)
                        .font(.system(size: 14, weight: .bold))
                    Text(warns == 0 ? "系统自检 · 全部通过 (\(store.doctorLines.count)项)" : "系统自检 · \(warns) 项告警")
                        .font(.system(size: 12.5, weight: .bold))
                    Spacer()
                    Button {
                        let text = store.doctorLines.map { "[\($0.ok ? "PASS" : "WARN")] \($0.label): \($0.detail)" }.joined(separator: "\n")
                        NSPasteboard.general.clearContents()
                        NSPasteboard.general.setString(text, forType: .string)
                        withAnimation(.easeOut(duration: 0.14)) { store.showDoctorSheet = false }
                    } label: {
                        Image(systemName: "doc.on.doc")
                            .font(.system(size: 10.5, weight: .semibold))
                            .frame(width: 22, height: 22)
                            .background(Color.white.opacity(0.12), in: Circle())
                            .contentShape(Circle())
                    }
                    .buttonStyle(.plain)
                    .help("复制自检报告")

                    Button {
                        withAnimation(.easeOut(duration: 0.14)) { store.showDoctorSheet = false }
                    } label: {
                        Image(systemName: "xmark")
                            .font(.system(size: 10, weight: .semibold))
                            .frame(width: 22, height: 22)
                            .background(Color.white.opacity(0.12), in: Circle())
                            .contentShape(Circle())
                    }
                    .buttonStyle(.plain)
                }

                Divider().opacity(0.25)

                ScrollView(.vertical, showsIndicators: true) {
                    VStack(alignment: .leading, spacing: 6) {
                        ForEach(Array(store.doctorLines.enumerated()), id: \.offset) { _, item in
                            doctorRow(ok: item.ok, label: item.label, detail: item.detail)
                        }
                    }
                }
                .frame(maxHeight: 370)
            }
            .padding(12)
            .background(
                RoundedRectangle(cornerRadius: 16, style: .continuous)
                    .fill(Color(nsColor: .windowBackgroundColor).opacity(0.92))
            )
            .overlay(
                RoundedRectangle(cornerRadius: 16, style: .continuous)
                    .strokeBorder(Color.white.opacity(0.32), lineWidth: 0.9)
            )
            .shadow(color: Color.black.opacity(0.35), radius: 16, y: 6)
            .padding(14)
        }
    }

    private func doctorRow(ok: Bool, label: String, detail: String) -> some View {
        let fg: Color = ok ? Color.primary : Color.orange
        let iconColor: Color = ok ? Color.mint : Color.orange
        let bg: Color = ok ? Color.white.opacity(0.06) : Color.orange.opacity(0.14)
        return HStack(alignment: .top, spacing: 6) {
            Image(systemName: ok ? "checkmark.circle.fill" : "exclamationmark.triangle.fill")
                .foregroundStyle(iconColor)
                .font(.system(size: 11))
                .padding(.top, 1)
            VStack(alignment: .leading, spacing: 1) {
                Text(label)
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundStyle(fg)
                if !detail.isEmpty {
                    Text(detail)
                        .font(.system(size: 9.5, design: .monospaced))
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            Spacer(minLength: 0)
        }
        .padding(.horizontal, 8)
        .padding(.vertical, 5)
        .background(bg, in: RoundedRectangle(cornerRadius: 8, style: .continuous))
    }

    private var headerBar: some View {
        HStack(spacing: 7) {
            ZStack {
                Circle().fill(presenceColor.opacity(0.28)).frame(width: 15, height: 15)
                Circle().fill(presenceColor).frame(width: 7.5, height: 7.5)
            }
            VStack(alignment: .leading, spacing: 0) {
                Text(store.live?.host.deviceLabel ?? "PulseBar")
                    .font(.system(size: 13, weight: .semibold))
                Text(presenceText)
                    .font(.system(size: 10))
                    .foregroundStyle(.secondary)
            }
            Spacer()
            if let live = store.live {
                Text(shortTime(live.ts))
                    .font(.system(size: 10, design: .monospaced))
                    .foregroundStyle(.secondary)
                    .padding(.horizontal, 7)
                    .padding(.vertical, 3)
                    .background(Color.white.opacity(0.1), in: Capsule())
            }
            // Keep-awake coffee duration menu (single click picks duration or turns off)
            Menu {
                Button("常亮") { store.startKeepAwake(seconds: nil, label: "常亮") }
                Divider()
                Button("30 分钟") { store.startKeepAwake(seconds: 1800, label: "30m") }
                Button("1 小时") { store.startKeepAwake(seconds: 3600, label: "1h") }
                Button("2 小时") { store.startKeepAwake(seconds: 7200, label: "2h") }
                Button("4 小时") { store.startKeepAwake(seconds: 14400, label: "4h") }
                if store.keepAwake {
                    Divider()
                    Button("关闭防休眠") { store.stopKeepAwake() }
                }
            } label: {
                HStack(spacing: 3) {
                    Image(systemName: store.keepAwake ? "cup.and.saucer.fill" : "cup.and.saucer")
                        .font(.system(size: 11, weight: .semibold))
                    if let badge = store.keepAwakeBadge {
                        Text(badge)
                            .font(.system(size: 9.5, weight: .bold, design: .monospaced))
                    }
                }
                .foregroundStyle(store.keepAwake ? .orange : .primary)
                .padding(.horizontal, store.keepAwake ? 7 : 0)
                .frame(minWidth: 24, minHeight: 24)
                .background(store.keepAwake ? Color.orange.opacity(0.22) : Color.white.opacity(0.12), in: Capsule())
                .overlay(Capsule().strokeBorder(Color.white.opacity(0.25), lineWidth: 0.6))
                .contentShape(Capsule())
            }
            .menuStyle(.borderlessButton)
            .menuIndicator(.hidden)
            .fixedSize()
            .help(store.keepAwake ? "防休眠已开启 (\(store.keepAwakeBadge ?? "∞"))，点击切换时长或关闭" : "点击选择防休眠时长")

            // Manual refresh
            Button(action: { store.triggerRefresh() }) {
                Image(systemName: store.isRefreshing ? "hourglass" : "arrow.clockwise")
                    .font(.system(size: 11, weight: .semibold))
                    .frame(width: 24, height: 24)
                    .background(Color.white.opacity(0.12), in: Circle())
                    .overlay(Circle().strokeBorder(Color.white.opacity(0.25), lineWidth: 0.6))
                    .contentShape(Circle())
            }
            .buttonStyle(.plain)
            .help("立即刷新 (15s节流)")

            if let onClose {
                Button(action: onClose) {
                    Image(systemName: "xmark")
                        .font(.system(size: 10, weight: .semibold))
                        .foregroundStyle(.secondary)
                        .frame(width: 22, height: 22)
                        .background(Color.white.opacity(0.08), in: Circle())
                        .contentShape(Circle())
                }
                .buttonStyle(.plain)
                .help("收起浮窗 (⌘⇧M 随时呼出)")
            }
        }
    }

    private var glassTabBar: some View {
        HStack(spacing: 4) {
            ForEach(MonitorTab.allCases, id: \.self) { t in
                Button {
                    withAnimation(.easeOut(duration: 0.14)) { tab = t }
                } label: {
                    HStack(spacing: 5) {
                        Image(systemName: t.icon)
                            .font(.system(size: 11, weight: .medium))
                        Text(t.rawValue)
                            .font(.system(size: 12, weight: tab == t ? .semibold : .medium))
                    }
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 6.5)
                    .background {
                        if tab == t {
                            Capsule()
                                .fill(Color.white.opacity(0.22))
                                .overlay(Capsule().strokeBorder(Color.white.opacity(0.4), lineWidth: 0.8))
                                .shadow(color: Color.black.opacity(0.08), radius: 4, y: 2)
                                .matchedGeometryEffect(id: "activeTab", in: tabNS)
                        }
                    }
                    .foregroundStyle(tab == t ? .primary : .secondary)
                    .contentShape(Capsule())
                }
                .buttonStyle(.plain)
            }
        }
        .padding(3.5)
        .background(Color.black.opacity(0.12), in: Capsule())
        .overlay(Capsule().strokeBorder(Color.white.opacity(0.16), lineWidth: 0.6))
    }

    // MARK: - Tab 1: 概览

    private var overviewTab: some View {
        VStack(spacing: 10) {
            if let live = store.live {
                let h = live.host

                // Overview only shows non-network alerts (host/quota/agent); Surge node errors stay in 网络 tab
                let hostAlerts = (live.alerts ?? []).filter { $0.category != "network" }
                if !hostAlerts.isEmpty {
                    LiquidGlassCard {
                        VStack(alignment: .leading, spacing: 5) {
                            ForEach(hostAlerts) { a in
                                HStack(spacing: 6) {
                                    Image(systemName: a.level == "error" ? "exclamationmark.circle.fill" : "exclamationmark.triangle.fill")
                                        .foregroundStyle(a.level == "error" ? .red : .orange)
                                        .font(.system(size: 11))
                                    Text(a.message).font(.system(size: 11)).lineLimit(2)
                                }
                            }
                        }
                    }
                }

                LiquidGlassCard {
                    VStack(alignment: .leading, spacing: 8) {
                        HStack {
                            Text("系统资源")
                                .font(.system(size: 11.5, weight: .semibold))
                            Spacer()
                            Text(String(format: "%d核 · 负载 %.2f", h.cpuCores, h.load1))
                                .font(.system(size: 9.5, design: .monospaced))
                                .foregroundStyle(.secondary)
                        }
                        HStack(spacing: 6) {
                            CompactRingGauge(
                                title: "CPU",
                                pct: h.cpuUsedPct,
                                sub: String(format: "%d核·%.1f", h.cpuCores, h.load1),
                                icon: nil,
                                colors: gaugeColors(h.cpuUsedPct, defaultPair: [.cyan, .blue])
                            )
                            CompactRingGauge(
                                title: "内存",
                                pct: h.memUsedPct,
                                sub: String(format: "%.0f GB", h.memTotalGB),
                                icon: nil,
                                colors: gaugeColors(h.memUsedPct, defaultPair: [.indigo, .purple])
                            )
                            let diskPct = store.finderDiskUsedPct ?? h.diskUsedPct
                            let diskFree = store.finderDiskFreeGB ?? h.diskFreeGB
                            CompactRingGauge(
                                title: "磁盘",
                                pct: diskPct,
                                sub: String(format: "%.2f GB", diskFree),
                                icon: nil,
                                colors: gaugeColors(diskPct, defaultPair: [.mint, .teal])
                            )
                            if h.batteryPct > 0 || h.batteryHealthPct > 0 {
                                CompactRingGauge(
                                    title: "电量",
                                    pct: Double(h.batteryPct),
                                    sub: h.batteryHealthPct > 0 ? "健康\(h.batteryHealthPct)%" : (h.charging ? "充电中" : "电池"),
                                    icon: h.charging ? "bolt.fill" : nil,
                                    colors: h.batteryPct <= 20 ? [.orange, .red] : [.green, .mint]
                                )
                            } else {
                                CompactRingGauge(
                                    title: "电源",
                                    pct: 100,
                                    sub: "交流电",
                                    icon: nil,
                                    colors: [.mint, .cyan],
                                    centerIconOnly: "powerplug.fill"
                                )
                            }
                        }
                    }
                }

                LiquidGlassCard {
                    let hoveredPt = hoveredNetID.flatMap { id in store.netSeries.first(where: { $0.id == id }) }
                    let displayRx = hoveredPt?.rx ?? h.netRxKBps
                    let displayTx = hoveredPt?.tx ?? h.netTxKBps
                    VStack(alignment: .leading, spacing: 6) {
                        HStack {
                            Text(hoveredPt != nil ? "网速 · \(hoveredPt!.timeLabel)" : "实时网速")
                                .font(.system(size: 11.5, weight: .semibold))
                            Spacer()
                            HStack(spacing: 10) {
                                Label(fmtSpeed(displayRx), systemImage: "arrow.down")
                                    .foregroundStyle(.mint)
                                Label(fmtSpeed(displayTx), systemImage: "arrow.up")
                                    .foregroundStyle(.cyan)
                            }
                            .font(.system(size: 10.5, weight: .semibold, design: .monospaced))
                            .contentTransition(.numericText())
                        }

                        Chart(store.netSeries) { pt in
                            AreaMark(x: .value("T", pt.id), y: .value("↓", pt.rx))
                                .interpolationMethod(.catmullRom)
                                .foregroundStyle(
                                    LinearGradient(colors: [Color.mint.opacity(0.35), Color.mint.opacity(0.0)], startPoint: .top, endPoint: .bottom)
                                )
                            LineMark(x: .value("T", pt.id), y: .value("↓", pt.rx))
                                .interpolationMethod(.catmullRom)
                                .foregroundStyle(.mint)
                                .lineStyle(StrokeStyle(lineWidth: 2, lineCap: .round))
                            LineMark(x: .value("T", pt.id), y: .value("↑", pt.tx))
                                .interpolationMethod(.catmullRom)
                                .foregroundStyle(.cyan.opacity(0.85))
                                .lineStyle(StrokeStyle(lineWidth: 1.5, lineCap: .round, dash: [3, 2]))

                            if let hp = hoveredPt, hp.id == pt.id {
                                RuleMark(x: .value("T", hp.id))
                                    .foregroundStyle(Color.white.opacity(0.45))
                                    .lineStyle(StrokeStyle(lineWidth: 1, dash: [2, 2]))
                                PointMark(x: .value("T", hp.id), y: .value("↓", hp.rx))
                                    .foregroundStyle(.mint)
                                    .symbolSize(42)
                                PointMark(x: .value("T", hp.id), y: .value("↑", hp.tx))
                                    .foregroundStyle(.cyan)
                                    .symbolSize(30)
                            }
                        }
                        .chartXAxis(.hidden)
                        .chartYAxis {
                            AxisMarks(position: .leading, values: .automatic(desiredCount: 3)) { val in
                                AxisGridLine().foregroundStyle(Color.white.opacity(0.08))
                                AxisValueLabel {
                                    if let v = val.as(Double.self) {
                                        Text(fmtSpeedShort(v)).font(.system(size: 8.5, design: .monospaced))
                                    }
                                }
                            }
                        }
                        .chartOverlay { proxy in
                            GeometryReader { geo in
                                Rectangle().fill(.clear).contentShape(Rectangle())
                                    .onContinuousHover { phase in
                                        switch phase {
                                        case .active(let loc):
                                            let series = store.netSeries
                                            guard !series.isEmpty else { return }
                                            let plotFrame = geo[proxy.plotAreaFrame]
                                            let width = max(plotFrame.width, 1)
                                            let relX = min(max((loc.x - plotFrame.origin.x) / width, 0), 1)
                                            let idx = min(max(Int(round(relX * Double(series.count - 1))), 0), series.count - 1)
                                            let targetID = series[idx].id
                                            if hoveredNetID != targetID {
                                                hoveredNetID = targetID
                                            }
                                        case .ended:
                                            hoveredNetID = nil
                                        }
                                    }
                            }
                        }
                        .frame(height: 62)
                    }
                }

                // Quick Surge active exit latency strip (clickable -> 网络 tab)
                if let net = store.summary?.network, let nodes = net.nodes, !nodes.isEmpty {
                    let activeNames = [net.groups?["TW自动"], net.groups?["US自动"]].compactMap { $0 }
                    let picked = activeNames.compactMap { name in nodes.first(where: { $0.name == name }) }
                    let shown = picked.isEmpty ? Array(nodes.prefix(2)) : picked
                    Button {
                        withAnimation(.easeOut(duration: 0.14)) { tab = .network }
                    } label: {
                        LiquidGlassCard {
                            HStack(spacing: 8) {
                                Image(systemName: "dot.radiowaves.left.and.right")
                                    .font(.system(size: 10.5, weight: .semibold))
                                    .foregroundStyle(.cyan)
                                ForEach(shown) { n in
                                    HStack(spacing: 4) {
                                        Circle().fill(levelColor(n.level)).frame(width: 6, height: 6)
                                        Text(n.name)
                                            .font(.system(size: 10.5, weight: .semibold, design: .monospaced))
                                            .lineLimit(1)
                                        Text(n.ok ? "\(n.rttMs ?? 0)ms" : "ERR")
                                            .font(.system(size: 10.5, weight: .bold, design: .monospaced))
                                            .foregroundStyle(levelColor(n.level))
                                            .lineLimit(1)
                                    }
                                    .padding(.horizontal, 7)
                                    .padding(.vertical, 3)
                                    .background(Color.white.opacity(0.08), in: Capsule())
                                }
                                Spacer(minLength: 0)
                                Image(systemName: "chevron.right")
                                    .font(.system(size: 9, weight: .semibold))
                                    .foregroundStyle(.secondary)
                            }
                        }
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                }

                // Front-and-center Quick Actions & Smart Egress-TZ Isolation (visible immediately, no scrolling!)
                quickActionsCard

                LiquidGlassCard {
                    VStack(alignment: .leading, spacing: 8) {
                        if let agents = h.activeAgents, !agents.isEmpty {
                            HStack(spacing: 6) {
                                Text("Agent")
                                    .font(.system(size: 10.5, weight: .medium))
                                    .foregroundStyle(.secondary)
                                    .fixedSize()
                                ScrollView(.horizontal, showsIndicators: false) {
                                    HStack(spacing: 5) {
                                        ForEach(agents, id: \.self) { ag in
                                            HStack(spacing: 3.5) {
                                                Circle().fill(.green).frame(width: 5, height: 5)
                                                Text(ag)
                                                    .font(.system(size: 10, weight: .medium))
                                                    .lineLimit(1)
                                            }
                                            .fixedSize(horizontal: true, vertical: true)
                                            .padding(.horizontal, 7)
                                            .padding(.vertical, 2.5)
                                            .background(Color.white.opacity(0.1), in: Capsule())
                                        }
                                    }
                                }
                            }
                        }
                        let displayProcs: [ProcInfo] = {
                            if procSort == .mem {
                                if let mp = h.topMemProcs, !mp.isEmpty { return mp }
                                return (h.topProcs ?? []).sorted { $0.memMB > $1.memMB }
                            }
                            return h.topProcs ?? []
                        }()
                        if !displayProcs.isEmpty {
                            Divider().opacity(0.2)
                            HStack(spacing: 4) {
                                Text("Top 进程")
                                    .font(.system(size: 10, weight: .semibold))
                                    .foregroundStyle(.secondary)
                                Spacer()
                                Button {
                                    withAnimation(.easeOut(duration: 0.14)) { procSort = .cpu }
                                } label: {
                                    HStack(spacing: 2.5) {
                                        Text("CPU")
                                        if procSort == .cpu {
                                            Image(systemName: "chevron.down")
                                                .font(.system(size: 7.5, weight: .bold))
                                        }
                                    }
                                    .font(.system(size: 9.5, weight: procSort == .cpu ? .bold : .medium))
                                    .foregroundStyle(procSort == .cpu ? Color.cyan : Color.secondary)
                                    .padding(.horizontal, 6)
                                    .padding(.vertical, 2)
                                    .background(procSort == .cpu ? Color.cyan.opacity(0.16) : Color.clear, in: Capsule())
                                    .frame(width: 52, alignment: .trailing)
                                    .contentShape(Capsule())
                                }
                                .buttonStyle(.plain)

                                Button {
                                    withAnimation(.easeOut(duration: 0.14)) { procSort = .mem }
                                } label: {
                                    HStack(spacing: 2.5) {
                                        Text("内存")
                                        if procSort == .mem {
                                            Image(systemName: "chevron.down")
                                                .font(.system(size: 7.5, weight: .bold))
                                        }
                                    }
                                    .font(.system(size: 9.5, weight: procSort == .mem ? .bold : .medium))
                                    .foregroundStyle(procSort == .mem ? Color.cyan : Color.secondary)
                                    .padding(.horizontal, 6)
                                    .padding(.vertical, 2)
                                    .background(procSort == .mem ? Color.cyan.opacity(0.16) : Color.clear, in: Capsule())
                                    .frame(width: 52, alignment: .trailing)
                                    .contentShape(Capsule())
                                }
                                .buttonStyle(.plain)
                            }
                            ForEach(displayProcs) { p in
                                HStack(spacing: 4) {
                                    Text(p.name).font(.system(size: 11)).lineLimit(1)
                                    Spacer()
                                    Text(String(format: "%.1f%%", p.cpuPct))
                                        .font(.system(size: 11, weight: procSort == .cpu ? .semibold : .regular, design: .monospaced))
                                        .foregroundStyle(procSort == .cpu ? Color.primary : Color.secondary)
                                        .frame(width: 52, alignment: .trailing)
                                    Text(p.memMB >= 1024 ? String(format: "%.1fG", p.memMB / 1024.0) : String(format: "%.0fM", p.memMB))
                                        .font(.system(size: 10.5, weight: procSort == .mem ? .semibold : .regular, design: .monospaced))
                                        .foregroundStyle(procSort == .mem ? Color.primary : Color.secondary)
                                        .frame(width: 52, alignment: .trailing)
                                }
                            }
                        }
                    }
                }
            }
        }
    }

    // MARK: - Tab 2: AI 算力

    private var aiRangeBar: some View {
        HStack(spacing: 4) {
            ForEach(TokenRange.allCases, id: \.self) { r in
                Button {
                    withAnimation(.easeOut(duration: 0.14)) { range = r }
                } label: {
                    Text(r.rawValue)
                        .font(.system(size: 11, weight: range == r ? .semibold : .regular))
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 4.5)
                        .background(range == r ? Color.white.opacity(0.2) : Color.clear, in: Capsule())
                        .foregroundStyle(range == r ? .primary : .secondary)
                        .contentShape(Capsule())
                }
                .buttonStyle(.plain)
            }
        }
        .padding(3)
        .background(Color.black.opacity(0.12), in: Capsule())
    }

    private var aiTab: some View {
        VStack(spacing: 10) {
            aiHeroCard
            isolatedLauncherCard

            if range == .d7 || range == .d30 {
                tokenTrendChartCard
            }

            modelBreakdownCard
            quotasCard
        }
    }

    private var quickActionsCard: some View {
        let info = store.currentAITZ
        return LiquidGlassCard {
            VStack(alignment: .leading, spacing: 7) {
                HStack(spacing: 5) {
                    Label("时区隔离与快捷操作", systemImage: "bolt.shield.fill")
                        .font(.system(size: 11, weight: .semibold))
                        .foregroundStyle(.cyan)
                    Spacer()
                    Text(info.label)
                        .font(.system(size: 9.5, design: .monospaced))
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }
                HStack(spacing: 6) {
                    isolatedTerminalMenu(label: "AI 隔离启动")

                    Button(action: { store.launchIsolatedChrome() }) {
                        Label("隔离 Chrome", systemImage: "safari")
                            .font(.system(size: 10.5, weight: .semibold))
                            .frame(maxWidth: .infinity)
                            .padding(.vertical, 5.5)
                            .background(Color.cyan.opacity(0.18), in: RoundedRectangle(cornerRadius: 8, style: .continuous))
                            .overlay(RoundedRectangle(cornerRadius: 8, style: .continuous).strokeBorder(Color.cyan.opacity(0.35), lineWidth: 0.6))
                            .foregroundStyle(.cyan)
                            .contentShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
                    }
                    .buttonStyle(.plain)
                }
                HStack(spacing: 6) {
                    quickMiniBtn("清DNS", icon: "arrow.triangle.2.circlepath") { store.flushDNS() }
                    quickMiniBtn("自检", icon: "checkmark.shield") { store.runDoctorCheck() }
                    quickMiniBtn("周报", icon: "doc.on.doc") { store.copyWeeklyReport() }
                    quickMiniBtn("息屏", icon: "lock") { store.sleepDisplay() }
                }
            }
        }
    }

    private func isolatedTerminalMenu(label: String) -> some View {
        let apps = store.availableAIApps
        let terms = store.availableTerminals
        return Menu {
            if !apps.isEmpty {
                Section("启动自动对齐出口时区 (勾选即生效)") {
                    ForEach(apps) { app in
                        let checked = store.isAppAutoGuarded(app.bundleID)
                        Button {
                            store.toggleAutoGuardApp(app)
                        } label: {
                            if checked {
                                Label(app.name, systemImage: "checkmark")
                            } else {
                                Text(app.name)
                            }
                        }
                    }
                }
            }
            if !terms.isEmpty {
                Section("隔离终端 (立即打开)") {
                    ForEach(terms) { t in
                        Button(t.id == "cmux" ? "\(t.name) (推荐)" : t.name) {
                            store.launchIsolatedTerminal(appID: t.id)
                        }
                    }
                }
            }
        } label: {
            HStack(spacing: 4) {
                Image(systemName: "bolt.shield")
                    .font(.system(size: 10, weight: .semibold))
                Text(label)
                    .font(.system(size: 10.5, weight: .semibold))
                    .lineLimit(1)
                Image(systemName: "chevron.down")
                    .font(.system(size: 8, weight: .semibold))
                    .foregroundStyle(.secondary)
            }
            .frame(maxWidth: .infinity)
            .padding(.vertical, 5.5)
            .background(Color.white.opacity(0.14), in: RoundedRectangle(cornerRadius: 8, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: 8, style: .continuous).strokeBorder(Color.white.opacity(0.24), lineWidth: 0.6))
            .contentShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
        }
        .menuStyle(.borderlessButton)
        .menuIndicator(.hidden)
    }

    private func quickMiniBtn(_ title: String, icon: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack(spacing: 3.5) {
                Image(systemName: icon).font(.system(size: 9.5, weight: .semibold))
                Text(title).font(.system(size: 10, weight: .medium)).lineLimit(1)
            }
            .frame(maxWidth: .infinity)
            .padding(.vertical, 4.5)
            .background(Color.white.opacity(0.08), in: RoundedRectangle(cornerRadius: 7, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: 7, style: .continuous).strokeBorder(Color.white.opacity(0.16), lineWidth: 0.5))
            .contentShape(RoundedRectangle(cornerRadius: 7, style: .continuous))
        }
        .buttonStyle(.plain)
    }

    private var isolatedLauncherCard: some View {
        let info = store.currentAITZ
        return LiquidGlassCard {
            VStack(alignment: .leading, spacing: 8) {
                HStack {
                    Label("智能时区隔离启动", systemImage: "globe.americas.fill")
                        .font(.system(size: 11.5, weight: .semibold))
                        .foregroundStyle(.cyan)
                    Spacer()
                    Text(info.label)
                        .font(.system(size: 9.5, design: .monospaced))
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }
                HStack(spacing: 8) {
                    isolatedTerminalMenu(label: "AI 隔离启动")

                    Button(action: { store.launchIsolatedChrome() }) {
                        Label("隔离 Chrome", systemImage: "safari")
                            .font(.system(size: 11, weight: .semibold))
                            .frame(maxWidth: .infinity)
                            .padding(.vertical, 6)
                            .background(Color.cyan.opacity(0.18), in: RoundedRectangle(cornerRadius: 9, style: .continuous))
                            .overlay(RoundedRectangle(cornerRadius: 9, style: .continuous).strokeBorder(Color.cyan.opacity(0.35), lineWidth: 0.6))
                            .foregroundStyle(.cyan)
                    }
                    .buttonStyle(.plain)
                }
            }
        }
    }

    private var aiHeroCard: some View {
        let stats = currentRangeStats
        return LiquidGlassCard {
            VStack(spacing: 10) {
                HStack(alignment: .top) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text("\(range.rawValue)总 Token")
                            .font(.system(size: 10.5))
                            .foregroundStyle(.secondary)
                        Text(fmtTok(stats.total))
                            .font(.system(size: 28, weight: .bold, design: .rounded))
                            .monospacedDigit()
                    }
                    Spacer()
                    VStack(alignment: .trailing, spacing: 4) {
                        Text(String(format: "等效 $%.2f", stats.usd))
                            .font(.system(size: 13.5, weight: .bold, design: .monospaced))
                        Text(String(format: "缓存省 $%.2f", stats.savedUSD))
                            .font(.system(size: 10.5, weight: .semibold))
                            .padding(.horizontal, 8)
                            .padding(.vertical, 2.5)
                            .background(Color.green.opacity(0.22), in: Capsule())
                            .foregroundStyle(.green)
                    }
                }
                HStack(spacing: 0) {
                    miniStat(label: "Input", value: fmtTok(stats.input), color: .cyan)
                    Divider().frame(height: 20).opacity(0.25)
                    miniStat(label: "Output", value: fmtTok(stats.output), color: .purple)
                    Divider().frame(height: 20).opacity(0.25)
                    miniStat(label: "Cache", value: fmtTok(stats.cacheRead), color: .mint)
                    Divider().frame(height: 20).opacity(0.25)
                    miniStat(label: "命中率", value: String(format: "%.1f%%", stats.hitPct), color: .green)
                }
                .padding(.vertical, 6)
                .background(Color.black.opacity(0.12), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
            }
        }
    }

    private var tokenTrendChartCard: some View {
        let days = (range == .d7 ? store.summary?.last7Days : store.summary?.last30Days) ?? []
        let hoveredDay = hoveredDayDate.flatMap { dt in days.first(where: { $0.shortDate == dt }) }
        return LiquidGlassCard {
            VStack(alignment: .leading, spacing: 8) {
                HStack {
                    if let hd = hoveredDay {
                        Text("\(hd.shortDate) · \(fmtTok(hd.total.total)) · 命中\(String(format: "%.0f%%", hd.cacheHitRatePct)) · \(hd.total.events)次")
                            .font(.system(size: 11, weight: .semibold, design: .monospaced))
                            .foregroundStyle(.cyan)
                    } else {
                        Text(range == .d7 ? "近 7 天消耗走势" : "近 30 天消耗走势")
                            .font(.system(size: 11.5, weight: .semibold))
                        Spacer()
                        Text("\(days.filter { $0.total.total > 0 }.count) 活跃天")
                            .font(.system(size: 10, design: .monospaced))
                            .foregroundStyle(.secondary)
                    }
                }
                Chart(days) { d in
                    let isHov = hoveredDay?.shortDate == d.shortDate
                    BarMark(
                        x: .value("日期", d.shortDate),
                        y: .value("M", Double(d.total.total) / 1_000_000.0)
                    )
                    .foregroundStyle(
                        isHov
                        ? LinearGradient(colors: [.white, .cyan], startPoint: .bottom, endPoint: .top)
                        : LinearGradient(colors: [.mint.opacity(0.85), .cyan, .blue], startPoint: .bottom, endPoint: .top)
                    )
                    .opacity(hoveredDay == nil || isHov ? 1.0 : 0.45)
                    .cornerRadius(range == .d7 ? 6 : 3)
                }
                .chartXAxis {
                    if range == .d7 {
                        AxisMarks(values: .automatic) { _ in AxisValueLabel().font(.system(size: 9, design: .monospaced)) }
                    } else {
                        AxisMarks(values: .stride(by: 6)) { _ in AxisValueLabel().font(.system(size: 9, design: .monospaced)) }
                    }
                }
                .chartYAxis {
                    AxisMarks(position: .leading, values: .automatic(desiredCount: 4)) { val in
                        AxisGridLine().foregroundStyle(Color.white.opacity(0.08))
                        AxisValueLabel {
                            if let v = val.as(Double.self) {
                                Text(String(format: "%.0fM", v)).font(.system(size: 9, design: .monospaced))
                            }
                        }
                    }
                }
                .chartOverlay { proxy in
                    GeometryReader { geo in
                        Rectangle().fill(.clear).contentShape(Rectangle())
                            .onContinuousHover { phase in
                                switch phase {
                                case .active(let loc):
                                    let origin = geo[proxy.plotAreaFrame].origin
                                    if let dt: String = proxy.value(atX: loc.x - origin.x), hoveredDayDate != dt {
                                        withAnimation(.easeOut(duration: 0.1)) { hoveredDayDate = dt }
                                    }
                                case .ended:
                                    withAnimation(.easeOut(duration: 0.15)) { hoveredDayDate = nil }
                                }
                            }
                    }
                }
                .frame(height: 120)
            }
        }
    }

    private var modelBreakdownCard: some View {
        let items: [ModelUsageItem] = range == .today
            ? (store.live?.todayByModel ?? store.summary?.todayByModel ?? [])
            : (store.summary?.allByModel ?? [])
        let maxTok = max(items.map(\.totalTokens).max() ?? 1, 1)

        return LiquidGlassCard {
            VStack(alignment: .leading, spacing: 8) {
                HStack {
                    Text(range == .today ? "今日模型明细" : "历史模型排行")
                        .font(.system(size: 11.5, weight: .semibold))
                    Spacer()
                    Text("\(items.count) 个模型")
                        .font(.system(size: 10, design: .monospaced))
                        .foregroundStyle(.secondary)
                }
                ForEach(items.prefix(5)) { m in
                    VStack(alignment: .leading, spacing: 3.5) {
                        HStack(spacing: 6) {
                            Text(m.model).font(.system(size: 11, weight: .semibold)).lineLimit(1)
                            Text(m.tool)
                                .font(.system(size: 9, weight: .medium))
                                .padding(.horizontal, 5)
                                .padding(.vertical, 1)
                                .background(Color.cyan.opacity(0.18), in: Capsule())
                                .foregroundStyle(.cyan)
                            Spacer()
                            Text(fmtTok(m.totalTokens))
                                .font(.system(size: 11, weight: .bold, design: .monospaced))
                            Text(String(format: "$%.2f", m.usd))
                                .font(.system(size: 10.5, design: .monospaced))
                                .foregroundStyle(.secondary)
                        }
                        GeometryReader { geo in
                            ZStack(alignment: .leading) {
                                Capsule().fill(Color.white.opacity(0.1))
                                Capsule()
                                    .fill(LinearGradient(colors: [.mint, .cyan, .blue], startPoint: .leading, endPoint: .trailing))
                                    .frame(width: max(6, geo.size.width * CGFloat(Double(m.totalTokens) / Double(maxTok))))
                            }
                        }
                        .frame(height: 4.5)
                        HStack {
                            Text("In \(fmtTok(m.input)) · Out \(fmtTok(m.output)) · Cache \(fmtTok(m.cacheRead))")
                            Spacer()
                            Text("\(m.events)次 · 省$\(String(format: "%.2f", m.cacheSavedUSD))")
                                .foregroundStyle(.mint)
                        }
                        .font(.system(size: 9.5, design: .monospaced))
                        .foregroundStyle(.secondary)
                    }
                }
            }
        }
    }

    private var quotasCard: some View {
        let quotas = store.summary?.quotas ?? []
        return Group {
            if !quotas.isEmpty {
                LiquidGlassCard {
                    VStack(alignment: .leading, spacing: 7) {
                        Text("配额与余额").font(.system(size: 11.5, weight: .semibold))
                        ForEach(quotas) { q in
                            if let bal = q.balanceCNY {
                                HStack {
                                    Text("DeepSeek 余额").font(.system(size: 11, weight: .medium))
                                    Spacer()
                                    if let st = q.spentTodayCNY {
                                        Text(String(format: "今日-¥%.2f", st))
                                            .font(.system(size: 10, design: .monospaced))
                                            .foregroundStyle(.secondary)
                                    }
                                    Text(String(format: "¥%.2f", bal))
                                        .font(.system(size: 12.5, weight: .bold, design: .monospaced))
                                        .foregroundStyle(bal < 5 ? .red : .mint)
                                }
                            } else if q.provider == "antigravity" {
                                VStack(alignment: .leading, spacing: 3) {
                                    HStack {
                                        Text(q.account).font(.system(size: 11)).lineLimit(1)
                                        Spacer()
                                        Text(String(format: "5h %.0f%% · 7d %.0f%%", q.fiveHourUsed ?? 0, q.weeklyUsed ?? 0))
                                            .font(.system(size: 10, design: .monospaced))
                                            .foregroundStyle(.secondary)
                                    }
                                    ProgressView(value: min((q.fiveHourUsed ?? 0) / 100.0, 1.0))
                                        .tint((q.fiveHourUsed ?? 0) >= 80 ? .red : .cyan)
                                }
                            }
                        }
                    }
                }
            }
        }
    }

    // MARK: - Tab 3: 网络 (一键切出口 + 清 DNS + 悬停 24h 热力条)

    private var networkTab: some View {
        let net = store.summary?.network
        let nodes = net?.nodes ?? []
        let activeTW = net?.groups?["TW自动"]
        let activeUS = net?.groups?["US自动"]
        let focusedNode: NodeLatency? = {
            if let sel = selectedNodeName, let found = nodes.first(where: { $0.name == sel }) {
                return found
            }
            if let tw = activeTW, let found = nodes.first(where: { $0.name == tw }) {
                return found
            }
            return nodes.first
        }()

        return VStack(spacing: 10) {
            if let focused = focusedNode {
                let isActive = focused.name == activeTW || focused.name == activeUS
                LiquidGlassCard {
                    VStack(alignment: .leading, spacing: 8) {
                        HStack {
                            Circle().fill(levelColor(focused.level)).frame(width: 8, height: 8)
                            Text(focused.name)
                                .font(.system(size: 14, weight: .bold, design: .monospaced))
                            Text(focused.group)
                                .font(.system(size: 9.5, weight: .medium))
                                .padding(.horizontal, 6)
                                .padding(.vertical, 2)
                                .background(Color.white.opacity(0.12), in: Capsule())
                            Spacer()
                            if isActive {
                                Text("当前出口")
                                    .font(.system(size: 9.5, weight: .semibold))
                                    .padding(.horizontal, 7)
                                    .padding(.vertical, 2.5)
                                    .background(Color.green.opacity(0.22), in: Capsule())
                                    .foregroundStyle(.green)
                            } else if focused.ok {
                                Button("设为出口") {
                                    store.switchSurgeNode(focused)
                                }
                                .font(.system(size: 10, weight: .semibold))
                                .padding(.horizontal, 8)
                                .padding(.vertical, 3)
                                .background(Color.cyan.opacity(0.22), in: Capsule())
                                .foregroundStyle(.cyan)
                                .buttonStyle(.plain)
                            }
                        }

                        HStack(spacing: 0) {
                            miniStat(
                                label: "代理延迟",
                                value: focused.ok ? "\(focused.rttMs ?? 0) ms" : (focused.error ?? "ERR"),
                                color: levelColor(focused.level)
                            )
                            Divider().frame(height: 22).opacity(0.25)
                            miniStat(
                                label: "入口 TCP",
                                value: (focused.tcpMs ?? 0) > 0 ? "\(focused.tcpMs ?? 0) ms" : "-",
                                color: .cyan
                            )
                            Divider().frame(height: 22).opacity(0.25)
                            miniStat(
                                label: "24h 可用率",
                                value: focused.uptime24hPct != nil ? String(format: "%.1f%%", focused.uptime24hPct!) : "-",
                                color: .mint
                            )
                        }
                        .padding(.vertical, 6)
                        .background(Color.black.opacity(0.12), in: RoundedRectangle(cornerRadius: 10, style: .continuous))

                        if let slots = focused.slots24h {
                            let chars = Array(slots)
                            VStack(spacing: 4) {
                                HStack(spacing: 2.5) {
                                    ForEach(Array(chars.enumerated()), id: \.offset) { idx, ch in
                                        RoundedRectangle(cornerRadius: 2.5)
                                            .fill(slotColor(ch))
                                            .frame(maxWidth: .infinity)
                                            .frame(height: hoveredHour == idx ? 15 : 12)
                                            .overlay(
                                                RoundedRectangle(cornerRadius: 2.5)
                                                    .strokeBorder(hoveredHour == idx ? Color.white.opacity(0.8) : .clear, lineWidth: 1)
                                            )
                                            .onHover { inside in
                                                withAnimation(.easeOut(duration: 0.1)) {
                                                    hoveredHour = inside ? idx : (hoveredHour == idx ? nil : hoveredHour)
                                                }
                                            }
                                    }
                                }
                                .frame(height: 16)
                                HStack {
                                    if let hh = hoveredHour, hh < chars.count {
                                        Text(String(format: "%02d:00 · %@", hh, slotLabel(chars[hh])))
                                            .foregroundStyle(slotColor(chars[hh]))
                                        Spacer()
                                    } else {
                                        Text("00"); Spacer(); Text("06"); Spacer(); Text("12"); Spacer(); Text("18"); Spacer(); Text("23")
                                    }
                                }
                                .font(.system(size: 8.5, weight: hoveredHour != nil ? .semibold : .regular, design: .monospaced))
                                .foregroundStyle(.secondary)
                            }
                        }
                    }
                }
            }

            if nodes.isEmpty {
                LiquidGlassCard {
                    VStack(spacing: 8) {
                        Image(systemName: (net?.surgeRunning ?? false) ? "antenna.radiowaves.left.and.right" : "wifi.slash")
                            .font(.system(size: 20))
                            .foregroundStyle(.secondary)
                        Text((net?.surgeRunning ?? false) ? "Surge 已连接 · 正在探测节点延迟…" : "未检测到活跃的 Surge 节点")
                            .font(.system(size: 11.5, weight: .semibold))
                        Text("若刚启动 Surge 或切换了配置，点击下方按钮立即刷新")
                            .font(.system(size: 10))
                            .foregroundStyle(.secondary)
                        Button("立即探测刷新") {
                            store.triggerRefresh()
                        }
                        .font(.system(size: 11, weight: .semibold))
                        .padding(.horizontal, 12)
                        .padding(.vertical, 5)
                        .background(Color.cyan.opacity(0.2), in: Capsule())
                        .foregroundStyle(.cyan)
                        .buttonStyle(.plain)
                    }
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 14)
                }
            }

            if !nodes.isEmpty {
                LiquidGlassCard {
                    VStack(spacing: 5) {
                        HStack {
                            Text("点击线路查看 / 切换出口")
                                .font(.system(size: 10.5))
                                .foregroundStyle(.secondary)
                            Spacer()
                            Button {
                                store.flushDNS()
                            } label: {
                                Label("清DNS", systemImage: "arrow.triangle.2.circlepath")
                                    .font(.system(size: 10, weight: .medium))
                                    .padding(.horizontal, 7)
                                    .padding(.vertical, 2.5)
                                    .background(Color.white.opacity(0.1), in: Capsule())
                            }
                            .buttonStyle(.plain)
                        }
                        ForEach(nodes) { n in
                            let isSel = focusedNode?.name == n.name
                            Button {
                                withAnimation(.spring(response: 0.25, dampingFraction: 0.85)) { selectedNodeName = n.name }
                            } label: {
                                HStack(spacing: 6) {
                                    Circle().fill(levelColor(n.level)).frame(width: 7, height: 7)
                                    Text(n.name)
                                        .font(.system(size: 11, weight: isSel ? .bold : .medium, design: .monospaced))
                                        .frame(width: 82, alignment: .leading)
                                    if let slots = n.slots24h {
                                        miniHeatmap(slots: slots)
                                    }
                                    Spacer()
                                    if n.ok, let rtt = n.rttMs {
                                        Text("\(rtt)ms")
                                            .font(.system(size: 11, weight: .semibold, design: .monospaced))
                                            .foregroundStyle(levelColor(n.level))
                                            .frame(width: 44, alignment: .trailing)
                                    } else {
                                        Text(n.error ?? "ERR")
                                            .font(.system(size: 9.5))
                                            .foregroundStyle(.red)
                                            .lineLimit(1)
                                    }
                                }
                                .padding(.horizontal, 7)
                                .padding(.vertical, 5)
                                .background(
                                    isSel ? Color.white.opacity(0.16) : Color.clear,
                                    in: RoundedRectangle(cornerRadius: 8, style: .continuous)
                                )
                                .contentShape(Rectangle())
                            }
                            .buttonStyle(.plain)
                        }
                    }
                }
            }
        }
    }

    private var footerBar: some View {
        HStack(spacing: 12) {
            Button(action: { store.checkForUpdates(manual: true) }) {
                Label(store.hasUpdate ? "有新版可升" : "检查更新", systemImage: "arrow.down.circle")
                    .font(.system(size: 11, weight: .medium))
            }
            .buttonStyle(.plain)
            .foregroundStyle(store.hasUpdate ? Color.cyan : Color.secondary)
            .help("检查 PulseBar 新版本 (当前 v\(store.currentVersion))")

            Spacer()

            Text("v\(store.currentVersion) · ⌘⇧M")
                .font(.system(size: 9.5, design: .monospaced))
                .foregroundStyle(.secondary.opacity(0.75))

            Button("退出") { NSApplication.shared.terminate(nil) }
                .font(.system(size: 11))
                .buttonStyle(.plain)
                .foregroundStyle(.secondary)
        }
        .padding(.horizontal, 4)
    }

    // MARK: - Helpers

    private struct RangeStats {
        let total, input, output, cacheRead: Int64
        let hitPct, usd, savedUSD: Double
    }

    private var currentRangeStats: RangeStats {
        switch range {
        case .today:
            let t = store.live?.today.total ?? store.summary?.today.total
            return RangeStats(
                total: t?.total ?? 0, input: t?.input ?? 0, output: t?.output ?? 0, cacheRead: t?.cacheRead ?? 0,
                hitPct: store.live?.today.cacheHitRatePct ?? 0,
                usd: store.live?.costToday.todayUSD ?? 0,
                savedUSD: store.live?.costToday.todayCacheSavedUSD ?? 0
            )
        case .d7:
            let days = store.summary?.last7Days ?? []
            let inp = days.reduce(0) { $0 + $1.total.input }
            let out = days.reduce(0) { $0 + $1.total.output }
            let cr = days.reduce(0) { $0 + $1.total.cacheRead }
            let tot = days.reduce(0) { $0 + $1.total.total }
            let hit = (inp + cr) > 0 ? Double(cr) * 100.0 / Double(inp + cr) : 0
            let d30 = store.summary?.last30Days ?? []
            let tot30 = max(d30.reduce(0) { $0 + $1.total.total }, 1)
            let ratio = min(Double(tot) / Double(tot30), 1.0)
            return RangeStats(
                total: tot, input: inp, output: out, cacheRead: cr, hitPct: hit,
                usd: (store.summary?.cost?.last30dUSD ?? 0) * ratio,
                savedUSD: (store.summary?.cost?.last30dCacheSavedUSD ?? 0) * ratio
            )
        case .d30:
            let days = store.summary?.last30Days ?? []
            let inp = days.reduce(0) { $0 + $1.total.input }
            let out = days.reduce(0) { $0 + $1.total.output }
            let cr = days.reduce(0) { $0 + $1.total.cacheRead }
            let tot = days.reduce(0) { $0 + $1.total.total }
            let hit = (inp + cr) > 0 ? Double(cr) * 100.0 / Double(inp + cr) : 0
            return RangeStats(
                total: tot, input: inp, output: out, cacheRead: cr, hitPct: hit,
                usd: store.summary?.cost?.last30dUSD ?? 0,
                savedUSD: store.summary?.cost?.last30dCacheSavedUSD ?? 0
            )
        case .all:
            let g = store.summary?.grandTotal
            return RangeStats(
                total: g?.total ?? 0, input: g?.input ?? 0, output: g?.output ?? 0, cacheRead: g?.cacheRead ?? 0,
                hitPct: g?.cacheHitPct ?? 0,
                usd: store.summary?.cost?.grandUSD ?? 0,
                savedUSD: store.summary?.cost?.grandCacheSavedUSD ?? 0
            )
        }
    }

    private func miniStat(label: String, value: String, color: Color) -> some View {
        VStack(spacing: 2) {
            Text(label).font(.system(size: 9.5)).foregroundStyle(.secondary)
            Text(value).font(.system(size: 11, weight: .bold, design: .monospaced)).foregroundStyle(color).lineLimit(1)
        }
        .frame(maxWidth: .infinity)
    }

    private func miniHeatmap(slots: String) -> some View {
        HStack(spacing: 1.5) {
            ForEach(Array(slots.enumerated()), id: \.offset) { _, ch in
                RoundedRectangle(cornerRadius: 1)
                    .fill(slotColor(ch))
                    .frame(width: 3, height: 10)
            }
        }
    }

    private func slotLabel(_ ch: Character) -> String {
        switch ch {
        case "g": return "稳定"
        case "o": return "偏慢/抖动"
        case "r": return "异常/超时"
        default: return "未采集"
        }
    }

    private func slotColor(_ ch: Character) -> Color {
        switch ch {
        case "g": return .mint
        case "o": return .orange
        case "r": return .red
        default: return Color.white.opacity(0.14)
        }
    }

    private func gaugeColors(_ pct: Double, defaultPair: [Color]) -> [Color] {
        if pct >= 85 { return [.orange, .red] }
        if pct >= 70 { return [.yellow, .orange] }
        return defaultPair
    }

    private func levelColor(_ level: String) -> Color {
        level == "green" ? .mint : (level == "orange" ? .orange : .red)
    }

    private var presenceColor: Color {
        switch store.live?.host.presence {
        case "active": return .mint
        case "working": return .purple
        case "idle": return .orange
        default: return .gray
        }
    }

    private var presenceText: String {
        switch store.live?.host.presence {
        case "active": return "活跃在线"
        case "working": return "锁屏远程干活中"
        case "idle": return "短时闲置"
        default: return "已离开"
        }
    }

    private func shortTime(_ iso: String) -> String {
        if let idx = iso.firstIndex(of: "T") {
            return String(iso[iso.index(after: idx)...].prefix(8))
        }
        return iso
    }

    private func fmtSpeed(_ kbps: Double) -> String {
        if kbps >= 1024 { return String(format: "%.1f MB/s", kbps / 1024.0) }
        return String(format: "%.0f KB/s", kbps)
    }

    private func fmtSpeedShort(_ kbps: Double) -> String {
        if kbps >= 1024 { return String(format: "%.1fM", kbps / 1024.0) }
        return String(format: "%.0fK", kbps)
    }

    private func fmtTok(_ n: Int64) -> String {
        switch n {
        case 1_000_000_000...: return String(format: "%.2fB", Double(n) / 1e9)
        case 1_000_000...: return String(format: "%.2fM", Double(n) / 1e6)
        case 1_000...: return String(format: "%.1fK", Double(n) / 1e3)
        default: return "\(n)"
        }
    }
}

// MARK: - App Entry + Zero-CPU Global Hotkey (⌘⇧M) + Floating Panel

// Loads the crisp Retina monochrome Eagle template icon from app bundle Resources.
func makeEagleMenuBarIcon() -> NSImage {
    if let url = Bundle.main.url(forResource: "MenuBarIcon@2x", withExtension: "png"),
       let img = NSImage(contentsOf: url) {
        img.size = NSSize(width: 20, height: 20)
        img.isTemplate = true
        return img
    }
    let fallback = NSImage(systemSymbolName: "bird.fill", accessibilityDescription: "PulseBar") ?? NSImage()
    fallback.isTemplate = true
    return fallback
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
    private var hotKeyRef: EventHotKeyRef?
    private var hotKeyHandler: EventHandlerRef?
    fileprivate static weak var sharedDelegate: AppDelegate?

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
        if kbps >= 10 { return String(format: "%.0fK", kbps) }
        return String(format: "%.0fK", max(0, kbps))
    }

    func refreshStatusItemBadge() {
        guard let btn = statusItem?.button else { return }
        let store = MonitorStore.shared
        store.menuBarMetricsActive = anyBarMetricEnabled

        let out = NSMutableAttributedString()
        if store.hasUpdate, let latest = store.latestVersion {
            out.append(NSAttributedString(string: "•", attributes: [
                .foregroundColor: NSColor.systemCyan,
                .font: NSFont.systemFont(ofSize: 13, weight: .bold)
            ]))
            btn.toolTip = "PulseBar · 发现新版本 v\(latest) 可一键升级 (左键面板 · 右键菜单)"
        } else {
            btn.toolTip = "PulseBar (左键面板 · 右键菜单 · ⌘⇧M)"
        }

        if anyBarMetricEnabled, let h = store.live?.host {
            let diskPct = store.finderDiskUsedPct ?? h.diskUsedPct
            if barTwoLine {
                let smallFont = NSFont.monospacedSystemFont(ofSize: 8.6, weight: .semibold)
                let midFont = NSFont.monospacedSystemFont(ofSize: 9.4, weight: .bold)
                let singleFont = NSFont.monospacedDigitSystemFont(ofSize: 11.5, weight: .medium)

                var sysShort: [String] = []
                var sysFull: [String] = []
                if showBarCPU {
                    sysShort.append(String(format: "C %2.0f%%", h.cpuUsedPct))
                    sysFull.append(String(format: "CPU %.0f%%", h.cpuUsedPct))
                }
                if showBarMem {
                    sysShort.append(String(format: "M %2.0f%%", h.memUsedPct))
                    sysFull.append(String(format: "MEM %.0f%%", h.memUsedPct))
                }
                if showBarDisk {
                    sysShort.append(String(format: "D %2.0f%%", diskPct))
                    sysFull.append(String(format: "SSD %.0f%%", diskPct))
                }

                let rxStr = "↓\(fmtBarSpeed(h.netRxKBps))"
                let txStr = "↑\(fmtBarSpeed(h.netTxKBps))"

                func appendTwoLines(top: String, topFont: NSFont, bot: String, botFont: NSFont, align: NSTextAlignment = .center) {
                    let pStyle = NSMutableParagraphStyle()
                    pStyle.lineSpacing = 0
                    pStyle.maximumLineHeight = 9.5
                    pStyle.minimumLineHeight = 9.5
                    pStyle.alignment = align
                    out.append(NSAttributedString(string: " \(top)\n", attributes: [
                        .font: topFont,
                        .foregroundColor: NSColor.labelColor,
                        .paragraphStyle: pStyle,
                        .baselineOffset: -1.5
                    ]))
                    out.append(NSAttributedString(string: " \(bot)", attributes: [
                        .font: botFont,
                        .foregroundColor: NSColor.labelColor,
                        .paragraphStyle: pStyle,
                        .baselineOffset: -1.5
                    ]))
                }

                if !showBarNet {
                    switch sysFull.count {
                    case 1:
                        out.append(NSAttributedString(string: " " + sysFull[0], attributes: [
                            .font: singleFont,
                            .foregroundColor: NSColor.labelColor
                        ]))
                    case 2:
                        // Clean 2 equal stacked rows
                        appendTwoLines(top: sysFull[0], topFont: smallFont, bot: sysFull[1], botFont: smallFont, align: .left)
                    default:
                        // 3 items: top 2 compact + bottom 1 slightly larger & centered for a balanced rectangular block!
                        appendTwoLines(
                            top: "\(sysShort[0])  \(sysShort[1])",
                            topFont: smallFont,
                            bot: sysFull[2],
                            botFont: midFont,
                            align: .center
                        )
                    }
                } else {
                    switch sysShort.count {
                    case 0:
                        appendTwoLines(top: rxStr, topFont: smallFont, bot: txStr, botFont: smallFont, align: .right)
                    case 1:
                        // Top: net ↓/↑ compact, Bottom: single sys metric centered & slightly larger
                        appendTwoLines(top: "\(rxStr) \(txStr)", topFont: smallFont, bot: sysFull[0], botFont: midFont, align: .center)
                    case 2:
                        // Perfect 2x2 aligned grid
                        appendTwoLines(top: "\(sysShort[0])  \(rxStr)", topFont: smallFont, bot: "\(sysShort[1])  \(txStr)", botFont: smallFont, align: .left)
                    default:
                        // All 4: top 2 sys + ↓, bottom 1 sys + ↑ centered cleanly
                        appendTwoLines(top: "\(sysShort[0]) \(sysShort[1]) \(rxStr)", topFont: smallFont, bot: "\(sysFull[2])  \(txStr)", botFont: smallFont, align: .center)
                    }
                }
            } else {
                var parts: [String] = []
                if showBarCPU { parts.append(String(format: "CPU %.0f%%", h.cpuUsedPct)) }
                if showBarMem { parts.append(String(format: "MEM %.0f%%", h.memUsedPct)) }
                if showBarDisk { parts.append(String(format: "SSD %.0f%%", diskPct)) }
                if showBarNet { parts.append("↓\(fmtBarSpeed(h.netRxKBps)) ↑\(fmtBarSpeed(h.netTxKBps))") }
                let singleFont = NSFont.monospacedDigitSystemFont(ofSize: 11.5, weight: .medium)
                out.append(NSAttributedString(string: " " + parts.joined(separator: " · "), attributes: [
                    .font: singleFont,
                    .foregroundColor: NSColor.labelColor
                ]))
            }
        }
        btn.attributedTitle = out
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
            title: "自动守护 Claude/ChatGPT 时区",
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

    // Releasing contentViewController + panel on hide frees SwiftUI/Charts Metal caches immediately.
    func hidePanel() {
        guard let p = panel else { return }
        p.orderOut(nil)
        p.contentViewController = nil
        self.panel = nil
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
    }
}
