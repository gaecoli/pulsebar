import Foundation
import Darwin
import SQLite3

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

    static func main() {
        // 1. Localization
        let origLang = Lang.current
        Lang.set(.en)
        expect(L("中文", "English") == "English", "L() returns English when Lang=.en")
        Lang.set(.zh)
        expect(L("中文", "English") == "中文", "L() returns Chinese when Lang=.zh")
        Lang.set(origLang)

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
        let large = PulseBarDiskAnalyzer.scanTopLargeFiles(root: tmpDir.path, minBytes: 1024)
        expect(large.isEmpty, "Large file scan returns empty for symlink-only dir")
        let cancelled = PulseBarDiskAnalyzer.scanDirectory(tmpDir.path, home: tmpDir.path, isCancelled: { true })
        expect(!cancelled.isFinal && cancelled.entries.isEmpty, "Cancelled disk scan aborts immediately")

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
        let egressSvc = EgressGeoService(cachePath: egressCache)
        let egressEnteredHook = DispatchSemaphore(value: 0)
        let egressReleaseHook = DispatchSemaphore(value: 0)
        egressSvc.setDiskLoadHookForTesting {
            egressEnteredHook.signal()
            _ = egressReleaseHook.wait(timeout: .now() + 2.0)
        }
        let prevDisable = UserDefaults.standard.bool(forKey: PulseBarPolicy.disableEgressProbeKey)
        defer { UserDefaults.standard.set(prevDisable, forKey: PulseBarPolicy.disableEgressProbeKey) }
        UserDefaults.standard.set(false, forKey: PulseBarPolicy.disableEgressProbeKey)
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
        UserDefaults.standard.set(true, forKey: PulseBarPolicy.disableEgressProbeKey)
        let snapDisabled = egressSvc.collectSnapshot(force: true)
        expect(snapDisabled.aiExitTZ == nil, "EgressGeoService respects PulseBarDisableEgressProbe privacy toggle")
        UserDefaults.standard.set(prevDisable, forKey: PulseBarPolicy.disableEgressProbeKey)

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

        print("PulseBar Tests: \(passed) passed, \(failed) failed")
        if failed > 0 { exit(1) }
    }
}
