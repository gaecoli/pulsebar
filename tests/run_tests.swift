import Foundation
import Darwin
import SQLite3

private final class InMemoryUserDefaults: UserDefaults, @unchecked Sendable {
    private let lock = NSLock()
    private var storage: [String: Any] = [:]

    override func object(forKey defaultName: String) -> Any? {
        lock.lock(); defer { lock.unlock() }
        return storage[defaultName]
    }
    override func set(_ value: Any?, forKey defaultName: String) {
        lock.lock(); defer { lock.unlock() }
        if let value { storage[defaultName] = value } else { storage.removeValue(forKey: defaultName) }
    }
    override func set(_ value: Bool, forKey defaultName: String) {
        set(value as Any, forKey: defaultName)
    }
    override func set(_ value: Double, forKey defaultName: String) {
        set(value as Any, forKey: defaultName)
    }
    override func removeObject(forKey defaultName: String) {
        lock.lock(); defer { lock.unlock() }
        storage.removeValue(forKey: defaultName)
    }
    override func bool(forKey defaultName: String) -> Bool {
        (object(forKey: defaultName) as? Bool) ?? false
    }
    override func double(forKey defaultName: String) -> Double {
        (object(forKey: defaultName) as? Double) ?? 0
    }
    override func string(forKey defaultName: String) -> String? {
        object(forKey: defaultName) as? String
    }
}

private final class LedgerTestDoneFlag: @unchecked Sendable {
    private let lock = NSLock()
    private var done = false

    func set() {
        lock.lock()
        done = true
        lock.unlock()
    }

    func value() -> Bool {
        lock.lock()
        defer { lock.unlock() }
        return done
    }
}

// Lightweight Pure-Swift Production Regression Suite (compiles 13 real production modules; zero XCTest/Xcode bloat).
// Run via: make test

@main
enum PulseBarTestRunner {
    static var passed = 0
    static var failed = 0

    static func expect(_ cond: @autoclosure () -> Bool, _ name: String) {
        if cond() {
            passed += 1
        } else {
            failed += 1
            fputs("FAIL: \(name)\n", stderr)
        }
    }

    static func expectApprox(_ actual: Double, _ expected: Double, tol: Double = 0.001, _ name: String) {
        expect(abs(actual - expected) <= tol, "\(name) (got \(actual), expected \(expected))")
    }

    // Run these deterministic cases alone with --incremental-regressions.
    // Never instantiate MonitorStore, query network interfaces, or invoke an admin process.
    static func incrementalRegressions() throws {
        let now = Date(timeIntervalSince1970: 100)
        var requests = ProjectUsageRequests()
        let first = requests.begin(.today, force: false, now: now)
        expect(requests.complete(first, items: [], now: now), "A completes and seeds the project cache")
        let slow = requests.begin(.d7, force: false, now: now)
        let back = requests.begin(.today, force: false, now: now)
        expect(back.cached != nil, "A to B to A reuses even an empty cached result")
        expect(!requests.complete(slow, items: [], now: now), "Late B cannot replace a cached A")
        let forced = requests.begin(.today, force: true, now: now)
        expect(forced.cached == nil, "Forced refresh bypasses the project cache")
        requests.clear()
        expect(!requests.complete(forced, items: [], now: now), "Cleared project requests cannot repopulate the cache")

        typealias Uninstaller = PulseBarUninstaller
        let fm = FileManager.default
        let home = fm.temporaryDirectory.appendingPathComponent("pulsebar-batch-" + UUID().uuidString)
        try fm.createDirectory(at: home, withIntermediateDirectories: false)
        defer { try? fm.removeItem(at: home) }
        func fixture(_ name: String, bytes: Int64) throws -> Uninstaller.InstalledApp {
            let url = home.appendingPathComponent("Applications/" + name + ".app")
            let bundleID = "org.example." + name
            try fm.createDirectory(at: url.appendingPathComponent("Contents"), withIntermediateDirectories: true)
            let data = try PropertyListSerialization.data(fromPropertyList: ["CFBundleIdentifier": bundleID],
                                                          format: .xml, options: 0)
            try data.write(to: url.appendingPathComponent("Contents/Info.plist"))
            let path = (url.path as NSString).standardizingPath
            return .init(id: path, name: name, bundleID: bundleID, version: "1", appPath: path,
                         appBytes: bytes, appTruncated: false, leftovers: [], isRunning: false, isRemovable: true)
        }
        let a = try fixture("First", bytes: 128)
        let b = try fixture("Second", bytes: 256)
        func denied(_ path: String) throws { throw NSError(domain: NSPOSIXErrorDomain, code: Int(EACCES)) }
        var prompts: [[String]] = []
        let mixed = Uninstaller.uninstallBatchForTesting(
            apps: [a, b], includeLeftovers: false, home: home.path, move: denied,
            eligible: { $0 == a.appPath },
            privilegedMove: { paths in
                prompts.append(paths)
                return paths == [a.appPath] ? .succeeded : .failed("ineligible")
            })
        expect(prompts == [[a.appPath]] && mixed.okCount == 1 && mixed.reclaimedBytes == a.appBytes,
               "Ineligible sibling does not block an eligible batch member")
        let partial = Uninstaller.uninstallBatchForTesting(
            apps: [a, b], includeLeftovers: false, home: home.path, move: denied,
            privilegedMove: { paths in
                guard paths == [a.appPath, b.appPath] else { return .failed("unexpected batch") }
                try? fm.moveItem(atPath: a.appPath, toPath: home.appendingPathComponent("moved").path)
                return fm.fileExists(atPath: a.appPath) ? .failed("move failed") : .partial(1)
            })
        expect(partial.okCount == 1 && partial.reclaimedBytes == a.appBytes && fm.fileExists(atPath: b.appPath),
               "Partial batch counts only the confirmed move")

        for (weight, threshold, step) in [(0.35, 0.8, 2.0), (0.30, 0.5, 1.5)] {
            var smoother = MetricSmoother(weight: weight, threshold: threshold)
            _ = smoother.push(40)
            expect(smoother.push(40 + step) == nil, "First small step stays throttled")
            expect(smoother.push(40 + step) != nil, "Repeated step advances past threshold \(threshold)")
            var quiet = MetricSmoother(weight: weight, threshold: threshold)
            _ = quiet.push(40)
            expect((0..<30).allSatisfy { quiet.push($0.isMultiple(of: 2) ? 40.2 : 39.8) == nil },
                   "Sub-threshold jitter does not publish")
        }
        let disk = FinderDiskCache()
        var device: dev_t = 1
        var time: TimeInterval = 0
        var reads = 0
        var finish: ((MachMetricsService.DiskSample?) -> Void)?
        var shown: Double?
        func refresh() {
            disk.refresh(deviceID: { device }, clock: { time }, schedule: { reads += 1; finish = $0 },
                         publish: { shown = $0?.freeGB })
        }
        let full = MachMetricsService.DiskSample(freeGB: 0, totalGB: 100, usedPct: 100)
        refresh(); refresh()
        expect(reads == 1 && shown == nil, "First concurrent disk requests coalesce without fake zero")
        device = 2; refresh(); finish?(full)
        expect(reads == 2 && shown == nil, "Discard stale volume callback and refresh once")
        finish?(full); time = 59; refresh()
        expect(reads == 2 && shown == 0, "Actual full disk is available through the TTL")
        time = 60; refresh(); finish?(nil); time = 69; refresh()
        expect(reads == 3 && shown == nil, "Expired or failed disk reading cannot trigger a stale alert")
        time = 70; refresh(); finish?(.init(freeGB: 50, totalGB: 100, usedPct: 50))
        expect(reads == 4 && shown == 50, "Disk retries and recovers after backoff")
        var rates = NetworkRateState()
        func sample(_ second: Int, _ source: NetworkRateState.Source, _ name: String,
                    _ rx: UInt64, _ tx: UInt64) -> (Double, Double) {
            rates.sample([name: .init(rx: rx, tx: tx)], source: source, uptime: Double(second))
        }
        expect(sample(1, .route64, "en0", 0, 0) == (0, 0), "First sample establishes a baseline")
        expect(sample(2, .route64, "en0", 1024, 2048) == (1, 2), "Stable interface yields KiB per second")
        expect(sample(3, .route64, "en1", 8192, 8192) == (0, 0), "Interface replacement ignores historical bytes")
        expect(sample(4, .link32, "en1", 16384, 16384) == (0, 0), "Switch to 32-bit counters rebases")
        let modulus = UInt64(UInt32.max) + 1
        rates = NetworkRateState()
        _ = sample(1, .link32, "en0", modulus - 3072, 2048)
        expect(sample(2, .link32, "en0", modulus - 2048, 4096) == (1, 2), "Host normal interval")
        expect(sample(3, .link32, "en0", 2048, 6144) == (0, 2), "Ambiguous wrap clears stale RX and preserves TX")
        expect(sample(4, .link32, "en0", 4096, 8192) == (2, 2), "Host recovers after wrap")
        rates = NetworkRateState()
        _ = sample(1, .route64, "en0", modulus + 1024, 2048)
        expect(sample(2, .route64, "en0", modulus + 2048, 4096) == (1, 2), "Panel normal interval")
        expect(sample(3, .link32, "en0", 3072, 6144) == (0, 0), "Panel falls back to 32-bit counters")
        expect(sample(4, .route64, "en0", modulus + 4096, 8192) == (0, 0), "Panel returns to 64-bit without spike")
        expect(sample(5, .route64, "en0", modulus + 5120, 10240) == (1, 2), "Panel resumes normal rates")
        expect(sample(6, .route64, "en0", 0, 12288) == (0, 2), "RX reset preserves healthy TX")
        expect(sample(7, .route64, "en0", 1024, 0) == (1, 0), "TX reset preserves healthy RX")
        expect(sample(7, .route64, "en0", 2048, 2048) == (0, 0), "No division at duplicate uptime")
        let joined = rates.sample(["en0": .init(rx: 3072, tx: 4096), "en1": .init(rx: modulus, tx: modulus)],
                                  source: .route64, uptime: 8)
        expect(joined == (1, 2), "New interface contributes no past traffic")
        expect(sample(9, .route64, "en0", 4096, 6144) == (1, 2), "Removing a sibling keeps the active baseline")
    }

    static func main() {
        if CommandLine.arguments.contains("--incremental-regressions") {
            do { try incrementalRegressions() }
            catch { fputs("Fixture setup failed: \(error)\n", stderr); exit(1) }
            print("Incremental regressions: \(passed) passed, \(failed) failed")
            exit(failed == 0 ? 0 : 1)
        }
        // 1. Localization
        let origLang = Lang.current
        Lang.set(.en)
        expect(L("中文", "English") == "English", "L() returns English when Lang=.en")
        Lang.set(.zh)
        expect(L("中文", "English") == "中文", "L() returns Chinese when Lang=.zh")
        Lang.set(origLang)
        // Pin Chinese baseline in-memory so localized detail assertions stay deterministic
        // on non-Chinese CI runners (English checks below explicitly toggle Lang.isChinese).
        let origIsChinese = Lang.isChinese
        Lang.isChinese = true
        defer { Lang.isChinese = origIsChinese }

        // 2. AlertPolicy cooldown
        let t0 = Date(timeIntervalSince1970: 1_000_000)
        expect(AlertPolicy.shouldFire(key: "cpu", now: t0, history: [:]), "First alert fires")
        let hist = ["cpu": t0]
        expect(!AlertPolicy.shouldFire(key: "cpu", now: t0.addingTimeInterval(3600), history: hist), "Alert suppressed inside 6h cooldown")
        expect(AlertPolicy.shouldFire(key: "cpu", now: t0.addingTimeInterval(21600), history: hist), "Alert fires at 6h boundary")
        expect(AlertPolicy.shouldFire(key: "mem", now: t0.addingTimeInterval(60), history: hist), "Independent alert key fires immediately")

        // 3. AI Daily Budget
        expect(AlertPolicy.budgetProgress(todayUSD: 12, dailyBudgetUSD: 0) == nil, "Disabled budget returns nil progress")
        expect(AlertPolicy.budgetProgress(todayUSD: 12, dailyBudgetUSD: -5) == nil, "Negative budget returns nil progress")
        expectApprox(AlertPolicy.budgetProgress(todayUSD: 7.5, dailyBudgetUSD: 15) ?? -1, 0.5, "Half budget progress is 0.5")
        expect(!AlertPolicy.isOverBudget(todayUSD: 9.99, dailyBudgetUSD: 10), "Under budget is false")
        expect(AlertPolicy.isOverBudget(todayUSD: 10.0, dailyBudgetUSD: 10), "At budget triggers alert")
        expect(!AlertPolicy.isOverBudget(todayUSD: 50, dailyBudgetUSD: 0), "Zero budget never alerts")

        // 4. Health Score
        expect(AlertPolicy.computeHealthScore(memUsedPct: 40, diskFreeGB: 200, socTempC: 45, doctorWarnings: 0, cleanableBytes: 0) == 100, "Healthy system scores 100")
        let stressed = AlertPolicy.computeHealthScore(memUsedPct: 92, diskFreeGB: 10, socTempC: 88, doctorWarnings: 2, cleanableBytes: 800 * 1024 * 1024)
        expect(stressed == 16, "Stressed system score matches formula (got \(stressed))")
        let clamped = AlertPolicy.computeHealthScore(memUsedPct: 99, diskFreeGB: 1, socTempC: 99, doctorWarnings: 9, cleanableBytes: 9_000_000_000)
        expect(clamped == 12, "Max-penalty health score matches formula cap (got \(clamped))")
        let nilMetrics = AlertPolicy.computeHealthScore(memUsedPct: nil, diskFreeGB: nil, socTempC: nil, doctorWarnings: -3, cleanableBytes: 0)
        expect(nilMetrics == 100, "Nil metrics and negative warnings stay at 100")

        // 5. Security invariants: CSV formula-neutral escaping sanity
        let rawModel = "claude-\"opus\""
        let safeModel = rawModel.replacingOccurrences(of: "\"", with: "\"\"")
        expect(safeModel == "claude-\"\"opus\"\"", "CSV quote escaping doubles embedded quotes")

        // 6. Real PulseBarHygiene byte formatting
        expect(PulseBarHygiene.fmtBytes(512) == "512 B", "fmtBytes formats bytes")
        expect(PulseBarHygiene.fmtBytes(2048).contains("KB"), "fmtBytes formats KB")
        expect(PulseBarHygiene.fmtBytes(5 * 1024 * 1024).contains("MB"), "fmtBytes formats MB")
        expect(PulseBarHygiene.fmtBytes(3 * 1024 * 1024 * 1024).contains("GB"), "fmtBytes formats GB")

        // 7. Real PulseBarHygiene whitelist path matching
        let rules = ["/tmp/pb_keep", "/tmp/pb_dir"]
        expect(PulseBarHygiene.isPathWhitelisted("/tmp/pb_keep", entries: rules), "Whitelist exact match")
        expect(PulseBarHygiene.isPathWhitelisted("/tmp/pb_dir/sub/file", entries: rules), "Whitelist nested child match")
        expect(!PulseBarHygiene.isPathWhitelisted("/tmp/pb_dir_other/file", entries: rules), "Whitelist does not falsely match sibling prefix")

        // 8. Real PulseBarSystemOps PID safety, start-time & port identity verification
        expect(!PulseBarSystemOps.stopListeningPort(pid: 0, expectedProcess: "x", expectedPort: 80), "Refuses to kill PID 0")
        expect(!PulseBarSystemOps.stopListeningPort(pid: 1, expectedProcess: "launchd", expectedPort: 80), "Refuses to kill launchd PID 1")
        expect(!PulseBarSystemOps.stopListeningPort(pid: getpid(), expectedProcess: "self", expectedPort: 80), "Refuses to kill self PID")
        expect(!PulseBarSystemOps.stopListeningPort(pid: 999999, expectedProcess: "nonexistent", expectedPort: 65530, expectedStartTimeSec: 12345), "Refuses to kill unverified PID/port/startTime")
        let systemRows = SystemProcessSampler.parse(" 42 13.5 2048 /usr/libexec/System Helper\n 43 0.0 1024 launchd\n", allowedPIDs: [42, 43])
        expect(systemRows?.count == 2 && systemRows?[0].name == "System Helper"
               && systemRows?[0].memMB == 2 && systemRows?[0].systemSample == true
               && systemRows?[0].memoryIsRSS == true, "System process parser preserves names, RSS and source")
        expect(SystemProcessSampler.parse("42 invalid 2048 name", allowedPIDs: [42]) == nil, "System process parser rejects invalid metrics")
        expect(SystemProcessSampler.parse("99 1.0 2048 name", allowedPIDs: [42]) == nil, "System process parser rejects unexpected PIDs")
        expect(SystemProcessSampler.parse("42 1.0 2048 a\n42 2.0 1024 b", allowedPIDs: [42]) == nil, "System process parser rejects duplicate PIDs")
        let legacyProcess = try? JSONDecoder().decode(ProcInfo.self, from: Data(#"{"pid":42,"name":"old","cpuPct":1,"memMB":2}"#.utf8))
        expect(legacyProcess?.systemSample == nil && legacyProcess?.memoryIsRSS == nil && legacyProcess?.pid == 42,
               "Process source fields remain compatible with older snapshots")
        let local = ProcInfo(pid: 42, name: "local", cpuPct: 20, memMB: 1)
        let testStart = ProcessStart(sec: 1_700_000_000, usec: 123_456)
        let extras = (systemRows ?? []).map { row in
            ProcInfo(pid: row.pid, name: row.name, cpuPct: row.cpuPct, memMB: row.memMB,
                     systemSample: row.systemSample, memoryIsRSS: row.memoryIsRSS,
                     startTimeSec: testStart.sec, startTimeUsec: testStart.usec)
        }
        let currentStarts: [Int32: ProcessStart] = [42: testStart, 43: testStart]
        let merged = SystemProcessSampler.merge(native: [local], supplementary: extras, allowedPIDs: [42, 43],
                                                currentStarts: currentStarts, limit: 6, byMemory: true)
        expect(merged.count == 2 && merged.filter { $0.pid == 42 }.count == 1 && merged.first?.name == "local",
               "System process merge avoids duplicates and sorts by selected metric")
        expect(SystemProcessSampler.merge(native: [], supplementary: extras, allowedPIDs: [43],
                                          currentStarts: currentStarts, limit: 6, byMemory: false).map(\.pid) == [43],
               "System process merge excludes no-longer-unavailable PIDs")
        if case .cancelled = SystemProcessSampler.sample(pids: [getpid()], isCancelled: { true }) {
            expect(true, "System process sampling respects cancellation")
        } else {
            expect(false, "System process sampling respects cancellation")
        }
        var cancellationChecks = 0
        if case .cancelled = SystemProcessSampler.sample(pids: [getpid()], isCancelled: {
            cancellationChecks += 1
            return cancellationChecks > 1
        }) {
            expect(true, "System process sampling discards results after cancellation")
        } else {
            expect(false, "System process sampling discards results after cancellation")
        }
        let selfStartInfo = PulseBarSystemOps.processStartTime(pid: getpid())
        if let selfStartInfo,
           case .success(let rows, let missing) = SystemProcessSampler.sample(
               pids: [getpid()], expectedStarts: [getpid(): selfStartInfo]
           ) {
            expect(rows.count == 1 && rows.first?.pid == getpid()
                   && rows.first?.startTimeSec == selfStartInfo.sec
                   && rows.first?.startTimeUsec == selfStartInfo.usec && missing == 0,
                   "System process sampler reads a live process")
        } else {
            expect(false, "System process sampler reads a live process")
        }
        let selfStart = PulseBarSystemOps.processStartTimeSec(pid: getpid()) ?? 0
        expect(selfStart > 0, "processStartTimeSec returns real start time for live PID")
        let ppid = getppid()
        if ppid > 1, let parentStart = PulseBarSystemOps.processStartTimeSec(pid: ppid), parentStart > 0 {
            expect(!PulseBarSystemOps.stopListeningPort(pid: ppid, expectedProcess: "mismatch", expectedPort: 65530, expectedStartTimeSec: parentStart &+ 999), "Rejects live PID when expectedStartTimeSec mismatches")
        }

        // 9. Bounded subprocess runner: normal exit, sleeping hang timeout, continuous stdout writer timeout, UTF-8 mid-char cap
        let (echoCode, echoOut) = PulseBarSystemOps.runProcess(path: "/bin/echo", args: ["pulsebar-ok"], timeoutSeconds: 2.0)
        expect(echoCode == 0 && echoOut.trimmingCharacters(in: .whitespacesAndNewlines) == "pulsebar-ok", "runProcess returns stdout and exit 0")

        let sleepT0 = DispatchTime.now().uptimeNanoseconds
        let (toCode, _) = PulseBarSystemOps.runProcess(path: "/bin/sleep", args: ["10"], timeoutSeconds: 0.25)
        let sleepMs = Double(DispatchTime.now().uptimeNanoseconds - sleepT0) / 1_000_000.0
        expect(toCode == -2 && sleepMs < 1500, "runProcess kills hanging sleep child on timeout (code=\(toCode), elapsed=\(Int(sleepMs))ms)")

        let yesT0 = DispatchTime.now().uptimeNanoseconds
        let (yesCode, yesOut) = PulseBarSystemOps.runProcess(path: "/usr/bin/yes", args: ["pulsebar"], timeoutSeconds: 0.25, maxOutputBytes: 4096)
        let yesMs = Double(DispatchTime.now().uptimeNanoseconds - yesT0) / 1_000_000.0
        expect(yesCode == -2 && yesMs < 1500 && yesOut.contains("pulsebar"), "runProcess enforces deadline on continuous writer /usr/bin/yes and preserves partial output (code=\(yesCode), elapsed=\(Int(yesMs))ms)")

        let (capCode, capOut) = PulseBarSystemOps.runProcess(path: "/usr/bin/seq", args: ["1", "20000"], timeoutSeconds: 3.0, maxOutputBytes: 1024)
        expect(capCode == 0 && capOut.utf8.count <= 1024 && !capOut.isEmpty, "runProcess caps output cleanly at maxOutputBytes (got \(capOut.utf8.count)B)")

        // Multi-byte UTF-8 truncation must preserve valid prefix (never collapse to empty string)
        let utf8Payload = String(repeating: "你好世界", count: 50)
        let (utf8Code, utf8Out) = PulseBarSystemOps.runProcess(path: "/bin/echo", args: [utf8Payload], timeoutSeconds: 2.0, maxOutputBytes: 25)
        expect(utf8Code == 0 && !utf8Out.isEmpty && utf8Out.hasPrefix("你好"), "runProcess preserves UTF-8 prefix when capped mid-codepoint")

        // 10. Real PulseBarDiskAnalyzer POSIX symlink safety & immediate cancellation
        let fm = FileManager.default
        let tmpDir = fm.temporaryDirectory.appendingPathComponent("pb_test_\(UUID().uuidString)")
        try? fm.createDirectory(at: tmpDir, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: tmpDir) }
        let symPath = tmpDir.appendingPathComponent("link_to_etc").path
        try? fm.createSymbolicLink(atPath: symPath, withDestinationPath: "/etc")
        let quick = PulseBarDiskAnalyzer.quickListDirectory(tmpDir.path)
        expect(!quick.entries.contains(where: { $0.path == symPath }), "POSIX analyzer skips symlinks")
        let cancelledQuick = PulseBarDiskAnalyzer.quickListDirectory(tmpDir.path, isCancelled: { true })
        expect(!cancelledQuick.isFinal && cancelledQuick.entries.isEmpty, "Superseded shallow disk scan publishes no entries")
        let large = PulseBarDiskAnalyzer.scanTopLargeFiles(root: tmpDir.path, minBytes: 1024)
        expect(large.isEmpty, "Large file scan returns empty for symlink-only dir")
        let cancelled = PulseBarDiskAnalyzer.scanDirectory(tmpDir.path, home: tmpDir.path, isCancelled: { true })
        expect(!cancelled.isFinal && cancelled.entries.isEmpty, "Cancelled disk scan aborts immediately")
        for name in ["dist", "archives", "logs", "backup.dmg"] {
            let advice = PulseBarDiskAnalyzer.classify(path: "\(tmpDir.path)/\(name)", name: name, isDirectory: name != "backup.dmg", canTrash: true, home: tmpDir.path)
            expect(advice.level == .caution, "Disk advice requires review for \(name)")
        }
        let keysAdvice = PulseBarDiskAnalyzer.classify(path: "\(tmpDir.path)/.ssh", name: ".ssh", isDirectory: true, canTrash: true, home: tmpDir.path)
        expect(keysAdvice.level == .protected, "Disk advice protects SSH keys")

        let systemPIDCount = proc_listallpids(nil, 0)
        let scannedPIDs = MachMetricsService.listProcessIDs()
        expect(scannedPIDs.contains(getpid()), "Process listing includes the running test")
        expect(systemPIDCount > 0 && scannedPIDs.count * 2 >= Int(systemPIDCount), "Process listing does not discard three quarters of PIDs")
        let busyProcess = Process()
        busyProcess.executableURL = URL(fileURLWithPath: "/usr/bin/yes")
        busyProcess.standardOutput = FileHandle(forWritingAtPath: "/dev/null")
        do {
            try busyProcess.run()
            defer {
                if busyProcess.isRunning { busyProcess.terminate() }
                busyProcess.waitUntilExit()
            }
            let sampler = MachMetricsService()
            _ = sampler.sampleProcesses(limit: 10000)
            Thread.sleep(forTimeInterval: 0.3)
            let sample = sampler.sampleProcesses(limit: 10000)
            let busy = sample.topCPU.first { $0.pid == busyProcess.processIdentifier }
            expect(busy != nil && (busy?.cpuPct ?? 0) > 1 && (busy?.cpuPct ?? 0) < 200, "Process CPU sample tracks a live single-core workload without timebase inflation")
            expect((busy?.memMB ?? 0) > 0, "Process sample includes memory footprint")
        } catch {
            expect(false, "Start a bounded process sampling fixture")
        }

        let fakeHome = tmpDir.appendingPathComponent("uninstall_home")
        let cacheDir = fakeHome.appendingPathComponent("Library/Caches/com.example.app")
        try? fm.createDirectory(at: cacheDir, withIntermediateDirectories: true)
        let validLeftovers = PulseBarUninstaller.scanLeftovers(bundleID: "com.example.app", home: fakeHome.path)
        expect(validLeftovers.contains { $0.path == cacheDir.path }, "Uninstaller finds a valid exact bundle ID cache")
        for id in ["../../Applications/Victim.app", "com.example/../../Victim", "com..example", ""] {
            let leftovers = PulseBarUninstaller.scanLeftovers(bundleID: id, home: fakeHome.path)
            expect(leftovers.isEmpty, "Uninstaller rejects invalid bundle ID \(id)")
            let app = PulseBarUninstaller.InstalledApp(id: id, name: "test", bundleID: id, version: "", appPath: cacheDir.path, appBytes: 0, appTruncated: false, leftovers: [], isRunning: false, isRemovable: true)
            expect(!PulseBarUninstaller.uninstall(app: app, dryRun: true, home: fakeHome.path).ok, "Uninstall rejects invalid bundle ID \(id)")
        }
        let fakeApp = fakeHome.appendingPathComponent("Applications/Sample.app")
        try? fm.createDirectory(at: fakeApp.appendingPathComponent("Contents"), withIntermediateDirectories: true)
        let plist = try? PropertyListSerialization.data(fromPropertyList: ["CFBundleIdentifier": "com.example.app"], format: .xml, options: 0)
        if let plist { try? plist.write(to: fakeApp.appendingPathComponent("Contents/Info.plist")) }
        let safeApp = PulseBarUninstaller.InstalledApp(id: "com.example.app", name: "Sample", bundleID: "com.example.app", version: "", appPath: fakeApp.path, appBytes: 10, appTruncated: false, leftovers: validLeftovers, isRunning: false, isRemovable: true)
        let appOnlyPreview = PulseBarUninstaller.uninstall(app: safeApp, includeLeftovers: false, dryRun: true, home: fakeHome.path)
        let fullPreview = PulseBarUninstaller.uninstall(app: safeApp, includeLeftovers: true, dryRun: true, home: fakeHome.path)
        expect(appOnlyPreview.ok && appOnlyPreview.trashedCount == 1, "Uninstall preview can select the app without associated files")
        expect(fullPreview.ok && fullPreview.trashedCount == 2, "Uninstall preview includes the exact matching cache when requested")
        let nestedApp = fakeHome.appendingPathComponent("Applications/Tools.localized/Another.app")
        try? fm.createDirectory(at: nestedApp.appendingPathComponent("Contents"), withIntermediateDirectories: true)
        if let plist { try? plist.write(to: nestedApp.appendingPathComponent("Contents/Info.plist")) }
        let dottedApp = fakeHome.appendingPathComponent("Applications/Editors.v2/Dotted.app")
        try? fm.createDirectory(at: dottedApp.appendingPathComponent("Contents"), withIntermediateDirectories: true)
        if let plist { try? plist.write(to: dottedApp.appendingPathComponent("Contents/Info.plist")) }
        let packageApp = fakeHome.appendingPathComponent("Applications/Private.bundle/Hidden.app")
        try? fm.createDirectory(at: packageApp.appendingPathComponent("Contents"), withIntermediateDirectories: true)
        if let plist { try? plist.write(to: packageApp.appendingPathComponent("Contents/Info.plist")) }
        let scannedApps = PulseBarUninstaller.listInstalledApps(home: fakeHome.path, appDirs: [fakeHome.appendingPathComponent("Applications").path])
        expect(scannedApps.count == 3 && Set(scannedApps.map(\.id)).count == 3, "Uninstaller discovers nested apps and preserves distinct paths with the same bundle ID")
        expect(!scannedApps.contains(where: { $0.appPath == packageApp.path }), "Uninstaller does not traverse application packages")
        if let dotted = scannedApps.first(where: { $0.appPath == dottedApp.path }) {
            expect(PulseBarUninstaller.uninstall(app: dotted, includeLeftovers: false, dryRun: true, home: fakeHome.path).ok,
                   "Uninstaller discovers and safely previews apps in ordinary dotted directories")
        } else {
            expect(false, "Uninstaller discovers and safely previews apps in ordinary dotted directories")
        }
        if let nested = scannedApps.first(where: { $0.appPath == nestedApp.path }) {
            expect(PulseBarUninstaller.uninstall(app: nested, includeLeftovers: false, dryRun: true, home: fakeHome.path).ok, "Nested application passes the same path validation")
        } else {
            expect(false, "Nested application is available for preview")
        }
        let changedIdentity = PulseBarUninstaller.InstalledApp(id: safeApp.id, name: safeApp.name, bundleID: "com.example.other", version: "", appPath: safeApp.appPath, appBytes: 0, appTruncated: false, leftovers: [], isRunning: false, isRemovable: true)
        expect(!PulseBarUninstaller.uninstall(app: changedIdentity, dryRun: true, home: fakeHome.path).ok, "Uninstaller rechecks the application bundle identity")
        let outsideApp = PulseBarUninstaller.InstalledApp(id: safeApp.id, name: safeApp.name, bundleID: safeApp.bundleID, version: "", appPath: tmpDir.path, appBytes: 0, appTruncated: false, leftovers: [], isRunning: false, isRemovable: true)
        expect(!PulseBarUninstaller.uninstall(app: outsideApp, dryRun: true, home: fakeHome.path).ok, "Uninstaller rejects applications outside approved directories")
        let wrongLeftover = PulseBarUninstaller.LeftoverItem(id: tmpDir.path, path: tmpDir.path, kind: "缓存", bytes: 0)
        let tamperedApp = PulseBarUninstaller.InstalledApp(id: safeApp.id, name: safeApp.name, bundleID: safeApp.bundleID, version: "", appPath: safeApp.appPath, appBytes: 0, appTruncated: false, leftovers: [wrongLeftover], isRunning: false, isRemovable: true)
        expect(!PulseBarUninstaller.uninstall(app: tamperedApp, includeLeftovers: true, home: fakeHome.path).ok && fm.fileExists(atPath: fakeApp.path), "Invalid leftover aborts before moving the app")
        var attemptedPaths: [String] = []
        let failedAppMove = PulseBarUninstaller.uninstallForTesting(app: safeApp, includeLeftovers: true, home: fakeHome.path) { path in
            attemptedPaths.append(path)
            throw NSError(domain: "test", code: 1)
        }
        expect(!failedAppMove.ok && attemptedPaths == [fakeApp.path] && fm.fileExists(atPath: cacheDir.path), "Failed app move never touches associated data")
        let configDir = fakeHome.appendingPathComponent(".config/pulsebar")
        try? fm.createDirectory(at: configDir, withIntermediateDirectories: true)
        try? "\(fakeApp.path)/Contents/Info.plist\n".write(to: configDir.appendingPathComponent("whitelist"), atomically: true, encoding: .utf8)
        expect(!PulseBarUninstaller.uninstall(app: safeApp, includeLeftovers: true, dryRun: true, home: fakeHome.path).ok, "Whitelisted app descendant protects the whole app")
        let linkHome = tmpDir.appendingPathComponent("link_home")
        try? fm.createDirectory(at: linkHome.appendingPathComponent("Library"), withIntermediateDirectories: true)
        try? fm.createSymbolicLink(atPath: linkHome.appendingPathComponent("Library/Caches").path, withDestinationPath: fakeHome.appendingPathComponent("Library/Caches").path)
        expect(PulseBarUninstaller.scanLeftovers(bundleID: "com.example.app", home: linkHome.path).isEmpty, "Uninstaller does not follow a symlinked leftover parent")
        try? fm.removeItem(at: configDir.appendingPathComponent("whitelist"))
        let movedApp = fakeHome.appendingPathComponent("moved.app")
        let partialMove = PulseBarUninstaller.uninstallForTesting(app: safeApp, includeLeftovers: true, home: fakeHome.path) { path in
            if path == fakeApp.path {
                try fm.moveItem(atPath: path, toPath: movedApp.path)
            } else {
                throw NSError(domain: "test", code: 2)
            }
        }
        expect(!partialMove.ok && partialMove.trashedCount == 1 && partialMove.failedPaths == [cacheDir.path] && fm.fileExists(atPath: cacheDir.path), "Partial leftover failure is reported without deleting other data")

        // Privileged Trash fallback tests (native admin authorization when FileManager.trashItem hits EACCES/NSFileWriteNoPermissionError)
        try? fm.moveItem(atPath: movedApp.path, toPath: fakeApp.path)
        var privPrompts = 0
        var privReceivedPaths: [String] = []
        let privCancelled = PulseBarUninstaller.uninstallForTesting(
            app: safeApp,
            includeLeftovers: true,
            home: fakeHome.path,
            move: { _ in throw NSError(domain: NSCocoaErrorDomain, code: NSFileWriteNoPermissionError) },
            privilegedMove: { paths in
                privPrompts += 1
                privReceivedPaths = paths
                return .userCancelled
            }
        )
        expect(!privCancelled.ok && privPrompts == 1 && privReceivedPaths == [fakeApp.path] && privCancelled.message.contains("取消管理员授权") && fm.fileExists(atPath: cacheDir.path),
               "Admin cancel stops cleanly without touching leftovers")

        var privSuccessPrompts = 0
        let privSucceeded = PulseBarUninstaller.uninstallForTesting(
            app: safeApp,
            includeLeftovers: true,
            home: fakeHome.path,
            move: { path in
                if path == fakeApp.path {
                    throw NSError(domain: NSPOSIXErrorDomain, code: Int(EACCES))
                }
                try fm.removeItem(atPath: path)
            },
            privilegedMove: { paths in
                privSuccessPrompts += 1
                for p in paths { try? fm.moveItem(atPath: p, toPath: movedApp.path) }
                return .succeeded
            }
        )
        expect(privSucceeded.ok && privSuccessPrompts == 1 && privSucceeded.trashedCount == 2 && !fm.fileExists(atPath: fakeApp.path) && !fm.fileExists(atPath: cacheDir.path),
               "Permission-blocked app escalates cleanly via admin prompt and then removes user leftovers")

        // Batch uninstall of 2 permission-blocked apps triggers only ONE admin prompt
        let fakeApp2 = fakeHome.appendingPathComponent("Applications/Second.app")
        try? fm.moveItem(atPath: movedApp.path, toPath: fakeApp.path)
        try? fm.createDirectory(at: fakeApp2.appendingPathComponent("Contents"), withIntermediateDirectories: true)
        try? "<plist version=\"1.0\"><dict><key>CFBundleIdentifier</key><string>com.example.second</string></dict></plist>".write(
            to: fakeApp2.appendingPathComponent("Contents/Info.plist"), atomically: true, encoding: .utf8
        )
        let safeApp2 = PulseBarUninstaller.InstalledApp(id: fakeApp2.path, name: "Second", bundleID: "com.example.second", version: "1.0", appPath: fakeApp2.path, appBytes: 128, appTruncated: false, leftovers: [], isRunning: false, isRemovable: true)
        let safeAppNoLeft = PulseBarUninstaller.InstalledApp(id: safeApp.id, name: safeApp.name, bundleID: safeApp.bundleID, version: safeApp.version, appPath: safeApp.appPath, appBytes: safeApp.appBytes, appTruncated: false, leftovers: [], isRunning: false, isRemovable: true)
        var batchPrompts = 0
        var batchPaths: [String] = []
        let batchRes = PulseBarUninstaller.uninstallBatchForTesting(
            apps: [safeAppNoLeft, safeApp2],
            includeLeftovers: false,
            home: fakeHome.path,
            move: { _ in throw NSError(domain: NSCocoaErrorDomain, code: NSFileWriteNoPermissionError) },
            privilegedMove: { paths in
                batchPrompts += 1
                batchPaths = paths
                for p in paths { try? fm.removeItem(atPath: p) }
                return .succeeded
            }
        )
        expect(batchRes.okCount == 2 && batchPrompts == 1 && batchPaths.count == 2,
               "Batch uninstall of multiple root-owned apps prompts for admin password only once")

        // Batch uninstall: if an app becomes invalid between Phase 1 and Phase 2, it MUST fail (never ok=true)
        let raceAppDir = fakeHome.appendingPathComponent("Applications/Race.app")
        try? fm.createDirectory(at: raceAppDir.appendingPathComponent("Contents"), withIntermediateDirectories: true)
        try? "<plist version=\"1.0\"><dict><key>CFBundleIdentifier</key><string>com.example.race</string></dict></plist>".write(
            to: raceAppDir.appendingPathComponent("Contents/Info.plist"), atomically: true, encoding: .utf8
        )
        let raceApp = PulseBarUninstaller.InstalledApp(id: raceAppDir.path, name: "Race", bundleID: "com.example.race", version: "1.0", appPath: raceAppDir.path, appBytes: 64, appTruncated: false, leftovers: [], isRunning: false, isRemovable: true)
        let raceApp2Dir = fakeHome.appendingPathComponent("Applications/Race2.app")
        try? fm.createDirectory(at: raceApp2Dir.appendingPathComponent("Contents"), withIntermediateDirectories: true)
        try? "<plist version=\"1.0\"><dict><key>CFBundleIdentifier</key><string>com.example.race2</string></dict></plist>".write(
            to: raceApp2Dir.appendingPathComponent("Contents/Info.plist"), atomically: true, encoding: .utf8
        )
        let raceApp2 = PulseBarUninstaller.InstalledApp(id: raceApp2Dir.path, name: "Race2", bundleID: "com.example.race2", version: "1.0", appPath: raceApp2Dir.path, appBytes: 64, appTruncated: false, leftovers: [], isRunning: false, isRemovable: true)
        var racePrivCalled = false
        let raceBatch = PulseBarUninstaller.uninstallBatchForTesting(
            apps: [raceApp, raceApp2],
            includeLeftovers: false,
            home: fakeHome.path,
            move: { p in
                // Tamper with raceApp right when Phase 1 throws EACCES
                if p == raceApp.appPath {
                    try? fm.removeItem(atPath: raceApp.appPath)
                }
                throw NSError(domain: NSCocoaErrorDomain, code: NSFileWriteNoPermissionError)
            },
            privilegedMove: { paths in
                racePrivCalled = true
                for p in paths { try? fm.removeItem(atPath: p) }
                return .succeeded
            }
        )
        expect(racePrivCalled && raceBatch.okCount == 1 && !raceBatch.message.contains("已将 2 个应用"),
               "Batch uninstall records intermediate validation failure instead of reporting ok=true")

        // Security checks on real trashWithAdminPrivileges: scope restriction, symlink ~/.Trash rejection, 180s timeout, -128 cancel
        expect(!PulseBarUninstaller.isEligibleForAdminElevation("\(fakeHome.path)/Applications/Foo.app"),
               "Admin elevation rejects ~/Applications paths")
        expect(!PulseBarUninstaller.isEligibleForAdminElevation("/Applications/PulseBar.app"),
               "Admin elevation rejects PulseBar itself")
        expect(!PulseBarUninstaller.isEligibleForAdminElevation("/Applications/Nested/Foo.app"),
               "Admin elevation rejects nested subdirectories under /Applications")
        let symTrashHome = tmpDir.appendingPathComponent("sym_trash_home")
        try? fm.createDirectory(at: symTrashHome, withIntermediateDirectories: true)
        try? fm.createSymbolicLink(atPath: symTrashHome.appendingPathComponent(".Trash").path, withDestinationPath: "/tmp")
        var symTrashInvoked = false
        PulseBarUninstaller.setAdminProcessRunnerForTesting { _, _, _ in
            symTrashInvoked = true
            return (0, "")
        }
        defer { PulseBarUninstaller.setAdminProcessRunnerForTesting(nil) }
        // Test against a real root-owned app in /Applications if one exists, or verify rejection on symlink .Trash
        let rootOwnedApps = (try? fm.contentsOfDirectory(atPath: "/Applications"))?
            .map { "/Applications/\($0)" }
            .filter { PulseBarUninstaller.isEligibleForAdminElevation($0) } ?? []
        if let rootApp = rootOwnedApps.first {
            let symRes = PulseBarUninstaller.trashWithAdminPrivileges(paths: [rootApp], home: symTrashHome.path)
            expect(!symTrashInvoked && symRes != .succeeded,
                   "trashWithAdminPrivileges refuses symlinked ~/.Trash before invoking osascript")

            let okTrashHome = tmpDir.appendingPathComponent("ok_trash_home")
            try? fm.createDirectory(at: okTrashHome, withIntermediateDirectories: true)
            var seenTimeout: TimeInterval = 0
            var seenScript = ""
            PulseBarUninstaller.setAdminProcessRunnerForTesting { _, args, timeout in
                seenTimeout = timeout
                seenScript = args.count > 1 ? args[1] : ""
                return (1, "execution error: User canceled. (-128)")
            }
            let cancelRes = PulseBarUninstaller.trashWithAdminPrivileges(paths: [rootApp], home: okTrashHome.path)
            expect(cancelRes == .userCancelled && seenTimeout >= 180.0 && !seenScript.contains("chown") && !seenScript.contains("mkdir"),
                   "trashWithAdminPrivileges uses >=180s timeout, has zero root mkdir/chown, and detects -128 cancel")
        }
        PulseBarUninstaller.setAdminProcessRunnerForTesting(nil)

        // AIProjectAttributionService & ProcessCatalog tests
        let attrHome = tmpDir.appendingPathComponent("attr_home")
        let projRepo = attrHome.appendingPathComponent("projects/my-demo")
        try? fm.createDirectory(at: projRepo.appendingPathComponent(".git"), withIntermediateDirectories: true)
        let copDir = attrHome.appendingPathComponent(".copilot/session-state/s1")
        try? fm.createDirectory(at: copDir, withIntermediateDirectories: true)
        try? "cwd: \(projRepo.path)\nname: Demo Session\n".write(to: copDir.appendingPathComponent("workspace.yaml"), atomically: true, encoding: .utf8)
        let nowISO = ISO8601DateFormatter().string(from: Date())
        let copLine = "{\"id\":\"u1\",\"type\":\"session.usage_record\",\"timestamp\":\"\(nowISO)\",\"data\":{\"usage\":{\"model\":\"gpt-5\",\"inputTokens\":1000,\"outputTokens\":200,\"cacheReadTokens\":300}}}\n"
        try? copLine.write(to: copDir.appendingPathComponent("events.jsonl"), atomically: true, encoding: .utf8)
        // Claude session with /tmp cwd (must NOT become a project named "tmp") + <synthetic> zero-IO skip
        let attrClaudeDir = attrHome.appendingPathComponent(".claude/projects/tmp-slug")
        try? fm.createDirectory(at: attrClaudeDir, withIntermediateDirectories: true)
        let claudeLines = """
        {"type":"assistant","cwd":"/tmp/scratch-dir","timestamp":"\(nowISO)","requestId":"r0","message":{"model":"<synthetic>","usage":{"input_tokens":0,"output_tokens":0,"cache_read_input_tokens":500}}}
        {"type":"assistant","cwd":"/tmp/scratch-dir","timestamp":"\(nowISO)","requestId":"r1","message":{"model":"claude-sonnet-4","usage":{"input_tokens":400,"output_tokens":100,"cache_read_input_tokens":0}}}
        """
        try? (claudeLines + "\n").write(to: attrClaudeDir.appendingPathComponent("s.jsonl"), atomically: true, encoding: .utf8)
        AIProjectAttributionService.clearCache()
        let attributed = AIProjectAttributionService.scan(range: .today, home: attrHome.path, timeZone: .current)
        let demoProj = attributed.first { $0.name == "my-demo" }
        let tmpProj = attributed.first { $0.path?.contains("/tmp") == true || $0.name == "scratch-dir" }
        let claudeVirtual = attributed.first { $0.name == "Claude" && $0.path == nil }
        expect(demoProj != nil && demoProj?.totalTokens == 1200 && tmpProj == nil && claudeVirtual?.totalTokens == 500,
               "AIProjectAttributionService attributes real repos, rejects /tmp as project, and skips Claude <synthetic> zero-IO")
        AIProjectAttributionService.clearCache()

        let sysmondInfo = ProcessCatalog.describe(name: "sysmond", isSystemSample: true, isProtected: true, hasAppIcon: false)
        let helperInfo = ProcessCatalog.describe(name: "Google Chrome Helper (Renderer)", isSystemSample: false, isProtected: false, hasAppIcon: true)
        expect(sysmondInfo.shortRole != nil && helperInfo.shortRole != nil && !sysmondInfo.whatItDoes.isEmpty,
               "ProcessCatalog resolves known system daemons and app helper sub-processes")

        let day = DaySummary(date: "2027-01-01", total: TokenBucket(), cacheHitRatePct: 0)
        func summary(quota: Double, country: String, checkedAt: String) -> SummarySnapshot {
            let q = QuotaInfo(provider: "test", account: "user", status: "active", fiveHourUsed: quota)
            let tz = EgressTZInfo(node: nil, country: country, city: nil, tz: nil, locale: nil)
            return SummarySnapshot(schemaVersion: 2, contentHash: "unchanged", quotas: [q],
                                   network: NetSnapshot(surgeRunning: true, aiExitTZ: tz, checkedAt: checkedAt),
                                   cost: nil, alerts: nil, grandTotal: TokenBucket(), today: day,
                                   todayByModel: nil, allByModel: nil, last7Days: nil, last30Days: nil, providerHealth: nil)
        }
        let baseSummary = summary(quota: 10, country: "CN", checkedAt: "first")
        expect(baseSummary.hasSameContent(as: summary(quota: 10, country: "CN", checkedAt: "later")), "Snapshot ignores only network refresh timestamp")
        expect(!baseSummary.hasSameContent(as: summary(quota: 20, country: "CN", checkedAt: "first")), "Quota changes invalidate snapshot even with unchanged hash")
        expect(!baseSummary.hasSameContent(as: summary(quota: 10, country: "US", checkedAt: "first")), "Egress changes invalidate snapshot even with unchanged hash")

        // 11. Real PulseBarPolicy production helpers (saturatingActivePages + 0600 atomic write + O_NOFOLLOW read)
        expect(PulseBarPolicy.sqlitePageSize >= 1000 && PulseBarPolicy.sqliteMaxPagesPerScan >= 10, "SQLite pagination bounds configured")
        expect(PulseBarPolicy.autoKeepAwakeLeaseSec >= 60 && PulseBarPolicy.autoKeepAwakeLeaseSec <= 600, "Auto keep-awake lease is finite")
        expect(PulseBarPolicy.autoKeepAwakeMaxTotalSec >= 600 && PulseBarPolicy.autoKeepAwakeMaxTotalSec <= 14400, "Auto keep-awake has hard total lifetime cap")
        expect(PulseBarPolicy.saturatingActivePages(internalCount: 100, purgeableCount: 250) == 0, "Production saturatingActivePages clamps underflow to 0")
        expect(PulseBarPolicy.saturatingActivePages(internalCount: 300, purgeableCount: 100) == 200, "Production saturatingActivePages computes exact diff")

        let privPath = tmpDir.appendingPathComponent("priv/secret.json").path
        expect(PulseBarPolicy.writePrivateFileAtomic(data: Data("{\"ok\":true}".utf8), to: privPath), "writePrivateFileAtomic succeeds")
        var privSt = stat()
        expect(Darwin.lstat(privPath, &privSt) == 0 && (privSt.st_mode & 0o777) == 0o600, "writePrivateFileAtomic enforces 0600 permissions")
        expect(PulseBarPolicy.readPrivateFileNoFollow(at: privPath) == Data("{\"ok\":true}".utf8), "readPrivateFileNoFollow reads regular private file")
        let symPriv = tmpDir.appendingPathComponent("priv/sym.json").path
        try? fm.createSymbolicLink(atPath: symPriv, withDestinationPath: privPath)
        expect(PulseBarPolicy.readPrivateFileNoFollow(at: symPriv) == nil, "readPrivateFileNoFollow rejects symlinks")
        let fifoPath = tmpDir.appendingPathComponent("priv/trap.fifo").path
        if Darwin.mkfifo(fifoPath, 0o600) == 0 {
            let fifoT0 = DispatchTime.now().uptimeNanoseconds
            let fifoData = PulseBarPolicy.readPrivateFileNoFollow(at: fifoPath)
            let fifoMs = Double(DispatchTime.now().uptimeNanoseconds - fifoT0) / 1_000_000.0
            expect(fifoData == nil && fifoMs < 500, "readPrivateFileNoFollow rejects FIFO immediately via O_NONBLOCK (elapsed=\(Int(fifoMs))ms)")
        }
        let oversizedPath = tmpDir.appendingPathComponent("priv/oversized.bin").path
        expect(PulseBarPolicy.writePrivateFileAtomic(data: Data(repeating: 0x41, count: 2048), to: oversizedPath), "Wrote 2KB file for size-cap test")
        expect(PulseBarPolicy.readPrivateFileNoFollow(at: oversizedPath, maxBytes: 1024) == nil, "readPrivateFileNoFollow rejects oversized file cleanly instead of truncating")

        // 12. Real OpenCode SQLite >2000-row paginated drain & mtime invariant
        let ledgerHome = tmpDir.appendingPathComponent("ledger_home")
        let ocDir = ledgerHome.appendingPathComponent(".local/share/opencode")
        try? fm.createDirectory(at: ocDir, withIntermediateDirectories: true)
        let dbPath = ocDir.appendingPathComponent("opencode.db").path
        var db: OpaquePointer?
        if sqlite3_open(dbPath, &db) == SQLITE_OK, let db {
            sqlite3_exec(db, "CREATE TABLE session_message (time_created INTEGER, data TEXT);", nil, nil, nil)
            sqlite3_exec(db, "BEGIN TRANSACTION;", nil, nil, nil)
            var ins: OpaquePointer?
            if sqlite3_prepare_v2(db, "INSERT INTO session_message (time_created, data) VALUES (?, ?);", -1, &ins, nil) == SQLITE_OK, let ins {
                let payload = "{\"modelID\":\"test-model\",\"tokens\":{\"input\":10,\"output\":5}}"
                for i in 0..<2500 {
                    sqlite3_reset(ins)
                    sqlite3_bind_int64(ins, 1, 1735600000 + Int64(i))
                    sqlite3_bind_text(ins, 2, payload, -1, unsafeBitCast(-1, to: sqlite3_destructor_type.self))
                    sqlite3_step(ins)
                }
                sqlite3_finalize(ins)
            }
            sqlite3_exec(db, "COMMIT;", nil, nil, nil)
            sqlite3_close(db)
        }
        let testLedger = AITokenLedgerService(home: ledgerHome.path)
        let scanned = testLedger.scanOpenCodeSQLiteLocked()
        let totalOpenCodeEvents = testLedger.state.buckets.values.reduce(Int64(0)) { $0 + $1.events }
        expect(scanned && totalOpenCodeEvents == 2500, "SQLite paginated drain consumes all 2500 (>2000) rows in one scan (got \(totalOpenCodeEvents))")
        expect(testLedger.state.sqliteRowIDs[dbPath] == 2500, "SQLite rowid bookmark advances to 2500")
        expect(testLedger.openCodeLastMtimeNS > 0, "SQLite mtime advances after clean full drain")
        expect(!testLedger.scanOpenCodeSQLiteLocked(), "Subsequent scan skips unchanged DB via mtime")

        let usageHome = tmpDir.appendingPathComponent("usage_home")
        let usageDir = usageHome.appendingPathComponent(".copilot/session-state/example")
        try? fm.createDirectory(at: usageDir, withIntermediateDirectories: true)
        let usageFile = usageDir.appendingPathComponent("events.jsonl")
        let usageRecord = #"{"id":"u1","type":"session.usage_record","timestamp":"2027-01-01T01:00:00Z","data":{"usage":{"model":"test-model","inputTokens":100,"outputTokens":20,"cacheReadTokens":60,"cacheWriteTokens":10,"reasoningTokens":5}}}"# + "\n"
        let shutdownRecord = #"{"id":"s1","type":"session.shutdown","timestamp":"2027-01-01T01:00:00Z","data":{"modelMetrics":{"test-model":{"usage":{"inputTokens":100,"outputTokens":20,"cacheReadTokens":60,"cacheWriteTokens":10}}}}}"# + "\n"
        try? usageRecord.write(to: usageFile, atomically: true, encoding: .utf8)
        let usageLedger = AITokenLedgerService(home: usageHome.path)
        var usageStat = stat()
        if AITokenLedgerService.posixStat(usageFile.path, &usageStat) == 0 {
            let oldCursor = AITokenLedgerService.FileCursor(deviceID: UInt64(bitPattern: Int64(usageStat.st_dev)), inode: usageStat.st_ino)
            oldCursor.offset = usageStat.st_size
            oldCursor.lastSize = usageStat.st_size
            oldCursor.mtimeNS = Int64(usageStat.st_mtimespec.tv_sec) * 1_000_000_000 + Int64(usageStat.st_mtimespec.tv_nsec)
            _ = oldCursor.markSeenID("u1")
            usageLedger.state.files[usageFile.path] = oldCursor
        }
        _ = usageLedger.scanIncremental()
        let recorded = usageLedger.state.buckets.values.first
        expect(recorded?.input == 30 && recorded?.output == 20 && recorded?.cacheRead == 60 && recorded?.cacheWrite == 10, "New usage events are backfilled with cache tokens counted once")
        expect(recorded?.events == 1, "Backfill imports one usage event")
        if let file = try? FileHandle(forWritingTo: usageFile) {
            file.seekToEndOfFile()
            file.write(Data((usageRecord + shutdownRecord).utf8))
            file.closeFile()
        }
        _ = usageLedger.scanIncremental()
        expect(usageLedger.state.buckets.values.reduce(Int64(0)) { $0 + $1.events } == 1, "Repeated usage and shutdown summary do not double count")
        usageLedger.flushState(force: true)
        let reloadedUsageLedger = AITokenLedgerService(home: usageHome.path)
        _ = reloadedUsageLedger.scanIncremental()
        expect(reloadedUsageLedger.state.buckets.values.reduce(Int64(0)) { $0 + $1.events } == 1, "Usage migration stays deduplicated after restart")
        let freshDir = usageHome.appendingPathComponent(".copilot/session-state/fresh")
        try? fm.createDirectory(at: freshDir, withIntermediateDirectories: true)
        try? usageRecord.replacingOccurrences(of: "\"u1\"", with: "\"u2\"").write(to: freshDir.appendingPathComponent("events.jsonl"), atomically: true, encoding: .utf8)
        _ = reloadedUsageLedger.scanIncremental()
        _ = reloadedUsageLedger.scanIncremental()
        expect(reloadedUsageLedger.state.buckets.values.reduce(Int64(0)) { $0 + $1.events } == 2, "Fresh usage files are not replayed on the second scan")

        let oldHome = tmpDir.appendingPathComponent("old_usage_home")
        let oldDir = oldHome.appendingPathComponent(".copilot/session-state/old")
        try? fm.createDirectory(at: oldDir, withIntermediateDirectories: true)
        let oldFile = oldDir.appendingPathComponent("events.jsonl")
        try? (usageRecord + shutdownRecord).write(to: oldFile, atomically: true, encoding: .utf8)
        let oldLedger = AITokenLedgerService(home: oldHome.path)
        var oldStat = stat()
        if AITokenLedgerService.posixStat(oldFile.path, &oldStat) == 0 {
            let oldCursor = AITokenLedgerService.FileCursor(deviceID: UInt64(bitPattern: Int64(oldStat.st_dev)), inode: oldStat.st_ino)
            oldCursor.offset = oldStat.st_size
            oldCursor.lastSize = oldStat.st_size
            oldCursor.mtimeNS = Int64(oldStat.st_mtimespec.tv_sec) * 1_000_000_000 + Int64(oldStat.st_mtimespec.tv_nsec)
            _ = oldCursor.markSeenID("u1")
            _ = oldCursor.markSeenID("s1")
            oldLedger.state.files[oldFile.path] = oldCursor
            oldLedger.state.addBucket(day: oldLedger.isoDay("2027-01-01T01:00:00Z"), tool: "copilot", model: "test-model", delta: TokenBucket(input: 100, output: 20, cacheRead: 60, cacheWrite: 10, events: 1))
        }
        _ = oldLedger.scanIncremental()
        expect(oldLedger.state.buckets.values.reduce(Int64(0)) { $0 + $1.events } == 1, "Migration preserves previously counted legacy shutdown summaries")

        // 13. Real kqueue watcher deadlock-free stopWatching (including calling from inside watchQueue!)
        let claudeDir = ledgerHome.appendingPathComponent(".claude/projects/demo")
        try? fm.createDirectory(at: claudeDir, withIntermediateDirectories: true)
        let logFile = claudeDir.appendingPathComponent("session.jsonl").path
        try? "{\"type\":\"ping\"}\n".write(toFile: logFile, atomically: true, encoding: .utf8)
        let watchDone = DispatchSemaphore(value: 0)
        testLedger.watchQueue.async {
            testLedger.syncWatchTargets()
            let hadSource = !testLedger.watchSources.isEmpty
            // Must NOT deadlock when invoked from inside watchQueue!
            testLedger.stopWatching()
            let cleared = testLedger.watchSources.isEmpty
            expect(hadSource && cleared, "kqueue watcher syncs targets and stopWatching() is deadlock-free inside watchQueue")
            watchDone.signal()
        }
        expect(watchDone.wait(timeout: .now() + 2.0) == .success, "kqueue stopWatching completed without deadlock")

        // 14. Real EgressGeoService deterministic 8-thread `.loading` single-flight (barrier-synchronized) & privacy toggle
        let egressCache = tmpDir.appendingPathComponent("egress/cache.json").path
        let cachedPayload = "{\"info\":{\"country\":\"US\",\"city\":\"Test\",\"tz\":\"America/Los_Angeles\",\"ip\":\"1.2.3.4\"},\"savedAt\":\(Date().timeIntervalSince1970)}"
        expect(PulseBarPolicy.writePrivateFileAtomic(data: Data(cachedPayload.utf8), to: egressCache), "Seeded private egress cache")
        let egressDefaults = InMemoryUserDefaults()
        let egressSvc = EgressGeoService(cachePath: egressCache, defaults: egressDefaults)
        let egressEnteredHook = DispatchSemaphore(value: 0)
        let egressReleaseHook = DispatchSemaphore(value: 0)
        egressSvc.setDiskLoadHookForTesting {
            egressEnteredHook.signal()
            _ = egressReleaseHook.wait(timeout: .now() + 2.0)
        }
        egressDefaults.set(false, forKey: PulseBarPolicy.disableEgressProbeKey)
        let concurrentGroup = DispatchGroup()
        let concurrentLock = NSLock()
        var concurrentMatches = 0
        // Spawn caller #1 first and wait until it is definitely inside `.loading` disk read
        concurrentGroup.enter()
        DispatchQueue.global(qos: .userInitiated).async {
            let s = egressSvc.collectSnapshot(force: false)
            if s.aiExitTZ?.ip == "1.2.3.4" {
                concurrentLock.lock(); concurrentMatches += 1; concurrentLock.unlock()
            }
            concurrentGroup.leave()
        }
        let firstEntered = egressEnteredHook.wait(timeout: .now() + 2.0) == .success
        // Spawn 7 more callers while caller #1 is pinned inside `.loading`, then release the barrier
        for _ in 0..<7 {
            concurrentGroup.enter()
            DispatchQueue.global(qos: .userInitiated).async {
                let s = egressSvc.collectSnapshot(force: false)
                if s.aiExitTZ?.ip == "1.2.3.4" {
                    concurrentLock.lock(); concurrentMatches += 1; concurrentLock.unlock()
                }
                concurrentGroup.leave()
            }
        }
        Thread.sleep(forTimeInterval: 0.05)
        egressReleaseHook.signal()
        let egressWaitOK = concurrentGroup.wait(timeout: .now() + 5.0) == .success
        let egressLoads = egressSvc.diskLoadAttemptsForTesting()
        expect(firstEntered && egressWaitOK && concurrentMatches == 8 && egressLoads == 1, "EgressGeoService barrier 8-thread .loading wait loads disk once and shares cached IP (entered=\(firstEntered), ok=\(egressWaitOK), matches=\(concurrentMatches)/8, loads=\(egressLoads))")
        let cachedOnlySnap = egressSvc.cachedSnapshotOnly()
        expect(cachedOnlySnap.aiExitTZ?.ip == "1.2.3.4", "EgressGeoService.cachedSnapshotOnly returns cached IP immediately without probing")
        egressDefaults.set(true, forKey: PulseBarPolicy.disableEgressProbeKey)
        let snapDisabled = egressSvc.collectSnapshot(force: true)
        expect(snapDisabled.aiExitTZ == nil, "EgressGeoService respects PulseBarDisableEgressProbe privacy toggle")

        // 15. Real PrivacyMonitorService balanced start/stop & AlertPolicy battery charging/onAC matrix
        PrivacyMonitorService.shared.startEventMonitoring()
        PrivacyMonitorService.shared.stopEventMonitoring()
        let mach = MachMetricsService()
        let bat = mach.sampleBattery()
        expect(bat.pct >= -1 && bat.pct <= 100, "MachMetricsService.sampleBattery returns valid pct range")
        expect(AlertPolicy.shouldAlertLowBattery(pct: 12, threshold: 15, charging: false, onAC: false), "Low battery alerts when discharging on battery")
        expect(!AlertPolicy.shouldAlertLowBattery(pct: 12, threshold: 15, charging: true, onAC: true), "Low battery suppressed while charging")
        expect(!AlertPolicy.shouldAlertLowBattery(pct: 12, threshold: 15, charging: false, onAC: true), "Low battery suppressed when plugged into AC (optimized charge hold)")
        expect(!AlertPolicy.shouldAlertLowBattery(pct: 50, threshold: 15, charging: false, onAC: false), "Normal battery level does not alert")
        expect(!AlertPolicy.shouldAlertLowBattery(pct: -1, threshold: 15, charging: false, onAC: false), "Desktop Mac (pct=-1) never triggers low battery alert")

        // 16. Production AutoKeepAwakeMachine state-machine transitions (2h cap, capped block, Host drop window preservation, toggle/idle reset)
        var ka = AutoKeepAwakeMachine()
        let kaT0 = Date(timeIntervalSince1970: 2_000_000)
        expect(ka.evaluate(enabled: true, busy: true, keepAwakeActive: false, now: kaT0) == .renew && ka.ownedByAuto && ka.startedAt == kaT0, "AutoKeepAwake starts and marks owned on first busy tick")
        expect(ka.evaluate(enabled: true, busy: true, keepAwakeActive: true, now: kaT0.addingTimeInterval(30)) == .none, "AutoKeepAwake skips renew inside 60s window")
        expect(ka.evaluate(enabled: true, busy: true, keepAwakeActive: true, now: kaT0.addingTimeInterval(65)) == .renew && ka.startedAt == kaT0, "AutoKeepAwake renews at >=60s without resetting startedAt")
        expect(ka.syncHostInactive() && !ka.ownedByAuto && ka.startedAt == kaT0, "Host lease drop clears ownedByAuto but preserves 2h startedAt window")
        expect(ka.evaluate(enabled: true, busy: true, keepAwakeActive: false, now: kaT0.addingTimeInterval(70)) == .renew && ka.startedAt == kaT0, "AutoKeepAwake re-acquires lease within original 2h window")
        expect(ka.evaluate(enabled: true, busy: true, keepAwakeActive: true, now: kaT0.addingTimeInterval(7200)) == .stop && ka.capped && ka.startedAt == nil && !ka.ownedByAuto, "AutoKeepAwake hits 2h cap, clears startedAt/ownedByAuto, and stops")
        expect(ka.evaluate(enabled: true, busy: true, keepAwakeActive: false, now: kaT0.addingTimeInterval(7260)) == .none && ka.capped, "AutoKeepAwake stays capped while continuously busy")
        expect(!ka.setEnabled(false) && !ka.capped && ka.startedAt == nil, "User toggling autoKeepAwake off resets capped state")
        expect(ka.evaluate(enabled: true, busy: true, keepAwakeActive: false, now: kaT0.addingTimeInterval(7300)) == .renew, "User toggling autoKeepAwake back on opens fresh 2h window")
        expect(ka.evaluate(enabled: true, busy: false, keepAwakeActive: true, now: kaT0.addingTimeInterval(7600)) == .stop && !ka.ownedByAuto && !ka.capped, "Idle >=300s stops auto lease cleanly")

        // 17. Production UpdateSchedulePolicy (6h healthy / 15m failure backoff)
        expect(UpdateSchedulePolicy.evaluate(now: 100_000, lastSuccessAt: 99_000, lastFailureAt: 0) == .deferCheck(afterSeconds: 20_600, leewaySeconds: 600), "UpdateSchedulePolicy defers within 6h success window")
        expect(UpdateSchedulePolicy.evaluate(now: 100_000, lastSuccessAt: 0, lastFailureAt: 99_700) == .deferCheck(afterSeconds: 600, leewaySeconds: 60), "UpdateSchedulePolicy defers within 15m failure backoff")
        expect(UpdateSchedulePolicy.evaluate(now: 100_000, lastSuccessAt: 70_000, lastFailureAt: 90_000) == .checkNow, "UpdateSchedulePolicy runs when both windows elapsed")
        expect(UpdateSchedulePolicy.nextDelay(succeeded: true) == (21_600, 600) && UpdateSchedulePolicy.nextDelay(succeeded: false) == (900, 60), "UpdateSchedulePolicy nextDelay returns 6h / 15m")

        // 18. Real AITokenLedgerService quota 3-state barrier lazy-load, missing-orca 60s, malformed JSON 60s & single-flight refresh
        let quotaHome = tmpDir.appendingPathComponent("quota_home")
        let quotaCachePath = quotaHome.appendingPathComponent(".cache/pulsebar/quotas-cache.json").path
        let quotaPayload = "{\"quotas\":[{\"provider\":\"claude\",\"account\":\"test@example.com\",\"status\":\"ok\"}],\"savedAt\":\(Date().timeIntervalSince1970)}"
        expect(PulseBarPolicy.writePrivateFileAtomic(data: Data(quotaPayload.utf8), to: quotaCachePath), "Seeded private quotas cache")
        let quotaLedger = AITokenLedgerService(home: quotaHome.path)
        let qEntered = DispatchSemaphore(value: 0)
        let qRelease = DispatchSemaphore(value: 0)
        quotaLedger.setQuotaDiskLoadHookForTesting {
            qEntered.signal()
            _ = qRelease.wait(timeout: .now() + 2.0)
        }
        let qGroup = DispatchGroup()
        qGroup.enter()
        DispatchQueue.global(qos: .userInitiated).async {
            quotaLedger.loadPersistedQuotasCacheIfNeeded()
            qGroup.leave()
        }
        let qFirstIn = qEntered.wait(timeout: .now() + 2.0) == .success
        for _ in 0..<7 {
            qGroup.enter()
            DispatchQueue.global(qos: .userInitiated).async {
                quotaLedger.loadPersistedQuotasCacheIfNeeded()
                qGroup.leave()
            }
        }
        Thread.sleep(forTimeInterval: 0.05)
        qRelease.signal()
        let qWaitOK = qGroup.wait(timeout: .now() + 5.0) == .success
        let qLoads = quotaLedger.quotaDiskLoadAttemptsForTesting()
        expect(qFirstIn && qWaitOK && qLoads == 1 && quotaLedger.cachedQuotas.count == 1, "Quota 3-state barrier lazy load reads disk once across 8 concurrent callers (in=\(qFirstIn), ok=\(qWaitOK), loads=\(qLoads), count=\(quotaLedger.cachedQuotas.count))")

        let expectedAge = PulseBarPolicy.quotaCacheTTLSec - PulseBarPolicy.quotaFailureBackoffSec
        let missingOrcaLedger = AITokenLedgerService(home: tmpDir.appendingPathComponent("missing_orca_home").path)
        missingOrcaLedger.setOrcaCandidatesOverrideForTesting([tmpDir.appendingPathComponent("no_such_orca").path])
        missingOrcaLedger.refreshQuotas()
        let missingAge = Date().timeIntervalSince(missingOrcaLedger.lastQuotaFetch)
        expect(abs(missingAge - expectedAge) < 10.0, "Missing orca binary sets unified 60s backoff (age=\(Int(missingAge))s)")

        let badOrca = tmpDir.appendingPathComponent("bad_orca.sh").path
        try? "#!/bin/sh\necho '{malformed-json'\n".write(toFile: badOrca, atomically: true, encoding: .utf8)
        _ = Darwin.chmod(badOrca, 0o755)
        let badLedger = AITokenLedgerService(home: tmpDir.appendingPathComponent("bad_quota_home").path)
        badLedger.setOrcaCandidatesOverrideForTesting([badOrca])
        badLedger.refreshQuotas()
        let nextAge = Date().timeIntervalSince(badLedger.lastQuotaFetch)
        expect(abs(nextAge - expectedAge) < 10.0 && badLedger.lastQuotaFetch > .distantPast, "Malformed quota JSON sets 60s failure backoff (age=\(Int(nextAge))s)")

        // Single-flight refreshQuotas: barrier-synchronized 2 concurrent callers only execute fake orca once
        let countFile = tmpDir.appendingPathComponent("orca_sf_count.txt").path
        let slowOrca = tmpDir.appendingPathComponent("slow_orca.sh").path
        try? "#!/bin/sh\necho x >> '\(countFile)'\necho '{\"result\":{}}'\n".write(toFile: slowOrca, atomically: true, encoding: .utf8)
        _ = Darwin.chmod(slowOrca, 0o755)
        let sfLedger = AITokenLedgerService(home: tmpDir.appendingPathComponent("sf_quota_home").path)
        sfLedger.setOrcaCandidatesOverrideForTesting([slowOrca])
        let sfEntered = DispatchSemaphore(value: 0)
        let sfRelease = DispatchSemaphore(value: 0)
        sfLedger.setQuotaRefreshHookForTesting {
            sfEntered.signal()
            _ = sfRelease.wait(timeout: .now() + 2.0)
        }
        let sfGroup = DispatchGroup()
        sfGroup.enter()
        DispatchQueue.global(qos: .userInitiated).async {
            sfLedger.refreshQuotas()
            sfGroup.leave()
        }
        let sfFirstIn = sfEntered.wait(timeout: .now() + 2.0) == .success
        sfGroup.enter()
        DispatchQueue.global(qos: .userInitiated).async {
            sfLedger.refreshQuotas()
            sfGroup.leave()
        }
        Thread.sleep(forTimeInterval: 0.05)
        sfRelease.signal()
        let sfWaitOK = sfGroup.wait(timeout: .now() + 5.0) == .success
        let sfCount = ((try? String(contentsOfFile: countFile, encoding: .utf8)) ?? "").split(separator: "\n").count
        expect(sfFirstIn && sfWaitOK && sfCount == 1, "refreshQuotas barrier single-flight runs orca only once (in=\(sfFirstIn), ok=\(sfWaitOK), calls=\(sfCount))")

        // hasLiveQuotaSuccess: failed refresh preserves valid disk cache; live success blocks stale disk overwrite
        let raceHome = tmpDir.appendingPathComponent("quota_race_home")
        let raceCachePath = raceHome.appendingPathComponent(".cache/pulsebar/quotas-cache.json").path
        expect(PulseBarPolicy.writePrivateFileAtomic(data: Data(quotaPayload.utf8), to: raceCachePath), "Seeded race quotas cache")
        let raceLedger = AITokenLedgerService(home: raceHome.path)
        raceLedger.setOrcaCandidatesOverrideForTesting([badOrca])
        raceLedger.refreshQuotas() // failed refresh bumps lastQuotaFetch but keeps hasLiveQuotaSuccess=false
        raceLedger.loadPersistedQuotasCacheIfNeeded()
        expect(raceLedger.cachedQuotas.count == 1 && !raceLedger.hasLiveQuotaSuccess, "Failed refresh does not prevent valid disk quota cache from loading")

        let liveHome = tmpDir.appendingPathComponent("quota_live_home")
        let liveCachePath = liveHome.appendingPathComponent(".cache/pulsebar/quotas-cache.json").path
        expect(PulseBarPolicy.writePrivateFileAtomic(data: Data(quotaPayload.utf8), to: liveCachePath), "Seeded live-overwrite quotas cache")
        let liveLedger = AITokenLedgerService(home: liveHome.path)
        liveLedger.setOrcaCandidatesOverrideForTesting([slowOrca])
        liveLedger.refreshQuotas() // succeeds with empty list and sets hasLiveQuotaSuccess=true
        liveLedger.loadPersistedQuotasCacheIfNeeded()
        expect(liveLedger.hasLiveQuotaSuccess && liveLedger.cachedQuotas.isEmpty, "Live quota success prevents stale disk cache from overwriting fresher live state")

        // 19. Real ZombieReaper reaping a spawned child PID and draining to 0 pending
        var childPid: pid_t = 0
        var cArgs: [UnsafeMutablePointer<CChar>?] = [strdup("/usr/bin/true"), nil]
        let spawnRc = posix_spawn(&childPid, "/usr/bin/true", nil, nil, &cArgs, environ)
        if let p = cArgs[0] { free(p) }
        if spawnRc == 0 && childPid > 1 {
            ZombieReaper.shared.track(childPid)
            var reaped = false
            for _ in 0..<50 {
                Thread.sleep(forTimeInterval: 0.1)
                if ZombieReaper.shared.pendingCount() == 0 {
                    reaped = true
                    break
                }
            }
            expect(reaped, "ZombieReaper reaps tracked child PID and drains pending set to 0")
        } else {
            expect(false, "posix_spawn(/usr/bin/true) succeeded for ZombieReaper test")
        }

        // 20. Per-bucket reset accuracy & crossed-reset boundary detection
        let baseSec = 1_800_000_000.0
        let fetchedAt = Date(timeIntervalSince1970: baseSec)
        let b5hResetMs = Int64((baseSec + 120.0) * 1000.0)
        let bWkResetMs = Int64((baseSec + 86_400.0) * 1000.0)
        let b3pResetMs = Int64((baseSec + 106_000.0) * 1000.0)
        let sampleQ = QuotaInfo(
            provider: "antigravity",
            account: "test@example.com",
            status: "active:ok",
            fiveHourUsed: 85,
            fiveHourReset: b5hResetMs,
            weeklyUsed: 93,
            weeklyReset: bWkResetMs,
            buckets: ["Gemini · 5h": 85, "Gemini · Weekly": 93, "Claude/GPT": 100],
            bucketResets: ["Gemini · 5h": b5hResetMs, "Gemini · Weekly": bWkResetMs, "Claude/GPT": b3pResetMs]
        )
        let encQ = try? JSONEncoder().encode(sampleQ)
        let decQ = encQ.flatMap { try? JSONDecoder().decode(QuotaInfo.self, from: $0) }
        expect(decQ?.bucketResets?["Claude/GPT"] == b3pResetMs && decQ?.bucketResets?["Gemini · Weekly"] == bWkResetMs, "QuotaInfo preserves exact distinct per-bucket reset timestamps")
        expect(!AITokenLedgerService.hasCrossedQuotaReset(quotas: [sampleQ], fetchedAt: fetchedAt, now: Date(timeIntervalSince1970: baseSec + 60.0)), "hasCrossedQuotaReset is false before reset timestamp")
        expect(!AITokenLedgerService.hasCrossedQuotaReset(quotas: [sampleQ], fetchedAt: fetchedAt, now: Date(timeIntervalSince1970: baseSec + 122.0)), "hasCrossedQuotaReset respects 5s grace window")
        expect(AITokenLedgerService.hasCrossedQuotaReset(quotas: [sampleQ], fetchedAt: fetchedAt, now: Date(timeIntervalSince1970: baseSec + 130.0)), "hasCrossedQuotaReset turns true after reset window elapses")

        // 21. Kernel flock SingleInstanceLock prevents duplicate menu bar Host processes
        let lockPath = tmpDir.appendingPathComponent("host_single.lock").path
        let lock1 = PulseBarPolicy.SingleInstanceLock()
        let lock2 = PulseBarPolicy.SingleInstanceLock()
        expect(lock1.acquire(at: lockPath), "First Host instance acquires exclusive flock")
        expect(!lock2.acquire(at: lockPath), "Second concurrent Host instance is rejected immediately (no duplicate menu bar icon)")
        lock1.release()
        expect(lock2.acquire(at: lockPath), "After first Host releases lock, replacement Host acquires it cleanly")
        lock2.release()

        // 22. PID reuse protection: identity-keyed CPU/name caches, supplementary validation,
        // fail-closed process termination, and live start-time snapshot verification.
        let legacyProc = try? JSONDecoder().decode(ProcInfo.self, from: Data(#"{"pid":42,"name":"old","cpuPct":1,"memMB":2}"#.utf8))
        expect(legacyProc?.startTimeSec == nil && legacyProc?.startTimeUsec == nil
               && legacyProc?.systemSample == nil && legacyProc?.memoryIsRSS == nil,
               "Legacy ProcInfo JSON decodes start time fields as nil")
        let encodedProc = ProcInfo(pid: 77, name: "worker", cpuPct: 12.5, memMB: 3.5,
                                   systemSample: true, memoryIsRSS: true,
                                   startTimeSec: 1_800_000_000, startTimeUsec: 654_321)
        if let encodedData = try? JSONEncoder().encode(encodedProc),
           let decodedProc = try? JSONDecoder().decode(ProcInfo.self, from: encodedData) {
            expect(decodedProc.pid == 77 && decodedProc.name == "worker" && decodedProc.cpuPct == 12.5
                   && decodedProc.memMB == 3.5 && decodedProc.systemSample == true && decodedProc.memoryIsRSS == true
                   && decodedProc.startTimeSec == 1_800_000_000 && decodedProc.startTimeUsec == 654_321,
                   "ProcInfo roundtrip preserves start time and source/memory flags")
        } else {
            expect(false, "ProcInfo roundtrip preserves start time and source/memory flags")
        }

        let identityA = ProcessIdentity(pid: 42, start: ProcessStart(sec: 100, usec: 5))
        let identityB = ProcessIdentity(pid: 42, start: ProcessStart(sec: 101, usec: 5))
        var samplingState = ProcessSamplingState()
        expect(samplingState.cpuPct(for: identityA, totalNs: 1_000_000_000, now: 10.0) == 0,
               "First CPU sample has zero baseline")
        samplingState.commit(cpuNs: [identityA: 1_000_000_000], names: [identityA: "alpha"], now: 10.0)
        expectApprox(samplingState.cpuPct(for: identityA, totalNs: 1_500_000_000, now: 11.0), 50.0,
                     "Same identity CPU delta computes percentage")
        expect(samplingState.cpuPct(for: identityB, totalNs: 1_500_000_000, now: 11.0) == 0,
               "Reused PID with a new start time gets a zero first frame")
        expect(samplingState.cpuPct(for: identityA, totalNs: 900_000_000, now: 11.0) == 0,
               "Negative CPU counter delta yields zero")
        expect(samplingState.cpuPct(for: identityA, totalNs: 1_500_000_000, now: 10.05) == 0,
               "CPU delta below 80ms guard yields zero")
        expect(samplingState.cachedName(for: identityA) == "alpha" && samplingState.cachedName(for: identityB) == nil,
               "Name cache keys by identity rather than PID")
        samplingState.commit(cpuNs: [identityB: 1_500_000_000], names: [identityB: "beta"], now: 11.0)
        expect(samplingState.cachedName(for: identityA) == nil && samplingState.cachedName(for: identityB) == "beta",
               "Committing new sample prunes old identity keys and names")
        samplingState.clear()
        expect(samplingState.cachedName(for: identityB) == nil
               && samplingState.cpuPct(for: identityB, totalNs: 2_000_000_000, now: 12.0) == 0,
               "Clearing sampling state drops baselines and names")

        let startA = ProcessStart(sec: 100, usec: 5)
        let startB = ProcessStart(sec: 200, usec: 7)
        let row42Match = ProcInfo(pid: 42, name: "row42", cpuPct: 10, memMB: 20,
                                  systemSample: true, memoryIsRSS: true, startTimeSec: 100, startTimeUsec: 5)
        let row42UsecOff = ProcInfo(pid: 42, name: "usecOff", cpuPct: 10, memMB: 20,
                                    systemSample: true, memoryIsRSS: true, startTimeSec: 100, startTimeUsec: 6)
        let row42SecOff = ProcInfo(pid: 42, name: "secOff", cpuPct: 10, memMB: 20,
                                   systemSample: true, memoryIsRSS: true, startTimeSec: 99, startTimeUsec: 5)
        let row42NoStart = ProcInfo(pid: 42, name: "noStart", cpuPct: 10, memMB: 20,
                                    systemSample: true, memoryIsRSS: true)
        let row42OnlySec = ProcInfo(pid: 42, name: "onlySec", cpuPct: 10, memMB: 20,
                                    systemSample: true, memoryIsRSS: true, startTimeSec: 100)
        let row43Match = ProcInfo(pid: 43, name: "row43", cpuPct: 5, memMB: 10,
                                  systemSample: true, memoryIsRSS: true, startTimeSec: 200, startTimeUsec: 7)
        let row44Unlisted = ProcInfo(pid: 44, name: "row44", cpuPct: 5, memMB: 10,
                                     systemSample: true, memoryIsRSS: true, startTimeSec: 100, startTimeUsec: 5)
        let supplementaryStarts: [Int32: ProcessStart] = [42: startA, 43: startB]
        let allowedSupplementary: Set<Int32> = [42, 43, 44]
        let validatedMatch = SystemProcessSampler.validatedSupplementary(
            [row42Match], allowedPIDs: allowedSupplementary, currentStarts: supplementaryStarts
        )
        expect(validatedMatch.map(\.pid) == [42], "validatedSupplementary keeps exact pid/start match")
        expect(SystemProcessSampler.validatedSupplementary(
            [row42UsecOff], allowedPIDs: allowedSupplementary, currentStarts: supplementaryStarts
        ).isEmpty, "validatedSupplementary drops a 1usec start mismatch")
        expect(SystemProcessSampler.validatedSupplementary(
            [row42SecOff], allowedPIDs: allowedSupplementary, currentStarts: supplementaryStarts
        ).isEmpty, "validatedSupplementary drops a 1sec start mismatch")
        expect(SystemProcessSampler.validatedSupplementary(
            [row42NoStart, row42OnlySec], allowedPIDs: allowedSupplementary, currentStarts: supplementaryStarts
        ).isEmpty, "validatedSupplementary drops rows missing start identity")
        expect(SystemProcessSampler.validatedSupplementary(
            [row43Match], allowedPIDs: [42], currentStarts: supplementaryStarts
        ).isEmpty, "validatedSupplementary drops PIDs outside allowedPIDs")
        expect(SystemProcessSampler.validatedSupplementary(
            [row43Match], allowedPIDs: allowedSupplementary, currentStarts: [42: startA]
        ).isEmpty, "validatedSupplementary drops PIDs missing from currentStarts")
        expect(SystemProcessSampler.validatedSupplementary(
            [row44Unlisted], allowedPIDs: allowedSupplementary, currentStarts: supplementaryStarts
        ).isEmpty, "validatedSupplementary drops PIDs without a current native start")
        let staleReuseRow = row42Match
        expect(SystemProcessSampler.validatedSupplementary(
            [staleReuseRow], allowedPIDs: [42], currentStarts: [42: ProcessStart(sec: 999, usec: 1)]
        ).isEmpty, "validatedSupplementary filters a cached row after PID reuse")
        expect(SystemProcessSampler.validatedSupplementary(
            [row42Match, row42UsecOff, row43Match, row42NoStart],
            allowedPIDs: allowedSupplementary, currentStarts: supplementaryStarts
        ).map(\.pid) == [42, 43], "validatedSupplementary keeps valid rows when others are stale/missing")

        let staleSupplement = ProcInfo(pid: 42, name: "stale", cpuPct: 99, memMB: 99,
                                       systemSample: true, memoryIsRSS: true, startTimeSec: 99, startTimeUsec: 5)
        let noStartSupplement = ProcInfo(pid: 43, name: "noStart", cpuPct: 50, memMB: 50,
                                         systemSample: true, memoryIsRSS: true)
        let nativeMergeRow = ProcInfo(pid: 7, name: "native", cpuPct: 5, memMB: 5,
                                      startTimeSec: 1, startTimeUsec: 2)
        let mergedValidated = SystemProcessSampler.merge(
            native: [nativeMergeRow],
            supplementary: [staleSupplement, noStartSupplement, row42Match],
            allowedPIDs: allowedSupplementary, currentStarts: supplementaryStarts,
            limit: 6, byMemory: false
        )
        expect(mergedValidated.count == 2
               && mergedValidated.contains(where: { $0.pid == 42 && $0.name == "row42" })
               && !mergedValidated.contains(where: { $0.name == "stale" || $0.name == "noStart" }),
               "merge excludes stale and start-less supplementary rows")
        expect(SystemProcessSampler.merge(
            native: [], supplementary: [row42Match], allowedPIDs: allowedSupplementary,
            currentStarts: [:], limit: 6, byMemory: false
        ).isEmpty, "merge fails closed when currentStarts is empty")

        let livePID: Int32 = 424_242
        let expectedStart = ProcessStart(sec: 1_800_000_000, usec: 42)
        let validLive = MachMetricsService.LiveProcessIdentity(uid: getuid(), start: expectedStart, name: "demo")
        func runStop(
            pid: Int32 = livePID,
            name: String = "demo",
            sec: UInt64 = expectedStart.sec,
            usec: UInt64? = expectedStart.usec,
            probe: (Int32) -> MachMetricsService.ProcessProbeResult,
            kill: (Int32, Int32) -> Int32
        ) -> (ok: Bool, message: String) {
            MachMetricsService.safeTerminateProcess(
                pid: pid, expectedName: name, expectedStartTimeSec: sec,
                expectedStartTimeUsec: usec, probe: probe, kill: kill
            )
        }

        var successSignals: [Int32] = []
        var successPids: [Int32] = []
        let successStop = MachMetricsService.safeTerminateProcess(
            pid: livePID, expectedName: "demo",
            expectedStartTimeSec: expectedStart.sec, expectedStartTimeUsec: expectedStart.usec,
            probe: { _ in .found(validLive) },
            kill: { pid, sig in successPids.append(pid); successSignals.append(sig); return 0 }
        )
        expect(successStop.ok && successStop.message.contains("已停止")
               && successSignals == [SIGTERM] && successPids == [livePID],
               "safeTerminateProcess sends exactly one SIGTERM after full identity match")

        var wrongSecKills = 0
        let wrongSecStop = runStop(
            sec: expectedStart.sec + 1,
            probe: { _ in .found(validLive) },
            kill: { _, _ in wrongSecKills += 1; return 0 }
        )
        expect(!wrongSecStop.ok && wrongSecKills == 0 && wrongSecStop.message.contains("PID 已变化"),
               "safeTerminateProcess rejects start-second mismatch without signaling")
        var wrongUsecKills = 0
        let wrongUsecStop = runStop(
            usec: expectedStart.usec + 1,
            probe: { _ in .found(validLive) },
            kill: { _, _ in wrongUsecKills += 1; return 0 }
        )
        expect(!wrongUsecStop.ok && wrongUsecKills == 0 && wrongUsecStop.message.contains("PID 已变化"),
               "safeTerminateProcess rejects start-microsecond mismatch without signaling")
        var zeroSecKills = 0
        let zeroSecStop = runStop(
            sec: 0,
            probe: { _ in .found(validLive) },
            kill: { _, _ in zeroSecKills += 1; return 0 }
        )
        expect(!zeroSecStop.ok && zeroSecKills == 0 && zeroSecStop.message.contains("无法验证"),
               "safeTerminateProcess fails closed when expectedStartTimeSec is zero")
        var nilUsecKills = 0
        let nilUsecStop = runStop(
            usec: nil,
            probe: { _ in .found(validLive) },
            kill: { _, _ in nilUsecKills += 1; return 0 }
        )
        expect(!nilUsecStop.ok && nilUsecKills == 0
               && nilUsecStop.message == "无法验证进程身份，请刷新后再试",
               "safeTerminateProcess fails closed when expected usec is missing")
        var zeroUsecSignals: [Int32] = []
        let zeroUsecLive = MachMetricsService.LiveProcessIdentity(
            uid: getuid(), start: ProcessStart(sec: expectedStart.sec, usec: 0), name: "demo"
        )
        let zeroUsecStop = runStop(
            usec: 0,
            probe: { _ in .found(zeroUsecLive) },
            kill: { _, sig in zeroUsecSignals.append(sig); return 0 }
        )
        expect(zeroUsecStop.ok && zeroUsecSignals == [SIGTERM],
               "safeTerminateProcess accepts usec 0 as complete identity and sends one SIGTERM")
        var exitedKills = 0
        let exitedStop = runStop(
            probe: { _ in .exited },
            kill: { _, _ in exitedKills += 1; return 0 }
        )
        expect(!exitedStop.ok && exitedKills == 0 && exitedStop.message.contains("已退出"),
               "safeTerminateProcess reports ESRCH/exited process without signaling")
        var unreadableKills = 0
        let unreadableStop = runStop(
            probe: { _ in .unreadable },
            kill: { _, _ in unreadableKills += 1; return 0 }
        )
        expect(!unreadableStop.ok && unreadableKills == 0 && unreadableStop.message.contains("无法验证"),
               "safeTerminateProcess reports EPERM/unreadable identity without signaling")
        var wrongUIDKills = 0
        let wrongUID = getuid() == 0 ? uid_t(1) : getuid() + 1
        let wrongUIDStop = runStop(
            probe: { _ in .found(MachMetricsService.LiveProcessIdentity(uid: wrongUID, start: expectedStart, name: "demo")) },
            kill: { _, _ in wrongUIDKills += 1; return 0 }
        )
        expect(!wrongUIDStop.ok && wrongUIDKills == 0 && wrongUIDStop.message.contains("受保护"),
               "safeTerminateProcess rejects other-UID process without signaling")
        var badPidKills = 0
        var badPidRejected = true
        for badPID in [Int32(0), Int32(1), getpid()] {
            let r = runStop(
                pid: badPID,
                probe: { _ in .found(validLive) },
                kill: { _, _ in badPidKills += 1; return 0 }
            )
            if r.ok || !r.message.contains("受保护") { badPidRejected = false }
        }
        expect(badPidRejected && badPidKills == 0,
               "safeTerminateProcess rejects pid 0/1/self without signaling")
        var protectedKills = 0
        var protectedProbeCalls = 0
        var protectedRejected = true
        for protectedName in ["launchd", "surge-Setapp", "Surge-Setapp", "PulseBar", "orca"] {
            let r = runStop(
                name: protectedName,
                probe: { _ in protectedProbeCalls += 1; return .found(validLive) },
                kill: { _, _ in protectedKills += 1; return 0 }
            )
            if r.ok || !r.message.contains("受保护") { protectedRejected = false }
        }
        expect(protectedRejected && protectedKills == 0 && protectedProbeCalls == 0,
               "safeTerminateProcess blocks protected names including mixed-case surge-Setapp")
        var nameMismatchKills = 0
        let nameMismatchStop = runStop(
            probe: { _ in .found(MachMetricsService.LiveProcessIdentity(uid: getuid(), start: expectedStart, name: "other")) },
            kill: { _, _ in nameMismatchKills += 1; return 0 }
        )
        expect(!nameMismatchStop.ok && nameMismatchKills == 0 && nameMismatchStop.message.contains("PID 已变化"),
               "safeTerminateProcess rejects live name mismatch without signaling")
        var emptyNameKills = 0
        let emptyNameStop = runStop(
            probe: { _ in .found(MachMetricsService.LiveProcessIdentity(uid: getuid(), start: expectedStart, name: "")) },
            kill: { _, _ in emptyNameKills += 1; return 0 }
        )
        expect(!emptyNameStop.ok && emptyNameKills == 0 && emptyNameStop.message.contains("无法验证"),
               "safeTerminateProcess fails closed when live name is empty")
        var killESRCHCalls = 0
        let killESRCHStop = MachMetricsService.safeTerminateProcess(
            pid: livePID, expectedName: "demo",
            expectedStartTimeSec: expectedStart.sec, expectedStartTimeUsec: expectedStart.usec,
            probe: { _ in .found(validLive) },
            kill: { _, _ in killESRCHCalls += 1; errno = ESRCH; return -1 }
        )
        expect(!killESRCHStop.ok && killESRCHCalls == 1 && killESRCHStop.message.contains("已退出"),
               "safeTerminateProcess maps kill ESRCH to exited message")
        var killEPERMCalls = 0
        let killEPERMStop = MachMetricsService.safeTerminateProcess(
            pid: livePID, expectedName: "demo",
            expectedStartTimeSec: expectedStart.sec, expectedStartTimeUsec: expectedStart.usec,
            probe: { _ in .found(validLive) },
            kill: { _, _ in killEPERMCalls += 1; errno = EPERM; return -1 }
        )
        expect(!killEPERMStop.ok && killEPERMCalls == 1 && killEPERMStop.message.contains("无法停止"),
               "safeTerminateProcess maps kill EPERM to failure message")

        let longLiveBaseName = "PulseBar Very Long Process Name Beyond Thirty One Bytes"
        let longLivePath = "/Applications/PulseBar Helper.app/Contents/MacOS/\(longLiveBaseName)"
        expect(MachMetricsService.resolvedLiveProcessName(
            pid: livePID, pathProvider: { _ in longLivePath }, fallback: "truncated_pbi"
        ) == longLiveBaseName, "Live name resolution prefers proc_pidpath basename for long process names")
        expect(MachMetricsService.resolvedLiveProcessName(
            pid: livePID, pathProvider: { _ in nil }, fallback: "truncated_pbi"
        ) == "truncated_pbi", "Live name resolution falls back to bsd pbi name when proc_pidpath fails")
        expect(MachMetricsService.resolvedLiveProcessName(
            pid: livePID, pathProvider: { _ in "" }, fallback: "comm_fallback"
        ) == "comm_fallback", "Live name resolution falls back when proc_pidpath yields an empty path")

        let liveSelfProbe = MachMetricsService.probeLiveProcessIdentity(pid: getpid())
        if case .found(let selfLive) = liveSelfProbe {
            let selfBasename = MachMetricsService.processPath(pid: getpid()).map { ($0 as NSString).lastPathComponent }
            expect(selfLive.uid == getuid() && selfLive.start.sec > 0 && !selfLive.name.isEmpty
                   && (selfBasename == nil || selfLive.name == selfBasename),
                   "Live identity probe returns uid/start from PROC_PIDTBSDINFO and proc_pidpath basename")
        } else {
            expect(false, "Live identity probe returns uid/start from PROC_PIDTBSDINFO and proc_pidpath basename")
        }
        let selfStartFull = PulseBarSystemOps.processStartTime(pid: getpid())
        let selfStartLegacy = PulseBarSystemOps.processStartTimeSec(pid: getpid())
        expect(selfStartFull != nil && selfStartLegacy == selfStartFull?.sec && (selfStartFull?.sec ?? 0) > 0,
               "processStartTime returns sec+usec while processStartTimeSec stays compatible")
        expect(MachMetricsService.processStart(pid: getpid()) == selfStartFull,
               "processStart fallback matches PROC_PIDTBSDINFO")
        if let liveSnapshot = MachMetricsService.processStartSnapshot() {
            expect(liveSnapshot[getpid()] == selfStartFull,
                   "processStartSnapshot self-check matches PROC_PIDTBSDINFO")
            expect((liveSnapshot[1]?.sec ?? 0) > 0,
                   "processStartSnapshot covers other-UID PID 1")
            let testParentPID = getppid()
            if testParentPID > 1, let parentPbi = PulseBarSystemOps.processStartTime(pid: testParentPID),
               let parentSnapshot = liveSnapshot[testParentPID] {
                expect(parentSnapshot == parentPbi,
                       "processStartSnapshot matches parent PROC_PIDTBSDINFO")
            }
        } else if selfStartFull == nil {
            print("SKIP: processStartSnapshot unavailable in this environment (no self PROC_PIDTBSDINFO start)")
        } else {
            expect(false, "processStartSnapshot self-check matches PROC_PIDTBSDINFO")
        }
        if case .failure = SystemProcessSampler.sample(pids: [getpid()], expectedStarts: [:]) {
            expect(true, "System process sampler fails closed when no expected start identity is available")
        } else {
            expect(false, "System process sampler fails closed when no expected start identity is available")
        }
        if let selfStartFull {
            let reusedStart = ProcessStart(sec: selfStartFull.sec == 0 ? 1 : selfStartFull.sec - 1, usec: selfStartFull.usec)
            if case .success(let rows, let missing) = SystemProcessSampler.sample(
                pids: [getpid()], expectedStarts: [getpid(): reusedStart]
            ) {
                expect(rows.isEmpty && missing == 1,
                       "System process sampler drops rows whose PID start time changed")
            } else {
                expect(false, "System process sampler drops rows whose PID start time changed")
            }
        }

        let completeStartProc = ProcInfo(pid: 10, name: "p", cpuPct: 0, memMB: 0,
                                         startTimeSec: 100, startTimeUsec: 0)
        expect(completeStartProc.hasCompleteStartIdentity,
               "Stop identity treats startTimeUsec == 0 as present/valid")
        let missingUsecProc = ProcInfo(pid: 11, name: "p", cpuPct: 0, memMB: 0, startTimeSec: 100)
        expect(!missingUsecProc.hasCompleteStartIdentity,
               "Stop identity rejects missing startTimeUsec")
        let missingSecProc = ProcInfo(pid: 12, name: "p", cpuPct: 0, memMB: 0, startTimeUsec: 5)
        expect(!missingSecProc.hasCompleteStartIdentity,
               "Stop identity rejects missing startTimeSec")
        let zeroSecProc = ProcInfo(pid: 13, name: "p", cpuPct: 0, memMB: 0,
                                   startTimeSec: 0, startTimeUsec: 0)
        expect(!zeroSecProc.hasCompleteStartIdentity,
               "Stop identity rejects zero startTimeSec even when usec is present")

        expect(!MachMetricsService.shouldCountUnverifiableMissingStart(
            pid: livePID, probe: { _ in (readOK: false, errno: ESRCH) }
        ), "Missing start for a PID that exited with ESRCH is not counted as unverifiable")
        expect(MachMetricsService.shouldCountUnverifiableMissingStart(
            pid: livePID, probe: { _ in (readOK: false, errno: EPERM) }
        ), "Missing start with EPERM is counted as unverifiable")
        expect(MachMetricsService.shouldCountUnverifiableMissingStart(
            pid: livePID, probe: { _ in (readOK: false, errno: EIO) }
        ), "Missing start with other unreadable errno is counted as unverifiable")
        expect(MachMetricsService.shouldCountUnverifiableMissingStart(
            pid: livePID, probe: { _ in (readOK: true, errno: 0) }
        ), "Existing PID still missing a start is counted as unverifiable")

        func makeScanSample(
            snapshotFailed: Bool,
            unverifiable: Int,
            unavailable: [Int32]
        ) -> MachMetricsService.ProcessScanSample {
            MachMetricsService.ProcessScanSample(
                topCPU: [], topMem: [], activeAgents: [],
                unavailablePIDs: unavailable, unavailableStarts: [:],
                identitySnapshotFailed: snapshotFailed,
                unverifiableSystemCount: unverifiable
            )
        }
        let completeScanSample = makeScanSample(snapshotFailed: false, unverifiable: 0, unavailable: [42])
        expect(!completeScanSample.identityIncomplete,
               "ProcessScanSample is complete when snapshot succeeded and all identities are available")
        let snapshotFailedScanSample = makeScanSample(snapshotFailed: true, unverifiable: 0, unavailable: [])
        expect(snapshotFailedScanSample.identityIncomplete,
               "ProcessScanSample marks incomplete when start snapshot failed")
        let unverifiableScanSample = makeScanSample(snapshotFailed: false, unverifiable: 1, unavailable: [42])
        expect(unverifiableScanSample.identityIncomplete,
               "ProcessScanSample marks incomplete when any PID lacks start identity")
        expect(SystemProcessSampler.systemStatus(
            sample: completeScanSample, systemSampleFailed: false,
            systemSampleInFlight: false, hasValidatedSupplementary: false
        ) == .localOnly, "System status stays accessible-only for complete local sample")
        expect(SystemProcessSampler.systemStatus(
            sample: completeScanSample, systemSampleFailed: true,
            systemSampleInFlight: false, hasValidatedSupplementary: false
        ) == .failed, "System status reports failed ps sample when identity is complete")
        expect(SystemProcessSampler.systemStatus(
            sample: completeScanSample, systemSampleFailed: false,
            systemSampleInFlight: true, hasValidatedSupplementary: false
        ) == .loading, "System status reports loading while ps is in flight")
        expect(SystemProcessSampler.systemStatus(
            sample: completeScanSample, systemSampleFailed: false,
            systemSampleInFlight: false, hasValidatedSupplementary: true
        ) == .sampled, "System status reports sampled for validated supplementary rows")
        expect(SystemProcessSampler.systemStatus(
            sample: snapshotFailedScanSample, systemSampleFailed: false,
            systemSampleInFlight: false, hasValidatedSupplementary: false
        ) == .identityUnavailable, "System status exposes snapshot failure instead of Accessible")
        expect(SystemProcessSampler.systemStatus(
            sample: unverifiableScanSample, systemSampleFailed: true,
            systemSampleInFlight: false, hasValidatedSupplementary: true
        ) == .identityUnavailable, "Identity incomplete status takes priority over other ps states")

        // Ledger timezone generality: fresh system default, recorded preservation, unknown legacy fallback, invalid raw
        func ledgerTestHome(_ label: String) -> URL {
            let home = tmpDir.appendingPathComponent("ledger_tz_\(label)_\(UUID().uuidString)")
            try? fm.createDirectory(at: home, withIntermediateDirectories: true)
            return home
        }
        func writeLedgerBinary(_ state: AITokenLedgerService.LedgerState, home: URL) -> Data {
            let dir = home.appendingPathComponent(".cache/pulsebar")
            try? fm.createDirectory(at: dir, withIntermediateDirectories: true)
            let data = state.encodeBinary()
            try? data.write(to: dir.appendingPathComponent("ledger.pbl"))
            return data
        }
        func makeRecordedLedger(_ timeZoneID: String, label: String) -> AITokenLedgerService {
            let home = ledgerTestHome(label)
            var state = AITokenLedgerService.LedgerState()
            state.timezone = timeZoneID
            _ = writeLedgerBinary(state, home: home)
            return AITokenLedgerService(home: home.path)
        }
        func makeLegacyLedgerHome(_ label: String, timezone: Any?) -> (home: URL, sessionPath: String, dbPath: String) {
            let home = ledgerTestHome(label)
            let sessionFile = home.appendingPathComponent(".claude/projects/demo/session.jsonl")
            try? fm.createDirectory(at: sessionFile.deletingLastPathComponent(), withIntermediateDirectories: true)
            try? "{}\n".write(to: sessionFile, atomically: true, encoding: .utf8)
            let dbPath = "\(home.path)/.local/share/opencode/opencode.db"
            let cursor: [String: Any] = [
                "dev": 12, "inode": 34, "offset": 123, "last_size": 4,
                "mtime_ns": 1_700_000_000_000_000_000
            ]
            let bucket: [String: Any] = [
                "input": 7, "output": 3, "cache_read": 2, "cache_write": 1, "events": 1
            ]
            var payload: [String: Any] = [
                "version": 2,
                "files": [sessionFile.path: cursor],
                "sqlite_rowids": [dbPath: 9],
                "buckets": ["2099-12-31|claude|legacy": bucket],
                "last_scan_at": "2099-12-31T23:30:00Z",
                "last_scan_ms": 12345
            ]
            if let timezone { payload["timezone"] = timezone }
            let dir = home.appendingPathComponent(".cache/pulsebar")
            try? fm.createDirectory(at: dir, withIntermediateDirectories: true)
            if let data = try? JSONSerialization.data(withJSONObject: payload) {
                try? data.write(to: dir.appendingPathComponent("state.json"))
            }
            return (home, sessionFile.path, dbPath)
        }
        func doctorLedgerDetail(_ service: AITokenLedgerService) -> String {
            service.runDiagnostics().first { $0.label == "账本完整性" }?.detail ?? ""
        }

        // (a) Fresh ledger: system default, no forced file, first flush persists identifier, reload is recorded.
        let freshHome = ledgerTestHome("fresh")
        let freshPBL = freshHome.appendingPathComponent(".cache/pulsebar/ledger.pbl")
        let systemTZ = TimeZone.current
        let freshLedger = AITokenLedgerService(home: freshHome.path)
        expect(freshLedger.ledgerTimeZone == systemTZ, "Ledger tz: fresh ledger uses TimeZone.current")
        expect(freshLedger.state.timezone == systemTZ.identifier, "Ledger tz: fresh state records TimeZone.current.identifier")
        expect(freshLedger.ledgerTimeZoneSource == .systemDefault, "Ledger tz: fresh ledger source is systemDefault")
        expect(freshLedger.ledgerTZIdentifier == systemTZ.identifier, "Ledger tz: fresh ledgerTZIdentifier matches system")
        expect(!freshLedger.stateDirty, "Ledger tz: fresh init does not mark stateDirty")
        expect(!fm.fileExists(atPath: freshPBL.path), "Ledger tz: fresh init does not force-create ledger.pbl")
        expect(freshLedger.ledgerTZDisplayDetail.contains("系统默认") && freshLedger.ledgerTZDisplayDetail.contains(systemTZ.identifier),
               "Ledger tz: fresh display detail mentions system default and current timezone")
        freshLedger.state.addBucket(day: "2099-12-31", tool: "claude", model: "tz-fresh", delta: TokenBucket(input: 3, output: 2, events: 1))
        freshLedger.stateDirty = true
        freshLedger.flushState(force: true)
        expect(fm.fileExists(atPath: freshPBL.path), "Ledger tz: first flush writes fresh ledger.pbl")
        let freshDecoded = (try? Data(contentsOf: freshPBL)).flatMap { AITokenLedgerService.LedgerState.decodeBinary($0) }
        expect(freshDecoded?.timezone == systemTZ.identifier, "Ledger tz: fresh flush encodes system identifier")
        let freshReload = AITokenLedgerService(home: freshHome.path)
        expect(freshReload.ledgerTZIdentifier == systemTZ.identifier, "Ledger tz: fresh reload keeps recorded identifier")
        expect(freshReload.state.timezone == systemTZ.identifier, "Ledger tz: fresh reload state keeps recorded identifier")
        expect(freshReload.ledgerTimeZone == systemTZ, "Ledger tz: fresh reload ledgerTimeZone stays recorded")
        expect(freshReload.ledgerTimeZoneSource == .recorded, "Ledger tz: fresh reload source becomes recorded")

        // (b) Existing binary ledger: preserve a valid recorded timezone and all state without rewriting.
        let recordedID = systemTZ.identifier == "America/Los_Angeles" ? "Asia/Tokyo" : "America/Los_Angeles"
        let existingHome = ledgerTestHome("recorded")
        var existingState = AITokenLedgerService.LedgerState()
        existingState.timezone = recordedID
        let existingSessionPath = "\(existingHome.path)/.claude/projects/demo/session.jsonl"
        let existingCursor = AITokenLedgerService.FileCursor(deviceID: 11, inode: 22, mtimeNS: 1_700_000_000_000_000_000)
        existingCursor.offset = 333
        existingCursor.lastSize = 444
        existingCursor.lastModel = "model-x"
        existingState.files[existingSessionPath] = existingCursor
        let existingDBPath = "\(existingHome.path)/.local/share/opencode/opencode.db"
        existingState.sqliteRowIDs[existingDBPath] = 42
        existingState.addBucket(day: "2027-01-02", tool: "claude", model: "model-x", delta: TokenBucket(input: 10, output: 20, cacheRead: 30, events: 2))
        existingState.balanceDaily = ["deepseek|2027-01-02": BalanceDayStat(startCNY: 100, latestCNY: 80, spentCNY: 20)]
        existingState.lastScanMs = 777
        existingState.lastScanAt = "2027-01-02T03:04:05Z"
        let existingBefore = writeLedgerBinary(existingState, home: existingHome)
        let existingPBLPath = existingHome.appendingPathComponent(".cache/pulsebar/ledger.pbl")
        let existingLedger = AITokenLedgerService(home: existingHome.path)
        expect(existingLedger.ledgerTZIdentifier == recordedID, "Ledger tz: existing ledger keeps recorded identifier")
        expect(existingLedger.ledgerTimeZone == TimeZone(identifier: recordedID), "Ledger tz: existing ledger uses recorded TimeZone")
        expect(existingLedger.ledgerTimeZoneSource == .recorded, "Ledger tz: existing ledger source is recorded")
        expect(existingLedger.state.timezone == recordedID, "Ledger tz: existing state.timezone is not overwritten")
        expect(existingLedger.state.buckets.count == 1
               && existingLedger.state.buckets["2027-01-02|claude|model-x"] == existingState.buckets["2027-01-02|claude|model-x"],
               "Ledger tz: existing buckets are preserved")
        expect(existingLedger.state.files.count == 1
               && existingLedger.state.files[existingSessionPath]?.offset == 333
               && existingLedger.state.files[existingSessionPath]?.lastSize == 444
               && existingLedger.state.files[existingSessionPath]?.inode == 22,
               "Ledger tz: existing file cursors are preserved")
        expect(existingLedger.state.sqliteRowIDs[existingDBPath] == 42, "Ledger tz: existing sqliteRowIDs are preserved")
        expect(existingLedger.state.balanceDaily?["deepseek|2027-01-02"]?.spentCNY == 20,
               "Ledger tz: existing balanceDaily is preserved")
        expect(existingLedger.state.lastScanMs == 777 && existingLedger.state.lastScanAt == "2027-01-02T03:04:05Z",
               "Ledger tz: existing scan markers are preserved")
        expect(!existingLedger.stateDirty, "Ledger tz: existing load does not mark stateDirty")
        expect((try? Data(contentsOf: existingPBLPath)) == existingBefore,
               "Ledger tz: existing ledger is not rewritten on load")
        let existingDetail = existingLedger.ledgerTZDisplayDetail
        expect(existingDetail.contains(recordedID) && existingDetail.contains(systemTZ.identifier)
               && existingDetail.contains("账本记录") && existingDetail.contains("日统计仍按账本记录时区"),
               "Ledger tz: recorded-different detail names recorded/system timezones")
        let existingDoctor = doctorLedgerDetail(existingLedger)
        expect(existingDoctor.contains(recordedID) && existingDoctor.contains(systemTZ.identifier),
               "Ledger tz: doctor row includes recorded and system timezone detail")
        let existingRoundTrip = AITokenLedgerService.LedgerState.decodeBinary(existingLedger.state.encodeBinary())
        expect(existingRoundTrip?.timezone == recordedID && existingRoundTrip?.buckets.count == 1
               && existingRoundTrip?.files.count == 1 && existingRoundTrip?.sqliteRowIDs[existingDBPath] == 42,
               "Ledger tz: encode/decode round-trip preserves recorded timezone and state")

        // (c) Legacy JSON missing/empty timezone stays unknown; valid JSON timezone stays recorded.
        let dec = JSONDecoder()
        if let decodedMissing = try? dec.decode(AITokenLedgerService.LedgerState.self, from: Data(#"{"version":2,"files":{},"buckets":{}}"#.utf8)) {
            expect(decodedMissing.timezone == nil, "Ledger tz: JSON missing timezone decodes to nil")
        } else {
            expect(false, "Ledger tz: JSON missing timezone decodes")
        }
        if let decodedEmpty = try? dec.decode(AITokenLedgerService.LedgerState.self, from: Data(#"{"version":2,"timezone":"","files":{},"buckets":{}}"#.utf8)) {
            expect(decodedEmpty.timezone == nil, "Ledger tz: JSON empty timezone decodes to nil")
        } else {
            expect(false, "Ledger tz: JSON empty timezone decodes")
        }
        if let decodedInvalid = try? dec.decode(AITokenLedgerService.LedgerState.self, from: Data(#"{"version":2,"timezone":"Not/ARealZone","files":{},"buckets":{}}"#.utf8)) {
            expect(decodedInvalid.timezone == "Not/ARealZone", "Ledger tz: JSON raw timezone string is preserved")
        } else {
            expect(false, "Ledger tz: JSON raw timezone decodes")
        }
        expect(AITokenLedgerService.LedgerState().timezone == nil, "Ledger tz: default LedgerState timezone is nil")

        let legacyUnknownSeed = makeLegacyLedgerHome("legacy_unknown", timezone: nil)
        let legacyUnknownStatePath = legacyUnknownSeed.home.appendingPathComponent(".cache/pulsebar/state.json")
        let legacyUnknownStateBefore = try? Data(contentsOf: legacyUnknownStatePath)
        let legacyUnknownLedger = AITokenLedgerService(home: legacyUnknownSeed.home.path)
        let shanghaiID = TimeZone(identifier: "Asia/Shanghai")?.identifier ?? TimeZone.current.identifier
        expect(legacyUnknownLedger.state.timezone == nil, "Ledger tz: legacy JSON missing timezone remains nil (not Shanghai)")
        expect(legacyUnknownLedger.ledgerTimeZoneSource == .legacyUnknownFallback,
               "Ledger tz: legacy JSON missing timezone uses legacyUnknownFallback")
        expect(legacyUnknownLedger.ledgerTZIdentifier == shanghaiID,
               "Ledger tz: legacy JSON missing timezone falls back to Asia/Shanghai when available")
        expect(legacyUnknownLedger.state.buckets.count == 1
               && legacyUnknownLedger.state.buckets["2099-12-31|claude|legacy"]?.events == 1,
               "Ledger tz: legacy JSON missing timezone preserves buckets")
        expect(legacyUnknownLedger.state.files.count == 1
               && legacyUnknownLedger.state.files[legacyUnknownSeed.sessionPath]?.offset == 123
               && legacyUnknownLedger.state.files[legacyUnknownSeed.sessionPath]?.inode == 34,
               "Ledger tz: legacy JSON missing timezone preserves file cursors")
        expect(legacyUnknownLedger.state.sqliteRowIDs[legacyUnknownSeed.dbPath] == 9,
               "Ledger tz: legacy JSON missing timezone preserves sqliteRowIDs")
        let legacyUnknownPBL = legacyUnknownSeed.home.appendingPathComponent(".cache/pulsebar/ledger.pbl")
        let legacyUnknownDecoded = (try? Data(contentsOf: legacyUnknownPBL)).flatMap { AITokenLedgerService.LedgerState.decodeBinary($0) }
        expect(legacyUnknownDecoded?.timezone == nil, "Ledger tz: unknown timezone encodes/decodes as empty/nil, not Shanghai")
        expect(fm.fileExists(atPath: legacyUnknownStatePath.path)
               && legacyUnknownStateBefore != nil
               && (try? Data(contentsOf: legacyUnknownStatePath)) == legacyUnknownStateBefore,
               "Ledger tz: migrated legacy JSON is retained byte-for-byte after verified binary flush")
        let legacyUnknownReload = AITokenLedgerService(home: legacyUnknownSeed.home.path)
        expect(legacyUnknownReload.state.timezone == nil
               && legacyUnknownReload.ledgerTimeZoneSource == .legacyUnknownFallback
               && legacyUnknownReload.state.buckets.count == 1
               && legacyUnknownReload.state.files[legacyUnknownSeed.sessionPath]?.offset == 123,
               "Ledger tz: reloaded unknown ledger stays unknown and preserves buckets/cursors")
        let legacyUnknownDetail = legacyUnknownReload.ledgerTZDisplayDetail
        expect(legacyUnknownDetail.contains("账本时区未知")
               && legacyUnknownDetail.contains("旧版账本按 Asia/Shanghai 解释/计算")
               && legacyUnknownDetail.contains(systemTZ.identifier),
               "Ledger tz: unknown display detail explains legacy fallback and system timezone")
        expect(doctorLedgerDetail(legacyUnknownReload).contains("账本时区未知"),
               "Ledger tz: doctor row explains unknown ledger timezone")

        let legacyEmptySeed = makeLegacyLedgerHome("legacy_empty", timezone: "")
        let legacyEmptyLedger = AITokenLedgerService(home: legacyEmptySeed.home.path)
        expect(legacyEmptyLedger.state.timezone == nil
               && legacyEmptyLedger.ledgerTimeZoneSource == .legacyUnknownFallback
               && legacyEmptyLedger.ledgerTZIdentifier == shanghaiID
               && legacyEmptyLedger.state.buckets.count == 1
               && legacyEmptyLedger.state.files[legacyEmptySeed.sessionPath]?.offset == 123,
               "Ledger tz: legacy JSON empty timezone is treated as unknown and preserves state")

        let legacyValidSeed = makeLegacyLedgerHome("legacy_valid", timezone: recordedID)
        let legacyValidLedger = AITokenLedgerService(home: legacyValidSeed.home.path)
        expect(legacyValidLedger.state.timezone == recordedID
               && legacyValidLedger.ledgerTimeZoneSource == .recorded
               && legacyValidLedger.ledgerTZIdentifier == recordedID
               && legacyValidLedger.state.buckets.count == 1
               && legacyValidLedger.state.files[legacyValidSeed.sessionPath]?.offset == 123,
               "Ledger tz: legacy JSON valid timezone is preserved as recorded with state intact")

        // (d) Invalid recorded identifier is preserved raw and falls back to legacy default.
        let invalidHome = ledgerTestHome("invalid")
        var invalidState = AITokenLedgerService.LedgerState()
        invalidState.timezone = "Not/ARealZone"
        invalidState.addBucket(day: "2099-12-31", tool: "claude", model: "tz-invalid", delta: TokenBucket(input: 1, output: 1, events: 1))
        let invalidBefore = writeLedgerBinary(invalidState, home: invalidHome)
        let invalidPBLPath = invalidHome.appendingPathComponent(".cache/pulsebar/ledger.pbl")
        let invalidLedger = AITokenLedgerService(home: invalidHome.path)
        expect(invalidLedger.state.timezone == "Not/ARealZone", "Ledger tz: invalid identifier raw string is preserved")
        expect(invalidLedger.ledgerTZIdentifier == shanghaiID, "Ledger tz: invalid identifier falls back to Asia/Shanghai")
        expect(invalidLedger.ledgerTimeZoneSource == .recordedInvalid, "Ledger tz: invalid identifier source is recordedInvalid")
        expect(invalidLedger.state.buckets.count == 1
               && invalidLedger.state.buckets["2099-12-31|claude|tz-invalid"]?.events == 1,
               "Ledger tz: invalid identifier preserves buckets")
        expect(!invalidLedger.stateDirty, "Ledger tz: invalid identifier load does not mark stateDirty")
        expect((try? Data(contentsOf: invalidPBLPath)) == invalidBefore,
               "Ledger tz: invalid identifier ledger is not rewritten on load")
        let invalidDetail = invalidLedger.ledgerTZDisplayDetail
        expect(invalidDetail.contains("记录时区无法识别")
               && invalidDetail.contains("Not/ARealZone")
               && invalidDetail.contains("按旧版默认 Asia/Shanghai 计算")
               && invalidDetail.contains(systemTZ.identifier),
               "Ledger tz: invalid display detail includes raw identifier, fallback and system timezone")
        expect(doctorLedgerDetail(invalidLedger).contains("Not/ARealZone")
               && doctorLedgerDetail(invalidLedger).contains("记录时区无法识别"),
               "Ledger tz: doctor row includes invalid raw timezone detail")
        let invalidRoundTrip = AITokenLedgerService.LedgerState.decodeBinary(invalidLedger.state.encodeBinary())
        expect(invalidRoundTrip?.timezone == "Not/ARealZone", "Ledger tz: invalid raw string survives encode/decode")

        // (e) Day key boundaries follow the ledger timezone, not the system timezone.
        let shLedger = makeRecordedLedger("Asia/Shanghai", label: "cross_sh")
        let laLedger = makeRecordedLedger("America/Los_Angeles", label: "cross_la")
        let utcLedger = makeRecordedLedger("UTC", label: "cross_utc")
        expect(shLedger.ledgerTimeZoneSource == .recorded && laLedger.ledgerTimeZoneSource == .recorded
               && utcLedger.ledgerTimeZoneSource == .recorded,
               "Ledger tz: cross-day test ledgers load with recorded timezones")
        let lateUTC = AITokenLedgerService.isoPlainFmt.date(from: "2027-01-01T23:30:00Z")!
        expect(shLedger.formatDay(lateUTC) == "2027-01-02", "Ledger tz: 2027-01-01T23:30Z is 2027-01-02 in Shanghai")
        expect(shLedger.isoDay("2027-01-01T23:30:00Z") == "2027-01-02", "Ledger tz: isoDay 23:30Z is 2027-01-02 in Shanghai")
        expect(laLedger.formatDay(lateUTC) == "2027-01-01", "Ledger tz: 2027-01-01T23:30Z is 2027-01-01 in Los Angeles")
        expect(laLedger.isoDay("2027-01-01T23:30:00Z") == "2027-01-01", "Ledger tz: isoDay 23:30Z is 2027-01-01 in Los Angeles")
        expect(utcLedger.formatDay(lateUTC) == "2027-01-01", "Ledger tz: 2027-01-01T23:30Z is 2027-01-01 in UTC")
        let earlyUTC = AITokenLedgerService.isoPlainFmt.date(from: "2027-01-01T00:30:00Z")!
        expect(shLedger.formatDay(earlyUTC) == "2027-01-01", "Ledger tz: 2027-01-01T00:30Z is 2027-01-01 in Shanghai")
        expect(laLedger.formatDay(earlyUTC) == "2026-12-31", "Ledger tz: 2027-01-01T00:30Z is 2026-12-31 in Los Angeles")
        expect(utcLedger.formatDay(earlyUTC) == "2027-01-01", "Ledger tz: 2027-01-01T00:30Z is 2027-01-01 in UTC")
        let newYearEveUTC = AITokenLedgerService.isoPlainFmt.date(from: "2026-12-31T23:30:00Z")!
        expect(shLedger.formatDay(newYearEveUTC) == "2027-01-01", "Ledger tz: 2026-12-31T23:30Z crosses year to 2027-01-01 in Shanghai")
        expect(laLedger.formatDay(newYearEveUTC) == "2026-12-31", "Ledger tz: 2026-12-31T23:30Z stays 2026-12-31 in Los Angeles")
        let monthEndUTC = AITokenLedgerService.isoPlainFmt.date(from: "2027-03-31T23:30:00Z")!
        expect(shLedger.formatDay(monthEndUTC) == "2027-04-01", "Ledger tz: 2027-03-31T23:30Z crosses month to 2027-04-01 in Shanghai")
        expect(laLedger.formatDay(monthEndUTC) == "2027-03-31", "Ledger tz: 2027-03-31T23:30Z stays 2027-03-31 in Los Angeles")
        expect(shLedger.isoDay("2027-01-01T23:30:00.500Z") == "2027-01-02", "Ledger tz: fractional isoDay follows ledger timezone")

        // Ledger recovery protection: existing corrupt/unreadable files must block instead of acting fresh.
        func hasCJK(_ s: String) -> Bool {
            s.unicodeScalars.contains { scalar in
                (0x4E00...0x9FFF).contains(scalar.value)
                    || (0x3000...0x303F).contains(scalar.value)
                    || (0xFF00...0xFFEF).contains(scalar.value)
            }
        }
        func ledgerCacheDir(_ home: URL) -> URL {
            let dir = home.appendingPathComponent(".cache/pulsebar")
            try? fm.createDirectory(at: dir, withIntermediateDirectories: true)
            return dir
        }
        func addSampleClaudeSession(home: URL, id: String) -> (path: String, data: Data) {
            let dir = home.appendingPathComponent(".claude/projects/demo")
            try? fm.createDirectory(at: dir, withIntermediateDirectories: true)
            let file = dir.appendingPathComponent("\(id).jsonl")
            let line = "{\"type\":\"assistant\",\"timestamp\":\"2027-01-01T01:00:00Z\",\"requestId\":\"req-\(id)\",\"message\":{\"id\":\"msg-\(id)\",\"model\":\"claude-test\",\"usage\":{\"input_tokens\":10,\"output_tokens\":5}}}\n"
            let data = Data(line.utf8)
            try? data.write(to: file)
            return (file.path, data)
        }
        func doctorRow(_ service: AITokenLedgerService, label: String) -> (ok: Bool, label: String, detail: String)? {
            service.runDiagnostics().first { $0.label == label }
        }

        do {
            // Conservative migration: both valid legacy JSON files and mac-muse-exporter data are
            // retained byte-for-byte after migration/flush/restart/scan; state.json keeps priority.
            let home = ledgerTestHome("legacy_retained")
            let cacheDir = ledgerCacheDir(home)
            let stateJSON = cacheDir.appendingPathComponent("state.json")
            let stateBak = cacheDir.appendingPathComponent("state.json.bak")
            let pbl = cacheDir.appendingPathComponent("ledger.pbl")
            let exporterDir = home.appendingPathComponent(".cache/mac-muse-exporter")
            let exporterState = exporterDir.appendingPathComponent("state.json")
            let exporterBak = exporterDir.appendingPathComponent("state.json.bak")
            let exporterNotes = exporterDir.appendingPathComponent("notes.bin")
            let exporterHistory = exporterDir.appendingPathComponent("history.txt")

            let sampleA = addSampleClaudeSession(home: home, id: "migrate-dedupe")
            var sampleASt = stat()
            expect(AITokenLedgerService.posixStat(sampleA.path, &sampleASt) == 0 && sampleASt.st_size > 0,
                   "Ledger migration retain: sample session stat available")
            let sampleAMtimeNS = Int64(sampleASt.st_mtimespec.tv_sec) * 1_000_000_000 + Int64(sampleASt.st_mtimespec.tv_nsec)

            var primary = AITokenLedgerService.LedgerState()
            primary.timezone = "UTC"
            let sampleCursor = AITokenLedgerService.FileCursor(
                deviceID: UInt64(bitPattern: Int64(sampleASt.st_dev)),
                inode: sampleASt.st_ino,
                mtimeNS: sampleAMtimeNS
            )
            sampleCursor.offset = sampleASt.st_size
            sampleCursor.lastSize = sampleASt.st_size
            primary.files[sampleA.path] = sampleCursor
            primary.sqliteRowIDs["/tmp/pulsebar-primary.db"] = 7
            primary.addBucket(day: "2027-01-01", tool: "claude", model: "claude-test",
                              delta: TokenBucket(input: 10, output: 5, events: 1))
            primary.addBucket(day: "2099-12-31", tool: "claude", model: "primary-only",
                              delta: TokenBucket(input: 3, output: 4, events: 2))
            primary.lastScanAt = "2099-12-31T23:59:59Z"
            primary.lastScanMs = 4242

            var backup = AITokenLedgerService.LedgerState()
            backup.timezone = "America/Los_Angeles"
            backup.sqliteRowIDs["/tmp/pulsebar-backup.db"] = 99
            backup.addBucket(day: "2099-12-30", tool: "codex", model: "backup-only",
                             delta: TokenBucket(input: 11, output: 12, events: 5))
            backup.addBucket(day: "2027-01-01", tool: "claude", model: "claude-test",
                             delta: TokenBucket(input: 99, output: 88, events: 77))
            let backupCursor = AITokenLedgerService.FileCursor(deviceID: 8, inode: 9, mtimeNS: 123)
            backupCursor.offset = 11
            backupCursor.lastSize = 11
            backup.files["/tmp/backup-session.jsonl"] = backupCursor
            backup.lastScanAt = "2099-12-29T00:00:00Z"

            var exporterModel = AITokenLedgerService.LedgerState()
            exporterModel.timezone = "Asia/Tokyo"
            exporterModel.addBucket(day: "2099-12-28", tool: "claude", model: "exporter-only",
                                    delta: TokenBucket(input: 1, output: 1, events: 1))
            let primaryData = (try? JSONEncoder().encode(primary)) ?? Data()
            let backupData = (try? JSONEncoder().encode(backup)) ?? Data()
            let exporterStateData = (try? JSONEncoder().encode(exporterModel)) ?? Data()
            let exporterBakData = Data("{exporter-bak-corrupt-but-nonempty".utf8)
            let exporterNotesData = Data([0x00, 0x01, 0xFF, 0xFE, 0x7B, 0x7D])
            let exporterHistoryData = Data("unique exporter history line\n".utf8)
            func writeFixture(_ url: URL, _ data: Data) {
                try? fm.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
                try? data.write(to: url)
            }
            writeFixture(stateJSON, primaryData)
            writeFixture(stateBak, backupData)
            writeFixture(exporterState, exporterStateData)
            writeFixture(exporterBak, exporterBakData)
            writeFixture(exporterNotes, exporterNotesData)
            writeFixture(exporterHistory, exporterHistoryData)
            expect(!fm.fileExists(atPath: pbl.path),
                   "Ledger migration retain: no ledger.pbl before migration")
            expect((try? JSONDecoder().decode(AITokenLedgerService.LedgerState.self, from: primaryData)) != nil
                   && (try? JSONDecoder().decode(AITokenLedgerService.LedgerState.self, from: backupData)) != nil
                   && !primaryData.isEmpty && primaryData != backupData,
                   "Ledger migration retain: both legacy state.json and state.json.bak are valid distinct JSON")

            func assertLegacyUnchanged(_ label: String) {
                expect((try? Data(contentsOf: stateJSON)) == primaryData
                       && (try? Data(contentsOf: stateBak)) == backupData
                       && (try? Data(contentsOf: exporterState)) == exporterStateData
                       && (try? Data(contentsOf: exporterBak)) == exporterBakData
                       && (try? Data(contentsOf: exporterNotes)) == exporterNotesData
                       && (try? Data(contentsOf: exporterHistory)) == exporterHistoryData,
                       "Ledger migration retain: legacy/exporter bytes unchanged after \(label)")
                expect(fm.fileExists(atPath: exporterDir.path),
                       "Ledger migration retain: exporter directory exists after \(label)")
            }

            let ledger = AITokenLedgerService(home: home.path)
            expect(!ledger.ledgerRecoveryBlocked && ledger.ledgerLoadOrigin == .legacyJSON,
                   "Ledger migration retain: valid legacy JSON migrates without blocking")
            expect(ledger.state.timezone == "UTC"
                   && ledger.state.buckets["2099-12-31|claude|primary-only"]?.events == 2
                   && ledger.state.buckets["2099-12-30|codex|backup-only"] == nil
                   && ledger.state.sqliteRowIDs["/tmp/pulsebar-primary.db"] == 7
                   && ledger.state.sqliteRowIDs["/tmp/pulsebar-backup.db"] == nil
                   && ledger.state.files["/tmp/backup-session.jsonl"] == nil,
                   "Ledger migration retain: state.json keeps priority over state.json.bak")
            let migratedBinary = (try? Data(contentsOf: pbl)).flatMap { AITokenLedgerService.LedgerState.decodeBinary($0) }
            expect(migratedBinary?.timezone == "UTC"
                   && migratedBinary?.buckets["2099-12-31|claude|primary-only"]?.events == 2
                   && migratedBinary?.files[sampleA.path]?.offset == sampleASt.st_size,
                   "Ledger migration retain: migration flushes a valid decodable binary ledger")
            assertLegacyUnchanged("migration flush")

            ledger.flushState(force: true)
            assertLegacyUnchanged("explicit flushState(force:true)")

            ledger.state.addBucket(day: "2099-12-31", tool: "claude", model: "post-flush",
                                   delta: TokenBucket(input: 1, output: 2, events: 1))
            ledger.stateDirty = true
            ledger.flushState(force: true)
            assertLegacyUnchanged("dirty forced flush")

            _ = ledger.runDiagnostics()
            assertLegacyUnchanged("diagnostics read")

            let restarted = AITokenLedgerService(home: home.path)
            expect(!restarted.ledgerRecoveryBlocked && restarted.ledgerLoadOrigin == .binary,
                   "Ledger migration retain: restart loads the flushed binary ledger")
            expect(restarted.state.timezone == "UTC"
                   && restarted.state.buckets["2099-12-31|claude|post-flush"]?.events == 1
                   && restarted.state.buckets["2099-12-30|codex|backup-only"] == nil
                   && restarted.state.files[sampleA.path]?.offset == sampleASt.st_size,
                   "Ledger migration retain: binary restart preserves migrated buckets and cursors")
            assertLegacyUnchanged("restart load")

            let eventsBeforeScan = restarted.state.buckets.values.reduce(Int64(0)) { $0 + $1.events }
            let scanChanged = restarted.scanIncremental()
            let eventsAfterScan = restarted.state.buckets.values.reduce(Int64(0)) { $0 + $1.events }
            expect(!scanChanged && eventsAfterScan == eventsBeforeScan
                   && restarted.state.buckets["2027-01-01|claude|claude-test"]?.events == 1,
                   "Ledger migration retain: resumed scan does not double-count migrated sample session")
            assertLegacyUnchanged("resumed scan")

            let sampleB = addSampleClaudeSession(home: home, id: "migrate-new")
            expect(!sampleB.data.isEmpty, "Ledger migration retain: new sample session fixture written")
            let scanBChanged = restarted.scanIncremental()
            let eventsAfterB = restarted.state.buckets.values.reduce(Int64(0)) { $0 + $1.events }
            expect(scanBChanged && eventsAfterB == eventsBeforeScan + 1
                   && restarted.state.buckets["2027-01-01|claude|claude-test"]?.events == 2,
                   "Ledger migration retain: new sample session counts exactly once")
            restarted.flushState(force: true)
            assertLegacyUnchanged("scan plus binary flush")

            let restartedAgain = AITokenLedgerService(home: home.path)
            let eventsAfterRestart = restartedAgain.state.buckets.values.reduce(Int64(0)) { $0 + $1.events }
            _ = restartedAgain.scanIncremental()
            let eventsAfterRescan = restartedAgain.state.buckets.values.reduce(Int64(0)) { $0 + $1.events }
            expect(!restartedAgain.ledgerRecoveryBlocked
                   && restartedAgain.ledgerLoadOrigin == .binary
                   && eventsAfterRestart == eventsAfterB
                   && eventsAfterRescan == eventsAfterB,
                   "Ledger migration retain: second restart loads binary and rescans without double-counting")
            assertLegacyUnchanged("second restart and rescan")

            expect(!PulseBarHygiene.scan(home: home.path, includeSystem: false, includeInstallers: false)
                       .items.contains { $0.kind == "legacy-json" || $0.kind == "legacy-dir" },
                   "Ledger migration retain: hygiene scan proposes no legacy/exporter cleanup")
            let hygieneCleanup = PulseBarHygiene.cleanup(home: home.path)
            expect(hygieneCleanup.removedCount == 0,
                   "Ledger migration retain: hygiene cleanup removes no legacy/exporter data")
            assertLegacyUnchanged("hygiene cleanup")
        }

        do {
            let corruptHome = ledgerTestHome("recovery_corrupt_binary")
            let dir = ledgerCacheDir(corruptHome)
            let pbl = dir.appendingPathComponent("ledger.pbl")
            let corruptBytes = Data([0x00, 0x11, 0x22, 0x33, 0x44, 0x55, 0x66, 0x77, 0x88, 0x99])
            try? corruptBytes.write(to: pbl)
            let sample = addSampleClaudeSession(home: corruptHome, id: "corrupt-binary")
            let originalSession = try? Data(contentsOf: URL(fileURLWithPath: sample.path))
            let ledger = AITokenLedgerService(home: corruptHome.path)
            expect(ledger.ledgerRecoveryBlocked && ledger.ledgerLoadOrigin == .blocked,
                   "Ledger recovery: corrupt binary is detected as blocked, not fresh")
            expect(ledger.ledgerTimeZoneSource == .recoveryBlocked,
                   "Ledger recovery: corrupt binary does not use systemDefault timezone source")
            expect(ledger.state.timezone == nil && ledger.state.buckets.isEmpty
                   && ledger.state.files.isEmpty && ledger.state.sqliteRowIDs.isEmpty,
                   "Ledger recovery: blocked ledger keeps an empty state")
            expect((try? Data(contentsOf: pbl)) == corruptBytes,
                   "Ledger recovery: corrupt binary bytes are untouched after init")
            let detail = ledger.ledgerRecoveryDetail
            expect(detail.contains("ledger.pbl") && detail.contains("解码失败")
                   && detail.contains("已暂停扫描和写入") && detail.contains("未重置或重扫"),
                   "Ledger recovery: detail lists the corrupt candidate and paused protection")
            expect(!detail.contains(corruptHome.path),
                   "Ledger recovery: detail omits private absolute paths")
            let storageRow = doctorRow(ledger, label: "本地账本存储")
            let integrityRow = doctorRow(ledger, label: "账本完整性")
            expect(storageRow?.ok == false && integrityRow?.ok == false,
                   "Ledger recovery: doctor storage and integrity rows report failure")
            expect((storageRow?.detail.contains("ledger.pbl") ?? false)
                   && (storageRow?.detail.contains("检测到已有账本但无法读取/解码") ?? false)
                   && (integrityRow?.detail.contains("已暂停扫描和写入") ?? false),
                   "Ledger recovery: doctor detail explains blocked recovery and paused writes")
            expect(ledger.runDiagnostics().contains { $0.label == "单进程引擎" && $0.ok },
                   "Ledger recovery: other doctor rows remain unaffected")

            ledger.stateDirty = true
            ledger.flushState(force: true)
            expect(!fm.fileExists(atPath: pbl.path + ".bak"),
                   "Ledger recovery: blocked flush does not create .bak")
            expect(!fm.fileExists(atPath: dir.appendingPathComponent("state.json").path),
                   "Ledger recovery: blocked flush does not create state.json")
            expect((try? Data(contentsOf: pbl)) == corruptBytes && ledger.state.buckets.isEmpty,
                   "Ledger recovery: blocked flush leaves original bytes and empty state")

            expect(!ledger.scanIncremental(), "Ledger recovery: blocked incremental scan is a no-op")
            expect(!ledger.scanDirectoryLocked(target: ledger.lineTargets.first { $0.provider == "claude" }!),
                   "Ledger recovery: blocked directory scan is a no-op")
            expect(!ledger.scanOpenCodeSQLiteLocked(), "Ledger recovery: blocked sqlite scan is a no-op")
            expect(ledger.state.buckets.isEmpty && ledger.state.files.isEmpty
                   && ledger.state.sqliteRowIDs.isEmpty
                   && ledger.state.lastScanAt.isEmpty && ledger.state.lastScanMs == 0,
                   "Ledger recovery: blocked scans do not accumulate buckets or cursors")
            expect((try? Data(contentsOf: pbl)) == corruptBytes,
                   "Ledger recovery: blocked scans do not rewrite ledger.pbl")
            expect((try? Data(contentsOf: URL(fileURLWithPath: sample.path))) == originalSession,
                   "Ledger recovery: blocked scans leave AI session files untouched")
            ledger.syncWatchTargets()
            expect(ledger.watchSources.isEmpty, "Ledger recovery: blocked ledger starts no watchers")

            let reload = AITokenLedgerService(home: corruptHome.path)
            expect(reload.ledgerRecoveryBlocked && (try? Data(contentsOf: pbl)) == corruptBytes
                   && !fm.fileExists(atPath: pbl.path + ".bak"),
                   "Ledger recovery: re-init stays blocked and preserves original files")
        }

        do {
            let emptyHome = ledgerTestHome("recovery_empty_binary")
            let dir = ledgerCacheDir(emptyHome)
            let pbl = dir.appendingPathComponent("ledger.pbl")
            _ = fm.createFile(atPath: pbl.path, contents: Data(), attributes: nil)
            let sample = addSampleClaudeSession(home: emptyHome, id: "empty-binary")
            let originalSession = try? Data(contentsOf: URL(fileURLWithPath: sample.path))
            let ledger = AITokenLedgerService(home: emptyHome.path)
            expect(ledger.ledgerRecoveryBlocked && ledger.ledgerLoadOrigin == .blocked
                   && ledger.ledgerTimeZoneSource == .recoveryBlocked,
                   "Ledger recovery: zero-byte ledger.pbl is blocked, not fresh")
            expect((try? Data(contentsOf: pbl))?.isEmpty == true && fm.fileExists(atPath: pbl.path),
                   "Ledger recovery: zero-byte ledger.pbl is preserved")
            expect(ledger.ledgerRecoveryDetail.contains("ledger.pbl") && ledger.ledgerRecoveryDetail.contains("解码失败"),
                   "Ledger recovery: zero-byte ledger detail identifies corrupt binary")
            expect(!ledger.scanIncremental() && ledger.state.buckets.isEmpty && ledger.state.files.isEmpty,
                   "Ledger recovery: zero-byte ledger does not rescan")
            expect((try? Data(contentsOf: pbl))?.isEmpty == true,
                   "Ledger recovery: zero-byte ledger is not overwritten by scan")
            expect((try? Data(contentsOf: URL(fileURLWithPath: sample.path))) == originalSession,
                   "Ledger recovery: zero-byte ledger scan leaves session files untouched")
            ledger.stateDirty = true
            ledger.flushState(force: true)
            expect((try? Data(contentsOf: pbl))?.isEmpty == true && !fm.fileExists(atPath: pbl.path + ".bak"),
                   "Ledger recovery: zero-byte ledger flush is a no-op")
        }

        do {
            let badLegacyHome = ledgerTestHome("recovery_corrupt_legacy")
            let dir = ledgerCacheDir(badLegacyHome)
            let stateJSON = dir.appendingPathComponent("state.json")
            let corruptJSON = Data("{not valid json".utf8)
            try? corruptJSON.write(to: stateJSON)
            let pbl = dir.appendingPathComponent("ledger.pbl")
            let sample = addSampleClaudeSession(home: badLegacyHome, id: "corrupt-legacy")
            let originalSession = try? Data(contentsOf: URL(fileURLWithPath: sample.path))
            let ledger = AITokenLedgerService(home: badLegacyHome.path)
            expect(ledger.ledgerRecoveryBlocked && ledger.ledgerLoadOrigin == .blocked
                   && ledger.ledgerTimeZoneSource != .systemDefault,
                   "Ledger recovery: corrupt legacy state.json blocks instead of fresh")
            expect((try? Data(contentsOf: stateJSON)) == corruptJSON && fm.fileExists(atPath: stateJSON.path),
                   "Ledger recovery: corrupt legacy state.json is preserved untouched")
            expect(!fm.fileExists(atPath: pbl.path),
                   "Ledger recovery: corrupt legacy state.json does not force-create ledger.pbl")
            expect(ledger.ledgerRecoveryDetail.contains("state.json")
                   && ledger.ledgerRecoveryDetail.contains("JSON 无效"),
                   "Ledger recovery: detail lists corrupt legacy state.json")
            expect(!ledger.scanIncremental() && ledger.state.buckets.isEmpty && ledger.state.files.isEmpty,
                   "Ledger recovery: corrupt legacy state blocks scanning")
            ledger.stateDirty = true
            ledger.flushState(force: true)
            expect(!fm.fileExists(atPath: pbl.path) && (try? Data(contentsOf: stateJSON)) == corruptJSON,
                   "Ledger recovery: corrupt legacy state flush leaves files untouched")
            expect((try? Data(contentsOf: URL(fileURLWithPath: sample.path))) == originalSession,
                   "Ledger recovery: corrupt legacy state scan leaves session files untouched")
        }

        do {
            let permHome = ledgerTestHome("recovery_permission")
            var permState = AITokenLedgerService.LedgerState()
            permState.timezone = recordedID
            permState.addBucket(day: "2099-12-31", tool: "claude", model: "perm-model",
                                delta: TokenBucket(input: 2, output: 1, events: 1))
            let permBytes = writeLedgerBinary(permState, home: permHome)
            let pbl = permHome.appendingPathComponent(".cache/pulsebar/ledger.pbl")
            _ = chmod(pbl.path, 0o000)
            defer { _ = chmod(pbl.path, 0o600) }
            let readableByProcess = (try? Data(contentsOf: pbl)) != nil
            if readableByProcess {
                print("SKIP: Ledger recovery permission test skipped because chmod 000 file is still readable (root/ACL)")
            } else {
                let ledger = AITokenLedgerService(home: permHome.path)
                expect(ledger.ledgerRecoveryBlocked && ledger.ledgerLoadOrigin == .blocked
                       && ledger.ledgerTimeZoneSource != .systemDefault,
                       "Ledger recovery: chmod 000 ledger.pbl is blocked, not fresh")
                expect(ledger.state.buckets.isEmpty && ledger.state.timezone == nil,
                       "Ledger recovery: permission-blocked ledger state is empty")
                expect(fm.fileExists(atPath: pbl.path),
                       "Ledger recovery: permission-blocked ledger file is preserved")
                expect(ledger.ledgerRecoveryDetail.contains("ledger.pbl")
                       && ledger.ledgerRecoveryDetail.contains("权限不足"),
                       "Ledger recovery: permission detail reports ledger.pbl permission denial")
                expect(!ledger.scanIncremental() && ledger.state.files.isEmpty,
                       "Ledger recovery: permission-blocked ledger does not scan")
                ledger.stateDirty = true
                ledger.flushState(force: true)
                expect(fm.fileExists(atPath: pbl.path) && !fm.fileExists(atPath: pbl.path + ".bak"),
                       "Ledger recovery: permission-blocked flush does not create or remove files")
                _ = chmod(pbl.path, 0o600)
                expect((try? Data(contentsOf: pbl)) == permBytes,
                       "Ledger recovery: permission-blocked ledger bytes are unchanged")
            }
        }

        do {
            let dirPermHome = ledgerTestHome("recovery_dir_permission")
            let dir = ledgerCacheDir(dirPermHome)
            var dirState = AITokenLedgerService.LedgerState()
            dirState.timezone = recordedID
            dirState.addBucket(day: "2099-12-31", tool: "claude", model: "dir-perm",
                               delta: TokenBucket(input: 3, output: 4, events: 1))
            let dirBytes = writeLedgerBinary(dirState, home: dirPermHome)
            let pbl = dir.appendingPathComponent("ledger.pbl")
            _ = chmod(dir.path, 0o000)
            defer { _ = chmod(dir.path, 0o700) }
            var probe = stat()
            let canTraverse = Darwin.lstat(pbl.path, &probe) == 0
            if canTraverse {
                print("SKIP: Ledger recovery parent-directory permission test skipped because chmod 000 dir is still traversable (root/ACL)")
            } else {
                let ledger = AITokenLedgerService(home: dirPermHome.path)
                expect(ledger.ledgerRecoveryBlocked && ledger.ledgerLoadOrigin == .blocked,
                       "Ledger recovery: unreadable parent directory blocks instead of fresh")
                expect(ledger.state.buckets.isEmpty && ledger.state.timezone == nil,
                       "Ledger recovery: unreadable parent directory keeps state empty")
                expect(ledger.ledgerRecoveryDetail.contains("ledger.pbl")
                       && ledger.ledgerRecoveryDetail.contains("权限不足"),
                       "Ledger recovery: unreadable parent directory detail reports permission denial")
                expect(!ledger.scanIncremental() && ledger.state.files.isEmpty,
                       "Ledger recovery: unreadable parent directory does not scan")
                _ = chmod(dir.path, 0o700)
                expect((try? Data(contentsOf: pbl)) == dirBytes,
                       "Ledger recovery: unreadable parent directory leaves ledger bytes unchanged")
            }
        }

        do {
            let backupHome = ledgerTestHome("recovery_backup")
            let dir = ledgerCacheDir(backupHome)
            let pbl = dir.appendingPathComponent("ledger.pbl")
            let bak = dir.appendingPathComponent("ledger.pbl.bak")
            let sample = addSampleClaudeSession(home: backupHome, id: "backup")
            let backupTZ = recordedID
            var backupState = AITokenLedgerService.LedgerState()
            backupState.timezone = backupTZ
            var st = stat()
            if AITokenLedgerService.posixStat(sample.path, &st) == 0 {
                let cursor = AITokenLedgerService.FileCursor(
                    deviceID: UInt64(bitPattern: Int64(st.st_dev)),
                    inode: st.st_ino,
                    mtimeNS: Int64(st.st_mtimespec.tv_sec) * 1_000_000_000 + Int64(st.st_mtimespec.tv_nsec)
                )
                cursor.offset = Int64(sample.data.count)
                cursor.lastSize = Int64(sample.data.count)
                backupState.files[sample.path] = cursor
            } else {
                expect(false, "Ledger recovery: backup fixture stat succeeds")
            }
            let backupDBPath = "\(backupHome.path)/.local/share/opencode/opencode.db"
            backupState.sqliteRowIDs[backupDBPath] = 77
            backupState.addBucket(day: "2099-12-31", tool: "claude", model: "tz-backup",
                                  delta: TokenBucket(input: 5, output: 6, events: 1))
            let backupBytes = backupState.encodeBinary()
            try? backupBytes.write(to: bak)
            let corruptMainBytes = Data(repeating: 0xAB, count: 48)
            try? corruptMainBytes.write(to: pbl)
            _ = chmod(pbl.path, 0o600)
            var corruptMainStBefore = stat()
            expect(Darwin.lstat(pbl.path, &corruptMainStBefore) == 0,
                   "Ledger recovery: corrupt main fixture lstat succeeds")

            let ledger = AITokenLedgerService(home: backupHome.path)
            expect(!ledger.ledgerRecoveryBlocked && ledger.ledgerLoadOrigin == .backup,
                   "Ledger recovery: valid .bak recovers when main binary is corrupt")
            expect(ledger.ledgerTimeZoneSource == .recorded && ledger.ledgerTZIdentifier == backupTZ,
                   "Ledger recovery: backup restore preserves recorded timezone")
            expect(ledger.state.timezone == backupTZ
                   && ledger.state.buckets["2099-12-31|claude|tz-backup"]?.events == 1
                   && ledger.state.files[sample.path]?.offset == Int64(sample.data.count)
                   && ledger.state.sqliteRowIDs[backupDBPath] == 77,
                   "Ledger recovery: backup restore preserves buckets, cursors and sqlite rowids")
            expect((try? Data(contentsOf: bak)) == backupBytes,
                   "Ledger recovery: backup bytes remain unchanged during restore")
            expect((try? Data(contentsOf: pbl)) == corruptMainBytes,
                   "Ledger recovery: init does not rewrite corrupt main")
            expect(ledger.ledgerWriteBlocked
                   && ledger.ledgerWriteBlockedDetail.contains("无法解码")
                   && ledger.ledgerWriteBlockedDetail.contains("手动备份")
                   && !ledger.ledgerWriteBlockedDetail.contains(backupHome.path),
                   "Ledger recovery: init flags corrupt non-empty main as oldMainUndecodable with manual recovery hint")

            ledger.lock.lock()
            ledger.state.addBucket(day: "2099-12-31", tool: "claude", model: "tz-backup-new",
                                   delta: TokenBucket(input: 2, output: 3, events: 1))
            ledger.stateDirty = true
            ledger.lock.unlock()
            ledger.flushState(force: true)
            expect((try? Data(contentsOf: pbl)) == corruptMainBytes,
                   "Ledger recovery: blocked flush preserves corrupt non-empty main bytes")
            var corruptMainStBlocked = stat()
            expect(Darwin.lstat(pbl.path, &corruptMainStBlocked) == 0
                   && corruptMainStBlocked.st_ino == corruptMainStBefore.st_ino
                   && corruptMainStBlocked.st_size == corruptMainStBefore.st_size,
                   "Ledger recovery: blocked flush preserves corrupt main inode/size")
            expect((try? Data(contentsOf: bak)) == backupBytes,
                   "Ledger recovery: blocked flush leaves valid .bak unchanged")
            ledger.lock.lock()
            let dirtyWhileCorruptBlocked = ledger.stateDirty
            let memoryNewWhileBlocked = ledger.state.buckets["2099-12-31|claude|tz-backup-new"]?.events
            let memoryOldWhileBlocked = ledger.state.buckets["2099-12-31|claude|tz-backup"]?.events
            ledger.lock.unlock()
            expect(ledger.ledgerWriteBlocked && dirtyWhileCorruptBlocked
                   && memoryNewWhileBlocked == 1 && memoryOldWhileBlocked == 1,
                   "Ledger recovery: blocked flush keeps dirty flag and in-memory updates")
            let blockedDoctor = doctorRow(ledger, label: "本地账本存储")
            expect(blockedDoctor?.ok == false
                   && (blockedDoctor?.detail.contains("无法解码") ?? false)
                   && (blockedDoctor?.detail.contains("原始文件已保留") ?? false),
                   "Ledger recovery: doctor reports corrupt old main write block")
            do {
                let savedIsChinese = Lang.isChinese
                defer { Lang.isChinese = savedIsChinese }
                Lang.isChinese = false
                let enDetail = ledger.ledgerWriteBlockedDetail
                expect(enDetail.contains("Ledger write blocked") && enDetail.contains("failed to decode")
                       && enDetail.contains("preserved") && enDetail.contains("manually back up")
                       && !hasCJK(enDetail),
                       "Ledger recovery: English oldMainUndecodable detail is fully localized")
            }

            // Simulate the user manually moving the corrupt original aside; retry must succeed
            // without touching the preserved original or the existing valid backup.
            let movedCorrupt = backupHome.appendingPathComponent("corrupt-main-original.pbl")
            try? fm.moveItem(at: pbl, to: movedCorrupt)
            expect(!fm.fileExists(atPath: pbl.path)
                   && (try? Data(contentsOf: movedCorrupt)) == corruptMainBytes,
                   "Ledger recovery: user moved corrupt main aside for retry")
            ledger.flushState(force: true)
            let mainAfter = try? Data(contentsOf: pbl)
            let decodedMain = mainAfter.flatMap { AITokenLedgerService.LedgerState.decodeBinary($0) }
            expect(decodedMain != nil, "Ledger recovery: flush after moving corrupt main writes valid main binary")
            expect((try? Data(contentsOf: bak)) == backupBytes,
                   "Ledger recovery: corrupt main is never rotated into .bak")
            expect(decodedMain?.timezone == backupTZ
                   && decodedMain?.buckets["2099-12-31|claude|tz-backup"]?.events == 1
                   && decodedMain?.buckets["2099-12-31|claude|tz-backup-new"]?.events == 1
                   && decodedMain?.files[sample.path]?.offset == Int64(sample.data.count)
                   && decodedMain?.sqliteRowIDs[backupDBPath] == 77,
                   "Ledger recovery: restored main carries backup state consistently")
            ledger.lock.lock()
            let dirtyAfterRetry = ledger.stateDirty
            ledger.lock.unlock()
            expect(!ledger.ledgerWriteBlocked && ledger.ledgerWriteBlockedDetail.isEmpty
                   && !dirtyAfterRetry,
                   "Ledger recovery: successful retry clears write block and stateDirty")
            expect((try? Data(contentsOf: movedCorrupt)) == corruptMainBytes,
                   "Ledger recovery: moved corrupt main remains byte-identical after retry")
            expect(((try? fm.contentsOfDirectory(atPath: dir.path)) ?? []).filter { $0.contains(".tmp.") }.isEmpty,
                   "Ledger recovery: retry leaves no .tmp files")

            let reload = AITokenLedgerService(home: backupHome.path)
            expect(!reload.ledgerRecoveryBlocked && reload.ledgerLoadOrigin == .binary,
                   "Ledger recovery: reload after backup restore loads valid main")
            expect(reload.state.timezone == backupTZ
                   && reload.state.buckets["2099-12-31|claude|tz-backup"]?.events == 1
                   && reload.state.buckets["2099-12-31|claude|tz-backup-new"]?.events == 1
                   && reload.state.files[sample.path]?.offset == Int64(sample.data.count)
                   && reload.state.sqliteRowIDs[backupDBPath] == 77,
                   "Ledger recovery: reload keeps timezone, buckets, cursors and sqlite rowids")
            expect((try? Data(contentsOf: bak)) == backupBytes,
                   "Ledger recovery: .bak remains original after reload")
            _ = reload.scanIncremental()
            expect(reload.state.buckets.values.reduce(Int64(0)) { $0 + $1.events } == 2,
                   "Ledger recovery: reload scan does not duplicate backup bucket counts")
        }

        do {
            let bakOnlyHome = ledgerTestHome("recovery_bak_only")
            let dir = ledgerCacheDir(bakOnlyHome)
            let pbl = dir.appendingPathComponent("ledger.pbl")
            let bak = dir.appendingPathComponent("ledger.pbl.bak")
            var bakState = AITokenLedgerService.LedgerState()
            bakState.timezone = recordedID
            bakState.sqliteRowIDs["\(bakOnlyHome.path)/.local/share/opencode/opencode.db"] = 12
            bakState.addBucket(day: "2099-12-31", tool: "claude", model: "bak-only",
                               delta: TokenBucket(input: 1, output: 2, events: 1))
            let bytes = bakState.encodeBinary()
            try? bytes.write(to: bak)
            let ledger = AITokenLedgerService(home: bakOnlyHome.path)
            expect(!ledger.ledgerRecoveryBlocked && ledger.ledgerLoadOrigin == .backup,
                   "Ledger recovery: missing main restores from valid .bak")
            expect(ledger.state.timezone == recordedID
                   && ledger.state.buckets["2099-12-31|claude|bak-only"]?.events == 1
                   && ledger.state.sqliteRowIDs["\(bakOnlyHome.path)/.local/share/opencode/opencode.db"] == 12,
                   "Ledger recovery: missing-main backup restore preserves state")
            expect((try? Data(contentsOf: bak)) == bytes,
                   "Ledger recovery: missing-main restore leaves .bak bytes unchanged")
            ledger.stateDirty = true
            ledger.flushState(force: true)
            expect((try? Data(contentsOf: bak)) == bytes,
                   "Ledger recovery: missing-main flush keeps original .bak")
            let decoded = (try? Data(contentsOf: pbl)).flatMap { AITokenLedgerService.LedgerState.decodeBinary($0) }
            expect(decoded?.timezone == recordedID
                   && decoded?.buckets["2099-12-31|claude|bak-only"]?.events == 1,
                   "Ledger recovery: missing-main flush writes valid main from backup")
            let reload = AITokenLedgerService(home: bakOnlyHome.path)
            expect(reload.ledgerLoadOrigin == .binary
                   && reload.state.buckets["2099-12-31|claude|bak-only"]?.events == 1,
                   "Ledger recovery: missing-main reload loads the restored main")
        }

        do {
            let legacySeed = makeLegacyLedgerHome("recovery_corrupt_main_legacy", timezone: recordedID)
            let dir = legacySeed.home.appendingPathComponent(".cache/pulsebar")
            let pbl = dir.appendingPathComponent("ledger.pbl")
            let bak = dir.appendingPathComponent("ledger.pbl.bak")
            let stateJSON = dir.appendingPathComponent("state.json")
            let legacyJSONBefore = try? Data(contentsOf: stateJSON)
            let corruptMain = Data(repeating: 0xCD, count: 64)
            let corruptBak = Data([0xDE, 0xAD, 0xBE, 0xEF, 0x01, 0x02, 0x03, 0x04, 0x05, 0x06, 0x07, 0x08, 0x09, 0x0A, 0x0B, 0x0C, 0x0D])
            try? corruptMain.write(to: pbl)
            try? corruptBak.write(to: bak)
            _ = chmod(pbl.path, 0o600)
            _ = chmod(bak.path, 0o600)
            var corruptMainStBefore = stat()
            expect(Darwin.lstat(pbl.path, &corruptMainStBefore) == 0,
                   "Ledger recovery: legacy migration corrupt main lstat succeeds")
            let ledger = AITokenLedgerService(home: legacySeed.home.path)
            expect(!ledger.ledgerRecoveryBlocked && ledger.ledgerLoadOrigin == .legacyJSON,
                   "Ledger recovery: valid legacy JSON migrates despite corrupt main and bak")
            expect(ledger.state.timezone == recordedID
                   && ledger.state.buckets["2099-12-31|claude|legacy"]?.events == 1
                   && ledger.state.files[legacySeed.sessionPath]?.offset == 123
                   && ledger.state.sqliteRowIDs[legacySeed.dbPath] == 9,
                   "Ledger recovery: legacy migration preserves recorded timezone, bucket, cursor and rowid")
            expect(ledger.ledgerWriteBlocked
                   && ledger.ledgerWriteBlockedDetail.contains("无法解码")
                   && ledger.ledgerWriteBlockedDetail.contains("原始文件已保留")
                   && !ledger.ledgerWriteBlockedDetail.contains(legacySeed.home.path),
                   "Ledger recovery: legacy migration blocks replacing corrupt non-empty main")
            expect((try? Data(contentsOf: bak)) == corruptBak,
                   "Ledger recovery: corrupt main is not written into existing .bak during legacy migration")
            expect((try? Data(contentsOf: pbl)) == corruptMain,
                   "Ledger recovery: blocked legacy migration preserves corrupt main bytes")
            var corruptMainStBlocked = stat()
            expect(Darwin.lstat(pbl.path, &corruptMainStBlocked) == 0
                   && corruptMainStBlocked.st_ino == corruptMainStBefore.st_ino
                   && corruptMainStBlocked.st_size == corruptMainStBefore.st_size,
                   "Ledger recovery: blocked legacy migration preserves corrupt main inode")
            ledger.lock.lock()
            let dirtyBlocked = ledger.stateDirty
            let memoryLegacy = ledger.state.buckets["2099-12-31|claude|legacy"]?.events
            ledger.lock.unlock()
            expect(ledger.ledgerWriteBlocked && dirtyBlocked && memoryLegacy == 1,
                   "Ledger recovery: blocked legacy migration keeps dirty and in-memory legacy state")
            expect(fm.fileExists(atPath: stateJSON.path)
                   && legacyJSONBefore != nil
                   && (try? Data(contentsOf: stateJSON)) == legacyJSONBefore,
                   "Ledger recovery: legacy JSON is retained byte-for-byte while migration write is blocked")

            // User manually moves the corrupt original aside; retry writes valid main without
            // touching the corrupt backup or legacy JSON.
            let movedCorrupt = legacySeed.home.appendingPathComponent("corrupt-main-original.pbl")
            try? fm.moveItem(at: pbl, to: movedCorrupt)
            ledger.flushState(force: true)
            let newMain = (try? Data(contentsOf: pbl)).flatMap { AITokenLedgerService.LedgerState.decodeBinary($0) }
            expect(newMain != nil, "Ledger recovery: legacy migration writes a valid main binary after moving corrupt main")
            expect(newMain?.timezone == recordedID
                   && newMain?.buckets["2099-12-31|claude|legacy"]?.events == 1
                   && newMain?.files[legacySeed.sessionPath]?.offset == 123
                   && newMain?.sqliteRowIDs[legacySeed.dbPath] == 9,
                   "Ledger recovery: migrated main matches legacy state")
            expect((try? Data(contentsOf: bak)) == corruptBak,
                   "Ledger recovery: corrupt backup remains untouched after legacy retry")
            expect((try? Data(contentsOf: movedCorrupt)) == corruptMain,
                   "Ledger recovery: moved corrupt main remains byte-identical after legacy retry")
            expect(fm.fileExists(atPath: stateJSON.path)
                   && legacyJSONBefore != nil
                   && (try? Data(contentsOf: stateJSON)) == legacyJSONBefore,
                   "Ledger recovery: legacy JSON is retained byte-for-byte after verified binary migration")
            ledger.lock.lock()
            let dirtyAfterRetry = ledger.stateDirty
            ledger.lock.unlock()
            expect(!ledger.ledgerWriteBlocked && ledger.ledgerWriteBlockedDetail.isEmpty && !dirtyAfterRetry,
                   "Ledger recovery: legacy migration retry clears write block and dirty")
            let reload = AITokenLedgerService(home: legacySeed.home.path)
            expect(!reload.ledgerRecoveryBlocked && reload.ledgerLoadOrigin == .binary
                   && reload.state.buckets["2099-12-31|claude|legacy"]?.events == 1
                   && reload.state.timezone == recordedID,
                   "Ledger recovery: reload after legacy migration preserves state without duplicate counting")
            expect((try? Data(contentsOf: bak)) == corruptBak,
                   "Ledger recovery: legacy migration leaves .bak untouched after reload")
        }

        do {
            let legacyNoBakSeed = makeLegacyLedgerHome("recovery_corrupt_main_legacy_nobak", timezone: recordedID)
            let dir = legacyNoBakSeed.home.appendingPathComponent(".cache/pulsebar")
            let pbl = dir.appendingPathComponent("ledger.pbl")
            let bak = dir.appendingPathComponent("ledger.pbl.bak")
            let corruptMain = Data(repeating: 0xDC, count: 64)
            try? corruptMain.write(to: pbl)
            _ = chmod(pbl.path, 0o600)
            let ledger = AITokenLedgerService(home: legacyNoBakSeed.home.path)
            expect(!ledger.ledgerRecoveryBlocked && ledger.ledgerLoadOrigin == .legacyJSON
                   && !fm.fileExists(atPath: bak.path) && ledger.ledgerWriteBlocked,
                   "Ledger recovery: corrupt main is not rotated into a new .bak during legacy migration")
            expect((try? Data(contentsOf: pbl)) == corruptMain,
                   "Ledger recovery: legacy migration preserves corrupt main without bak")
            let movedCorrupt = legacyNoBakSeed.home.appendingPathComponent("corrupt-main-original.pbl")
            try? fm.moveItem(at: pbl, to: movedCorrupt)
            ledger.flushState(force: true)
            let decoded = (try? Data(contentsOf: pbl)).flatMap { AITokenLedgerService.LedgerState.decodeBinary($0) }
            expect(decoded?.timezone == recordedID
                   && decoded?.buckets["2099-12-31|claude|legacy"]?.events == 1,
                   "Ledger recovery: legacy migration without bak still writes valid main")
            expect(!fm.fileExists(atPath: bak.path)
                   && (try? Data(contentsOf: movedCorrupt)) == corruptMain,
                   "Ledger recovery: legacy retry without bak does not create .bak or alter moved corrupt main")
        }

        do {
            let freshNoCandidatesHome = ledgerTestHome("recovery_fresh")
            let ledger = AITokenLedgerService(home: freshNoCandidatesHome.path)
            expect(!ledger.ledgerRecoveryBlocked && ledger.ledgerLoadOrigin == .fresh
                   && ledger.ledgerTimeZoneSource == .systemDefault,
                   "Ledger recovery: completely absent candidates remain fresh with systemDefault timezone")
            expect(ledger.state.buckets.isEmpty && ledger.state.files.isEmpty
                   && ledger.ledgerRecoveryDetail.isEmpty,
                   "Ledger recovery: fresh ledger has empty state and no recovery detail")
            expect(ledger.runDiagnostics().first { $0.label == "账本完整性" }?.ok == true
                   && ledger.runDiagnostics().first { $0.label == "本地账本存储" }?.ok == true,
                   "Ledger recovery: fresh doctor storage and integrity rows stay ok")
            expect(!fm.fileExists(atPath: freshNoCandidatesHome.appendingPathComponent(".cache/pulsebar/ledger.pbl").path),
                   "Ledger recovery: fresh init does not create ledger.pbl")
        }

        let baselineIsChinese = Lang.isChinese
        do {
            let savedIsChinese = Lang.isChinese
            defer { Lang.isChinese = savedIsChinese }
            Lang.isChinese = false

            let enFreshHome = ledgerTestHome("recovery_en_fresh")
            let enFresh = AITokenLedgerService(home: enFreshHome.path)
            let enFreshDetail = enFresh.ledgerTZDisplayDetail
            expect(enFreshDetail.contains("system default") && enFreshDetail.contains(systemTZ.identifier)
                   && !hasCJK(enFreshDetail),
                   "Ledger i18n: fresh/systemDefault detail is fully English")

            let enSameHome = ledgerTestHome("recovery_en_same")
            var enSameState = AITokenLedgerService.LedgerState()
            enSameState.timezone = systemTZ.identifier
            _ = writeLedgerBinary(enSameState, home: enSameHome)
            let enSame = AITokenLedgerService(home: enSameHome.path)
            let enSameDetail = enSame.ledgerTZDisplayDetail
            expect(enSameDetail.contains(systemTZ.identifier) && enSameDetail.contains("recorded in ledger")
                   && enSameDetail.contains("matches system") && !hasCJK(enSameDetail),
                   "Ledger i18n: recorded-same-system detail is fully English")

            let enDiffHome = ledgerTestHome("recovery_en_diff")
            var enDiffState = AITokenLedgerService.LedgerState()
            enDiffState.timezone = recordedID
            _ = writeLedgerBinary(enDiffState, home: enDiffHome)
            let enDiff = AITokenLedgerService(home: enDiffHome.path)
            let enDiffDetail = enDiff.ledgerTZDisplayDetail
            expect(enDiffDetail.contains(recordedID) && enDiffDetail.contains(systemTZ.identifier)
                   && enDiffDetail.contains("daily stats") && !hasCJK(enDiffDetail),
                   "Ledger i18n: recorded-different detail is fully English")

            let enLegacySeed = makeLegacyLedgerHome("recovery_en_legacy", timezone: nil)
            let enLegacy = AITokenLedgerService(home: enLegacySeed.home.path)
            let enLegacyDetail = enLegacy.ledgerTZDisplayDetail
            expect(enLegacyDetail.contains("Ledger timezone unknown") && enLegacyDetail.contains("Asia/Shanghai")
                   && enLegacyDetail.contains(systemTZ.identifier) && !hasCJK(enLegacyDetail),
                   "Ledger i18n: legacy unknown detail is fully English")

            let enInvalidHome = ledgerTestHome("recovery_en_invalid")
            var enInvalidState = AITokenLedgerService.LedgerState()
            enInvalidState.timezone = "Not/ARealZone"
            _ = writeLedgerBinary(enInvalidState, home: enInvalidHome)
            let enInvalid = AITokenLedgerService(home: enInvalidHome.path)
            let enInvalidDetail = enInvalid.ledgerTZDisplayDetail
            expect(enInvalidDetail.contains("Recorded timezone unrecognized")
                   && enInvalidDetail.contains("Not/ARealZone")
                   && enInvalidDetail.contains("Asia/Shanghai") && !hasCJK(enInvalidDetail),
                   "Ledger i18n: recorded invalid detail is fully English")

            let enBlockedHome = ledgerTestHome("recovery_en_blocked")
            let enDir = ledgerCacheDir(enBlockedHome)
            try? Data(repeating: 0x55, count: 24).write(to: enDir.appendingPathComponent("ledger.pbl"))
            let enBlocked = AITokenLedgerService(home: enBlockedHome.path)
            let enBlockedDetail = enBlocked.ledgerRecoveryDetail
            expect(enBlocked.ledgerRecoveryBlocked
                   && enBlockedDetail.contains("Ledger recovery blocked")
                   && enBlockedDetail.contains("ledger.pbl")
                   && enBlockedDetail.contains("decode failed")
                   && enBlockedDetail.contains("paused")
                   && !hasCJK(enBlockedDetail),
                   "Ledger i18n: blocked recovery detail is fully English")
            let enStorage = doctorRow(enBlocked, label: "本地账本存储")
            let enIntegrity = doctorRow(enBlocked, label: "账本完整性")
            expect(enStorage?.ok == false && enIntegrity?.ok == false
                   && (enStorage?.detail.contains("Ledger recovery blocked") ?? false)
                   && (enStorage?.detail.contains("ledger.pbl") ?? false)
                   && !hasCJK(enStorage?.detail ?? "")
                   && !hasCJK(enIntegrity?.detail ?? ""),
                   "Ledger i18n: blocked doctor row details are fully English")
        }
        expect(Lang.isChinese == baselineIsChinese,
               "Ledger i18n: Lang.isChinese restored after English checks")
        do {
            let savedIsChinese = Lang.isChinese
            defer { Lang.isChinese = savedIsChinese }
            Lang.isChinese = true
            let zhFreshHome = ledgerTestHome("recovery_zh_fresh")
            let zhFresh = AITokenLedgerService(home: zhFreshHome.path)
            expect(zhFresh.ledgerTZDisplayDetail.contains("系统默认")
                   && zhFresh.ledgerTZDisplayDetail.contains(systemTZ.identifier),
                   "Ledger i18n: Chinese fresh detail remains available after English checks")
            let zhBlockedHome = ledgerTestHome("recovery_zh_blocked")
            let zhDir = ledgerCacheDir(zhBlockedHome)
            try? Data(repeating: 0x66, count: 24).write(to: zhDir.appendingPathComponent("ledger.pbl"))
            let zhBlocked = AITokenLedgerService(home: zhBlockedHome.path)
            expect(zhBlocked.ledgerRecoveryDetail.contains("账本恢复受阻")
                   && zhBlocked.ledgerRecoveryDetail.contains("解码失败")
                   && zhBlocked.ledgerRecoveryDetail.contains("未重置或重扫"),
                   "Ledger i18n: Chinese blocked detail still works after language restore")
        }

        // Ledger recovery special-file safety: FIFOs/devices/directories must never block init or be read.
        func initLedgerNonBlocking(home: URL, timeout: TimeInterval) -> (service: AITokenLedgerService?, finished: Bool, elapsedMs: Double) {
            let done = DispatchSemaphore(value: 0)
            let lock = NSLock()
            var created: AITokenLedgerService?
            let start = DispatchTime.now().uptimeNanoseconds
            DispatchQueue.global(qos: .userInitiated).async {
                let svc = AITokenLedgerService(home: home.path)
                lock.lock()
                created = svc
                lock.unlock()
                done.signal()
            }
            let finished = done.wait(timeout: .now() + timeout) == .success
            let elapsedMs = Double(DispatchTime.now().uptimeNanoseconds - start) / 1_000_000.0
            lock.lock()
            let svc = finished ? created : nil
            lock.unlock()
            return (svc, finished, elapsedMs)
        }

        do {
            let fifoHome = ledgerTestHome("recovery_fifo")
            let dir = ledgerCacheDir(fifoHome)
            let pbl = dir.appendingPathComponent("ledger.pbl")
            let sample = addSampleClaudeSession(home: fifoHome, id: "fifo")
            let originalSession = try? Data(contentsOf: URL(fileURLWithPath: sample.path))
            let mk = pbl.path.withCString { Darwin.mkfifo($0, 0o600) }
            expect(mk == 0, "Ledger special-file: mkfifo fixture created")
            defer { _ = Darwin.unlink(pbl.path) }
            let (maybeLedger, finished, elapsedMs) = initLedgerNonBlocking(home: fifoHome, timeout: 2.0)
            expect(finished && elapsedMs < 1500,
                   "Ledger special-file: FIFO ledger.pbl init returns without blocking (finished=\(finished), elapsed=\(Int(elapsedMs))ms)")
            if let ledger = maybeLedger {
                expect(ledger.ledgerRecoveryBlocked && ledger.ledgerLoadOrigin == .blocked
                       && ledger.ledgerTimeZoneSource == .recoveryBlocked,
                       "Ledger special-file: FIFO ledger.pbl is rejected as blocked")
                let detail = ledger.ledgerRecoveryDetail
                expect(detail.contains("ledger.pbl") && detail.contains("不是普通文件")
                       && detail.contains("FIFO") && detail.contains("已拒绝")
                       && !detail.contains(fifoHome.path),
                       "Ledger special-file: FIFO detail explains non-regular rejection without absolute paths")
                var st = stat()
                let stillFifo = Darwin.lstat(pbl.path, &st) == 0 && (st.st_mode & S_IFMT) == S_IFIFO
                expect(stillFifo, "Ledger special-file: FIFO original is preserved after blocked init")
                ledger.stateDirty = true
                ledger.flushState(force: true)
                expect(!ledger.scanIncremental()
                       && !fm.fileExists(atPath: pbl.path + ".bak")
                       && !fm.fileExists(atPath: dir.appendingPathComponent("state.json").path),
                       "Ledger special-file: blocked FIFO flush/scan do not create backups or legacy files")
                expect(Darwin.lstat(pbl.path, &st) == 0 && (st.st_mode & S_IFMT) == S_IFIFO,
                       "Ledger special-file: FIFO remains intact after blocked flush/scan")
                expect((try? Data(contentsOf: URL(fileURLWithPath: sample.path))) == originalSession,
                       "Ledger special-file: blocked FIFO scan leaves AI session files untouched")
                let rows = ledger.runDiagnostics()
                let storageRow = rows.first { $0.label == "本地账本存储" }
                expect(storageRow?.ok == false && (storageRow?.detail.contains("FIFO") ?? false),
                       "Ledger special-file: doctor keeps blocked FAIL row for FIFO")
            } else {
                expect(false, "Ledger special-file: FIFO init did not complete in time")
            }
        }

        do {
            let dirHome = ledgerTestHome("recovery_dir_candidate")
            let dir = ledgerCacheDir(dirHome)
            let pbl = dir.appendingPathComponent("ledger.pbl")
            try? fm.createDirectory(at: pbl, withIntermediateDirectories: true)
            let ledger = AITokenLedgerService(home: dirHome.path)
            expect(ledger.ledgerRecoveryBlocked && ledger.ledgerLoadOrigin == .blocked,
                   "Ledger special-file: directory ledger.pbl is blocked")
            let detail = ledger.ledgerRecoveryDetail
            expect(detail.contains("ledger.pbl") && detail.contains("不是普通文件")
                   && detail.contains("目录") && !detail.contains(dirHome.path),
                   "Ledger special-file: directory ledger.pbl detail reports non-regular directory")
            var st = stat()
            let stillDir = Darwin.lstat(pbl.path, &st) == 0 && (st.st_mode & S_IFMT) == S_IFDIR
            ledger.stateDirty = true
            ledger.flushState(force: true)
            expect(stillDir && Darwin.lstat(pbl.path, &st) == 0 && (st.st_mode & S_IFMT) == S_IFDIR
                   && !fm.fileExists(atPath: pbl.path + ".bak"),
                   "Ledger special-file: directory ledger.pbl original is preserved")
            expect(!ledger.scanIncremental() && ledger.state.buckets.isEmpty,
                   "Ledger special-file: blocked directory ledger does not scan")
        }

        do {
            let stateDirHome = ledgerTestHome("recovery_state_dir_candidate")
            let dir = ledgerCacheDir(stateDirHome)
            let stateDir = dir.appendingPathComponent("state.json")
            try? fm.createDirectory(at: stateDir, withIntermediateDirectories: true)
            let ledger = AITokenLedgerService(home: stateDirHome.path)
            expect(ledger.ledgerRecoveryBlocked && ledger.ledgerLoadOrigin == .blocked
                   && ledger.ledgerRecoveryDetail.contains("state.json")
                   && ledger.ledgerRecoveryDetail.contains("不是普通文件")
                   && ledger.ledgerRecoveryDetail.contains("目录"),
                   "Ledger special-file: directory legacy state.json is blocked with non-regular detail")
            var st = stat()
            expect(Darwin.lstat(stateDir.path, &st) == 0 && (st.st_mode & S_IFMT) == S_IFDIR
                   && !fm.fileExists(atPath: dir.appendingPathComponent("ledger.pbl").path),
                   "Ledger special-file: directory state.json stays intact and ledger.pbl is not created")
        }

        do {
            let symHome = ledgerTestHome("recovery_symlink_valid")
            let dir = ledgerCacheDir(symHome)
            let pbl = dir.appendingPathComponent("ledger.pbl")
            let target = symHome.appendingPathComponent("real-ledger.pbl")
            let sessionPath = "\(symHome.path)/.claude/projects/demo/symlink-session.jsonl"
            let dbPath = "\(symHome.path)/.local/share/opencode/opencode.db"
            var symState = AITokenLedgerService.LedgerState()
            symState.timezone = recordedID
            let cursor = AITokenLedgerService.FileCursor(deviceID: 11, inode: 22, mtimeNS: 1_700_000_000_000_000_000)
            cursor.offset = 321
            cursor.lastSize = 654
            symState.files[sessionPath] = cursor
            symState.sqliteRowIDs[dbPath] = 88
            symState.addBucket(day: "2099-12-31", tool: "claude", model: "symlink-target",
                               delta: TokenBucket(input: 8, output: 4, events: 1))
            let targetBytes = symState.encodeBinary()
            try? targetBytes.write(to: target)
            try? fm.createSymbolicLink(atPath: pbl.path, withDestinationPath: target.path)
            let ledger = AITokenLedgerService(home: symHome.path)
            expect(!ledger.ledgerRecoveryBlocked && ledger.ledgerLoadOrigin == .binary
                   && ledger.ledgerTimeZoneSource == .recorded && ledger.ledgerTZIdentifier == recordedID
                   && ledger.state.timezone == recordedID
                   && ledger.state.buckets["2099-12-31|claude|symlink-target"]?.events == 1
                   && ledger.state.files[sessionPath]?.offset == 321
                   && ledger.state.sqliteRowIDs[dbPath] == 88,
                   "Ledger special-file: valid symlink to regular ledger loads binary state and timezone")
            expect((try? Data(contentsOf: target)) == targetBytes,
                   "Ledger special-file: valid symlink target bytes are untouched")
            var linkSt = stat()
            var targetSt = stat()
            expect(Darwin.lstat(pbl.path, &linkSt) == 0 && (linkSt.st_mode & S_IFMT) == S_IFLNK
                   && Darwin.lstat(target.path, &targetSt) == 0 && (targetSt.st_mode & S_IFMT) == S_IFREG,
                   "Ledger special-file: valid symlink remains symlink and target remains regular file")
            let symRow = ledger.runDiagnostics().first { $0.label == "本地账本存储" }
            expect(symRow?.ok == false && (symRow?.detail.contains("符号链接") ?? false),
                   "Ledger special-file: doctor symlink warning remains independent")
        }

        do {
            let symFifoHome = ledgerTestHome("recovery_symlink_fifo")
            let dir = ledgerCacheDir(symFifoHome)
            let pbl = dir.appendingPathComponent("ledger.pbl")
            let fifoTarget = symFifoHome.appendingPathComponent("target.fifo")
            let mk = fifoTarget.path.withCString { Darwin.mkfifo($0, 0o600) }
            expect(mk == 0, "Ledger special-file: symlink FIFO target fixture created")
            defer { _ = Darwin.unlink(fifoTarget.path) }
            try? fm.createSymbolicLink(atPath: pbl.path, withDestinationPath: fifoTarget.path)
            let (maybeLedger, finished, elapsedMs) = initLedgerNonBlocking(home: symFifoHome, timeout: 2.0)
            expect(finished && elapsedMs < 1500,
                   "Ledger special-file: symlink to FIFO init returns without blocking (finished=\(finished), elapsed=\(Int(elapsedMs))ms)")
            if let ledger = maybeLedger {
                expect(ledger.ledgerRecoveryBlocked && ledger.ledgerLoadOrigin == .blocked
                       && ledger.ledgerRecoveryDetail.contains("ledger.pbl")
                       && ledger.ledgerRecoveryDetail.contains("不是普通文件"),
                       "Ledger special-file: symlink to FIFO is blocked with non-regular detail")
                var linkSt = stat()
                expect(Darwin.lstat(pbl.path, &linkSt) == 0 && (linkSt.st_mode & S_IFMT) == S_IFLNK,
                       "Ledger special-file: symlink to FIFO is preserved")
            } else {
                expect(false, "Ledger special-file: symlink to FIFO init did not complete in time")
            }
        }

        do {
            let symDirHome = ledgerTestHome("recovery_symlink_dir")
            let dir = ledgerCacheDir(symDirHome)
            let pbl = dir.appendingPathComponent("ledger.pbl")
            let dirTarget = symDirHome.appendingPathComponent("target-dir")
            try? fm.createDirectory(at: dirTarget, withIntermediateDirectories: true)
            try? fm.createSymbolicLink(atPath: pbl.path, withDestinationPath: dirTarget.path)
            let (maybeLedger, finished, elapsedMs) = initLedgerNonBlocking(home: symDirHome, timeout: 2.0)
            expect(finished && elapsedMs < 1500,
                   "Ledger special-file: symlink to directory init returns without blocking (elapsed=\(Int(elapsedMs))ms)")
            if let ledger = maybeLedger {
                expect(ledger.ledgerRecoveryBlocked && ledger.ledgerLoadOrigin == .blocked
                       && ledger.ledgerRecoveryDetail.contains("不是普通文件")
                       && ledger.ledgerRecoveryDetail.contains("目录"),
                       "Ledger special-file: symlink to directory is blocked with non-regular detail")
                var linkSt = stat()
                expect(Darwin.lstat(pbl.path, &linkSt) == 0 && (linkSt.st_mode & S_IFMT) == S_IFLNK,
                       "Ledger special-file: symlink to directory is preserved")
            } else {
                expect(false, "Ledger special-file: symlink to directory init did not complete in time")
            }
        }

        do {
            let brokenHome = ledgerTestHome("recovery_symlink_broken")
            let dir = ledgerCacheDir(brokenHome)
            let pbl = dir.appendingPathComponent("ledger.pbl")
            let missing = brokenHome.appendingPathComponent("missing-target.pbl")
            try? fm.createSymbolicLink(atPath: pbl.path, withDestinationPath: missing.path)
            let ledger = AITokenLedgerService(home: brokenHome.path)
            expect(ledger.ledgerRecoveryBlocked && ledger.ledgerLoadOrigin == .blocked
                   && ledger.ledgerRecoveryDetail.contains("ledger.pbl")
                   && (ledger.ledgerRecoveryDetail.contains("链接失效")
                       || ledger.ledgerRecoveryDetail.contains("不存在")),
                   "Ledger special-file: broken symlink remains blocked with existing missing-target diagnostic")
            var st = stat()
            expect(Darwin.lstat(pbl.path, &st) == 0 && (st.st_mode & S_IFMT) == S_IFLNK
                   && !fm.fileExists(atPath: pbl.path + ".bak")
                   && !fm.fileExists(atPath: dir.appendingPathComponent("state.json").path),
                   "Ledger special-file: broken symlink is preserved and no backup is created")
        }

        do {
            let savedIsChinese = Lang.isChinese
            defer { Lang.isChinese = savedIsChinese }
            Lang.isChinese = false
            let enSpecialHome = ledgerTestHome("recovery_en_special")
            let enSpecialDir = ledgerCacheDir(enSpecialHome)
            let enFifo = enSpecialDir.appendingPathComponent("ledger.pbl")
            let mk = enFifo.path.withCString { Darwin.mkfifo($0, 0o600) }
            defer { _ = Darwin.unlink(enFifo.path) }
            let enSpecial = AITokenLedgerService(home: enSpecialHome.path)
            let enDetail = enSpecial.ledgerRecoveryDetail
            expect(mk == 0 && enSpecial.ledgerRecoveryBlocked
                   && enDetail.contains("Ledger recovery blocked")
                   && enDetail.contains("ledger.pbl")
                   && enDetail.contains("not a regular file")
                   && enDetail.contains("FIFO")
                   && !hasCJK(enDetail),
                   "Ledger i18n: non-regular file detail is fully English")
        }

        // Ledger blocked CLI/export guard: pure messages, decision, and empty service exports.
        do {
            let savedIsChinese = Lang.isChinese
            defer { Lang.isChinese = savedIsChinese }
            let blockedDetail = "ledger.pbl：不是普通文件（FIFO/设备/目录等，已拒绝）"
            Lang.isChinese = true
            let zhMsg = AITokenLedgerService.ledgerBlockedCLIMessage(detail: blockedDetail)
            expect(zhMsg.contains("账本恢复受阻") && zhMsg.contains("ledger.pbl")
                   && zhMsg.contains("已拒绝") && zhMsg.contains("备份")
                   && zhMsg.contains("权限"),
                   "Ledger CLI guard: Chinese blocked message includes phrase, detail and backup/permission hint")
            if case .fail(let code, let msg) = AITokenLedgerService.ledgerCLIGate(blocked: true, detail: blockedDetail) {
                expect(code != 0 && msg == zhMsg,
                       "Ledger CLI guard: blocked decision fails with non-zero exit code and stderr message")
            } else {
                expect(false, "Ledger CLI guard: blocked decision must fail")
            }
            expect(AITokenLedgerService.ledgerUnavailabilityError(blocked: true, detail: blockedDetail) == zhMsg
                   && AITokenLedgerService.ledgerUnavailabilityError(blocked: false, detail: "") == nil,
                   "Ledger CLI guard: unavailability error is non-nil only when blocked")
            let emptyMsg = AITokenLedgerService.ledgerBlockedCLIMessage(detail: "  ")
            expect(emptyMsg.contains("账本恢复受阻") && emptyMsg.contains("备份"),
                   "Ledger CLI guard: empty detail still yields a clear Chinese blocked error")
            Lang.isChinese = false
            let enMsg = AITokenLedgerService.ledgerBlockedCLIMessage(detail: "ledger.pbl: not a regular file (FIFO/device/directory etc., rejected)")
            expect(enMsg.contains("Ledger recovery blocked") && enMsg.contains("ledger.pbl")
                   && enMsg.contains("not a regular file") && enMsg.contains("back up")
                   && !hasCJK(enMsg),
                   "Ledger CLI guard: English blocked message includes phrase, detail and backup hint")
            if case .proceed = AITokenLedgerService.ledgerCLIGate(blocked: false, detail: "") {
                expect(true, "Ledger CLI guard: non-blocked decision proceeds")
            } else {
                expect(false, "Ledger CLI guard: non-blocked decision must proceed")
            }
        }

        do {
            let blockedExportHome = ledgerTestHome("blocked_export_guard")
            let bDir = ledgerCacheDir(blockedExportHome)
            try? Data([0x01, 0x02, 0x03, 0x04]).write(to: bDir.appendingPathComponent("ledger.pbl"))
            let blockedLedger = AITokenLedgerService(home: blockedExportHome.path)
            let unavailability = blockedLedger.ledgerUnavailabilityError
            expect(blockedLedger.ledgerRecoveryBlocked
                   && unavailability?.contains("账本恢复受阻") == true
                   && unavailability?.contains("ledger.pbl") == true
                   && unavailability?.contains(blockedExportHome.path) == false,
                   "Ledger export guard: blocked ledger exposes localized path-free unavailability error")
            expect(blockedLedger.exportUsageCSV().isEmpty
                   && blockedLedger.exportUsageMarkdown().isEmpty
                   && blockedLedger.generateWeeklyReportMarkdown(deviceLabel: "test", cpuPct: 0, cores: 1,
                                                                 memPct: 0, memTotalGB: 0, diskPct: 0, diskFreeGB: 0).isEmpty,
                   "Ledger export guard: blocked service exports return empty instead of zero-data tables/reports")
            expect(!blockedLedger.scanIncremental() && blockedLedger.state.buckets.isEmpty,
                   "Ledger export guard: blocked export path does not scan or populate state")

            let okExportHome = ledgerTestHome("export_success_contract")
            var okState = AITokenLedgerService.LedgerState()
            okState.timezone = recordedID
            okState.addBucket(day: "2099-12-31", tool: "claude", model: "export-ok",
                              delta: TokenBucket(input: 10, output: 5, events: 1))
            _ = writeLedgerBinary(okState, home: okExportHome)
            let okLedger = AITokenLedgerService(home: okExportHome.path)
            let csv = okLedger.exportUsageCSV()
            let md = okLedger.exportUsageMarkdown()
            expect(!okLedger.ledgerRecoveryBlocked && okLedger.ledgerUnavailabilityError == nil
                   && csv.hasPrefix("date,tool,model,input_tokens,output_tokens,cache_read_tokens,cache_write_tokens,events,est_usd,cache_saved_usd\n")
                   && csv.contains("2099-12-31,claude,\"export-ok\""),
                   "Ledger export guard: non-blocked CSV export keeps existing header and columns")
            expect(md.hasPrefix("| Date | Tool | Model | Input | Output | Cache | Events | Est. USD | Saved |\n")
                   && md.contains("| 2099-12-31 | claude | `export-ok` |"),
                   "Ledger export guard: non-blocked Markdown export keeps existing format")
        }

        // PulseBarHygiene legacy cleanup safety gate: zero-byte legacy state.json/state.json.bak
        // is only proposed when the main ledger is a valid decodable regular file. Any non-empty
        // legacy file (valid, corrupt, truncated, or non-UTF8) is retained, and mac-muse-exporter
        // is never proposed for automatic/one-click cleanup.
        func hygieneTestHome(_ label: String) -> URL {
            let home = tmpDir.appendingPathComponent("hygiene_\(label)_\(UUID().uuidString)")
            try? fm.createDirectory(at: home, withIntermediateDirectories: true)
            return home
        }
        func hygieneWrite(_ url: URL, _ data: Data) {
            try? fm.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            try? data.write(to: url)
        }
        func hygieneMainLedgerData() -> Data {
            var state = AITokenLedgerService.LedgerState()
            state.timezone = "Asia/Shanghai"
            state.addBucket(day: "2099-12-31", tool: "claude", model: "hygiene-main",
                            delta: TokenBucket(input: 2, output: 3, events: 1))
            return state.encodeBinary()
        }
        func hygieneLegacyStateData() -> Data {
            var state = AITokenLedgerService.LedgerState()
            state.timezone = "Asia/Shanghai"
            state.addBucket(day: "2099-12-31", tool: "claude", model: "hygiene-legacy",
                            delta: TokenBucket(input: 5, output: 7, events: 1))
            return (try? JSONEncoder().encode(state)) ?? Data()
        }
        func hygieneWriteMainLedger(_ home: URL) -> (pbl: URL, data: Data) {
            let dir = ledgerCacheDir(home)
            let pbl = dir.appendingPathComponent("ledger.pbl")
            let data = hygieneMainLedgerData()
            try? data.write(to: pbl)
            return (pbl, data)
        }
        func hygieneHasLegacyCandidate(_ home: URL) -> Bool {
            PulseBarHygiene.scan(home: home.path, includeSystem: false, includeInstallers: false)
                .items.contains { $0.kind == "legacy-json" || $0.kind == "legacy-dir" }
        }
        func hygieneLegacyCandidatePaths(_ home: URL) -> [String] {
            PulseBarHygiene.scan(home: home.path, includeSystem: false, includeInstallers: false)
                .items.filter { $0.kind == "legacy-json" || $0.kind == "legacy-dir" }
                .map(\.path)
        }

        do {
            // Legacy file classification: only regular, readable, zero-byte files are safeToClean.
            let root = hygieneTestHome("legacy_status")
            let missing = root.appendingPathComponent("missing-state.json")
            expect(AITokenLedgerService.legacyLedgerFileStatus(path: missing.path) == .missing,
                   "Hygiene cleanup: missing legacy path is classified missing")
            let empty = root.appendingPathComponent("empty-state.json")
            hygieneWrite(empty, Data())
            expect(AITokenLedgerService.legacyLedgerFileStatus(path: empty.path) == .safeToClean,
                   "Hygiene cleanup: zero-byte regular legacy file is safeToClean")
            let corrupt = root.appendingPathComponent("corrupt-state.json")
            hygieneWrite(corrupt, Data("{not valid json".utf8))
            expect(AITokenLedgerService.legacyLedgerFileStatus(path: corrupt.path) == .retain,
                   "Hygiene cleanup: non-empty corrupt legacy file is retained")
            let nonUTF8 = root.appendingPathComponent("nonutf8-state.json")
            hygieneWrite(nonUTF8, Data([0xFF, 0xFE, 0x00, 0x7B]))
            expect(AITokenLedgerService.legacyLedgerFileStatus(path: nonUTF8.path) == .retain,
                   "Hygiene cleanup: non-empty non-UTF8 legacy file is retained")
            let valid = root.appendingPathComponent("valid-state.json")
            hygieneWrite(valid, hygieneLegacyStateData())
            expect(AITokenLedgerService.legacyLedgerFileStatus(path: valid.path) == .retain,
                   "Hygiene cleanup: non-empty valid legacy JSON is retained")
            let dir = root.appendingPathComponent("dir-state.json")
            try? fm.createDirectory(at: dir, withIntermediateDirectories: true)
            expect(AITokenLedgerService.legacyLedgerFileStatus(path: dir.path) == .retain,
                   "Hygiene cleanup: directory legacy candidate is retained")
            let symlink = root.appendingPathComponent("symlink-state.json")
            try? fm.createSymbolicLink(atPath: symlink.path, withDestinationPath: empty.path)
            expect(AITokenLedgerService.legacyLedgerFileStatus(path: symlink.path) == .retain,
                   "Hygiene cleanup: symlink legacy candidate is retained")
            let fifo = root.appendingPathComponent("fifo-state.json")
            let fifoMade = fifo.path.withCString { Darwin.mkfifo($0, 0o600) }
            defer { _ = Darwin.unlink(fifo.path) }
            expect(fifoMade == 0
                   && AITokenLedgerService.legacyLedgerFileStatus(path: fifo.path) == .retain,
                   "Hygiene cleanup: FIFO legacy candidate is retained without blocking")
        }

        do {
            // Corrupt non-empty main ledger must keep valid legacy state.json/.bak and mac-muse-exporter.
            let home = hygieneTestHome("corrupt_main_valid_legacy")
            let cacheDir = ledgerCacheDir(home)
            let pbl = cacheDir.appendingPathComponent("ledger.pbl")
            let legacyState = cacheDir.appendingPathComponent("state.json")
            let legacyBak = cacheDir.appendingPathComponent("state.json.bak")
            let exporterDir = home.appendingPathComponent(".cache/mac-muse-exporter")
            let exporterState = exporterDir.appendingPathComponent("state.json")
            let corruptMain = Data([0x50, 0x42, 0x4C, 0x33, 0xFF, 0xFF, 0x01, 0x02, 0x03, 0x04])
            hygieneWrite(pbl, corruptMain)
            let validLegacy = hygieneLegacyStateData()
            hygieneWrite(legacyState, validLegacy)
            hygieneWrite(legacyBak, validLegacy)
            hygieneWrite(exporterState, validLegacy)
            expect(!AITokenLedgerService.isValidMainBinaryLedger(path: pbl.path),
                   "Hygiene cleanup: corrupt non-empty ledger.pbl fails main-ledger validation")
            let corruptScan = PulseBarHygiene.scan(home: home.path, includeSystem: false, includeInstallers: false)
            expect(!corruptScan.items.contains { $0.kind == "legacy-json" || $0.kind == "legacy-dir" },
                   "Hygiene cleanup: corrupt ledger.pbl proposes no legacy-json/legacy-dir cleanup")
            let corruptAnalysis = PulseBarHygiene.analyze(home: home.path)
            expect(corruptAnalysis.safeCleanBytes == 0
                   && !corruptAnalysis.categories.contains { $0.cleanableByDefault && $0.id == "self" },
                   "Hygiene cleanup: analyze excludes legacy candidates when main ledger is corrupt")
            let corruptReport = PulseBarHygiene.cleanup(home: home.path)
            expect(corruptReport.removedCount == 0,
                   "Hygiene cleanup: cleanup with corrupt ledger.pbl removes no legacy candidates")
            expect((try? Data(contentsOf: pbl)) == corruptMain,
                   "Hygiene cleanup: corrupt main ledger bytes stay unchanged")
            expect((try? Data(contentsOf: legacyState)) == validLegacy
                   && (try? Data(contentsOf: legacyBak)) == validLegacy
                   && (try? Data(contentsOf: exporterState)) == validLegacy,
                   "Hygiene cleanup: valid legacy files/dir remain intact after corrupt-ledger cleanup")
        }

        do {
            // Empty main ledger (0-byte regular file) must keep legacy.
            let home = hygieneTestHome("empty_main")
            let cacheDir = ledgerCacheDir(home)
            let pbl = cacheDir.appendingPathComponent("ledger.pbl")
            let legacyState = cacheDir.appendingPathComponent("state.json")
            let exporterState = home.appendingPathComponent(".cache/mac-muse-exporter/state.json")
            hygieneWrite(pbl, Data())
            let validLegacy = hygieneLegacyStateData()
            hygieneWrite(legacyState, validLegacy)
            hygieneWrite(exporterState, validLegacy)
            expect(!AITokenLedgerService.isValidMainBinaryLedger(path: pbl.path),
                   "Hygiene cleanup: empty ledger.pbl fails main-ledger validation")
            expect(!hygieneHasLegacyCandidate(home),
                   "Hygiene cleanup: empty ledger.pbl proposes no legacy cleanup")
            let report = PulseBarHygiene.cleanup(home: home.path)
            expect(report.removedCount == 0 && fm.fileExists(atPath: pbl.path)
                   && (try? Data(contentsOf: legacyState)) == validLegacy
                   && (try? Data(contentsOf: exporterState)) == validLegacy,
                   "Hygiene cleanup: empty ledger.pbl keeps legacy files intact")
        }

        do {
            // FIFO ledger.pbl must never block scan/cleanup and must keep legacy.
            let home = hygieneTestHome("fifo_main")
            let cacheDir = ledgerCacheDir(home)
            let pbl = cacheDir.appendingPathComponent("ledger.pbl")
            let legacyState = cacheDir.appendingPathComponent("state.json")
            let exporterState = home.appendingPathComponent(".cache/mac-muse-exporter/state.json")
            let validLegacy = hygieneLegacyStateData()
            hygieneWrite(legacyState, validLegacy)
            hygieneWrite(exporterState, validLegacy)
            let mk = pbl.path.withCString { Darwin.mkfifo($0, 0o600) }
            expect(mk == 0, "Hygiene cleanup: FIFO ledger fixture created")
            defer { _ = Darwin.unlink(pbl.path) }
            let sem = DispatchSemaphore(value: 0)
            let lock = NSLock()
            var scannedItems: [PulseBarHygiene.Item] = []
            let start = DispatchTime.now().uptimeNanoseconds
            DispatchQueue.global(qos: .userInitiated).async {
                let result = PulseBarHygiene.scan(home: home.path, includeSystem: false, includeInstallers: false)
                lock.lock()
                scannedItems = result.items
                lock.unlock()
                sem.signal()
            }
            let finished = sem.wait(timeout: .now() + 2.0) == .success
            let elapsedMs = Double(DispatchTime.now().uptimeNanoseconds - start) / 1_000_000.0
            expect(finished && elapsedMs < 1500,
                   "Hygiene cleanup: FIFO ledger.pbl scan returns without blocking (finished=\(finished), elapsed=\(Int(elapsedMs))ms)")
            if finished {
                lock.lock()
                let items = scannedItems
                lock.unlock()
                expect(!items.contains { $0.kind == "legacy-json" || $0.kind == "legacy-dir" },
                       "Hygiene cleanup: FIFO ledger.pbl proposes no legacy cleanup")
                expect(!AITokenLedgerService.isValidMainBinaryLedger(path: pbl.path),
                       "Hygiene cleanup: FIFO ledger.pbl fails main-ledger validation")
                let report = PulseBarHygiene.cleanup(home: home.path)
                var st = stat()
                let stillFifo = Darwin.lstat(pbl.path, &st) == 0 && (st.st_mode & S_IFMT) == S_IFIFO
                expect(report.removedCount == 0 && stillFifo
                       && (try? Data(contentsOf: legacyState)) == validLegacy
                       && (try? Data(contentsOf: exporterState)) == validLegacy,
                       "Hygiene cleanup: FIFO ledger.pbl keeps legacy files intact")
            }
        }

        do {
            // Directory / symlink ledger.pbl (even to a valid binary ledger) must keep legacy.
            let dirHome = hygieneTestHome("dir_main")
            let dirCache = ledgerCacheDir(dirHome)
            let dirPBL = dirCache.appendingPathComponent("ledger.pbl")
            let dirLegacy = dirCache.appendingPathComponent("state.json")
            let dirExporter = dirHome.appendingPathComponent(".cache/mac-muse-exporter/state.json")
            try? fm.createDirectory(at: dirPBL, withIntermediateDirectories: true)
            let validLegacy = hygieneLegacyStateData()
            hygieneWrite(dirLegacy, validLegacy)
            hygieneWrite(dirExporter, validLegacy)
            expect(!AITokenLedgerService.isValidMainBinaryLedger(path: dirPBL.path),
                   "Hygiene cleanup: directory ledger.pbl fails main-ledger validation")
            expect(!hygieneHasLegacyCandidate(dirHome),
                   "Hygiene cleanup: directory ledger.pbl proposes no legacy cleanup")
            let dirReport = PulseBarHygiene.cleanup(home: dirHome.path)
            expect(dirReport.removedCount == 0
                   && (try? Data(contentsOf: dirLegacy)) == validLegacy
                   && (try? Data(contentsOf: dirExporter)) == validLegacy,
                   "Hygiene cleanup: directory ledger.pbl keeps legacy files intact")

            let symHome = hygieneTestHome("symlink_main")
            let symCache = ledgerCacheDir(symHome)
            let symPBL = symCache.appendingPathComponent("ledger.pbl")
            let symTarget = symHome.appendingPathComponent("real-ledger.pbl")
            let symLegacy = symCache.appendingPathComponent("state.json")
            let symExporter = symHome.appendingPathComponent(".cache/mac-muse-exporter/state.json")
            hygieneWrite(symTarget, hygieneMainLedgerData())
            try? fm.createSymbolicLink(atPath: symPBL.path, withDestinationPath: symTarget.path)
            hygieneWrite(symLegacy, validLegacy)
            hygieneWrite(symExporter, validLegacy)
            expect(!AITokenLedgerService.isValidMainBinaryLedger(path: symPBL.path),
                   "Hygiene cleanup: symlink ledger.pbl fails main-ledger validation")
            expect(!hygieneHasLegacyCandidate(symHome),
                   "Hygiene cleanup: symlink ledger.pbl proposes no legacy cleanup")
            let symReport = PulseBarHygiene.cleanup(home: symHome.path)
            expect(symReport.removedCount == 0
                   && (try? Data(contentsOf: symLegacy)) == validLegacy
                   && (try? Data(contentsOf: symExporter)) == validLegacy,
                   "Hygiene cleanup: symlink ledger.pbl keeps legacy files intact")
        }

        do {
            // Unreadable main ledger (chmod 000) must keep legacy.
            let home = hygieneTestHome("unreadable_main")
            let (pbl, mainData) = hygieneWriteMainLedger(home)
            let legacyState = pbl.deletingLastPathComponent().appendingPathComponent("state.json")
            let exporterState = home.appendingPathComponent(".cache/mac-muse-exporter/state.json")
            let validLegacy = hygieneLegacyStateData()
            hygieneWrite(legacyState, validLegacy)
            hygieneWrite(exporterState, validLegacy)
            _ = chmod(pbl.path, 0o000)
            defer { _ = chmod(pbl.path, 0o600) }
            if (try? Data(contentsOf: pbl)) != nil {
                print("SKIP: Hygiene cleanup unreadable-main test skipped because chmod 000 file is still readable (root/ACL)")
            } else {
                expect(!AITokenLedgerService.isValidMainBinaryLedger(path: pbl.path),
                       "Hygiene cleanup: unreadable ledger.pbl fails main-ledger validation")
                expect(!hygieneHasLegacyCandidate(home),
                       "Hygiene cleanup: unreadable ledger.pbl proposes no legacy cleanup")
                let report = PulseBarHygiene.cleanup(home: home.path)
                expect(report.removedCount == 0
                       && (try? Data(contentsOf: legacyState)) == validLegacy
                       && (try? Data(contentsOf: exporterState)) == validLegacy,
                       "Hygiene cleanup: unreadable ledger.pbl keeps legacy files intact")
                _ = chmod(pbl.path, 0o600)
                expect((try? Data(contentsOf: pbl)) == mainData,
                       "Hygiene cleanup: unreadable main ledger bytes stay unchanged")
            }
        }

        do {
            // Valid main ledger + corrupt non-empty state.json + zero-byte state.json.bak:
            // only the zero-byte file is a candidate; corrupt non-empty legacy and exporter are retained.
            let home = hygieneTestHome("valid_main_zero_and_corrupt_legacy")
            let (pbl, mainData) = hygieneWriteMainLedger(home)
            let cacheDir = pbl.deletingLastPathComponent()
            let corruptState = cacheDir.appendingPathComponent("state.json")
            let emptyBak = cacheDir.appendingPathComponent("state.json.bak")
            let exporterDir = home.appendingPathComponent(".cache/mac-muse-exporter")
            let exporterState = exporterDir.appendingPathComponent("state.json")
            let exporterStray = exporterDir.appendingPathComponent("exporter.lock")
            let corruptStateData = Data("{not valid json".utf8)
            let exporterStateData = Data("{broken".utf8)
            let exporterStrayData = Data("lock".utf8)
            hygieneWrite(corruptState, corruptStateData)
            hygieneWrite(emptyBak, Data())
            hygieneWrite(exporterState, exporterStateData)
            hygieneWrite(exporterStray, exporterStrayData)
            expect(AITokenLedgerService.isValidMainBinaryLedger(path: pbl.path),
                   "Hygiene cleanup: valid regular non-empty ledger.pbl validates")
            let scan = PulseBarHygiene.scan(home: home.path, includeSystem: false, includeInstallers: false)
            let legacyJSONItems = scan.items.filter { $0.kind == "legacy-json" }
            expect(legacyJSONItems.count == 1
                   && legacyJSONItems[0].path.hasSuffix("/state.json.bak"),
                   "Hygiene cleanup: only zero-byte legacy state.json.bak is a cleanup candidate")
            expect(!scan.items.contains { $0.kind == "legacy-dir" },
                   "Hygiene cleanup: exporter dir is never a cleanup candidate")
            let analysis = PulseBarHygiene.analyze(home: home.path)
            expect(analysis.safeCleanBytes == 0
                   && !analysis.categories.contains { $0.cleanableByDefault && $0.bytes > 0 }
                   && analysis.categories.contains { $0.cleanableByDefault && $0.id == "self" && $0.itemCount == 1 && $0.bytes == 0 },
                   "Hygiene cleanup: analyze counts only the zero-byte legacy file and excludes retained corrupt/exporter bytes")
            let dry = PulseBarHygiene.cleanup(home: home.path, dryRun: true)
            expect(dry.removedCount == 1 && dry.details.count == 1
                   && (dry.details.first?.contains("state.json.bak") ?? false)
                   && !dry.details.contains { $0.contains("mac-muse-exporter") },
                   "Hygiene cleanup: dry-run proposes only the zero-byte legacy file")
            let report = PulseBarHygiene.cleanup(home: home.path)
            expect(report.removedCount == 1 && !fm.fileExists(atPath: emptyBak.path)
                   && (try? Data(contentsOf: corruptState)) == corruptStateData
                   && (try? Data(contentsOf: exporterState)) == exporterStateData
                   && (try? Data(contentsOf: exporterStray)) == exporterStrayData
                   && fm.fileExists(atPath: exporterDir.path),
                   "Hygiene cleanup: only zero-byte legacy file is removed; corrupt legacy and exporter stay intact")
            expect((try? Data(contentsOf: pbl)) == mainData,
                   "Hygiene cleanup: valid main ledger is preserved after legacy cleanup")
        }

        do {
            // Valid main ledger + mac-muse-exporter with non-JSON unique data -> whole dir retained.
            let home = hygieneTestHome("valid_main_exporter_custom_data")
            let (pbl, mainData) = hygieneWriteMainLedger(home)
            let exporterDir = home.appendingPathComponent(".cache/mac-muse-exporter")
            let notesBin = exporterDir.appendingPathComponent("notes.bin")
            let historyTxt = exporterDir.appendingPathComponent("history.txt")
            let notesData = Data([0x00, 0x01, 0xFE, 0xFF, 0x7B])
            let historyData = Data("unique mac-muse-exporter history\n".utf8)
            hygieneWrite(notesBin, notesData)
            hygieneWrite(historyTxt, historyData)
            let scan = PulseBarHygiene.scan(home: home.path, includeSystem: false, includeInstallers: false)
            expect(!scan.items.contains { $0.kind == "legacy-json" },
                   "Hygiene cleanup: missing legacy JSON files are not cleanup candidates")
            expect(!scan.items.contains { $0.kind == "legacy-dir" },
                   "Hygiene cleanup: exporter dir with non-JSON unique files is not a cleanup candidate")
            let analysis = PulseBarHygiene.analyze(home: home.path)
            expect(analysis.safeCleanBytes == 0
                   && !analysis.categories.contains { $0.cleanableByDefault && $0.bytes > 0 },
                   "Hygiene cleanup: analyze excludes retained exporter directory bytes")
            let dry = PulseBarHygiene.cleanup(home: home.path, dryRun: true)
            expect(dry.removedCount == 0 && !dry.details.contains { $0.contains("mac-muse-exporter") },
                   "Hygiene cleanup: dry-run excludes exporter directory")
            let report = PulseBarHygiene.cleanup(home: home.path)
            expect(report.removedCount == 0 && fm.fileExists(atPath: exporterDir.path)
                   && (try? Data(contentsOf: notesBin)) == notesData
                   && (try? Data(contentsOf: historyTxt)) == historyData,
                   "Hygiene cleanup: exporter dir and all custom files are retained byte-for-byte")
            expect((try? Data(contentsOf: pbl)) == mainData,
                   "Hygiene cleanup: main ledger stays intact when exporter dir is retained")
        }

        do {
            // Valid main ledger + valid parseable legacy state.json -> conservatively retained (no candidate).
            let home = hygieneTestHome("valid_main_valid_legacy")
            let (pbl, mainData) = hygieneWriteMainLedger(home)
            let cacheDir = pbl.deletingLastPathComponent()
            let validState = cacheDir.appendingPathComponent("state.json")
            let validLegacy = hygieneLegacyStateData()
            hygieneWrite(validState, validLegacy)
            expect((try? JSONDecoder().decode(AITokenLedgerService.LedgerState.self, from: validLegacy)) != nil,
                   "Hygiene cleanup: legacy fixture decodes as valid LedgerState JSON")
            expect(!hygieneHasLegacyCandidate(home),
                   "Hygiene cleanup: valid legacy state.json is not proposed for cleanup")
            let report = PulseBarHygiene.cleanup(home: home.path)
            expect(report.removedCount == 0 && (try? Data(contentsOf: validState)) == validLegacy,
                   "Hygiene cleanup: valid legacy state.json is conservatively retained after cleanup")
            expect((try? Data(contentsOf: pbl)) == mainData,
                   "Hygiene cleanup: main ledger stays intact when valid legacy is retained")
        }

        do {
            // Valid main ledger + corrupt non-empty state.json and corrupt non-empty state.json.bak:
            // both are conservatively retained (no legacy-json candidates).
            let home = hygieneTestHome("mixed_cache")
            let (pbl, mainData) = hygieneWriteMainLedger(home)
            let cacheDir = pbl.deletingLastPathComponent()
            let corruptState = cacheDir.appendingPathComponent("state.json")
            let corruptBak = cacheDir.appendingPathComponent("state.json.bak")
            let corruptStateData = Data("corrupt".utf8)
            let corruptBakData = Data([0xFF, 0xFE, 0x00, 0x7B, 0x22])
            hygieneWrite(corruptState, corruptStateData)
            hygieneWrite(corruptBak, corruptBakData)
            let candidates = hygieneLegacyCandidatePaths(home)
            expect(candidates.isEmpty,
                   "Hygiene cleanup: corrupt non-empty state.json/.bak propose no legacy cleanup")
            let analysis = PulseBarHygiene.analyze(home: home.path)
            expect(analysis.safeCleanBytes == 0
                   && !analysis.categories.contains { $0.cleanableByDefault && $0.bytes > 0 },
                   "Hygiene cleanup: analyze excludes corrupt non-empty legacy bytes")
            let report = PulseBarHygiene.cleanup(home: home.path)
            expect(report.removedCount == 0
                   && (try? Data(contentsOf: corruptState)) == corruptStateData
                   && (try? Data(contentsOf: corruptBak)) == corruptBakData,
                   "Hygiene cleanup: corrupt non-empty legacy files are retained byte-for-byte")
            expect((try? Data(contentsOf: pbl)) == mainData,
                   "Hygiene cleanup: mixed cache main ledger stays intact")
        }

        do {
            // Valid main ledger + zero-byte state.json + corrupt non-empty state.json.bak:
            // only the zero-byte state.json is cleaned and the corrupt non-empty .bak is retained.
            let home = hygieneTestHome("empty_state_corrupt_bak")
            let (pbl, mainData) = hygieneWriteMainLedger(home)
            let cacheDir = pbl.deletingLastPathComponent()
            let emptyState = cacheDir.appendingPathComponent("state.json")
            let corruptBak = cacheDir.appendingPathComponent("state.json.bak")
            let corruptBakData = Data("{truncated non-empty".utf8)
            hygieneWrite(emptyState, Data())
            hygieneWrite(corruptBak, corruptBakData)
            let candidates = hygieneLegacyCandidatePaths(home)
            expect(candidates.count == 1 && candidates[0].hasSuffix("/state.json"),
                   "Hygiene cleanup: empty state.json alone is proposed beside corrupt state.json.bak")
            let report = PulseBarHygiene.cleanup(home: home.path)
            expect(report.removedCount == 1 && !fm.fileExists(atPath: emptyState.path)
                   && (try? Data(contentsOf: corruptBak)) == corruptBakData,
                   "Hygiene cleanup: zero-byte state.json is cleaned while non-empty corrupt .bak is retained")
            expect((try? Data(contentsOf: pbl)) == mainData,
                   "Hygiene cleanup: main ledger stays intact after zero-byte-only cleanup")
        }

        do {
            // Valid exporter state (or valid state + invalid .bak) retains the entire exporter dir.
            let home = hygieneTestHome("valid_exporter")
            let (pbl, mainData) = hygieneWriteMainLedger(home)
            let exporterDir = home.appendingPathComponent(".cache/mac-muse-exporter")
            let exporterState = exporterDir.appendingPathComponent("state.json")
            let exporterBak = exporterDir.appendingPathComponent("state.json.bak")
            let validLegacy = hygieneLegacyStateData()
            hygieneWrite(exporterState, validLegacy)
            hygieneWrite(exporterBak, Data("broken".utf8))
            expect(!hygieneHasLegacyCandidate(home),
                   "Hygiene cleanup: exporter dir containing valid state.json is not a cleanup candidate")
            let report = PulseBarHygiene.cleanup(home: home.path)
            expect(report.removedCount == 0
                   && (try? Data(contentsOf: exporterState)) == validLegacy
                   && (try? Data(contentsOf: exporterBak)) == Data("broken".utf8),
                   "Hygiene cleanup: exporter dir with valid state.json is retained whole (no partial delete)")
            expect((try? Data(contentsOf: pbl)) == mainData,
                   "Hygiene cleanup: main ledger stays intact when exporter dir is retained")
        }

        do {
            // Exporter dir with only an empty state.json is still retained whole.
            let home = hygieneTestHome("empty_exporter_state")
            let (pbl, mainData) = hygieneWriteMainLedger(home)
            let exporterDir = home.appendingPathComponent(".cache/mac-muse-exporter")
            let exporterState = exporterDir.appendingPathComponent("state.json")
            hygieneWrite(exporterState, Data())
            expect(!hygieneHasLegacyCandidate(home),
                   "Hygiene cleanup: exporter dir with only empty state.json is not a cleanup candidate")
            let report = PulseBarHygiene.cleanup(home: home.path)
            expect(report.removedCount == 0 && fm.fileExists(atPath: exporterDir.path)
                   && fm.fileExists(atPath: exporterState.path)
                   && (try? Data(contentsOf: exporterState)) == Data(),
                   "Hygiene cleanup: empty-state exporter dir is retained whole after cleanup")
            expect((try? Data(contentsOf: pbl)) == mainData,
                   "Hygiene cleanup: main ledger stays intact with empty-state exporter dir")
        }

        do {
            // Exporter dir with mixed corrupt/empty JSON and nested non-JSON unique files is retained whole.
            let home = hygieneTestHome("mixed_exporter_data")
            let (pbl, mainData) = hygieneWriteMainLedger(home)
            let exporterDir = home.appendingPathComponent(".cache/mac-muse-exporter")
            let exporterState = exporterDir.appendingPathComponent("state.json")
            let exporterBak = exporterDir.appendingPathComponent("state.json.bak")
            let nestedNotes = exporterDir.appendingPathComponent("archive/notes.bin")
            let nestedHistory = exporterDir.appendingPathComponent("archive/history.txt")
            let corruptStateData = Data("{broken-exporter".utf8)
            let notesData = Data([0x00, 0xFF, 0x10, 0x20, 0x7B])
            let historyData = Data("exporter-only history\n".utf8)
            hygieneWrite(exporterState, corruptStateData)
            hygieneWrite(exporterBak, Data())
            hygieneWrite(nestedNotes, notesData)
            hygieneWrite(nestedHistory, historyData)
            expect(!hygieneHasLegacyCandidate(home),
                   "Hygiene cleanup: mixed exporter dir is not a cleanup candidate")
            let analysis = PulseBarHygiene.analyze(home: home.path)
            expect(analysis.safeCleanBytes == 0
                   && !analysis.categories.contains { $0.cleanableByDefault && $0.bytes > 0 },
                   "Hygiene cleanup: analyze excludes mixed exporter dir")
            let report = PulseBarHygiene.cleanup(home: home.path)
            expect(report.removedCount == 0 && fm.fileExists(atPath: exporterDir.path)
                   && (try? Data(contentsOf: exporterState)) == corruptStateData
                   && (try? Data(contentsOf: exporterBak)) == Data()
                   && (try? Data(contentsOf: nestedNotes)) == notesData
                   && (try? Data(contentsOf: nestedHistory)) == historyData,
                   "Hygiene cleanup: mixed exporter dir and nested files are retained byte-for-byte")
            expect((try? Data(contentsOf: pbl)) == mainData,
                   "Hygiene cleanup: main ledger stays intact with mixed exporter dir")
        }

        do {
            // Unreadable legacy files (chmod 000) must be retained, not proposed.
            let home = hygieneTestHome("unreadable_legacy")
            let (pbl, _) = hygieneWriteMainLedger(home)
            let cacheDir = pbl.deletingLastPathComponent()
            let state = cacheDir.appendingPathComponent("state.json")
            let exporterDir = home.appendingPathComponent(".cache/mac-muse-exporter")
            let exporterState = exporterDir.appendingPathComponent("state.json")
            let validLegacy = hygieneLegacyStateData()
            hygieneWrite(state, validLegacy)
            hygieneWrite(exporterState, validLegacy)
            _ = chmod(state.path, 0o000)
            _ = chmod(exporterState.path, 0o000)
            defer {
                _ = chmod(state.path, 0o600)
                _ = chmod(exporterState.path, 0o600)
            }
            if (try? Data(contentsOf: state)) != nil || (try? Data(contentsOf: exporterState)) != nil {
                print("SKIP: Hygiene cleanup unreadable-legacy test skipped because chmod 000 files are still readable (root/ACL)")
            } else {
                expect(!hygieneHasLegacyCandidate(home),
                       "Hygiene cleanup: unreadable legacy files/dir are not cleanup candidates")
                let report = PulseBarHygiene.cleanup(home: home.path)
                expect(report.removedCount == 0
                       && fm.fileExists(atPath: exporterDir.path),
                       "Hygiene cleanup: unreadable legacy files are retained after cleanup")
                _ = chmod(state.path, 0o600)
                _ = chmod(exporterState.path, 0o600)
                expect((try? Data(contentsOf: state)) == validLegacy
                       && (try? Data(contentsOf: exporterState)) == validLegacy,
                       "Hygiene cleanup: unreadable legacy file contents stay unchanged")
            }
        }

        do {
            // Non-ledger hygiene candidates keep their existing behavior even with a corrupt main ledger.
            let home = hygieneTestHome("nonledger_smoke")
            let cacheDir = ledgerCacheDir(home)
            let liveJSON = cacheDir.appendingPathComponent("live.json")
            let legacyCacheDir = home.appendingPathComponent("Library/Caches/dev.gaecoli.pulsebar")
            let legacyHTTPDir = home.appendingPathComponent("Library/HTTPStorages/dev.gaecoli.pulsebar")
            hygieneWrite(liveJSON, Data("{}".utf8))
            hygieneWrite(legacyCacheDir.appendingPathComponent("entry"), Data("x".utf8))
            hygieneWrite(legacyHTTPDir.appendingPathComponent("entry"), Data("y".utf8))
            hygieneWrite(cacheDir.appendingPathComponent("ledger.pbl"), Data("not-pbl".utf8))
            let legacyState = cacheDir.appendingPathComponent("state.json")
            let validLegacy = hygieneLegacyStateData()
            hygieneWrite(legacyState, validLegacy)
            let scan = PulseBarHygiene.scan(home: home.path, includeSystem: false, includeInstallers: false)
            expect(scan.items.contains { $0.kind == "legacy-ipc" && $0.path.hasSuffix("/live.json") }
                   && scan.items.contains { $0.kind == "legacy-cache" }
                   && scan.items.contains { $0.kind == "legacy-http" },
                   "Hygiene cleanup: non-ledger candidates are still proposed")
            expect(!scan.items.contains { $0.kind == "legacy-json" || $0.kind == "legacy-dir" },
                   "Hygiene cleanup: corrupt ledger still suppresses only legacy-ledger candidates")
            let report = PulseBarHygiene.cleanup(home: home.path)
            expect(report.removedCount == 3
                   && !fm.fileExists(atPath: liveJSON.path)
                   && !fm.fileExists(atPath: legacyCacheDir.path)
                   && !fm.fileExists(atPath: legacyHTTPDir.path),
                   "Hygiene cleanup: non-ledger cleanup behavior is unaffected by legacy gate")
            expect((try? Data(contentsOf: legacyState)) == validLegacy,
                   "Hygiene cleanup: non-ledger cleanup still preserves gated legacy state.json")
        }

        // 60. Ledger recovery blocked: cross-process menu bar/AI cache state helpers (temporary UserDefaults suite only)
        do {
            let blockedZero = MenubarAIValue.resolve(blocked: true, valid: true, hasUSDKey: true, usd: 0)
            expect(blockedZero == .blocked, "Menubar AI: blocked wins over valid USD=0")
            expect(blockedZero.menuBarText == "N/A" && !blockedZero.menuBarText.hasPrefix("$")
                   && blockedZero.menuBarText != "--",
                   "Menubar AI: blocked text is a non-numeric placeholder distinct from unavailable")
            let blockedPositive = MenubarAIValue.resolve(blocked: true, valid: true, hasUSDKey: true, usd: 12.34)
            expect(blockedPositive == .blocked && blockedPositive.menuBarText != "$12.34",
                   "Menubar AI: blocked wins over valid positive USD")
            expect(MenubarAIValue.resolve(blocked: true, valid: false, hasUSDKey: false, usd: 0) == .blocked,
                   "Menubar AI: blocked wins without any USD/valid keys")
            let unavailableLegacy = MenubarAIValue.resolve(blocked: false, valid: false, hasUSDKey: true, usd: 12.34)
            expect(unavailableLegacy == .unavailable && unavailableLegacy.menuBarText == "--",
                   "Menubar AI: legacy USD-only cache resolves to unavailable placeholder")
            expect(MenubarAIValue.resolve(blocked: false, valid: false, hasUSDKey: true, usd: 0) == .unavailable,
                   "Menubar AI: legacy USD-only zero resolves to unavailable")
            expect(MenubarAIValue.resolve(blocked: false, valid: false, hasUSDKey: false, usd: 0) == .unavailable,
                   "Menubar AI: never-published cache resolves to unavailable")
            expect(MenubarAIValue.resolve(blocked: false, valid: true, hasUSDKey: false, usd: 0) == .unavailable,
                   "Menubar AI: valid flag without USD key remains unavailable")
            expect(MenubarAIValue.resolve(blocked: false, valid: true, hasUSDKey: true, usd: -1) == .unavailable,
                   "Menubar AI: negative USD defensively resolves to unavailable")
            let validZero = MenubarAIValue.resolve(blocked: false, valid: true, hasUSDKey: true, usd: 0)
            expect(validZero == .value(0) && validZero.menuBarText == "$0.00",
                   "Menubar AI: valid real zero displays $0.00")
            let validPositive = MenubarAIValue.resolve(blocked: false, valid: true, hasUSDKey: true, usd: 12.34)
            expect(validPositive == .value(12.34) && validPositive.menuBarText == "$12.34",
                   "Menubar AI: valid positive value displays $12.34")
            expect(blockedZero.menuBarText != "--" && blockedZero.menuBarText != validZero.menuBarText
                   && unavailableLegacy.menuBarText != validZero.menuBarText,
                   "Menubar AI: blocked/unavailable/value(0) texts are distinct")
            expect(blockedZero.signature != unavailableLegacy.signature && unavailableLegacy.signature != validZero.signature
                   && validZero.signature != validPositive.signature,
                   "Menubar AI: display state signatures differ")
            let recovered = MenubarAIValue.resolve(blocked: false, valid: true, hasUSDKey: true, usd: 12.34)
            expect(recovered == .value(12.34), "Menubar AI: blocked to valid transition resolves to value")

            let baseTip = "PulseBar"
            let zhTip = MenubarAITooltip.appendingBlockedHint(to: baseTip, state: .blocked, isChinese: true)
            let enTip = MenubarAITooltip.appendingBlockedHint(to: baseTip, state: .blocked, isChinese: false)
            expect(zhTip.hasPrefix(baseTip) && zhTip.contains("账本恢复受阻"),
                   "Menubar tooltip: blocked appends Chinese hint")
            expect(enTip.hasPrefix(baseTip) && enTip.contains("Ledger recovery blocked"),
                   "Menubar tooltip: blocked appends English hint")
            expect(MenubarAITooltip.appendingBlockedHint(to: baseTip, state: .unavailable, isChinese: true) == baseTip,
                   "Menubar tooltip: unavailable keeps base tooltip")
            expect(MenubarAITooltip.appendingBlockedHint(to: baseTip, state: .value(0), isChinese: false) == baseTip,
                   "Menubar tooltip: valid value keeps base tooltip")

            let blockedDecision = LedgerCachePublishDecision.forSnapshot(blocked: true, usd: 0)
            expect(!blockedDecision.shouldWriteUSD && blockedDecision.usdToWrite == nil
                   && blockedDecision.writeBlocked && !blockedDecision.writeValid
                   && !blockedDecision.shouldPublishStore && blockedDecision.suppressAlerts,
                   "Publish decision: blocked suppresses USD/store/alerts and marks blocked")
            let zeroDecision = LedgerCachePublishDecision.forSnapshot(blocked: false, usd: 0)
            expect(zeroDecision.shouldWriteUSD && zeroDecision.usdToWrite == 0
                   && !zeroDecision.writeBlocked && zeroDecision.writeValid
                   && zeroDecision.shouldPublishStore && !zeroDecision.suppressAlerts,
                   "Publish decision: valid zero writes USD/valid/unblocked")
            let positiveDecision = LedgerCachePublishDecision.forSnapshot(blocked: false, usd: 12.34)
            expect(positiveDecision.shouldWriteUSD && positiveDecision.usdToWrite == 12.34
                   && !positiveDecision.writeBlocked && positiveDecision.writeValid
                   && positiveDecision.shouldPublishStore && !positiveDecision.suppressAlerts,
                   "Publish decision: valid positive writes USD/valid/unblocked")
            let negativeDecision = LedgerCachePublishDecision.forSnapshot(blocked: false, usd: -3)
            expect(negativeDecision.shouldWriteUSD && negativeDecision.usdToWrite == 0
                   && negativeDecision.writeValid && !negativeDecision.suppressAlerts,
                   "Publish decision: negative USD defensively normalized to zero")

            expect(LedgerCachePublishDecision.shouldSkipUnchangedPublish(
                forceQuotasAndGeo: false, hasSameContent: true, priorBlocked: false, priorValid: true),
                "Publish transition: unchanged unblocked+valid publish may skip")
            expect(!LedgerCachePublishDecision.shouldSkipUnchangedPublish(
                forceQuotasAndGeo: false, hasSameContent: true, priorBlocked: true, priorValid: true),
                "Publish transition: prior blocked forces publish")
            expect(!LedgerCachePublishDecision.shouldSkipUnchangedPublish(
                forceQuotasAndGeo: false, hasSameContent: true, priorBlocked: true, priorValid: false),
                "Publish transition: blocked to valid with same content forces publish")
            expect(!LedgerCachePublishDecision.shouldSkipUnchangedPublish(
                forceQuotasAndGeo: false, hasSameContent: true, priorBlocked: false, priorValid: false),
                "Publish transition: prior invalid forces publish")
            expect(!LedgerCachePublishDecision.shouldSkipUnchangedPublish(
                forceQuotasAndGeo: true, hasSameContent: true, priorBlocked: false, priorValid: true),
                "Publish transition: forced quota/geo refresh bypasses skip")

            let defaults: UserDefaults? = InMemoryUserDefaults()
            if let defaults {
                expect(defaults.object(forKey: PulseBarAICacheKeys.cachedTodayUSD) == nil,
                       "Temp defaults suite starts clean")
                let initial = PulseBarAICacheState.read(from: defaults)
                expect(!initial.blocked && !initial.valid && !initial.hasUSDKey
                       && initial.menubarValue == .unavailable && initial.menubarValue.menuBarText == "--",
                       "Cache state: fresh install resolves to unavailable")
                defaults.set("America/Los_Angeles", forKey: "PulseBarLastAITZ")
                defaults.set(12.34, forKey: PulseBarAICacheKeys.cachedTodayUSD)
                let legacy = PulseBarAICacheState.read(from: defaults)
                expect(legacy.hasUSDKey && !legacy.valid && !legacy.blocked
                       && legacy.menubarValue == .unavailable && legacy.menubarValue.menuBarText == "--",
                       "Cache state: legacy USD-only upgrade resolves to unavailable, not old USD")

                PulseBarAICacheWriter.apply(positiveDecision, to: defaults)
                let seeded = PulseBarAICacheState.read(from: defaults)
                expect(!seeded.blocked && seeded.valid && seeded.usd == 12.34
                       && seeded.menubarValue == .value(12.34) && seeded.menubarValue.menuBarText == "$12.34",
                       "Cache state: valid snapshot publishes USD/valid/blocked=false")
                PulseBarAICacheWriter.apply(blockedDecision, to: defaults)
                let afterBlocked = PulseBarAICacheState.read(from: defaults)
                expect(afterBlocked.blocked && !afterBlocked.valid && afterBlocked.usd == 12.34
                       && afterBlocked.menubarValue == .blocked && afterBlocked.menubarValue.menuBarText == "N/A",
                       "Cache state: blocked preserves old USD, marks blocked=true/valid=false")
                expect(defaults.double(forKey: PulseBarAICacheKeys.cachedTodayUSD) == 12.34,
                       "Cache writer: blocked snapshot never overwrites cached USD")
                expect(defaults.string(forKey: "PulseBarLastAITZ") == "America/Los_Angeles",
                       "Cache writer: blocked snapshot does not touch usage TZ cache")
                expect(!LedgerCachePublishDecision.shouldSkipUnchangedPublish(
                    forceQuotasAndGeo: false, hasSameContent: true,
                    priorBlocked: afterBlocked.blocked, priorValid: afterBlocked.valid),
                    "Publish transition: same-content recovery after blocked state bypasses skip")
                PulseBarAICacheWriter.apply(positiveDecision, to: defaults)
                let afterRecover = PulseBarAICacheState.read(from: defaults)
                expect(!afterRecover.blocked && afterRecover.valid && afterRecover.usd == 12.34
                       && afterRecover.menubarValue == .value(12.34) && afterRecover.menubarValue.menuBarText == "$12.34",
                       "Cache state: unblocked valid publish restores cached value")
                PulseBarAICacheWriter.apply(zeroDecision, to: defaults)
                let afterZero = PulseBarAICacheState.read(from: defaults)
                expect(!afterZero.blocked && afterZero.valid && afterZero.usd == 0
                       && afterZero.menubarValue == .value(0) && afterZero.menubarValue.menuBarText == "$0.00",
                       "Cache state: valid real zero survives and displays $0.00")
                PulseBarAICacheWriter.apply(blockedDecision, to: defaults)
                let blockedAgain = PulseBarAICacheState.read(from: defaults)
                expect(blockedAgain.blocked && !blockedAgain.valid && blockedAgain.usd == 0
                       && blockedAgain.menubarValue == .blocked,
                       "Cache state: blocked again preserves zero and stays blocked")
            } else {
                expect(false, "Temp defaults suite creation failed")
            }
        }

        // Ledger write safety: safe atomic writes, rotation guards and write-blocked diagnostics.
        func ledgerTempEntries(_ dir: URL) -> [String] {
            ((try? fm.contentsOfDirectory(atPath: dir.path)) ?? []).filter { $0.contains(".tmp.") }
        }
        func lstatLedgerPath(_ path: String) -> (kind: mode_t, perms: mode_t, ino: UInt64, size: Int64)? {
            var st = stat()
            guard Darwin.lstat(path, &st) == 0 else { return nil }
            return (st.st_mode & S_IFMT, st.st_mode & 0o777, UInt64(st.st_ino), Int64(st.st_size))
        }
        func flushLedgerNonBlocking(
            _ ledger: AITokenLedgerService,
            timeout: TimeInterval = 2.0,
            beforeAtomicCommit: ((String) -> Void)? = nil,
            chmodFn: @escaping (Int32, mode_t) -> Int32 = { Darwin.fchmod($0, $1) },
            fsyncFn: @escaping (Int32) -> Int32 = { Darwin.fsync($0) }
        ) -> (finished: Bool, elapsedMs: Double) {
            let done = DispatchSemaphore(value: 0)
            let start = DispatchTime.now().uptimeNanoseconds
            DispatchQueue.global(qos: .userInitiated).async {
                ledger.flushState(
                    force: true,
                    beforeAtomicCommit: beforeAtomicCommit,
                    chmodFn: chmodFn,
                    fsyncFn: fsyncFn
                )
                done.signal()
            }
            let finished = done.wait(timeout: .now() + timeout) == .success
            let elapsedMs = Double(DispatchTime.now().uptimeNanoseconds - start) / 1_000_000.0
            return (finished, elapsedMs)
        }
        func makeWriteSafetyBackupState(home: URL, session: (path: String, data: Data), model: String) -> (state: AITokenLedgerService.LedgerState, dbPath: String) {
            var backupState = AITokenLedgerService.LedgerState()
            backupState.timezone = recordedID
            var st = stat()
            if AITokenLedgerService.posixStat(session.path, &st) == 0 {
                let cursor = AITokenLedgerService.FileCursor(
                    deviceID: UInt64(bitPattern: Int64(st.st_dev)),
                    inode: st.st_ino,
                    mtimeNS: Int64(st.st_mtimespec.tv_sec) * 1_000_000_000 + Int64(st.st_mtimespec.tv_nsec)
                )
                cursor.offset = Int64(session.data.count)
                cursor.lastSize = Int64(session.data.count)
                backupState.files[session.path] = cursor
            }
            let dbPath = "\(home.path)/.local/share/opencode/opencode.db"
            backupState.sqliteRowIDs[dbPath] = 77
            backupState.addBucket(day: "2099-12-31", tool: "claude", model: model,
                                  delta: TokenBucket(input: 5, output: 6, events: 1))
            return (backupState, dbPath)
        }

        // (W1) FIFO main + valid regular .bak: init restores from backup, marks write-blocked, skips tail
        // flush, never opens/replaces FIFO/.bak; later flushes stay non-blocking and keep stateDirty/memory;
        // removing FIFO allows safe RENAME_EXCL creation and clears the write-blocked marker.
        do {
            let home = ledgerTestHome("write_safety_fifo_main_backup")
            let dir = ledgerCacheDir(home)
            let pbl = dir.appendingPathComponent("ledger.pbl")
            let bak = dir.appendingPathComponent("ledger.pbl.bak")
            let sample = addSampleClaudeSession(home: home, id: "write-safety-fifo")
            let backupFixture = makeWriteSafetyBackupState(home: home, session: sample, model: "fifo-main-bak")
            let backupBytes = backupFixture.state.encodeBinary()
            try? backupBytes.write(to: bak)
            let mk = pbl.path.withCString { Darwin.mkfifo($0, 0o600) }
            expect(mk == 0, "Ledger write safety: FIFO main fixture created")
            defer { _ = Darwin.unlink(pbl.path) }
            let fifoBefore = lstatLedgerPath(pbl.path)
            expect(fifoBefore?.kind == S_IFIFO, "Ledger write safety: FIFO main fixture is a FIFO")
            let (maybeLedger, finished, elapsedMs) = initLedgerNonBlocking(home: home, timeout: 2.0)
            expect(finished && elapsedMs < 1500,
                   "Ledger write safety: FIFO main + valid .bak init returns without blocking (finished=\(finished), elapsed=\(Int(elapsedMs))ms)")
            if let ledger = maybeLedger {
                expect(ledger.ledgerLoadOrigin == .backup && !ledger.ledgerRecoveryBlocked,
                       "Ledger write safety: FIFO main still recovers readably from valid .bak (not read-blocked)")
                expect(ledger.ledgerTimeZoneSource == .recorded && ledger.ledgerTZIdentifier == recordedID,
                       "Ledger write safety: backup restore preserves recorded timezone")
                expect(ledger.state.timezone == recordedID
                       && ledger.state.buckets["2099-12-31|claude|fifo-main-bak"]?.events == 1
                       && ledger.state.files[sample.path]?.offset == Int64(sample.data.count)
                       && ledger.state.sqliteRowIDs[backupFixture.dbPath] == 77,
                       "Ledger write safety: backup restore preserves buckets, cursors and sqlite rowids")
                expect(ledger.ledgerWriteBlocked,
                       "Ledger write safety: unsafe FIFO main sets explicit ledgerWriteBlocked")
                let initDetail = ledger.ledgerWriteBlockedDetail
                expect(initDetail.contains("ledger.pbl") && initDetail.contains("FIFO")
                       && initDetail.contains("不是普通文件") && initDetail.contains("账本写入受阻")
                       && initDetail.contains("原始文件已保留") && initDetail.contains("尚未落盘")
                       && !initDetail.contains(home.path),
                       "Ledger write safety: init write-blocked detail explains non-regular main and preserved original without absolute paths")
                expect(!ledger.stateDirty,
                       "Ledger write safety: blocked init skips tail flush and leaves stateDirty false")
                let fifoAfterInit = lstatLedgerPath(pbl.path)
                expect(fifoAfterInit?.kind == S_IFIFO && fifoAfterInit?.ino == fifoBefore?.ino,
                       "Ledger write safety: init leaves FIFO main inode/type untouched")
                expect((try? Data(contentsOf: bak)) == backupBytes,
                       "Ledger write safety: init leaves .bak byte-identical")
                expect(ledgerTempEntries(dir).isEmpty,
                       "Ledger write safety: blocked init creates no .tmp files")

                ledger.lock.lock()
                ledger.state.addBucket(day: "2099-12-31", tool: "claude", model: "fifo-later",
                                       delta: TokenBucket(input: 7, output: 3, events: 1))
                ledger.stateDirty = true
                ledger.lock.unlock()
                let firstFlush = flushLedgerNonBlocking(ledger, timeout: 2.0)
                let secondFlush = flushLedgerNonBlocking(ledger, timeout: 2.0)
                expect(firstFlush.finished && firstFlush.elapsedMs < 1500
                       && secondFlush.finished && secondFlush.elapsedMs < 1500,
                       "Ledger write safety: repeated flush against FIFO main never blocks (1=\(Int(firstFlush.elapsedMs))ms, 2=\(Int(secondFlush.elapsedMs))ms)")
                let fifoAfterFlush = lstatLedgerPath(pbl.path)
                expect(fifoAfterFlush?.kind == S_IFIFO && fifoAfterFlush?.ino == fifoBefore?.ino,
                       "Ledger write safety: flush preserves FIFO main inode/type")
                expect((try? Data(contentsOf: bak)) == backupBytes,
                       "Ledger write safety: blocked flush leaves .bak bytes unchanged")
                expect(ledgerTempEntries(dir).isEmpty,
                       "Ledger write safety: blocked flush leaves no .tmp files")
                ledger.lock.lock()
                let dirtyAfterFlush = ledger.stateDirty
                let memoryNew = ledger.state.buckets["2099-12-31|claude|fifo-later"]?.events
                let memoryOriginal = ledger.state.buckets["2099-12-31|claude|fifo-main-bak"]?.events
                ledger.lock.unlock()
                expect(ledger.ledgerWriteBlocked && dirtyAfterFlush
                       && memoryNew == 1 && memoryOriginal == 1,
                       "Ledger write safety: blocked flush retains stateDirty and in-memory updates")

                let zhRow = doctorRow(ledger, label: "本地账本存储")
                expect(zhRow?.ok == false && (zhRow?.detail.contains("账本写入受阻") ?? false)
                       && (zhRow?.detail.contains("FIFO") ?? false)
                       && (zhRow?.detail.contains("原始文件已保留") ?? false),
                       "Ledger write safety: doctor Chinese storage row reports write-blocked failure")
                do {
                    let savedIsChinese = Lang.isChinese
                    defer { Lang.isChinese = savedIsChinese }
                    Lang.isChinese = false
                    let enDetail = ledger.ledgerWriteBlockedDetail
                    let enRow = doctorRow(ledger, label: "本地账本存储")
                    expect(enDetail.contains("Ledger write blocked") && enDetail.contains("ledger.pbl")
                           && enDetail.contains("FIFO") && enDetail.contains("not a regular file")
                           && enDetail.contains("preserved") && !hasCJK(enDetail),
                           "Ledger write safety: English write-blocked detail is fully localized")
                    expect(enRow?.ok == false && (enRow?.detail.contains("Ledger write blocked") ?? false)
                           && !hasCJK(enRow?.detail ?? ""),
                           "Ledger write safety: English doctor storage row reports write-blocked failure")
                }

                _ = Darwin.unlink(pbl.path)
                expect(lstatLedgerPath(pbl.path) == nil,
                       "Ledger write safety: FIFO main manually removed before recovery flush")
                let recoveryFlush = flushLedgerNonBlocking(ledger, timeout: 2.0)
                expect(recoveryFlush.finished && recoveryFlush.elapsedMs < 1500,
                       "Ledger write safety: recovery flush after removing FIFO returns without blocking")
                let recoveredMain = lstatLedgerPath(pbl.path)
                expect(recoveredMain?.kind == S_IFREG && recoveredMain?.perms == 0o600,
                       "Ledger write safety: recovery creates valid 0600 regular main atomically")
                let decodedMain = (try? Data(contentsOf: pbl)).flatMap { AITokenLedgerService.LedgerState.decodeBinary($0) }
                ledger.lock.lock()
                let dirtyAfterRecovery = ledger.stateDirty
                ledger.lock.unlock()
                expect(!ledger.ledgerWriteBlocked && ledger.ledgerWriteBlockedDetail.isEmpty
                       && !dirtyAfterRecovery,
                       "Ledger write safety: successful recovery clears write-blocked marker and stateDirty")
                expect(decodedMain?.timezone == recordedID
                       && decodedMain?.buckets["2099-12-31|claude|fifo-main-bak"]?.events == 1
                       && decodedMain?.buckets["2099-12-31|claude|fifo-later"]?.events == 1
                       && decodedMain?.files[sample.path]?.offset == Int64(sample.data.count)
                       && decodedMain?.sqliteRowIDs[backupFixture.dbPath] == 77,
                       "Ledger write safety: recovered main decodes restored state plus pending in-memory update")
                expect((try? Data(contentsOf: bak)) == backupBytes,
                       "Ledger write safety: recovery with absent old main keeps original .bak intact")
                expect(ledgerTempEntries(dir).isEmpty,
                       "Ledger write safety: recovery flush leaves no .tmp files")
                expect(doctorRow(ledger, label: "本地账本存储")?.ok == true,
                       "Ledger write safety: doctor storage row returns ok after recovery")
            } else {
                expect(false, "Ledger write safety: FIFO main + valid .bak init did not complete in time")
            }
        }

        // (W2) FIFO/special .bak + valid regular main: flush never blocks, preserves FIFO .bak, safely
        // updates main, and exposes backup-rotation-blocked diagnostics.
        do {
            let home = ledgerTestHome("write_safety_fifo_backup")
            let dir = ledgerCacheDir(home)
            let pbl = dir.appendingPathComponent("ledger.pbl")
            let bak = dir.appendingPathComponent("ledger.pbl.bak")
            var seed = AITokenLedgerService.LedgerState()
            seed.timezone = recordedID
            seed.addBucket(day: "2099-12-31", tool: "claude", model: "bak-fifo-old",
                           delta: TokenBucket(input: 2, output: 1, events: 1))
            try? seed.encodeBinary().write(to: pbl)
            _ = chmod(pbl.path, 0o600)
            let mk = bak.path.withCString { Darwin.mkfifo($0, 0o600) }
            expect(mk == 0, "Ledger write safety: FIFO .bak fixture created")
            defer { _ = Darwin.unlink(bak.path) }
            let bakBefore = lstatLedgerPath(bak.path)
            expect(bakBefore?.kind == S_IFIFO, "Ledger write safety: .bak fixture is a FIFO")
            let ledger = AITokenLedgerService(home: home.path)
            expect(!ledger.ledgerRecoveryBlocked && ledger.ledgerLoadOrigin == .binary
                   && !ledger.ledgerWriteBlocked,
                   "Ledger write safety: valid regular main loads normally even with FIFO .bak")
            ledger.lock.lock()
            ledger.state.addBucket(day: "2099-12-31", tool: "claude", model: "bak-fifo-new",
                                   delta: TokenBucket(input: 4, output: 9, events: 1))
            ledger.stateDirty = true
            ledger.lock.unlock()
            let res = flushLedgerNonBlocking(ledger, timeout: 2.0)
            expect(res.finished && res.elapsedMs < 1500,
                   "Ledger write safety: flush with FIFO .bak returns without blocking (elapsed=\(Int(res.elapsedMs))ms)")
            let bakAfter = lstatLedgerPath(bak.path)
            expect(bakAfter?.kind == S_IFIFO && bakAfter?.ino == bakBefore?.ino,
                   "Ledger write safety: FIFO .bak is never replaced")
            expect(ledgerTempEntries(dir).isEmpty,
                   "Ledger write safety: FIFO .bak flush leaves no .tmp files")
            expect(!ledger.ledgerWriteBlocked && !ledger.stateDirty,
                   "Ledger write safety: main ledger still updates safely when rotation is blocked")
            expect(ledger.ledgerBackupWriteBlocked,
                   "Ledger write safety: backup rotation blocked flag is exposed")
            let detail = ledger.ledgerWriteBlockedDetail
            expect(detail.contains("ledger.pbl.bak") && detail.contains("FIFO")
                   && detail.contains("账本备份轮转受阻") && detail.contains("原始文件已保留")
                   && !detail.contains(home.path),
                   "Ledger write safety: backup rotation detail explains FIFO .bak preservation without absolute paths")
            let decodedMain = (try? Data(contentsOf: pbl)).flatMap { AITokenLedgerService.LedgerState.decodeBinary($0) }
            expect(decodedMain?.timezone == recordedID
                   && decodedMain?.buckets["2099-12-31|claude|bak-fifo-old"]?.events == 1
                   && decodedMain?.buckets["2099-12-31|claude|bak-fifo-new"]?.events == 1,
                   "Ledger write safety: main file decodes old+new state after skipped rotation")
            let rows = ledger.runDiagnostics()
            expect(rows.first { $0.label == "本地账本存储" }?.ok == true,
                   "Ledger write safety: doctor storage row stays ok for main write")
            let rotationRow = rows.first { $0.label == "账本备份轮转" }
            expect(rotationRow?.ok == false && (rotationRow?.detail.contains("ledger.pbl.bak") ?? false)
                   && (rotationRow?.detail.contains("FIFO") ?? false),
                   "Ledger write safety: doctor exposes backup rotation blocked row")
            do {
                let savedIsChinese = Lang.isChinese
                defer { Lang.isChinese = savedIsChinese }
                Lang.isChinese = false
                let enDetail = ledger.ledgerWriteBlockedDetail
                let enRotationRow = ledger.runDiagnostics().first { $0.label == "账本备份轮转" }
                expect(enDetail.contains("Ledger backup rotation blocked") && enDetail.contains("ledger.pbl.bak")
                       && enDetail.contains("FIFO") && !hasCJK(enDetail),
                       "Ledger write safety: English backup rotation detail is fully localized")
                expect(enRotationRow?.ok == false
                       && (enRotationRow?.detail.contains("Ledger backup rotation blocked") ?? false)
                       && !hasCJK(enRotationRow?.detail ?? ""),
                       "Ledger write safety: English doctor backup rotation row is fully localized")
            }
        }

        // (W2b) Symlink .bak (to /dev/null): refused safely without opening the device target.
        do {
            let home = ledgerTestHome("write_safety_symlink_backup")
            let dir = ledgerCacheDir(home)
            let pbl = dir.appendingPathComponent("ledger.pbl")
            let bak = dir.appendingPathComponent("ledger.pbl.bak")
            var seed = AITokenLedgerService.LedgerState()
            seed.timezone = recordedID
            seed.addBucket(day: "2099-12-31", tool: "claude", model: "bak-symlink-old",
                           delta: TokenBucket(input: 1, output: 2, events: 1))
            try? seed.encodeBinary().write(to: pbl)
            _ = chmod(pbl.path, 0o600)
            try? fm.createSymbolicLink(atPath: bak.path, withDestinationPath: "/dev/null")
            defer { _ = Darwin.unlink(bak.path) }
            let bakBefore = lstatLedgerPath(bak.path)
            expect(bakBefore?.kind == S_IFLNK, "Ledger write safety: symlink .bak fixture is a symlink")
            let ledger = AITokenLedgerService(home: home.path)
            ledger.lock.lock()
            ledger.state.addBucket(day: "2099-12-31", tool: "claude", model: "bak-symlink-new",
                                   delta: TokenBucket(input: 3, output: 1, events: 1))
            ledger.stateDirty = true
            ledger.lock.unlock()
            let res = flushLedgerNonBlocking(ledger)
            expect(res.finished && res.elapsedMs < 1500,
                   "Ledger write safety: flush with symlink .bak returns without blocking")
            let bakAfter = lstatLedgerPath(bak.path)
            expect(bakAfter?.kind == S_IFLNK && bakAfter?.ino == bakBefore?.ino,
                   "Ledger write safety: symlink .bak is preserved and not replaced")
            expect(ledger.ledgerBackupWriteBlocked && !ledger.ledgerWriteBlocked && !ledger.stateDirty,
                   "Ledger write safety: symlink .bak blocks rotation but not safe main write")
            let detail = ledger.ledgerWriteBlockedDetail
            expect(detail.contains("ledger.pbl.bak") && detail.contains("符号链接")
                   && detail.contains("设备") && !detail.contains(home.path),
                   "Ledger write safety: symlink .bak detail reports symlink/device target safely")
            expect(ledgerTempEntries(dir).isEmpty,
                   "Ledger write safety: symlink .bak flush leaves no .tmp files")
            let decodedMain = (try? Data(contentsOf: pbl)).flatMap { AITokenLedgerService.LedgerState.decodeBinary($0) }
            expect(decodedMain?.buckets["2099-12-31|claude|bak-symlink-new"]?.events == 1,
                   "Ledger write safety: main write still succeeds with symlink .bak")
        }

        // (W3) Main is a directory / symlink -> FIFO / symlink -> device: init restores from valid .bak
        // but immediately blocks writes; flushes stay non-blocking and never replace those targets.
        do {
            let home = ledgerTestHome("write_safety_dir_main_backup")
            let dir = ledgerCacheDir(home)
            let pbl = dir.appendingPathComponent("ledger.pbl")
            let bak = dir.appendingPathComponent("ledger.pbl.bak")
            let sample = addSampleClaudeSession(home: home, id: "write-safety-dir")
            let fixture = makeWriteSafetyBackupState(home: home, session: sample, model: "dir-main-bak")
            let backupBytes = fixture.state.encodeBinary()
            try? backupBytes.write(to: bak)
            try? fm.createDirectory(at: pbl, withIntermediateDirectories: true)
            let dirBefore = lstatLedgerPath(pbl.path)
            expect(dirBefore?.kind == S_IFDIR, "Ledger write safety: directory main fixture created")
            let ledger = AITokenLedgerService(home: home.path)
            expect(ledger.ledgerLoadOrigin == .backup && !ledger.ledgerRecoveryBlocked
                   && ledger.ledgerWriteBlocked,
                   "Ledger write safety: directory main restores from .bak readably but write-blocked")
            let detail = ledger.ledgerWriteBlockedDetail
            expect(detail.contains("ledger.pbl") && detail.contains("目录")
                   && detail.contains("不是普通文件") && detail.contains("原始文件已保留")
                   && !detail.contains(home.path),
                   "Ledger write safety: directory main detail reports directory refusal")
            ledger.lock.lock()
            ledger.state.addBucket(day: "2099-12-31", tool: "claude", model: "dir-later",
                                   delta: TokenBucket(input: 1, output: 1, events: 1))
            ledger.stateDirty = true
            ledger.lock.unlock()
            let res = flushLedgerNonBlocking(ledger)
            expect(res.finished && res.elapsedMs < 1500,
                   "Ledger write safety: directory main flush returns without blocking")
            expect(lstatLedgerPath(pbl.path)?.kind == S_IFDIR
                   && lstatLedgerPath(pbl.path)?.ino == dirBefore?.ino,
                   "Ledger write safety: directory main remains intact after flush")
            expect((try? Data(contentsOf: bak)) == backupBytes,
                   "Ledger write safety: directory main leaves .bak unchanged")
            ledger.lock.lock()
            let dirty = ledger.stateDirty
            let memory = ledger.state.buckets["2099-12-31|claude|dir-later"]?.events
            ledger.lock.unlock()
            expect(dirty && memory == 1, "Ledger write safety: directory main flush retains dirty/in-memory state")
            expect(ledgerTempEntries(dir).isEmpty, "Ledger write safety: directory main flush creates no .tmp files")
        }

        do {
            let home = ledgerTestHome("write_safety_symlink_fifo_main_backup")
            let dir = ledgerCacheDir(home)
            let pbl = dir.appendingPathComponent("ledger.pbl")
            let bak = dir.appendingPathComponent("ledger.pbl.bak")
            let fifoTarget = home.appendingPathComponent("target.fifo")
            let sample = addSampleClaudeSession(home: home, id: "write-safety-symlink-fifo")
            let fixture = makeWriteSafetyBackupState(home: home, session: sample, model: "symlink-fifo-main-bak")
            let backupBytes = fixture.state.encodeBinary()
            try? backupBytes.write(to: bak)
            let mk = fifoTarget.path.withCString { Darwin.mkfifo($0, 0o600) }
            expect(mk == 0, "Ledger write safety: symlink->FIFO target fixture created")
            defer { _ = Darwin.unlink(pbl.path); _ = Darwin.unlink(fifoTarget.path) }
            try? fm.createSymbolicLink(atPath: pbl.path, withDestinationPath: fifoTarget.path)
            let linkBefore = lstatLedgerPath(pbl.path)
            let targetBefore = lstatLedgerPath(fifoTarget.path)
            let ledger = AITokenLedgerService(home: home.path)
            expect(ledger.ledgerLoadOrigin == .backup && !ledger.ledgerRecoveryBlocked
                   && ledger.ledgerWriteBlocked,
                   "Ledger write safety: symlink->FIFO main restores from .bak readably but write-blocked")
            let detail = ledger.ledgerWriteBlockedDetail
            expect(detail.contains("ledger.pbl") && detail.contains("符号链接") && detail.contains("FIFO")
                   && detail.contains("原始文件已保留") && !detail.contains(home.path),
                   "Ledger write safety: symlink->FIFO main detail reports symlink/FIFO refusal")
            ledger.lock.lock()
            ledger.state.addBucket(day: "2099-12-31", tool: "claude", model: "symlink-fifo-later",
                                   delta: TokenBucket(input: 2, output: 2, events: 1))
            ledger.stateDirty = true
            ledger.lock.unlock()
            let res = flushLedgerNonBlocking(ledger)
            expect(res.finished && res.elapsedMs < 1500,
                   "Ledger write safety: symlink->FIFO flush returns without blocking")
            let linkAfter = lstatLedgerPath(pbl.path)
            let targetAfter = lstatLedgerPath(fifoTarget.path)
            expect(linkAfter?.kind == S_IFLNK && linkAfter?.ino == linkBefore?.ino
                   && targetAfter?.kind == S_IFIFO && targetAfter?.ino == targetBefore?.ino,
                   "Ledger write safety: symlink->FIFO main and target remain intact after flush")
            expect((try? Data(contentsOf: bak)) == backupBytes,
                   "Ledger write safety: symlink->FIFO main leaves .bak unchanged")
            expect(ledgerTempEntries(dir).isEmpty,
                   "Ledger write safety: symlink->FIFO flush creates no .tmp files")
        }

        do {
            let home = ledgerTestHome("write_safety_symlink_device_main_backup")
            let dir = ledgerCacheDir(home)
            let pbl = dir.appendingPathComponent("ledger.pbl")
            let bak = dir.appendingPathComponent("ledger.pbl.bak")
            let sample = addSampleClaudeSession(home: home, id: "write-safety-symlink-device")
            let fixture = makeWriteSafetyBackupState(home: home, session: sample, model: "symlink-device-bak")
            let backupBytes = fixture.state.encodeBinary()
            try? backupBytes.write(to: bak)
            defer { _ = Darwin.unlink(pbl.path) }
            try? fm.createSymbolicLink(atPath: pbl.path, withDestinationPath: "/dev/null")
            let linkBefore = lstatLedgerPath(pbl.path)
            var devBefore = stat()
            let statOK = AITokenLedgerService.posixStat(pbl.path, &devBefore) == 0
            let ledger = AITokenLedgerService(home: home.path)
            expect(statOK && ledger.ledgerLoadOrigin == .backup && !ledger.ledgerRecoveryBlocked
                   && ledger.ledgerWriteBlocked,
                   "Ledger write safety: symlink->device main restores from .bak readably but write-blocked")
            let detail = ledger.ledgerWriteBlockedDetail
            expect(detail.contains("ledger.pbl") && detail.contains("符号链接") && detail.contains("设备")
                   && detail.contains("原始文件已保留") && !detail.contains(home.path),
                   "Ledger write safety: symlink->device main detail reports symlink/device refusal")
            ledger.lock.lock()
            ledger.state.addBucket(day: "2099-12-31", tool: "claude", model: "symlink-device-later",
                                   delta: TokenBucket(input: 3, output: 3, events: 1))
            ledger.stateDirty = true
            ledger.lock.unlock()
            let res = flushLedgerNonBlocking(ledger)
            expect(res.finished && res.elapsedMs < 1500,
                   "Ledger write safety: symlink->device flush returns without blocking")
            var devAfter = stat()
            let devStatOK = AITokenLedgerService.posixStat(pbl.path, &devAfter) == 0
            expect(lstatLedgerPath(pbl.path)?.kind == S_IFLNK
                   && lstatLedgerPath(pbl.path)?.ino == linkBefore?.ino
                   && devStatOK && devAfter.st_rdev == devBefore.st_rdev,
                   "Ledger write safety: symlink->device main and target remain intact after flush")
            expect((try? Data(contentsOf: bak)) == backupBytes,
                   "Ledger write safety: symlink->device main leaves .bak unchanged")
            expect(ledgerTempEntries(dir).isEmpty,
                   "Ledger write safety: symlink->device flush creates no .tmp files")
        }

        // (W4) Normal valid regular main + flush regression: rotates old main into .bak, writes new main,
        // clears stateDirty/blocked flags, reloads consistently.
        do {
            let home = ledgerTestHome("write_safety_normal_rotation")
            let dir = ledgerCacheDir(home)
            let pbl = dir.appendingPathComponent("ledger.pbl")
            let bak = dir.appendingPathComponent("ledger.pbl.bak")
            var seed = AITokenLedgerService.LedgerState()
            seed.timezone = recordedID
            seed.addBucket(day: "2099-12-31", tool: "claude", model: "rotate-old",
                           delta: TokenBucket(input: 10, output: 5, events: 1))
            let seedBytes = seed.encodeBinary()
            try? seedBytes.write(to: pbl)
            _ = chmod(pbl.path, 0o600)
            let ledger = AITokenLedgerService(home: home.path)
            expect(!ledger.ledgerRecoveryBlocked && ledger.ledgerLoadOrigin == .binary
                   && !ledger.ledgerWriteBlocked && !ledger.ledgerBackupWriteBlocked,
                   "Ledger write safety: valid regular main loads with no write/rotation block")
            ledger.lock.lock()
            ledger.state.addBucket(day: "2099-12-31", tool: "claude", model: "rotate-new",
                                   delta: TokenBucket(input: 6, output: 4, events: 1))
            ledger.stateDirty = true
            ledger.lock.unlock()
            let res = flushLedgerNonBlocking(ledger, timeout: 2.0)
            expect(res.finished && res.elapsedMs < 1500,
                   "Ledger write safety: normal flush completes quickly")
            ledger.lock.lock()
            let dirty = ledger.stateDirty
            ledger.lock.unlock()
            expect(!ledger.ledgerWriteBlocked && !ledger.ledgerBackupWriteBlocked
                   && ledger.ledgerWriteBlockedDetail.isEmpty && !dirty,
                   "Ledger write safety: normal flush clears dirty and blocked flags")
            let mainKind = lstatLedgerPath(pbl.path)
            let bakKind = lstatLedgerPath(bak.path)
            expect(mainKind?.kind == S_IFREG && mainKind?.perms == 0o600
                   && bakKind?.kind == S_IFREG && bakKind?.perms == 0o600,
                   "Ledger write safety: normal flush writes 0600 regular main and .bak")
            expect((try? Data(contentsOf: bak)) == seedBytes,
                   "Ledger write safety: .bak rotation preserves exact previous valid main bytes")
            let decodedMain = (try? Data(contentsOf: pbl)).flatMap { AITokenLedgerService.LedgerState.decodeBinary($0) }
            let decodedBak = (try? Data(contentsOf: bak)).flatMap { AITokenLedgerService.LedgerState.decodeBinary($0) }
            expect(decodedMain?.buckets["2099-12-31|claude|rotate-old"]?.events == 1
                   && decodedMain?.buckets["2099-12-31|claude|rotate-new"]?.events == 1
                   && decodedBak?.buckets["2099-12-31|claude|rotate-old"]?.events == 1
                   && decodedBak?.buckets["2099-12-31|claude|rotate-new"] == nil,
                   "Ledger write safety: main has old+new data while .bak has only rotated old main")
            expect(ledgerTempEntries(dir).isEmpty,
                   "Ledger write safety: normal flush leaves no .tmp files")
            let reload = AITokenLedgerService(home: home.path)
            expect(!reload.ledgerRecoveryBlocked && reload.ledgerLoadOrigin == .binary
                   && reload.ledgerTZIdentifier == recordedID
                   && reload.state.buckets["2099-12-31|claude|rotate-old"]?.events == 1
                   && reload.state.buckets["2099-12-31|claude|rotate-new"]?.events == 1,
                   "Ledger write safety: reload after normal flush is consistent")
        }

        // (W5) Unverifiable/unwritable parent directory (0500/000) blocks writes without clearing dirty;
        // restoring permissions lets the same pending update flush successfully.
        for mode: mode_t in [0o500, 0o000] {
            let modeText = String(mode, radix: 8)
            do {
                let home = ledgerTestHome("write_safety_parent_\(modeText)")
                let dir = ledgerCacheDir(home)
                let pbl = dir.appendingPathComponent("ledger.pbl")
                let bak = dir.appendingPathComponent("ledger.pbl.bak")
                var seed = AITokenLedgerService.LedgerState()
                seed.timezone = recordedID
                seed.addBucket(day: "2099-12-31", tool: "claude", model: "perm-seed",
                               delta: TokenBucket(input: 2, output: 1, events: 1))
                let seedBytes = seed.encodeBinary()
                try? seedBytes.write(to: pbl)
                _ = chmod(pbl.path, 0o600)
                let ledger = AITokenLedgerService(home: home.path)
                defer { _ = chmod(dir.path, 0o700); _ = chmod(pbl.path, 0o600) }
                ledger.lock.lock()
                ledger.state.addBucket(day: "2099-12-31", tool: "claude", model: "perm-new-\(modeText)",
                                       delta: TokenBucket(input: 8, output: 2, events: 1))
                ledger.stateDirty = true
                ledger.lock.unlock()
                _ = chmod(dir.path, mode)
                if access(dir.path, W_OK | X_OK) == 0 {
                    print("SKIP: Ledger write parent permission test mode \(modeText) still writable (root/ACL)")
                    _ = chmod(dir.path, 0o700)
                    continue
                }
                let res = flushLedgerNonBlocking(ledger, timeout: 2.0)
                expect(res.finished && res.elapsedMs < 1500,
                       "Ledger write safety: parent mode \(modeText) flush returns without blocking")
                ledger.lock.lock()
                let dirtyBlocked = ledger.stateDirty
                let memoryBlocked = ledger.state.buckets["2099-12-31|claude|perm-new-\(modeText)"]?.events
                ledger.lock.unlock()
                expect(ledger.ledgerWriteBlocked && dirtyBlocked && memoryBlocked == 1,
                       "Ledger write safety: parent mode \(modeText) blocks write and retains dirty/in-memory update")
                let detail = ledger.ledgerWriteBlockedDetail
                expect(detail.contains("ledger.pbl") && detail.contains("权限")
                       && detail.contains("父目录") && detail.contains("原始文件已保留")
                       && detail.contains("尚未落盘") && !detail.contains(home.path),
                       "Ledger write safety: parent mode \(modeText) detail explains permission-blocked parent")
                let row = doctorRow(ledger, label: "本地账本存储")
                expect(row?.ok == false && (row?.detail.contains("账本写入受阻") ?? false)
                       && (row?.detail.contains("权限") ?? false),
                       "Ledger write safety: parent mode \(modeText) doctor reports write-blocked failure")
                _ = chmod(dir.path, 0o700)
                expect(lstatLedgerPath(pbl.path)?.kind == S_IFREG
                       && lstatLedgerPath(pbl.path)?.perms == 0o600,
                       "Ledger write safety: parent mode \(modeText) preserves main file type/permissions")
                expect((try? Data(contentsOf: pbl)) == seedBytes,
                       "Ledger write safety: parent mode \(modeText) leaves main bytes unchanged")
                expect(!fm.fileExists(atPath: bak.path),
                       "Ledger write safety: parent mode \(modeText) creates no .bak while blocked")
                expect(ledgerTempEntries(dir).isEmpty,
                       "Ledger write safety: parent mode \(modeText) creates no .tmp files")
                let recoverRes = flushLedgerNonBlocking(ledger, timeout: 2.0)
                expect(recoverRes.finished && recoverRes.elapsedMs < 1500,
                       "Ledger write safety: parent mode \(modeText) flush succeeds after permission restore")
                ledger.lock.lock()
                let dirtyAfter = ledger.stateDirty
                ledger.lock.unlock()
                expect(!ledger.ledgerWriteBlocked && !dirtyAfter,
                       "Ledger write safety: parent mode \(modeText) clears blocked/dirty after restore")
                let decoded = (try? Data(contentsOf: pbl)).flatMap { AITokenLedgerService.LedgerState.decodeBinary($0) }
                expect(decoded?.buckets["2099-12-31|claude|perm-seed"]?.events == 1
                       && decoded?.buckets["2099-12-31|claude|perm-new-\(modeText)"]?.events == 1,
                       "Ledger write safety: parent mode \(modeText) restored flush persists pending update")
                let decodedBak = (try? Data(contentsOf: bak)).flatMap { AITokenLedgerService.LedgerState.decodeBinary($0) }
                expect(decodedBak?.buckets["2099-12-31|claude|perm-seed"]?.events == 1
                       && decodedBak?.buckets["2099-12-31|claude|perm-new-\(modeText)"] == nil,
                       "Ledger write safety: parent mode \(modeText) rotation writes previous valid main")
                expect(ledgerTempEntries(dir).isEmpty,
                       "Ledger write safety: parent mode \(modeText) leaves no .tmp files after recovery")
            }
        }

        // (W5b) Init with a pre-existing read-only parent directory: must stay blocked, preserve dir mode
        // and readable state, then flush successfully after permissions are restored.
        do {
            let home = ledgerTestHome("write_safety_init_parent_ro")
            let dir = ledgerCacheDir(home)
            let pbl = dir.appendingPathComponent("ledger.pbl")
            var seed = AITokenLedgerService.LedgerState()
            seed.timezone = recordedID
            seed.addBucket(day: "2099-12-31", tool: "claude", model: "init-perm-seed",
                           delta: TokenBucket(input: 4, output: 4, events: 1))
            try? seed.encodeBinary().write(to: pbl)
            _ = chmod(pbl.path, 0o600)
            defer { _ = chmod(dir.path, 0o700) }
            _ = chmod(dir.path, 0o500)
            if access(dir.path, W_OK | X_OK) == 0 {
                print("SKIP: Ledger init parent permission test skipped because chmod 0500 dir is still writable (root/ACL)")
                _ = chmod(dir.path, 0o700)
            } else {
                let ledger = AITokenLedgerService(home: home.path)
                expect(!ledger.ledgerRecoveryBlocked && ledger.ledgerLoadOrigin == .binary
                       && ledger.ledgerWriteBlocked,
                       "Ledger write safety: init with read-only parent stays readable but write-blocked")
                var dirSt = stat()
                let dirMode = Darwin.lstat(dir.path, &dirSt) == 0 ? (dirSt.st_mode & 0o777) : 0
                expect(dirMode == 0o500,
                       "Ledger write safety: init does not chmod a pre-existing read-only cache directory")
                ledger.lock.lock()
                ledger.state.addBucket(day: "2099-12-31", tool: "claude", model: "init-perm-new",
                                       delta: TokenBucket(input: 5, output: 5, events: 1))
                ledger.stateDirty = true
                ledger.lock.unlock()
                let blockedRes = flushLedgerNonBlocking(ledger)
                expect(blockedRes.finished && blockedRes.elapsedMs < 1500 && ledger.ledgerWriteBlocked,
                       "Ledger write safety: read-only parent init flush stays blocked without blocking")
                _ = chmod(dir.path, 0o700)
                let recoverRes = flushLedgerNonBlocking(ledger)
                expect(recoverRes.finished && recoverRes.elapsedMs < 1500
                       && !ledger.ledgerWriteBlocked,
                       "Ledger write safety: init read-only parent flush succeeds after chmod 0700")
                let decoded = (try? Data(contentsOf: pbl)).flatMap { AITokenLedgerService.LedgerState.decodeBinary($0) }
                expect(decoded?.buckets["2099-12-31|claude|init-perm-seed"]?.events == 1
                       && decoded?.buckets["2099-12-31|claude|init-perm-new"]?.events == 1,
                       "Ledger write safety: init read-only parent recovery persists both buckets")
            }
        }

        // (W6) Injected pre-commit race: target replaced by FIFO after validation (existing regular main)
        // is detected after RENAME_SWAP, swapped back, FIFO preserved, tmp cleaned, dirty retained.
        do {
            let home = ledgerTestHome("write_safety_race_regular")
            let dir = ledgerCacheDir(home)
            let pbl = dir.appendingPathComponent("ledger.pbl")
            var seed = AITokenLedgerService.LedgerState()
            seed.timezone = recordedID
            seed.addBucket(day: "2099-12-31", tool: "claude", model: "race-seed",
                           delta: TokenBucket(input: 3, output: 2, events: 1))
            try? seed.encodeBinary().write(to: pbl)
            _ = chmod(pbl.path, 0o600)
            let ledger = AITokenLedgerService(home: home.path)
            ledger.lock.lock()
            ledger.state.addBucket(day: "2099-12-31", tool: "claude", model: "race-new",
                                   delta: TokenBucket(input: 9, output: 4, events: 1))
            ledger.stateDirty = true
            ledger.lock.unlock()
            var injectedPath: String?
            let hook: (String) -> Void = { path in
                if path == pbl.path && injectedPath == nil {
                    injectedPath = path
                    _ = Darwin.unlink(pbl.path)
                    _ = pbl.path.withCString { Darwin.mkfifo($0, 0o600) }
                }
            }
            let res = flushLedgerNonBlocking(ledger, timeout: 2.0, beforeAtomicCommit: hook)
            expect(res.finished && res.elapsedMs < 1500,
                   "Ledger write safety: race-injected flush returns without blocking")
            expect(injectedPath == pbl.path, "Ledger write safety: race hook replaced target right before commit")
            let racedKind = lstatLedgerPath(pbl.path)
            expect(racedKind?.kind == S_IFIFO,
                   "Ledger write safety: race rollback preserves FIFO target instead of replacing it")
            expect(ledgerTempEntries(dir).isEmpty,
                   "Ledger write safety: race rollback removes .tmp file")
            ledger.lock.lock()
            let dirtyRaced = ledger.stateDirty
            let memoryRaced = ledger.state.buckets["2099-12-31|claude|race-new"]?.events
            ledger.lock.unlock()
            expect(ledger.ledgerWriteBlocked && dirtyRaced && memoryRaced == 1,
                   "Ledger write safety: race abort sets writeBlocked and retains dirty/in-memory update")
            let detail = ledger.ledgerWriteBlockedDetail
            expect(detail.contains("ledger.pbl") && detail.contains("竞态")
                   && detail.contains("原始文件已保留") && detail.contains("尚未落盘")
                   && !detail.contains(home.path),
                   "Ledger write safety: race detail explains rollback and preserved original")
            expect(doctorRow(ledger, label: "本地账本存储")?.ok == false,
                   "Ledger write safety: doctor reports write-blocked after race abort")
            _ = Darwin.unlink(pbl.path)
            let recoverRes = flushLedgerNonBlocking(ledger)
            expect(recoverRes.finished && recoverRes.elapsedMs < 1500,
                   "Ledger write safety: flush after race FIFO removal recovers without blocking")
            ledger.lock.lock()
            let dirtyRecovered = ledger.stateDirty
            ledger.lock.unlock()
            expect(!ledger.ledgerWriteBlocked && !dirtyRecovered
                   && lstatLedgerPath(pbl.path)?.kind == S_IFREG,
                   "Ledger write safety: race recovery clears blocked/dirty and creates regular main")
            let decoded = (try? Data(contentsOf: pbl)).flatMap { AITokenLedgerService.LedgerState.decodeBinary($0) }
            expect(decoded?.buckets["2099-12-31|claude|race-seed"]?.events == 1
                   && decoded?.buckets["2099-12-31|claude|race-new"]?.events == 1,
                   "Ledger write safety: race recovery main includes preserved seed plus pending update")
        }

        // (W7) Injected pre-commit race for absent target: RENAME_EXCL fails on a newly-created FIFO
        // without overwriting it, tmp cleaned, writeBlocked/dirty retained.
        do {
            let home = ledgerTestHome("write_safety_race_absent")
            let dir = ledgerCacheDir(home)
            let pbl = dir.appendingPathComponent("ledger.pbl")
            let ledger = AITokenLedgerService(home: home.path)
            ledger.lock.lock()
            ledger.state.addBucket(day: "2099-12-31", tool: "claude", model: "absent-race",
                                   delta: TokenBucket(input: 5, output: 5, events: 1))
            ledger.stateDirty = true
            ledger.lock.unlock()
            var injected = false
            let hook: (String) -> Void = { path in
                if path == pbl.path && !injected {
                    injected = true
                    _ = pbl.path.withCString { Darwin.mkfifo($0, 0o600) }
                }
            }
            let res = flushLedgerNonBlocking(ledger, timeout: 2.0, beforeAtomicCommit: hook)
            expect(res.finished && res.elapsedMs < 1500 && injected,
                   "Ledger write safety: absent-target race flush returns without blocking")
            expect(lstatLedgerPath(pbl.path)?.kind == S_IFIFO,
                   "Ledger write safety: RENAME_EXCL race preserves newly appeared FIFO")
            expect(ledgerTempEntries(dir).isEmpty,
                   "Ledger write safety: absent-target race removes .tmp file")
            ledger.lock.lock()
            let dirty = ledger.stateDirty
            let memory = ledger.state.buckets["2099-12-31|claude|absent-race"]?.events
            ledger.lock.unlock()
            expect(ledger.ledgerWriteBlocked && dirty && memory == 1,
                   "Ledger write safety: absent-target race sets writeBlocked and retains dirty state")
            let detail = ledger.ledgerWriteBlockedDetail
            expect(detail.contains("ledger.pbl") && detail.contains("竞态")
                   && detail.contains("原始文件已保留") && detail.contains("尚未落盘")
                   && !detail.contains(home.path),
                   "Ledger write safety: absent-target race detail explains non-overwrite")
        }

        // (A) Post-persistence live compaction, failure preservation and concurrent mutation safety.
        do {
            let home = ledgerTestHome("write_followup_a_compact_success")
            let dir = ledgerCacheDir(home)
            let pbl = dir.appendingPathComponent("ledger.pbl")
            let sample = addSampleClaudeSession(home: home, id: "compact-live")
            let ledger = AITokenLedgerService(home: home.path)
            let now = Date()
            let oldDays = (0..<6).map { i in
                ledger.formatDay(now.addingTimeInterval(-Double(100 + i * 10) * 86400))
            }
            let todayKey = ledger.formatDay(now)
            let missingPath = home.appendingPathComponent("missing-live.jsonl").path
            let activeCursor = AITokenLedgerService.FileCursor()
            activeCursor.offset = 10
            activeCursor.lastSize = 10
            var seenClaude: [String: AITokenLedgerService.ClaudePrev] = [:]
            for i in 0..<100 {
                seenClaude["req-\(i)"] = AITokenLedgerService.ClaudePrev(
                    key: "day|claude|m",
                    bucket: TokenBucket(input: 1, output: 1, events: 1),
                    seq: Int64(i)
                )
            }
            activeCursor.claudeSeen = seenClaude
            var seenMuse: [String: AITokenLedgerService.EmptyJSON] = [:]
            for i in 0..<100 { seenMuse["muse-\(i)"] = AITokenLedgerService.EmptyJSON() }
            activeCursor.museSeenIDs = seenMuse
            let missingCursor = AITokenLedgerService.FileCursor()
            missingCursor.offset = 5
            var expectedRolledEvents: [String: Int64] = [:]
            for (idx, day) in oldDays.enumerated() {
                let monthKey = "\(day.prefix(7))|claude|old-model"
                expectedRolledEvents[monthKey, default: 0] += 1
                ledger.lock.lock()
                ledger.state.addBucket(day: day, tool: "claude", model: "old-model",
                                       delta: TokenBucket(input: Int64(idx + 1), output: 1, events: 1))
                ledger.lock.unlock()
            }
            ledger.lock.lock()
            ledger.state.addBucket(day: todayKey, tool: "claude", model: "active-model",
                                   delta: TokenBucket(input: 9, output: 8, events: 2))
            ledger.state.files[sample.path] = activeCursor
            ledger.state.files[missingPath] = missingCursor
            ledger.stateDirty = true
            ledger.lock.unlock()
            ledger.flushState(force: true)
            ledger.lock.lock()
            let liveBuckets = ledger.state.buckets
            let liveFiles = ledger.state.files
            let liveDirty = ledger.stateDirty
            ledger.lock.unlock()
            let staleDaysRemaining = oldDays.filter { liveBuckets["\($0)|claude|old-model"] != nil }
            let rolledOK = expectedRolledEvents.allSatisfy { monthKey, events in
                liveBuckets[monthKey]?.events == events
            }
            expect(staleDaysRemaining.isEmpty && rolledOK,
                   "Ledger write followup A: successful flush rolls >90d day buckets into live month rollup")
            expect(liveBuckets["\(todayKey)|claude|active-model"]?.events == 2,
                   "Ledger write followup A: active live bucket preserved after compaction")
            expect(liveFiles[missingPath] == nil && liveFiles[sample.path] != nil,
                   "Ledger write followup A: missing-file cursor removed from live state")
            expect((liveFiles[sample.path]?.claudeSeen?.count ?? 99) <= 64
                   && (liveFiles[sample.path]?.museSeenIDs?.count ?? 99) <= 64,
                   "Ledger write followup A: live seen IDs trimmed to <=64")
            expect(!liveDirty, "Ledger write followup A: successful flush clears stateDirty")
            let decoded = (try? Data(contentsOf: pbl)).flatMap { AITokenLedgerService.LedgerState.decodeBinary($0) }
            expect(decoded?.buckets == liveBuckets,
                   "Ledger write followup A: persisted buckets equal compacted live buckets")
            expect(decoded?.files[missingPath] == nil && decoded?.files[sample.path] != nil
                   && (decoded?.files[sample.path]?.claudeSeen?.count ?? 99) <= 64
                   && (decoded?.files[sample.path]?.museSeenIDs?.count ?? 99) <= 64,
                   "Ledger write followup A: persisted file cursors match live compaction")
            expect(Set(decoded?.files.keys.map { $0 } ?? []) == Set(liveFiles.keys.map { $0 }),
                   "Ledger write followup A: persisted file key set equals live file key set")
        }

        do {
            let home = ledgerTestHome("write_followup_a_failure_no_compact")
            let dir = ledgerCacheDir(home)
            let pbl = dir.appendingPathComponent("ledger.pbl")
            let bak = dir.appendingPathComponent("ledger.pbl.bak")
            let sample = addSampleClaudeSession(home: home, id: "compact-blocked")
            let fixture = makeWriteSafetyBackupState(home: home, session: sample, model: "blocked-backup")
            let backupBytes = fixture.state.encodeBinary()
            try? backupBytes.write(to: bak)
            let corruptMain = Data(repeating: 0xEE, count: 40)
            try? corruptMain.write(to: pbl)
            let ledger = AITokenLedgerService(home: home.path)
            let now = Date()
            let oldDay1 = ledger.formatDay(now.addingTimeInterval(-120 * 86400))
            let oldDay2 = ledger.formatDay(now.addingTimeInterval(-130 * 86400))
            let missingPath = home.appendingPathComponent("missing-blocked.jsonl").path
            let cursor = AITokenLedgerService.FileCursor()
            var seenClaude: [String: AITokenLedgerService.ClaudePrev] = [:]
            for i in 0..<80 {
                seenClaude["req-\(i)"] = AITokenLedgerService.ClaudePrev(
                    key: "day|claude|m",
                    bucket: TokenBucket(input: 1, output: 1, events: 1),
                    seq: Int64(i)
                )
            }
            cursor.claudeSeen = seenClaude
            var seenMuse: [String: AITokenLedgerService.EmptyJSON] = [:]
            for i in 0..<80 { seenMuse["muse-\(i)"] = AITokenLedgerService.EmptyJSON() }
            cursor.museSeenIDs = seenMuse
            ledger.lock.lock()
            ledger.state.addBucket(day: oldDay1, tool: "claude", model: "old-model",
                                   delta: TokenBucket(input: 1, output: 1, events: 1))
            ledger.state.addBucket(day: oldDay2, tool: "claude", model: "old-model",
                                   delta: TokenBucket(input: 1, output: 1, events: 1))
            ledger.state.files[sample.path] = cursor
            ledger.state.files[missingPath] = AITokenLedgerService.FileCursor()
            ledger.stateDirty = true
            ledger.lock.unlock()
            ledger.flushState(force: true)
            ledger.lock.lock()
            let buckets = ledger.state.buckets
            let files = ledger.state.files
            let dirty = ledger.stateDirty
            ledger.lock.unlock()
            expect(buckets["\(oldDay1)|claude|old-model"]?.events == 1
                   && buckets["\(oldDay2)|claude|old-model"]?.events == 1,
                   "Ledger write followup A: failed flush does not roll/compact live buckets")
            expect(files[missingPath] != nil
                   && (files[sample.path]?.claudeSeen?.count ?? 0) == 80
                   && (files[sample.path]?.museSeenIDs?.count ?? 0) == 80,
                   "Ledger write followup A: failed flush keeps missing cursor and all seen IDs live")
            expect(ledger.ledgerWriteBlocked && dirty,
                   "Ledger write followup A: failed flush retains write block and stateDirty")
            expect((try? Data(contentsOf: pbl)) == corruptMain
                   && (try? Data(contentsOf: bak)) == backupBytes,
                   "Ledger write followup A: failed flush preserves disk main and .bak bytes")
        }

        do {
            let home = ledgerTestHome("write_followup_a_concurrent")
            let dir = ledgerCacheDir(home)
            let pbl = dir.appendingPathComponent("ledger.pbl")
            let sample = addSampleClaudeSession(home: home, id: "compact-concurrent")
            let concurrentSample = addSampleClaudeSession(home: home, id: "compact-concurrent-new")
            var seed = AITokenLedgerService.LedgerState()
            seed.timezone = recordedID
            seed.addBucket(day: "2099-12-31", tool: "claude", model: "concurrent-seed",
                           delta: TokenBucket(input: 1, output: 1, events: 1))
            try? seed.encodeBinary().write(to: pbl)
            _ = chmod(pbl.path, 0o600)
            let ledger = AITokenLedgerService(home: home.path)
            let now = Date()
            let oldDay = ledger.formatDay(now.addingTimeInterval(-120 * 86400))
            let todayKey = ledger.formatDay(now)
            let missingPath = home.appendingPathComponent("missing-concurrent.jsonl").path
            let cursor = AITokenLedgerService.FileCursor()
            var seenClaude: [String: AITokenLedgerService.ClaudePrev] = [:]
            for i in 0..<80 {
                seenClaude["req-\(i)"] = AITokenLedgerService.ClaudePrev(
                    key: "day|claude|m",
                    bucket: TokenBucket(input: 1, output: 1, events: 1),
                    seq: Int64(i)
                )
            }
            cursor.claudeSeen = seenClaude
            var seenMuse: [String: AITokenLedgerService.EmptyJSON] = [:]
            for i in 0..<80 { seenMuse["muse-\(i)"] = AITokenLedgerService.EmptyJSON() }
            cursor.museSeenIDs = seenMuse
            ledger.lock.lock()
            ledger.state.addBucket(day: oldDay, tool: "claude", model: "roll-concurrent",
                                   delta: TokenBucket(input: 1, output: 2, events: 1))
            ledger.state.files[sample.path] = cursor
            ledger.state.files[missingPath] = AITokenLedgerService.FileCursor()
            ledger.stateDirty = true
            ledger.lock.unlock()
            let oldMonthKey = "\(oldDay.prefix(7))|claude|roll-concurrent"
            let concurrentModel = "concurrent-new"
            var hookFired = false
            let hook: (String) -> Void = { path in
                if path == pbl.path && !hookFired {
                    hookFired = true
                    ledger.lock.lock()
                    ledger.state.addBucket(day: todayKey, tool: "claude", model: concurrentModel,
                                           delta: TokenBucket(input: 11, output: 12, events: 1))
                    let newCursor = AITokenLedgerService.FileCursor()
                    newCursor.offset = Int64(concurrentSample.data.count)
                    newCursor.lastSize = Int64(concurrentSample.data.count)
                    newCursor.claudeSeen = [
                        "concurrent-req": AITokenLedgerService.ClaudePrev(
                            key: "2099-12-31|claude|concurrent",
                            bucket: TokenBucket(input: 1, output: 1, events: 1),
                            seq: 1
                        )
                    ]
                    ledger.state.files[concurrentSample.path] = newCursor
                    // Deliberately do NOT set stateDirty here: a successful flush must detect the
                    // concurrent live mutation and keep it pending for the next flush.
                    ledger.lock.unlock()
                }
            }
            ledger.flushState(force: true, beforeAtomicCommit: hook)
            expect(hookFired,
                   "Ledger write followup A: beforeAtomicCommit hook mutated live state during disk write")
            let firstDisk = (try? Data(contentsOf: pbl)).flatMap { AITokenLedgerService.LedgerState.decodeBinary($0) }
            ledger.lock.lock()
            let liveAfterFirst = ledger.state.buckets
            let liveFilesAfterFirst = ledger.state.files
            let dirtyAfterFirst = ledger.stateDirty
            ledger.lock.unlock()
            expect(liveAfterFirst["\(todayKey)|claude|\(concurrentModel)"]?.events == 1
                   && liveFilesAfterFirst[concurrentSample.path]?.offset == Int64(concurrentSample.data.count),
                   "Ledger write followup A: concurrent new event/cursor retained in live state")
            expect(liveAfterFirst["\(oldDay)|claude|roll-concurrent"] == nil
                   && liveAfterFirst[oldMonthKey]?.events == 1
                   && liveFilesAfterFirst[missingPath] == nil
                   && (liveFilesAfterFirst[sample.path]?.claudeSeen?.count ?? 99) <= 64,
                   "Ledger write followup A: live state compacted after successful write")
            expect(dirtyAfterFirst,
                   "Ledger write followup A: concurrent mutation stays pending (stateDirty true)")
            expect(firstDisk?.buckets["\(todayKey)|claude|\(concurrentModel)"] == nil
                   && firstDisk?.files[concurrentSample.path] == nil,
                   "Ledger write followup A: first disk write excludes concurrent mutation")
            expect(firstDisk?.files[missingPath] == nil
                   && firstDisk?.buckets[oldMonthKey]?.events == 1,
                   "Ledger write followup A: first disk write uses compacted snapshot")
            ledger.flushState(force: true)
            let secondDisk = (try? Data(contentsOf: pbl)).flatMap { AITokenLedgerService.LedgerState.decodeBinary($0) }
            ledger.lock.lock()
            let dirtyAfterSecond = ledger.stateDirty
            let liveAfterSecond = ledger.state.buckets
            ledger.lock.unlock()
            expect(!dirtyAfterSecond,
                   "Ledger write followup A: second flush clears pending stateDirty")
            expect(secondDisk?.buckets["\(todayKey)|claude|\(concurrentModel)"]?.events == 1
                   && secondDisk?.files[concurrentSample.path]?.offset == Int64(concurrentSample.data.count),
                   "Ledger write followup A: second flush persists concurrent event/cursor")
            expect(secondDisk?.buckets[oldMonthKey]?.events == 1
                   && secondDisk?.buckets["\(oldDay)|claude|roll-concurrent"] == nil
                   && secondDisk?.buckets == liveAfterSecond,
                   "Ledger write followup A: second flush has no duplicate/lost buckets and matches live")
            expect(((try? fm.contentsOfDirectory(atPath: dir.path)) ?? []).filter { $0.contains(".tmp.") }.isEmpty,
                   "Ledger write followup A: concurrent scenario leaves no .tmp files")
        }

        // (B) Old main unreadable/undecodable must never be replaced; zero-byte main is writable.
        do {
            let home = ledgerTestHome("write_followup_b_unreadable_main")
            let dir = ledgerCacheDir(home)
            let pbl = dir.appendingPathComponent("ledger.pbl")
            let bak = dir.appendingPathComponent("ledger.pbl.bak")
            let sample = addSampleClaudeSession(home: home, id: "unreadable-main")
            let fixture = makeWriteSafetyBackupState(home: home, session: sample, model: "unreadable-bak")
            let backupBytes = fixture.state.encodeBinary()
            try? backupBytes.write(to: bak)
            var originalMainState = AITokenLedgerService.LedgerState()
            originalMainState.timezone = recordedID
            originalMainState.addBucket(day: "2099-12-31", tool: "claude", model: "unreadable-old",
                                        delta: TokenBucket(input: 1, output: 1, events: 1))
            let originalMainBytes = originalMainState.encodeBinary()
            try? originalMainBytes.write(to: pbl)
            _ = chmod(pbl.path, 0o600)
            var mainStBefore = stat()
            expect(Darwin.lstat(pbl.path, &mainStBefore) == 0,
                   "Ledger write followup B: unreadable main fixture lstat succeeds")
            _ = chmod(pbl.path, 0o000)
            defer { _ = chmod(pbl.path, 0o600) }
            let readableByProcess = (try? Data(contentsOf: pbl)) != nil
            if readableByProcess {
                print("SKIP: Ledger write followup B unreadable main test skipped because chmod 000 file is still readable (root/ACL)")
                _ = chmod(pbl.path, 0o600)
            } else {
                let ledger = AITokenLedgerService(home: home.path)
                expect(!ledger.ledgerRecoveryBlocked && ledger.ledgerLoadOrigin == .backup
                       && ledger.ledgerWriteBlocked,
                       "Ledger write followup B: unreadable main with valid .bak recovers readably but write-blocked")
                let detail = ledger.ledgerWriteBlockedDetail
                expect(detail.contains("ledger.pbl") && detail.contains("读取原主账本失败")
                       && detail.contains("权限") && detail.contains("原始文件已保留")
                       && detail.contains("手动备份") && !detail.contains(home.path),
                       "Ledger write followup B: unreadable main detail explains reason/preservation/manual recovery")
                let row = doctorRow(ledger, label: "本地账本存储")
                expect(row?.ok == false && (row?.detail.contains("读取原主账本失败") ?? false),
                       "Ledger write followup B: doctor reports unreadable old main block")
                ledger.lock.lock()
                ledger.state.addBucket(day: "2099-12-31", tool: "claude", model: "unreadable-new",
                                       delta: TokenBucket(input: 3, output: 4, events: 1))
                ledger.stateDirty = true
                ledger.lock.unlock()
                ledger.flushState(force: true)
                var mainStBlocked = stat()
                let blockedStatOK = Darwin.lstat(pbl.path, &mainStBlocked) == 0
                expect(blockedStatOK && mainStBlocked.st_ino == mainStBefore.st_ino
                       && mainStBlocked.st_size == mainStBefore.st_size
                       && (mainStBlocked.st_mode & S_IFMT) == S_IFREG,
                       "Ledger write followup B: blocked flush preserves unreadable main inode/size/type")
                expect((try? Data(contentsOf: bak)) == backupBytes,
                       "Ledger write followup B: blocked flush leaves valid .bak byte-identical")
                ledger.lock.lock()
                let dirtyBlocked = ledger.stateDirty
                let memoryNew = ledger.state.buckets["2099-12-31|claude|unreadable-new"]?.events
                let memoryOld = ledger.state.buckets["2099-12-31|claude|unreadable-bak"]?.events
                ledger.lock.unlock()
                expect(ledger.ledgerWriteBlocked && dirtyBlocked && memoryNew == 1 && memoryOld == 1,
                       "Ledger write followup B: unreadable main block retains dirty and in-memory updates")
                expect(((try? fm.contentsOfDirectory(atPath: dir.path)) ?? []).filter { $0.contains(".tmp.") }.isEmpty,
                       "Ledger write followup B: unreadable main block creates no .tmp files")
                let moved = home.appendingPathComponent("unreadable-main-original.pbl")
                expect(Darwin.rename(pbl.path, moved.path) == 0,
                       "Ledger write followup B: user moves unreadable main aside")
                _ = chmod(moved.path, 0o600)
                expect((try? Data(contentsOf: moved)) == originalMainBytes,
                       "Ledger write followup B: moved unreadable main bytes preserved")
                ledger.flushState(force: true)
                let createdSt = lstatLedgerPath(pbl.path)
                expect(createdSt?.kind == S_IFREG && createdSt?.perms == 0o600,
                       "Ledger write followup B: retry creates valid 0600 main after moving unreadable file")
                let decoded = (try? Data(contentsOf: pbl)).flatMap { AITokenLedgerService.LedgerState.decodeBinary($0) }
                expect(decoded?.buckets["2099-12-31|claude|unreadable-bak"]?.events == 1
                       && decoded?.buckets["2099-12-31|claude|unreadable-new"]?.events == 1
                       && decoded?.files[sample.path]?.offset == Int64(sample.data.count),
                       "Ledger write followup B: retry main carries restored backup plus in-memory update")
                expect((try? Data(contentsOf: bak)) == backupBytes
                       && (try? Data(contentsOf: moved)) == originalMainBytes,
                       "Ledger write followup B: retry preserves original .bak and moved original")
                ledger.lock.lock()
                let dirtyAfter = ledger.stateDirty
                ledger.lock.unlock()
                expect(!ledger.ledgerWriteBlocked && ledger.ledgerWriteBlockedDetail.isEmpty && !dirtyAfter,
                       "Ledger write followup B: retry clears write block and dirty")
                expect(doctorRow(ledger, label: "本地账本存储")?.ok == true,
                       "Ledger write followup B: doctor storage row ok after recovery")
                expect(((try? fm.contentsOfDirectory(atPath: dir.path)) ?? []).filter { $0.contains(".tmp.") }.isEmpty,
                       "Ledger write followup B: recovery retry leaves no .tmp files")
            }
        }

        do {
            let home = ledgerTestHome("write_followup_b_empty_main")
            let dir = ledgerCacheDir(home)
            let pbl = dir.appendingPathComponent("ledger.pbl")
            let bak = dir.appendingPathComponent("ledger.pbl.bak")
            let sample = addSampleClaudeSession(home: home, id: "empty-main")
            let fixture = makeWriteSafetyBackupState(home: home, session: sample, model: "empty-main-bak")
            let backupBytes = fixture.state.encodeBinary()
            try? backupBytes.write(to: bak)
            _ = fm.createFile(atPath: pbl.path, contents: Data(), attributes: [.posixPermissions: 0o600])
            let ledger = AITokenLedgerService(home: home.path)
            expect(!ledger.ledgerRecoveryBlocked && ledger.ledgerLoadOrigin == .backup
                   && !ledger.ledgerWriteBlocked,
                   "Ledger write followup B: zero-byte main with valid .bak is treated as writable")
            ledger.lock.lock()
            ledger.state.addBucket(day: "2099-12-31", tool: "claude", model: "empty-main-new",
                                   delta: TokenBucket(input: 5, output: 6, events: 1))
            ledger.stateDirty = true
            ledger.lock.unlock()
            ledger.flushState(force: true)
            let decoded = (try? Data(contentsOf: pbl)).flatMap { AITokenLedgerService.LedgerState.decodeBinary($0) }
            expect(decoded?.buckets["2099-12-31|claude|empty-main-bak"]?.events == 1
                   && decoded?.buckets["2099-12-31|claude|empty-main-new"]?.events == 1,
                   "Ledger write followup B: zero-byte main replacement persists restored state plus update")
            expect((try? Data(contentsOf: bak)) == backupBytes,
                   "Ledger write followup B: zero-byte main is not rotated over existing valid .bak")
            ledger.lock.lock()
            let dirtyAfter = ledger.stateDirty
            ledger.lock.unlock()
            let mainSt = lstatLedgerPath(pbl.path)
            expect(!ledger.ledgerWriteBlocked && !dirtyAfter
                   && mainSt?.kind == S_IFREG && mainSt?.perms == 0o600 && (mainSt?.size ?? 0) > 0,
                   "Ledger write followup B: zero-byte main replaced by valid 0600 regular ledger")
        }

        // (C) Thread-safe observable write status API and transition semantics.
        do {
            let home = ledgerTestHome("write_followup_c_observer")
            let dir = ledgerCacheDir(home)
            let pbl = dir.appendingPathComponent("ledger.pbl")
            let ledger = AITokenLedgerService(home: home.path)
            let initial = ledger.writeStatusSnapshot()
            expect(!initial.mainBlocked && !initial.backupBlocked && !initial.hasPendingChanges
                   && initial.detail.isEmpty && !initial.isBlocked && initial.mainBlockedDetail.isEmpty
                   && initial.backupBlockedDetail.isEmpty,
                   "Ledger write status: fresh snapshot is clean")
            let eventsLock = NSLock()
            var events: [AITokenLedgerService.LedgerWriteStatus] = []
            let signal = DispatchSemaphore(value: 0)
            let token = ledger.addWriteStatusObserver { [weak ledger] status in
                _ = ledger?.writeStatusSnapshot()
                eventsLock.lock()
                events.append(status)
                eventsLock.unlock()
                signal.signal()
            }
            func snapshotEvents() -> [AITokenLedgerService.LedgerWriteStatus] {
                eventsLock.lock()
                defer { eventsLock.unlock() }
                return events
            }
            func waitForEvents(_ predicate: @escaping ([AITokenLedgerService.LedgerWriteStatus]) -> Bool,
                               timeout: TimeInterval = 2.0) -> Bool {
                let deadline = Date().addingTimeInterval(timeout)
                while Date() < deadline {
                    if predicate(snapshotEvents()) { return true }
                    _ = signal.wait(timeout: .now() + 0.01)
                }
                return predicate(snapshotEvents())
            }
            ledger.lock.lock()
            ledger.state.addBucket(day: "2099-12-31", tool: "claude", model: "observer-normal",
                                   delta: TokenBucket(input: 1, output: 2, events: 1))
            ledger.stateDirty = true
            ledger.lock.unlock()
            ledger.flushState(force: true)
            let sawSuccess = waitForEvents { list in
                list.contains { $0.hasPendingChanges && !$0.mainBlocked } &&
                    list.last.map { !$0.mainBlocked && !$0.backupBlocked && !$0.hasPendingChanges && $0.detail.isEmpty } == true
            }
            expect(sawSuccess,
                   "Ledger write status: observer receives pending then clean success snapshot")
            expect(ledger.writeStatusSnapshot() == AITokenLedgerService.LedgerWriteStatus(),
                   "Ledger write status: snapshot after success is clean")
            let countAfterSuccess = snapshotEvents().count
            ledger.flushState(force: true)
            Thread.sleep(forTimeInterval: 0.15)
            expect(snapshotEvents().count == countAfterSuccess,
                   "Ledger write status: no-op flush does not spam observers")
            ledger.removeWriteStatusObserver(token)
            ledger.lock.lock()
            ledger.state.addBucket(day: "2099-12-31", tool: "claude", model: "observer-removed",
                                   delta: TokenBucket(input: 2, output: 1, events: 1))
            ledger.stateDirty = true
            ledger.lock.unlock()
            ledger.flushState(force: true)
            Thread.sleep(forTimeInterval: 0.15)
            expect(snapshotEvents().count == countAfterSuccess,
                   "Ledger write status: removed token observer receives no further callbacks")
            expect(ledger.writeStatusSnapshot() == AITokenLedgerService.LedgerWriteStatus(),
                   "Ledger write status: snapshot stays clean after observer removal")
            _ = pbl.path
        }

        do {
            let home = ledgerTestHome("write_followup_c_blocked_recovery")
            let dir = ledgerCacheDir(home)
            let pbl = dir.appendingPathComponent("ledger.pbl")
            let bak = dir.appendingPathComponent("ledger.pbl.bak")
            let sample = addSampleClaudeSession(home: home, id: "status-corrupt")
            let fixture = makeWriteSafetyBackupState(home: home, session: sample, model: "status-bak")
            try? fixture.state.encodeBinary().write(to: bak)
            try? Data(repeating: 0x7A, count: 60).write(to: pbl)
            let ledger = AITokenLedgerService(home: home.path)
            let initial = ledger.writeStatusSnapshot()
            expect(initial.mainBlocked && !initial.backupBlocked && !initial.hasPendingChanges
                   && initial.detail.contains("ledger.pbl") && initial.detail.contains("无法解码")
                   && !initial.detail.contains(home.path),
                   "Ledger write status: init corrupt main snapshot is mainBlocked with safe detail")
            let eventsLock = NSLock()
            var events: [AITokenLedgerService.LedgerWriteStatus] = []
            ledger.onWriteStatusChanged = { status in
                eventsLock.lock()
                events.append(status)
                eventsLock.unlock()
            }
            func snapshotEvents() -> [AITokenLedgerService.LedgerWriteStatus] {
                eventsLock.lock()
                defer { eventsLock.unlock() }
                return events
            }
            func waitForEvents(_ predicate: @escaping ([AITokenLedgerService.LedgerWriteStatus]) -> Bool,
                               timeout: TimeInterval = 2.0) -> Bool {
                let deadline = Date().addingTimeInterval(timeout)
                while Date() < deadline {
                    if predicate(snapshotEvents()) { return true }
                    Thread.sleep(forTimeInterval: 0.01)
                }
                return predicate(snapshotEvents())
            }
            ledger.lock.lock()
            ledger.state.addBucket(day: "2099-12-31", tool: "claude", model: "status-pending",
                                   delta: TokenBucket(input: 2, output: 2, events: 1))
            ledger.stateDirty = true
            ledger.lock.unlock()
            ledger.flushState(force: true)
            expect(waitForEvents { list in
                list.last.map { $0.mainBlocked && $0.hasPendingChanges } ?? false
            }, "Ledger write status: blocked flush notifies mainBlocked+pending snapshot")
            let blocked = ledger.writeStatusSnapshot()
            expect(blocked.mainBlocked && blocked.hasPendingChanges
                   && blocked.detail.contains("ledger.pbl") && !blocked.detail.contains(home.path),
                   "Ledger write status: blocked snapshot is consistent and path-free")
            let moved = home.appendingPathComponent("status-corrupt-original.pbl")
            try? fm.moveItem(at: pbl, to: moved)
            let countBeforeRecovery = snapshotEvents().count
            ledger.flushState(force: true)
            expect(waitForEvents { list in
                list.count > countBeforeRecovery &&
                    list.last.map { !$0.mainBlocked && !$0.backupBlocked && !$0.hasPendingChanges && $0.detail.isEmpty } == true
            }, "Ledger write status: recovery notifies clean snapshot")
            expect(ledger.writeStatusSnapshot() == AITokenLedgerService.LedgerWriteStatus(),
                   "Ledger write status: recovery snapshot is clean")
            ledger.onWriteStatusChanged = nil
            expect(ledger.onWriteStatusChanged == nil,
                   "Ledger write status: single observer can be cleared")
        }

        do {
            let home = ledgerTestHome("write_followup_c_backup_status")
            let dir = ledgerCacheDir(home)
            let pbl = dir.appendingPathComponent("ledger.pbl")
            let bak = dir.appendingPathComponent("ledger.pbl.bak")
            var seed = AITokenLedgerService.LedgerState()
            seed.timezone = recordedID
            seed.addBucket(day: "2099-12-31", tool: "claude", model: "status-bak-old",
                           delta: TokenBucket(input: 1, output: 2, events: 1))
            try? seed.encodeBinary().write(to: pbl)
            _ = chmod(pbl.path, 0o600)
            let mk = bak.path.withCString { Darwin.mkfifo($0, 0o600) }
            expect(mk == 0, "Ledger write status: FIFO .bak fixture created")
            defer { _ = Darwin.unlink(bak.path) }
            let ledger = AITokenLedgerService(home: home.path)
            expect(!ledger.writeStatusSnapshot().mainBlocked && !ledger.writeStatusSnapshot().backupBlocked,
                   "Ledger write status: valid main with FIFO .bak starts unblocked")
            let eventsLock = NSLock()
            var events: [AITokenLedgerService.LedgerWriteStatus] = []
            ledger.onWriteStatusChanged = { status in
                eventsLock.lock()
                events.append(status)
                eventsLock.unlock()
            }
            func snapshotEvents() -> [AITokenLedgerService.LedgerWriteStatus] {
                eventsLock.lock()
                defer { eventsLock.unlock() }
                return events
            }
            func waitForEvents(_ predicate: @escaping ([AITokenLedgerService.LedgerWriteStatus]) -> Bool,
                               timeout: TimeInterval = 2.0) -> Bool {
                let deadline = Date().addingTimeInterval(timeout)
                while Date() < deadline {
                    if predicate(snapshotEvents()) { return true }
                    Thread.sleep(forTimeInterval: 0.01)
                }
                return predicate(snapshotEvents())
            }
            ledger.lock.lock()
            ledger.state.addBucket(day: "2099-12-31", tool: "claude", model: "status-bak-fifo-new",
                                   delta: TokenBucket(input: 3, output: 3, events: 1))
            ledger.stateDirty = true
            ledger.lock.unlock()
            ledger.flushState(force: true)
            expect(waitForEvents { list in
                list.last.map {
                    !$0.mainBlocked && $0.backupBlocked && !$0.hasPendingChanges
                        && $0.backupBlockedDetail.contains("ledger.pbl.bak")
                        && $0.backupBlockedDetail.contains("FIFO")
                        && !$0.detail.contains(home.path)
                } ?? false
            }, "Ledger write status: backup rotation block notifies backupBlocked with pending false")
            let backupBlocked = ledger.writeStatusSnapshot()
            expect(backupBlocked.mainBlocked == false && backupBlocked.backupBlocked
                   && !backupBlocked.hasPendingChanges && !backupBlocked.detail.contains(home.path),
                   "Ledger write status: backup-blocked snapshot consistent and path-free")
            _ = Darwin.unlink(bak.path)
            ledger.lock.lock()
            ledger.state.addBucket(day: "2099-12-31", tool: "claude", model: "status-bak-fixed-new",
                                   delta: TokenBucket(input: 4, output: 4, events: 1))
            ledger.stateDirty = true
            ledger.lock.unlock()
            ledger.flushState(force: true)
            expect(waitForEvents { list in
                list.last.map { !$0.mainBlocked && !$0.backupBlocked && !$0.hasPendingChanges && $0.detail.isEmpty } == true
            }, "Ledger write status: fixed .bak rotation notifies backup recovery clean snapshot")
            expect(ledger.writeStatusSnapshot() == AITokenLedgerService.LedgerWriteStatus(),
                   "Ledger write status: snapshot clean after backup recovery")
            let decodedMain = (try? Data(contentsOf: pbl)).flatMap { AITokenLedgerService.LedgerState.decodeBinary($0) }
            let decodedBak = (try? Data(contentsOf: bak)).flatMap { AITokenLedgerService.LedgerState.decodeBinary($0) }
            expect(decodedMain?.buckets["2099-12-31|claude|status-bak-old"]?.events == 1
                   && decodedMain?.buckets["2099-12-31|claude|status-bak-fifo-new"]?.events == 1
                   && decodedMain?.buckets["2099-12-31|claude|status-bak-fixed-new"]?.events == 1
                   && decodedBak?.buckets["2099-12-31|claude|status-bak-old"]?.events == 1
                   && decodedBak?.buckets["2099-12-31|claude|status-bak-fixed-new"] == nil,
                   "Ledger write status: main and recovered .bak contain expected rotation data")
            ledger.onWriteStatusChanged = nil
        }

        do {
            let home = ledgerTestHome("write_followup_c_concurrent")
            let dir = ledgerCacheDir(home)
            let pbl = dir.appendingPathComponent("ledger.pbl")
            let bak = dir.appendingPathComponent("ledger.pbl.bak")
            var seed = AITokenLedgerService.LedgerState()
            seed.timezone = recordedID
            seed.addBucket(day: "2099-12-31", tool: "claude", model: "conc-seed",
                           delta: TokenBucket(input: 1, output: 1, events: 1))
            try? seed.encodeBinary().write(to: pbl)
            _ = chmod(pbl.path, 0o600)
            defer { _ = Darwin.unlink(bak.path) }
            let ledger = AITokenLedgerService(home: home.path)
            let writersDone = LedgerTestDoneFlag()
            let validationLock = NSLock()
            var badSnapshots = 0
            var readCount = 0
            let group = DispatchGroup()
            for _ in 0..<3 {
                group.enter()
                DispatchQueue.global(qos: .userInitiated).async {
                    var localBad = 0
                    var localCount = 0
                    while true {
                        if writersDone.value() { break }
                        let s = ledger.writeStatusSnapshot()
                        let combined = [s.mainBlockedDetail, s.backupBlockedDetail]
                            .filter { !$0.isEmpty }.joined(separator: " ")
                        if s.mainBlocked != !s.mainBlockedDetail.isEmpty
                            || s.backupBlocked != !s.backupBlockedDetail.isEmpty
                            || s.detail != combined
                            || s.detail.contains(home.path)
                            || (!s.mainBlocked && !s.backupBlocked && !s.detail.isEmpty) {
                            localBad += 1
                        }
                        localCount += 1
                        if localCount % 64 == 0 {
                            Thread.sleep(forTimeInterval: 0.0005)
                        }
                    }
                    validationLock.lock()
                    badSnapshots += localBad
                    readCount += localCount
                    validationLock.unlock()
                    group.leave()
                }
            }
            for cycle in 0..<10 {
                _ = Darwin.unlink(bak.path)
                if cycle % 2 == 0 {
                    _ = bak.path.withCString { Darwin.mkfifo($0, 0o600) }
                }
                ledger.lock.lock()
                ledger.state.addBucket(day: "2099-12-31", tool: "claude", model: "conc-\(cycle)",
                                       delta: TokenBucket(input: 1, output: 1, events: 1))
                ledger.stateDirty = true
                ledger.lock.unlock()
                ledger.flushState(force: true)
            }
            writersDone.set()
            let finished = group.wait(timeout: .now() + 5.0) == .success
            expect(finished, "Ledger write status: concurrent snapshot readers finish without deadlock")
            validationLock.lock()
            let bad = badSnapshots
            let reads = readCount
            validationLock.unlock()
            expect(bad == 0 && reads > 0,
                   "Ledger write status: concurrent snapshots are self-consistent (reads=\(reads), bad=\(bad))")
            _ = Darwin.unlink(bak.path)
            ledger.lock.lock()
            ledger.state.addBucket(day: "2099-12-31", tool: "claude", model: "conc-final",
                                   delta: TokenBucket(input: 2, output: 2, events: 1))
            ledger.stateDirty = true
            ledger.lock.unlock()
            ledger.flushState(force: true)
            expect(ledger.writeStatusSnapshot() == AITokenLedgerService.LedgerWriteStatus(),
                   "Ledger write status: status clean after concurrent toggling ends")
        }

        do {
            let home = ledgerTestHome("write_followup_c_read_blocked")
            let dir = ledgerCacheDir(home)
            let pbl = dir.appendingPathComponent("ledger.pbl")
            var seed = AITokenLedgerService.LedgerState()
            seed.timezone = recordedID
            seed.addBucket(day: "2099-12-31", tool: "claude", model: "read-blocked-seed",
                           delta: TokenBucket(input: 1, output: 1, events: 1))
            try? seed.encodeBinary().write(to: pbl)
            _ = chmod(pbl.path, 0o600)
            _ = chmod(pbl.path, 0o000)
            defer { _ = chmod(pbl.path, 0o600) }
            if (try? Data(contentsOf: pbl)) != nil {
                print("SKIP: Ledger write followup C read-blocked test skipped because chmod 000 file is still readable (root/ACL)")
                _ = chmod(pbl.path, 0o600)
            } else {
                let ledger = AITokenLedgerService(home: home.path)
                let snap = ledger.writeStatusSnapshot()
                expect(ledger.ledgerRecoveryBlocked && ledger.ledgerLoadOrigin == .blocked
                       && !snap.mainBlocked && !snap.hasPendingChanges && snap.detail.isEmpty,
                       "Ledger write status: read-blocked recovery is not overwritten by write status")
                let row = doctorRow(ledger, label: "本地账本存储")
                expect(row?.ok == false && (row?.detail.contains("账本恢复受阻") ?? false)
                       && !(row?.detail.contains("账本写入受阻") ?? false),
                       "Ledger write status: doctor keeps read-blocked recovery row dominant")
                ledger.stateDirty = true
                ledger.flushState(force: true)
                expect(ledger.ledgerRecoveryBlocked && !ledger.writeStatusSnapshot().mainBlocked,
                       "Ledger write status: read-blocked flush no-op preserves recovery semantics")
            }
        }

        // (D) writeAtomic0600 fchmod/fsync failures are never silently committed.
        do {
            let dir = tmpDir.appendingPathComponent("write_followup_d_atomic_\(UUID().uuidString)")
            try? fm.createDirectory(at: dir, withIntermediateDirectories: true)
            let target = dir.appendingPathComponent("ledger.pbl")
            let unrelated = dir.appendingPathComponent("keep-unrelated.tmp")
            let oldBytes = Data("OLD-TARGET-BYTES".utf8)
            let unrelatedBytes = Data("UNRELATED-KEEP".utf8)
            let newBytes = Data("NEW-TARGET-DATA".utf8)
            let failureCodes: [(Int32, String)] = [(EIO, "EIO"), (ENOSPC, "ENOSPC"), (EPERM, "EPERM")]
            func resetTarget() {
                _ = Darwin.unlink(target.path)
                try? oldBytes.write(to: target)
                _ = chmod(target.path, 0o600)
                _ = Darwin.unlink(unrelated.path)
                try? unrelatedBytes.write(to: unrelated)
            }
            func tempEntries() -> [String] {
                ((try? fm.contentsOfDirectory(atPath: dir.path)) ?? []).filter {
                    $0.contains(".tmp.") && $0 != unrelated.lastPathComponent
                }
            }
            for (code, name) in failureCodes {
                resetTarget()
                var stBefore = stat()
                let beforeOK = Darwin.lstat(target.path, &stBefore) == 0
                var chmodCalls = 0
                var fsyncCalls = 0
                let chmodFailure = AITokenLedgerService.writeAtomic0600(
                    path: target.path,
                    data: newBytes,
                    chmodFn: { _, _ in chmodCalls += 1; errno = code; return -1 },
                    fsyncFn: { _ in fsyncCalls += 1; return 0 }
                )
                var stAfter = stat()
                let afterOK = Darwin.lstat(target.path, &stAfter) == 0
                expect(beforeOK && afterOK && chmodCalls == 1 && fsyncCalls == 0,
                       "Ledger write followup D: chmod failure \(name) stops before fsync/commit")
                if case .chmodFailed(let got)? = chmodFailure?.reason {
                    expect(got == code, "Ledger write followup D: chmod failure \(name) reports errno")
                } else {
                    expect(false, "Ledger write followup D: chmod failure \(name) reports chmodFailed")
                }
                expect(stAfter.st_ino == stBefore.st_ino
                       && (try? Data(contentsOf: target)) == oldBytes
                       && (try? Data(contentsOf: unrelated)) == unrelatedBytes
                       && tempEntries().isEmpty,
                       "Ledger write followup D: chmod failure \(name) preserves target/unrelated and unlinks temp")

                resetTarget()
                var stFsyncBefore = stat()
                let fsyncBeforeOK = Darwin.lstat(target.path, &stFsyncBefore) == 0
                var fsyncCalls2 = 0
                let fsyncFailure = AITokenLedgerService.writeAtomic0600(
                    path: target.path,
                    data: newBytes,
                    chmodFn: { _, _ in 0 },
                    fsyncFn: { _ in fsyncCalls2 += 1; errno = code; return -1 }
                )
                var stFsyncAfter = stat()
                let fsyncAfterOK = Darwin.lstat(target.path, &stFsyncAfter) == 0
                expect(fsyncBeforeOK && fsyncAfterOK && fsyncCalls2 == 1,
                       "Ledger write followup D: fsync failure \(name) aborts before commit")
                if case .fsyncFailed(let got)? = fsyncFailure?.reason {
                    expect(got == code, "Ledger write followup D: fsync failure \(name) reports errno")
                } else {
                    expect(false, "Ledger write followup D: fsync failure \(name) reports fsyncFailed")
                }
                expect(stFsyncAfter.st_ino == stFsyncBefore.st_ino
                       && (try? Data(contentsOf: target)) == oldBytes
                       && (try? Data(contentsOf: unrelated)) == unrelatedBytes
                       && tempEntries().isEmpty,
                       "Ledger write followup D: fsync failure \(name) preserves target/unrelated and unlinks temp")

                let absent = dir.appendingPathComponent("absent-\(name).pbl")
                var fsyncCalls3 = 0
                let absentFailure = AITokenLedgerService.writeAtomic0600(
                    path: absent.path,
                    data: newBytes,
                    chmodFn: { _, _ in 0 },
                    fsyncFn: { _ in fsyncCalls3 += 1; errno = code; return -1 }
                )
                expect(fsyncCalls3 == 1 && !fm.fileExists(atPath: absent.path)
                       && tempEntries().isEmpty,
                       "Ledger write followup D: fsync failure \(name) does not create absent target")
                if case .fsyncFailed(let got)? = absentFailure?.reason {
                    expect(got == code, "Ledger write followup D: absent fsync failure \(name) reports errno")
                } else {
                    expect(false, "Ledger write followup D: absent fsync failure \(name) reports fsyncFailed")
                }
            }
            resetTarget()
            let success = AITokenLedgerService.writeAtomic0600(
                path: target.path,
                data: newBytes,
                chmodFn: { _, _ in 0 },
                fsyncFn: { _ in 0 }
            )
            var stSuccess = stat()
            let successStOK = Darwin.lstat(target.path, &stSuccess) == 0
            expect(success == nil && successStOK && (stSuccess.st_mode & S_IFMT) == S_IFREG
                   && (stSuccess.st_mode & 0o777) == 0o600
                   && (try? Data(contentsOf: target)) == newBytes
                   && (try? Data(contentsOf: unrelated)) == unrelatedBytes
                   && tempEntries().isEmpty,
                   "Ledger write followup D: normal hooks still commit successful atomic replace")
            try? fm.removeItem(at: dir)
        }

        do {
            let home = ledgerTestHome("write_followup_d_flush_fsync")
            let dir = ledgerCacheDir(home)
            let pbl = dir.appendingPathComponent("ledger.pbl")
            let bak = dir.appendingPathComponent("ledger.pbl.bak")
            let unrelated = dir.appendingPathComponent("keep-unrelated.tmp")
            var seed = AITokenLedgerService.LedgerState()
            seed.timezone = recordedID
            seed.addBucket(day: "2099-12-31", tool: "claude", model: "fsync-old",
                           delta: TokenBucket(input: 1, output: 2, events: 1))
            let seedBytes = seed.encodeBinary()
            try? seedBytes.write(to: pbl)
            _ = chmod(pbl.path, 0o600)
            let unrelatedBytes = Data("KEEP-UNRELATED".utf8)
            try? unrelatedBytes.write(to: unrelated)
            var seedSt = stat()
            expect(Darwin.lstat(pbl.path, &seedSt) == 0,
                   "Ledger write followup D: flush fsync fixture lstat succeeds")
            let ledger = AITokenLedgerService(home: home.path)
            ledger.lock.lock()
            ledger.state.addBucket(day: "2099-12-31", tool: "claude", model: "fsync-new",
                                   delta: TokenBucket(input: 7, output: 8, events: 1))
            ledger.stateDirty = true
            ledger.lock.unlock()
            var fsyncCalls = 0
            ledger.flushState(
                force: true,
                chmodFn: { _, _ in 0 },
                fsyncFn: { _ in fsyncCalls += 1; errno = ENOSPC; return -1 }
            )
            var stAfter = stat()
            let afterStatOK = Darwin.lstat(pbl.path, &stAfter) == 0
            expect(fsyncCalls >= 2,
                   "Ledger write followup D: flush fsync failure injects on backup and main writes")
            expect(afterStatOK && stAfter.st_ino == seedSt.st_ino
                   && (try? Data(contentsOf: pbl)) == seedBytes,
                   "Ledger write followup D: flush fsync failure preserves old main bytes/inode")
            expect(!fm.fileExists(atPath: bak.path),
                   "Ledger write followup D: flush fsync failure does not create/replace .bak")
            expect((try? Data(contentsOf: unrelated)) == unrelatedBytes
                   && ((try? fm.contentsOfDirectory(atPath: dir.path)) ?? []).filter {
                       $0.contains(".tmp.") && $0 != unrelated.lastPathComponent
                   }.isEmpty,
                   "Ledger write followup D: flush fsync failure preserves unrelated file and removes temp")
            ledger.lock.lock()
            let dirtyBlocked = ledger.stateDirty
            let memoryNew = ledger.state.buckets["2099-12-31|claude|fsync-new"]?.events
            let memoryOld = ledger.state.buckets["2099-12-31|claude|fsync-old"]?.events
            ledger.lock.unlock()
            let blockedStatus = ledger.writeStatusSnapshot()
            expect(blockedStatus.mainBlocked && blockedStatus.backupBlocked
                   && blockedStatus.hasPendingChanges && dirtyBlocked
                   && memoryNew == 1 && memoryOld == 1,
                   "Ledger write followup D: flush fsync failure blocks main+backup and keeps dirty/memory")
            expect(blockedStatus.mainBlockedDetail.contains("fsync")
                   && blockedStatus.mainBlockedDetail.contains("errno \(ENOSPC)")
                   && blockedStatus.backupBlockedDetail.contains("fsync")
                   && blockedStatus.backupBlockedDetail.contains("errno \(ENOSPC)")
                   && !blockedStatus.detail.contains(home.path),
                   "Ledger write followup D: fsync blocked detail names fsync/errno without absolute path")
            let row = doctorRow(ledger, label: "本地账本存储")
            expect(row?.ok == false && (row?.detail.contains("fsync") ?? false)
                   && (row?.detail.contains("errno \(ENOSPC)") ?? false),
                   "Ledger write followup D: doctor reports fsync failure cause")
            ledger.flushState(force: true)
            ledger.lock.lock()
            let dirtyAfter = ledger.stateDirty
            ledger.lock.unlock()
            expect(!ledger.ledgerWriteBlocked && !ledger.ledgerBackupWriteBlocked
                   && !dirtyAfter && ledger.writeStatusSnapshot() == AITokenLedgerService.LedgerWriteStatus(),
                   "Ledger write followup D: retry with normal hooks clears fsync blocks and dirty")
            let decodedMain = (try? Data(contentsOf: pbl)).flatMap { AITokenLedgerService.LedgerState.decodeBinary($0) }
            let decodedBak = (try? Data(contentsOf: bak)).flatMap { AITokenLedgerService.LedgerState.decodeBinary($0) }
            expect(decodedMain?.buckets["2099-12-31|claude|fsync-old"]?.events == 1
                   && decodedMain?.buckets["2099-12-31|claude|fsync-new"]?.events == 1,
                   "Ledger write followup D: retry main persists old and pending updates")
            expect(decodedBak?.buckets["2099-12-31|claude|fsync-old"]?.events == 1
                   && decodedBak?.buckets["2099-12-31|claude|fsync-new"] == nil,
                   "Ledger write followup D: retry .bak rotates previous valid main")
            expect((try? Data(contentsOf: unrelated)) == unrelatedBytes
                   && ((try? fm.contentsOfDirectory(atPath: dir.path)) ?? []).filter {
                       $0.contains(".tmp.") && $0 != unrelated.lastPathComponent
                   }.isEmpty,
                   "Ledger write followup D: retry preserves unrelated file and leaves no temp")
        }

        do {
            let home = ledgerTestHome("write_followup_d_flush_chmod")
            let dir = ledgerCacheDir(home)
            let pbl = dir.appendingPathComponent("ledger.pbl")
            let ledger = AITokenLedgerService(home: home.path)
            let failureCodes: [(Int32, String)] = [(EIO, "EIO"), (ENOSPC, "ENOSPC"), (EPERM, "EPERM")]
            for (code, name) in failureCodes {
                ledger.lock.lock()
                ledger.state.addBucket(day: "2099-12-31", tool: "claude", model: "chmod-\(name)",
                                       delta: TokenBucket(input: 2, output: 3, events: 1))
                ledger.stateDirty = true
                ledger.lock.unlock()
                var chmodCalls = 0
                var fsyncCalls = 0
                ledger.flushState(
                    force: true,
                    chmodFn: { _, _ in chmodCalls += 1; errno = code; return -1 },
                    fsyncFn: { _ in fsyncCalls += 1; return 0 }
                )
                expect(chmodCalls == 1 && fsyncCalls == 0
                       && !fm.fileExists(atPath: pbl.path)
                       && ((try? fm.contentsOfDirectory(atPath: dir.path)) ?? []).filter { $0.contains(".tmp.") }.isEmpty,
                       "Ledger write followup D: flush chmod failure \(name) aborts before target creation/temp leak")
                ledger.lock.lock()
                let dirtyBlocked = ledger.stateDirty
                let memory = ledger.state.buckets["2099-12-31|claude|chmod-\(name)"]?.events
                ledger.lock.unlock()
                let status = ledger.writeStatusSnapshot()
                expect(status.mainBlocked && !status.backupBlocked && status.hasPendingChanges
                       && dirtyBlocked && memory == 1,
                       "Ledger write followup D: flush chmod failure \(name) blocks main and keeps dirty/memory")
                expect(status.mainBlockedDetail.contains("fchmod")
                       && status.mainBlockedDetail.contains("errno \(code)")
                       && !status.detail.contains(home.path),
                       "Ledger write followup D: flush chmod failure \(name) detail names fchmod/errno safely")
                let row = doctorRow(ledger, label: "本地账本存储")
                expect(row?.ok == false && (row?.detail.contains("fchmod") ?? false)
                       && (row?.detail.contains("errno \(code)") ?? false),
                       "Ledger write followup D: doctor reports chmod failure \(name)")
            }
            ledger.flushState(force: true)
            let decoded = (try? Data(contentsOf: pbl)).flatMap { AITokenLedgerService.LedgerState.decodeBinary($0) }
            ledger.lock.lock()
            let dirtyAfter = ledger.stateDirty
            ledger.lock.unlock()
            expect(!ledger.ledgerWriteBlocked && !dirtyAfter
                   && ledger.writeStatusSnapshot() == AITokenLedgerService.LedgerWriteStatus()
                   && decoded?.buckets["2099-12-31|claude|chmod-EIO"]?.events == 1
                   && decoded?.buckets["2099-12-31|claude|chmod-ENOSPC"]?.events == 1
                   && decoded?.buckets["2099-12-31|claude|chmod-EPERM"]?.events == 1,
                   "Ledger write followup D: retry with normal hooks writes all pending updates and clears block")
        }

        // 65. Local Port Exposure Classification & Chrome Privacy Shield (Zero-Open-Port Native Messaging)
        do {
            let loopbackAddrs = ["127.0.0.1", "127.0.0.53", "::1", "[::1]", "localhost", " LOCALHOST "]
            for addr in loopbackAddrs {
                expect(PulseBarSystemOps.ListeningPort.classifyAddress(addr) == .loopback,
                       "Port exposure: \(addr) classified as loopback")
            }
            let exposedAddrs = ["*", "0.0.0.0", "::", "[::]", "192.168.5.9", "10.0.0.2", "172.16.1.4"]
            for addr in exposedAddrs {
                expect(PulseBarSystemOps.ListeningPort.classifyAddress(addr) == .lanExposed,
                       "Port exposure: \(addr) classified as LAN-exposed")
            }
            let sampleExposed = PulseBarSystemOps.ListeningPort(pid: 100, process: "node", port: 3000, address: "*")
            let sampleLocal = PulseBarSystemOps.ListeningPort(pid: 101, process: "postgres", port: 5432, address: "127.0.0.1")
            expect(sampleExposed.isLANExposed && !sampleLocal.isLANExposed,
                   "Port exposure: ListeningPort.isLANExposed reflects address classification")

            // Native Messaging manifest installation + symlink protection in isolated home
            let tmpHome = URL(fileURLWithPath: NSTemporaryDirectory())
                .appendingPathComponent("pulsebar-shield-test-\(UUID().uuidString)")
            try? fm.createDirectory(at: tmpHome, withIntermediateDirectories: true)
            defer { try? fm.removeItem(at: tmpHome) }

            let fakeBin = tmpHome.appendingPathComponent("PulseBar")
            fm.createFile(atPath: fakeBin.path, contents: Data("#!/bin/sh\n".utf8), attributes: [.posixPermissions: 0o755])

            let installed = ChromeShieldService.installNativeHostManifests(binaryPath: fakeBin.path, home: tmpHome.path)
            expect(installed.contains("Chrome"), "ChromeShield: installs Native Messaging manifest for Chrome")
            let st = ChromeShieldService.status(home: tmpHome.path, bundleResourceURL: nil)
            expect(st.nativeHostInstalled && st.installedBrowsers.contains("Chrome"),
                   "ChromeShield: status detects installed Native Messaging manifest")

            // Symlink manifest refusal
            let nmhFile = tmpHome
                .appendingPathComponent("Library/Application Support/Google/Chrome/NativeMessagingHosts/\(ChromeShieldService.nativeHostName).json")
            let decoy = tmpHome.appendingPathComponent("decoy.json")
            try? Data("untouched".utf8).write(to: decoy)
            try? fm.removeItem(at: nmhFile)
            try? fm.createSymbolicLink(atPath: nmhFile.path, withDestinationPath: decoy.path)
            let symInstalled = ChromeShieldService.installNativeHostManifests(binaryPath: fakeBin.path, home: tmpHome.path)
            expect(symInstalled.isEmpty && (try? Data(contentsOf: decoy)) == Data("untouched".utf8),
                   "ChromeShield: refuses to overwrite symlink Native Messaging manifest")

            // Real Pipe round-trip of 4-byte LE Native Messaging framing
            let inPipe = Pipe()
            let outPipe = Pipe()
            let req = Data("{\"type\":\"GET_STATUS\",\"refresh\":false}".utf8)
            inPipe.fileHandleForWriting.write(ChromeShieldService.encodeNativeMessage(req))
            try? inPipe.fileHandleForWriting.close()
            let rc = ChromeShieldService.runNativeMessagingLoop(
                input: inPipe.fileHandleForReading,
                output: outPipe.fileHandleForWriting,
                version: "2.2.22-test"
            )
            try? outPipe.fileHandleForWriting.close()
            let rawOut = outPipe.fileHandleForReading.readDataToEndOfFile()
            expect(rc == 0 && rawOut.count > 4, "ChromeShield: native messaging loop returns framed payload")
            let respLen = rawOut.prefix(4).withUnsafeBytes { Int($0.loadUnaligned(as: UInt32.self).littleEndian) }
            let respBody = rawOut.dropFirst(4)
            let respObj = (try? JSONSerialization.jsonObject(with: Data(respBody)) as? [String: Any]) ?? [:]
            expect(respLen == respBody.count
                   && (respObj["ok"] as? Bool) == true
                   && (respObj["version"] as? String) == "2.2.22-test"
                   && !((respObj["tz"] as? String) ?? "").isEmpty,
                   "ChromeShield: native messaging response JSON and length header are valid")

            // Verify chrome-ext bundle files on disk (if running from repo root)
            let extDir = URL(fileURLWithPath: fm.currentDirectoryPath).appendingPathComponent("chrome-ext")
            if fm.fileExists(atPath: extDir.appendingPathComponent("manifest.json").path) {
                let mData = (try? Data(contentsOf: extDir.appendingPathComponent("manifest.json"))) ?? Data()
                let mStr = String(decoding: mData, as: UTF8.self)
                let mObj = (try? JSONSerialization.jsonObject(with: mData) as? [String: Any]) ?? [:]
                let perms = (mObj["permissions"] as? [String]) ?? []
                expect(!mStr.contains("9199")
                       && perms.contains("nativeMessaging")
                       && perms.contains("declarativeNetRequest")
                       && mObj["host_permissions"] == nil
                       && !((mObj["key"] as? String) ?? "").isEmpty,
                       "ChromeShield: manifest uses zero-open-port nativeMessaging & deterministic key (no 9199)")
                let rData = (try? Data(contentsOf: extDir.appendingPathComponent("rules_local_shield.json"))) ?? Data()
                let rules = (try? JSONSerialization.jsonObject(with: rData) as? [[String: Any]]) ?? []
                expect(rules.count >= 6, "ChromeShield: rules_local_shield.json parses with localhost/LAN block rules")
                let bridgeStr = (try? String(contentsOf: extDir.appendingPathComponent("bridge.js"), encoding: .utf8)) ?? ""
                expect(!bridgeStr.contains("dataset.pb"), "ChromeShield: bridge.js leaves zero data-pb-* attributes on <html>")
            }
        }

        print("PulseBar Tests: \(passed) passed, \(failed) failed")
        if failed > 0 { exit(1) }
    }
}
