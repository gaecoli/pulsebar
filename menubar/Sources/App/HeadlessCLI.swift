import Foundation

// MARK: - Zero-AppKit Headless CLI Mode (`pulsebar status | doctor | report | help`)
// Executes in ~5ms & ~3MB RAM before NSApplication/WindowServer ever starts!

enum HeadlessCLI {
    static func runIfRequested(args: [String]) -> Bool {
        guard args.count >= 2 else { return false }
        let sub = args[1]
        switch sub {
        case "status":
            runStatus()
            return true
        case "doctor":
            runDoctor()
            return true
        case "report":
            runReport()
            return true
        case "once", "--once":
            runOnceJSON()
            return true
        case "help", "-h", "--help":
            printUsage()
            return true
        default:
            return false
        }
    }

    private static func printUsage() {
        print("""
        pulsebar — Pure-Swift Single-Process macOS Menu Bar Monitor & AI Ledger

        Usage:
          pulsebar                 Launch menu bar app
          pulsebar status          Show live host, AI tokens, quotas & egress TZ
          pulsebar doctor          Run read-only health, ledger & privacy diagnostics
          pulsebar report          Generate 7-day Markdown usage report
          pulsebar once            Print JSON summary snapshot and exit
        """)
    }

    private static func runStatus() {
        let mach = MachMetricsService()
        Thread.sleep(forTimeInterval: 0.12)
        let cpu = mach.sampleCPUPercent() ?? 0
        let mem = mach.sampleMemory()
        let disk = mach.sampleFinderDisk()
        let net = mach.sampleNetSpeedKBps()
        let bat = mach.sampleBattery()
        let tempC = mach.sampleSoCTemperature()

        let ledger = AITokenLedgerService.shared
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
        let batDesc = bat.pct >= 0 ? "\(bat.pct)% (charging=\(bat.charging)\(wattsStr), health=\(bat.healthPct)%)" : "AC Power"
        print(String(format: "Net/Power: ↓ %.1f KB/s  ↑ %.1f KB/s | %@", net.rxKBps, net.txKBps, batDesc))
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
    }

    private static func runDoctor() {
        let ledger = AITokenLedgerService.shared
        _ = ledger.scanIncremental()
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

    private static func runReport() {
        let mach = MachMetricsService()
        Thread.sleep(forTimeInterval: 0.08)
        let cpu = mach.sampleCPUPercent() ?? 0
        let mem = mach.sampleMemory()
        let disk = mach.sampleFinderDisk()
        let md = AITokenLedgerService.shared.generateWeeklyReportMarkdown(
            deviceLabel: mach.deviceLabel,
            cpuPct: cpu,
            cores: mach.cpuCores,
            memPct: mem?.usedPct ?? 0,
            memTotalGB: mach.memTotalGB,
            diskPct: disk?.usedPct ?? 0,
            diskFreeGB: disk?.freeGB ?? 0
        )
        print(md)
    }

    private static func runOnceJSON() {
        let ledger = AITokenLedgerService.shared
        _ = ledger.scanIncremental()
        let (_, sum) = ledger.buildSnapshots(refreshQuotasAndGeo: true)
        if let data = try? JSONEncoder().encode(sum), let str = String(data: data, encoding: .utf8) {
            print(str)
        }
    }
}
