import Foundation
import AppKit

// MARK: - Zero-AppKit Headless CLI Mode (`pulsebar status | doctor | report | help`)
// Executes in ~5ms & ~3MB RAM before NSApplication/WindowServer ever starts!

enum HeadlessCLI {
    /// Returns nil when the arguments are not a headless CLI command (continue GUI launch),
    /// otherwise the process exit code (0 on success, non-zero when a ledger command must fail).
    static func runIfRequested(args: [String]) -> Int32? {
        guard args.count >= 2 else { return nil }
        let sub = args[1]
        if sub == "--native-host" || sub.hasPrefix("chrome-extension://") {
            return ChromeShieldService.runNativeMessagingLoop()
        }
        switch sub {
        case "status":
            return runStatus()
        case "ports":
            runPorts()
            return 0
        case "chrome-shield":
            runChromeShield(args: Array(args.dropFirst(2)))
            return 0
        case "doctor":
            let clean = args.contains("--clean")
            runDoctor(clean: clean)
            return 0
        case "clean":
            runClean(args: Array(args.dropFirst(2)))
            return 0
        case "analyze":
            let targetPath = args.dropFirst(2).first
            runAnalyze(path: targetPath)
            return 0
        case "optimize":
            runOptimize(dryRun: args.contains("--dry-run"))
            return 0
        case "startup":
            runStartup(args: Array(args.dropFirst(2)))
            return 0
        case "uninstall":
            runUninstall(args: Array(args.dropFirst(2)))
            return 0
        case "purge":
            runPurge(args: Array(args.dropFirst(2)))
            return 0
        case "report":
            return runReport()
        case "ai":
            return runAI(exportCSV: args.contains("--csv"), exportMD: args.contains("--md"))
        case "menubar":
            runMenuBar()
            return 0
        case "once", "--once":
            return runOnceJSON()
        case "help", "-h", "--help":
            printUsage()
            return 0
        default:
            return nil
        }
    }

    /// Writes a localized stderr error and returns a non-zero exit code when ledger recovery is
    /// blocked, before any scan/snapshot/export runs or any stdout success data is emitted.
    private static func ledgerBlockedExit(_ ledger: AITokenLedgerService) -> Int32? {
        switch AITokenLedgerService.ledgerCLIGate(blocked: ledger.ledgerRecoveryBlocked,
                                                 detail: ledger.ledgerRecoveryDetail) {
        case .proceed:
            return nil
        case .fail(let exitCode, let message):
            fputs(message + "\n", stderr)
            fflush(stderr)
            return exitCode
        }
    }

    private static func printUsage() {
        print("""
        pulsebar — Pure-Swift Single-Process macOS Menu Bar Monitor & AI Ledger

        Usage:
          pulsebar                 Launch menu bar app
          pulsebar status          Show live host, AI tokens, quotas & egress TZ
          pulsebar doctor          Run read-only health, ledger & privacy diagnostics
          pulsebar doctor --clean  Purge PulseBar stale caches/legacy files, then diagnose
          pulsebar clean           Safe cleanup: PulseBar caches, old crash logs (>14d) & brew downloads (>7d)
            --dry-run              Preview candidates without deleting (also lists ~/Downloads installers)
            --installers           Also move ~/Downloads/*.{dmg,pkg,iso} to Trash (skips mounted DMGs)
            --permanent            Delete selected installers permanently instead of moving to Trash
            --whitelist            Show ~/.config/pulsebar/whitelist protection rules
          pulsebar analyze         Analyze cleanable caches, installers, dev caches & Trash (read-only)
          pulsebar optimize        Safe non-sudo maintenance: PulseBar hygiene, DNS, QuickLook & memory
            --dry-run              Preview optimization steps without executing
          pulsebar startup         List user LaunchAgent startup items (add --all for /Library)
          pulsebar startup enable <label>   Enable & load a user LaunchAgent
          pulsebar startup disable <label>  Disable & unload a user LaunchAgent (reversible)
          pulsebar ports           Audit local listening TCP ports (loopback vs LAN-exposed)
          pulsebar chrome-shield [install|status]  Manage zero-open-port Chrome Native Messaging host
          pulsebar uninstall [list]         List installed apps & detected user leftovers
          pulsebar uninstall <name|id> [--dry-run] [--with-leftovers]
            --with-leftovers       Also move matching user data after reviewing it
          pulsebar purge [--dry-run] [--all]        Scan/trash rebuildable project artifacts (node_modules, target, .build, dist)
          pulsebar ai [--csv|--md] Show today's AI usage, estimated cost & quotas (or export CSV/Markdown)
          pulsebar report          Generate 7-day Markdown usage report
          pulsebar once            Print JSON summary snapshot and exit
        """)
    }

    private static func runStatus() -> Int32 {
        let ledger = AITokenLedgerService.shared
        if let code = ledgerBlockedExit(ledger) { return code }
        let mach = MachMetricsService()
        Thread.sleep(forTimeInterval: 0.12)
        let cpu = mach.sampleCPUPercent() ?? 0
        let mem = mach.sampleMemory()
        let disk = mach.sampleFinderDisk()
        let net = mach.sampleNetSpeedKBps()
        let bat = mach.sampleBattery()
        let tempC = mach.sampleSoCTemperature()

        _ = ledger.scanIncremental()
        let (live, sum) = ledger.buildSnapshots(
            refreshQuotasAndGeo: true,
            diskUsedPct: disk?.usedPct ?? 0,
            diskFreeGB: disk?.freeGB ?? 0
        )

        let tempStr = tempC.map { String(format: " · %.1f°C", $0) } ?? ""
        print("━━━ \(mach.deviceLabel)\(tempStr) ━━━  Engine: Single-Process Native Swift")
        print(String(format: "Hardware : CPU %5.1f%% (%d cores, load %.2f) | Mem %5.1f%% (%.1f/%.0fGB) | Disk %5.1f%% (free %.2fGB)",
                     cpu, mach.cpuCores, mach.sampleLoad1(),
                     mem?.usedPct ?? 0, mem?.usedGB ?? 0, mach.memTotalGB,
                     disk?.usedPct ?? 0, disk?.freeGB ?? 0))
        let wattsStr = bat.watts.map { String(format: ", %+.1fW", $0) } ?? ""
        let powerMode = bat.charging ? "charging" : (bat.onAC ? "AC" : "battery")
        let batDesc = bat.pct >= 0 ? "\(bat.pct)% (\(powerMode)\(wattsStr), health=\(bat.healthPct)%)" : "AC Power"
        print(String(format: "Net/Power: ↓ %.1f KB/s  ↑ %.1f KB/s | %@", net.rxKBps, net.txKBps, batDesc))
        let btAccs = HardwareController.shared.probeBluetoothBatteries()
        if !btAccs.isEmpty {
            let btSummary = btAccs.map { bt -> String in
                let chg = bt.isCharging ? "⚡" : ""
                if let d = bt.detail { return "\(bt.name) \(d)\(chg)" }
                if let p = bt.percent { return "\(bt.name) \(p)%\(chg)" }
                return "\(bt.name)"
            }.joined(separator: " | ")
            print("Bluetooth: \(btSummary)")
        }
        if let tz = sum.network?.aiExitTZ {
            print("Egress TZ: \(tz.country ?? "") \(tz.city ?? "") · \(tz.tz ?? "") (\(tz.node ?? "direct"))")
        }

        print("\n━━━ Today AI Usage (\(live.today.date)) ━━━")
        let t = live.today.total
        print(String(format: "Totals   : Events=%lld | In=%@ | Out=%@ | Cache=%@ (Hit %.1f%%)",
                     t.events, AITokenLedgerService.fmtTok(t.input), AITokenLedgerService.fmtTok(t.output),
                     AITokenLedgerService.fmtTok(t.cacheRead), live.today.cacheHitRatePct))
        print(String(format: "Est. USD : $%.2f  (Cache saved $%.2f)",
                     live.costToday.todayUSD, live.costToday.todayCacheSavedUSD))

        for m in (live.todayByModel ?? []).prefix(6) {
            print(String(format: "  %-11@ %-26@ | In %-7@ Out %-6@ Cache %-8@ | $%5.2f (%lld calls)",
                         m.tool as NSString, m.model as NSString,
                         AITokenLedgerService.fmtTok(m.input) as NSString,
                         AITokenLedgerService.fmtTok(m.output) as NSString,
                         AITokenLedgerService.fmtTok(m.cacheRead) as NSString,
                         m.usd, m.events))
        }
        return 0
    }

    private static func runDoctor(clean: Bool) {
        let ledger = AITokenLedgerService.shared
        _ = ledger.scanIncremental()
        if clean {
            let report = PulseBarHygiene.cleanup()
            if let err = report.whitelistError {
                print("Cleanup : ABORTED (\(err))\n")
            } else if report.removedCount > 0 {
                print("Cleanup : removed \(report.removedCount) item(s), reclaimed \(PulseBarHygiene.fmtBytes(report.reclaimedBytes))")
                for d in report.details {
                    print("  - \(d)")
                }
                print("")
            } else {
                print("Cleanup : already clean (0 stale caches/installers)\n")
            }
        }
        let rows = ledger.runDiagnostics()
        var warns = 0
        for r in rows {
            if !r.ok { warns += 1 }
            let tag = r.ok ? "[PASS]" : "[WARN]"
            let padded = r.label.padding(toLength: 24, withPad: " ", startingAt: 0)
            print("\(tag) \(padded) \(r.detail)")
        }
        print("")
        print(warns == 0 ? "Doctor Summary: ALL CHECKS PASSED (0 warnings)" : "Doctor Summary: \(warns) warning(s) found")
    }

    private static func runClean(args: [String]) {
        if args.contains("--whitelist") {
            let path = PulseBarHygiene.whitelistPath()
            let (entries, err) = PulseBarHygiene.loadWhitelist()
            print("Whitelist: \(path)")
            if let err {
                print("Error    : \(err)")
            } else if entries.isEmpty {
                print("(none — add one path or prefix per line to protect it from cleanup)")
            } else {
                for e in entries { print("  - \(e)") }
            }
            return
        }

        let dryRun = args.contains("--dry-run")
        let includeInstallers = args.contains("--installers") || dryRun
        let permanent = args.contains("--permanent")

        _ = AITokenLedgerService.shared // Ensure v1->v2 ledger migration runs before legacy cleanup
        let report = PulseBarHygiene.cleanup(
            includeSystem: true,
            includeInstallers: includeInstallers,
            dryRun: dryRun,
            permanentInstallers: permanent
        )
        if let err = report.whitelistError {
            print("Clean ABORTED: \(err)")
            return
        }

        let header = dryRun ? "Clean Preview (--dry-run)" : "Clean Complete"
        if report.removedCount == 0 && report.skippedMounted.isEmpty {
            print("\(header): already clean (0 items)")
        } else {
            let action = dryRun ? "would reclaim" : (report.trashedCount > 0 ? "removed/trashed" : "reclaimed")
            print("\(header): \(report.removedCount) item(s), \(action) \(PulseBarHygiene.fmtBytes(report.reclaimedBytes))")
            for d in report.details {
                print("  - \(d)")
            }
        }
        if !report.skippedByWhitelist.isEmpty {
            print("Protected by whitelist (\(report.skippedByWhitelist.count)):")
            for p in report.skippedByWhitelist {
                print("  - \(p)")
            }
        }
        if dryRun && report.details.contains(where: { $0.contains("[download-installer]") }) {
            print("\nTip: run `pulsebar clean --installers` to move ~/Downloads installers to Trash.")
        }
    }

    private static func runAnalyze(path: String? = nil) {
        if let path, !path.isEmpty {
            let expanded = path.hasPrefix("~/")
                ? "\(NSHomeDirectory())/\(path.dropFirst(2))"
                : (path == "~" ? NSHomeDirectory() : path)
            let rep = PulseBarDiskAnalyzer.scanDirectory(expanded, limit: 20)
            print("━━━ Disk Space Explorer: \(rep.rootPath) (\(PulseBarHygiene.fmtBytes(rep.totalBytes)), \(rep.elapsedMs) ms) ━━━")
            for item in rep.entries {
                let kind = item.isDirectory ? "[DIR ]" : "[FILE]"
                let sz = (PulseBarHygiene.fmtBytes(item.bytes) + (item.truncated ? "+" : "")).padding(toLength: 10, withPad: " ", startingAt: 0)
                print("  \(kind) \(sz)  \(item.name)")
            }
            return
        }
        let report = PulseBarHygiene.analyze()
        if let err = report.whitelistError {
            print("Analyze ABORTED: \(err)")
            return
        }
        print("━━━ Disk Waste Analysis (read-only) ━━━")
        if report.categories.isEmpty {
            print("All clean! No stale caches, installers or large dev caches found.")
            return
        }
        for c in report.categories {
            let tag = c.cleanableByDefault ? "[SAFE]" : "[REVW]"
            let padded = c.label.padding(toLength: 20, withPad: " ", startingAt: 0)
            let size = PulseBarHygiene.fmtBytes(c.bytes).padding(toLength: 10, withPad: " ", startingAt: 0)
            print("\(tag) \(padded) \(size) (\(c.itemCount))  \(c.detail)")
        }
        print("")
        print("Safe auto-clean total : \(PulseBarHygiene.fmtBytes(report.safeCleanBytes))   (`pulsebar clean`)")
        if report.installerBytes > 0 {
            print("Downloads installers  : \(PulseBarHygiene.fmtBytes(report.installerBytes))   (`pulsebar clean --installers` -> Trash)")
        }
        if report.reviewOnlyBytes > 0 {
            print("Review-only total     : \(PulseBarHygiene.fmtBytes(report.reviewOnlyBytes))   (never auto-deleted)")
        }
        if report.whitelistCount > 0 {
            print("Protected by whitelist: \(report.whitelistCount) item(s)")
        }
    }

    private static func runOptimize(dryRun: Bool) {
        let report = PulseBarSystemOps.optimize(dryRun: dryRun)
        print(dryRun ? "━━━ Optimize Preview (--dry-run) ━━━" : "━━━ Optimize Complete ━━━")
        for s in report.steps {
            let tag = s.ok ? "[OK  ]" : "[WARN]"
            let padded = s.name.padding(toLength: 20, withPad: " ", startingAt: 0)
            print("\(tag) \(padded) \(s.detail)")
        }
    }

    private static func runStartup(args: [String]) {
        let includeSystem = args.contains("--all")
        if let action = args.first, action == "enable" || action == "disable" {
            guard args.count >= 2 else {
                print("Usage: pulsebar startup \(action) <label>")
                return
            }
            let targetLabel = args[1]
            let items = PulseBarSystemOps.listStartupItems(includeSystemAgents: includeSystem)
            guard let item = items.first(where: { $0.label == targetLabel }) else {
                print("Startup item not found: \(targetLabel)")
                return
            }
            let res = PulseBarSystemOps.setStartupItemEnabled(item, enabled: action == "enable")
            print(res.ok ? "[OK] \(res.message)" : "[ERR] \(res.message)")
            return
        }

        let items = PulseBarSystemOps.listStartupItems(includeSystemAgents: includeSystem)
        print("━━━ Startup LaunchAgents (\(items.count)) ━━━")
        if items.isEmpty {
            print("(no LaunchAgent plist files found)")
            return
        }
        for it in items {
            let state = it.enabled ? "ON " : "OFF"
            let run = it.running ? "run" : "idle"
            let lock = it.editable ? "" : " [ro]"
            print("[\(state) | \(run)] \(it.label) (\(it.program))\(lock)")
        }
    }

    private static func runUninstall(args: [String]) {
        let dryRun = args.contains("--dry-run")
        let includeLeftovers = args.contains("--with-leftovers")
        let nonFlags = args.filter { !$0.hasPrefix("-") }
        let runningBIDs = Set(NSWorkspace.shared.runningApplications.compactMap(\.bundleIdentifier))
        let apps = PulseBarUninstaller.listInstalledApps(runningBundleIDs: runningBIDs)

        guard let target = nonFlags.first, target != "list" else {
            print("━━━ Installed Apps (\(apps.count)) ━━━")
            for a in apps.prefix(30) {
                let sz = PulseBarHygiene.fmtBytes(a.totalBytes) + (a.appTruncated ? "+" : "")
                let lf = a.leftovers.isEmpty ? "" : " (+\(a.leftovers.count) leftovers, \(PulseBarHygiene.fmtBytes(a.leftoverBytes)))"
                let ver = a.version.isEmpty ? "" : " v\(a.version)"
                print("  \(a.name)\(ver) [\(a.bundleID)] — \(sz)\(lf)")
            }
            if apps.count > 30 {
                print("  ... and \(apps.count - 30) more")
            }
            return
        }

        let low = target.lowercased()
        let matches = apps.filter { $0.bundleID.lowercased() == low || $0.name.lowercased() == low }
        guard !matches.isEmpty else {
            print("App not found (exact name or bundleID required): \(target)")
            return
        }
        guard matches.count == 1, let app = matches.first else {
            print("Multiple applications match; use the app UI to choose the exact path:")
            for match in matches { print("  \(match.appPath)") }
            return
        }
        if app.isRunning && !dryRun {
            print("App is still running; quit it before uninstalling: \(app.name)")
            return
        }

        print("Target: \(app.name) [\(app.bundleID)] — \(app.appPath) (\(PulseBarHygiene.fmtBytes(app.appBytes)))")
        if !app.leftovers.isEmpty {
            print("Leftovers (\(app.leftovers.count)):")
            for lf in app.leftovers {
                print("  - [\(lf.kind)] \(lf.path) (\(PulseBarHygiene.fmtBytes(lf.bytes)))")
            }
        }
        if !includeLeftovers && !app.leftovers.isEmpty {
            print("Associated files are not included. Review them and pass --with-leftovers to include them.")
        }
        let rep = PulseBarUninstaller.uninstall(app: app, includeLeftovers: includeLeftovers, dryRun: dryRun)
        print(rep.ok ? "[OK] \(rep.message)" : "[WARN] \(rep.message)")
        if !rep.skippedByWhitelist.isEmpty {
            print("Protected by whitelist: \(rep.skippedByWhitelist.count) item(s)")
        }
    }

    private static func runPurge(args: [String]) {
        let dryRun = args.contains("--dry-run") || !args.contains("--all")
        let list = PulseBarPurge.scan()
        print("━━━ Project Build Artifacts (\(list.count)) ━━━")
        if list.isEmpty {
            print("All clean! No rebuildable project artifacts (>=512KB) found.")
            return
        }
        for a in list.prefix(30) {
            let sz = PulseBarHygiene.fmtBytes(a.bytes) + (a.truncated ? "+" : "")
            print("  \(a.projectName)/\(a.kind) — \(sz)  (\(a.path))")
        }
        let rep = PulseBarPurge.purge(artifacts: list, dryRun: dryRun)
        print("\n\(rep.message)")
        if dryRun {
            print("Tip: pass `--all` to move all listed artifacts to macOS Trash.")
        }
    }

    private static func runReport() -> Int32 {
        let ledger = AITokenLedgerService.shared
        if let code = ledgerBlockedExit(ledger) { return code }
        let mach = MachMetricsService()
        Thread.sleep(forTimeInterval: 0.08)
        let cpu = mach.sampleCPUPercent() ?? 0
        let mem = mach.sampleMemory()
        let disk = mach.sampleFinderDisk()
        let md = ledger.generateWeeklyReportMarkdown(
            deviceLabel: mach.deviceLabel,
            cpuPct: cpu,
            cores: mach.cpuCores,
            memPct: mem?.usedPct ?? 0,
            memTotalGB: mach.memTotalGB,
            diskPct: disk?.usedPct ?? 0,
            diskFreeGB: disk?.freeGB ?? 0
        )
        print(md)
        return 0
    }

    private static func runAI(exportCSV: Bool, exportMD: Bool) -> Int32 {
        let ledger = AITokenLedgerService.shared
        if let code = ledgerBlockedExit(ledger) { return code }
        if exportCSV {
            fputs(ledger.exportUsageCSV(), stdout)
            return 0
        }
        if exportMD {
            fputs(ledger.exportUsageMarkdown(), stdout)
            return 0
        }
        _ = ledger.scanIncremental()
        let (live, sum) = ledger.buildSnapshots(refreshQuotasAndGeo: true, diskUsedPct: 0, diskFreeGB: 0)
        print("━━━ AI Usage (\(live.today.date)) ━━━")
        print(String(format: "Today : %@ tokens · $%.2f (saved $%.2f, cache %.1f%%)",
                     AITokenLedgerService.fmtTok(live.today.total.total),
                     live.costToday.todayUSD,
                     live.costToday.todayCacheSavedUSD,
                     live.today.cacheHitRatePct))
        if let quotas = sum.quotas, !quotas.isEmpty {
            print("\nQuotas:")
            for q in quotas {
                let acc = q.account.isEmpty ? q.provider : "\(q.provider) · \(q.account)"
                var parts: [String] = []
                if let fh = q.fiveHourUsed { parts.append(String(format: "5h %.0f%%", fh)) }
                if let wk = q.weeklyUsed { parts.append(String(format: "7d %.0f%%", wk)) }
                if let bal = q.balanceCNY { parts.append(String(format: "¥%.2f", bal)) }
                print("  - \(acc): \(parts.isEmpty ? "ok" : parts.joined(separator: " | "))")
            }
        }
        return 0
    }

    private static func runMenuBar() {
        let ax = MenuBarFinderService.isAccessibilityGranted
        let items = MenuBarFinderService.listAllItems()
        print("Accessibility: \(ax ? "GRANTED" : "NOT GRANTED") | macOS Tahoe+: \(MenuBarFinderService.isTahoeOrLater) | Items: \(items.count)")
        for (i, it) in items.enumerated() {
            print(String(format: "  [%d] %-20@ pid=%-6d exact=%@ x=%6.1f y=%4.1f w=%5.1f axIdx=%@ title=%@",
                         i, it.appName as NSString, it.pid,
                         it.hasExactPosition ? "yes" : "no ",
                         it.x, it.y, it.width,
                         it.axIndex.map(String.init) ?? "-",
                         it.windowTitle))
        }
    }

    private static func runPorts() {
        let ports = PulseBarSystemOps.listListeningPorts()
        let exposed = ports.filter(\.isLANExposed)
        print("━━━ Listening TCP Ports (\(ports.count) total · \(exposed.count) LAN-exposed) ━━━")
        if ports.isEmpty {
            print("No listening TCP ports found.")
            return
        }
        for p in ports {
            let tag = p.isLANExposed ? "[LAN EXPOSED]" : "[loopback]   "
            print(String(format: "  %@ :%-5d  %-16@  %-20@  PID %d",
                         tag as NSString, p.port, p.address as NSString, p.process as NSString, p.pid))
        }
    }

    private static func runChromeShield(args: [String]) {
        let action = args.first ?? "status"
        if action == "install" {
            let installed = ChromeShieldService.installNativeHostManifests()
            if installed.isEmpty {
                print("Failed to install Chrome Native Messaging manifest.")
            } else {
                print("Installed zero-open-port Native Messaging host (\(ChromeShieldService.nativeHostName)) for: \(installed.joined(separator: ", "))")
                print("Extension ID: \(ChromeShieldService.extensionID)")
            }
            return
        }
        let st = ChromeShieldService.status()
        print("━━━ Chrome Privacy Shield ━━━")
        print("Extension ID  : \(ChromeShieldService.extensionID)")
        print("Extension Dir : \(st.extensionPath ?? "not found")")
        print("Native Host   : \(st.nativeHostInstalled ? "INSTALLED (\(st.installedBrowsers.joined(separator: ", ")))" : "NOT INSTALLED (run: pulsebar chrome-shield install)")")
    }

    private static func runOnceJSON() -> Int32 {
        let ledger = AITokenLedgerService.shared
        if let code = ledgerBlockedExit(ledger) { return code }
        _ = ledger.scanIncremental()
        let (_, sum) = ledger.buildSnapshots(refreshQuotasAndGeo: true)
        if let data = try? JSONEncoder().encode(sum), let str = String(data: data, encoding: .utf8) {
            print(str)
        }
        return 0
    }
}
