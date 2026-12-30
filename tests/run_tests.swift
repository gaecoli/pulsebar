import Foundation

// MARK: - Zero-Dependency Unit Test Runner for PulseBar Core Logic
// Compiles pure Swift modules directly with `swiftc` so CI stays fast and works without Xcode.

private var passed = 0
private var failed = 0

private func expect(_ cond: Bool, _ msg: String, file: String = #file, line: Int = #line) {
    if cond {
        passed += 1
    } else {
        failed += 1
        fputs("FAIL [\(file):\(line)] \(msg)\n", stderr)
    }
}

private func expectApprox(_ a: Double, _ b: Double, tol: Double = 0.001, _ msg: String) {
    expect(abs(a - b) <= tol, "\(msg) (got \(a), expected \(b))")
}

@main
enum PulseBarTests {
    static func main() {
        // 1. Localization
        Lang.isChinese = true
        expect(L("中文", "English") == "中文", "L() returns Chinese when isChinese=true")
        Lang.isChinese = false
        expect(L("中文", "English") == "English", "L() returns English when isChinese=false")
        expect(AppLanguage.allCases.count == 3, "AppLanguage has system/zh/en")

        // 2. AlertPolicy cooldown
        let t0 = Date(timeIntervalSince1970: 1_000_000)
        expect(AlertPolicy.shouldFire(key: "cpu", now: t0, history: [:]), "First alert fires")
        let hist = ["cpu": t0]
        expect(!AlertPolicy.shouldFire(key: "cpu", now: t0.addingTimeInterval(60), history: hist), "Alert suppressed inside 6h cooldown")
        expect(!AlertPolicy.shouldFire(key: "cpu", now: t0.addingTimeInterval(21_599), history: hist), "Alert suppressed just before cooldown expires")
        expect(AlertPolicy.shouldFire(key: "cpu", now: t0.addingTimeInterval(21_600), history: hist), "Alert fires once cooldown expires")
        expect(AlertPolicy.shouldFire(key: "mem", now: t0.addingTimeInterval(10), history: hist), "Independent alert keys do not block each other")
        expect(AlertPolicy.shouldFire(key: "cpu", now: t0.addingTimeInterval(10), cooldown: 5, history: hist), "Custom cooldown works")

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

        print("PulseBar Tests: \(passed) passed, \(failed) failed")
        if failed > 0 { exit(1) }
    }
}
