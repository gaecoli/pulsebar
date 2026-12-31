import Foundation

// MARK: - Pure Alert Cooldown & Budget Evaluation (Unit-Testable, Zero UI Dependencies)

enum AlertPolicy {
    static let defaultCooldown: TimeInterval = 21600 // 6 hours

    static func shouldFire(
        key: String,
        now: Date = Date(),
        cooldown: TimeInterval = defaultCooldown,
        history: [String: Date]
    ) -> Bool {
        if let prev = history[key], now.timeIntervalSince(prev) < cooldown {
            return false
        }
        return true
    }

    static func budgetProgress(todayUSD: Double, dailyBudgetUSD: Double) -> Double? {
        guard dailyBudgetUSD > 0 else { return nil }
        return max(0, todayUSD / dailyBudgetUSD)
    }

    static func isOverBudget(todayUSD: Double, dailyBudgetUSD: Double) -> Bool {
        guard dailyBudgetUSD > 0 else { return false }
        return todayUSD >= dailyBudgetUSD
    }

    static func shouldAlertLowBattery(
        pct: Int,
        threshold: Int,
        charging: Bool,
        onAC: Bool
    ) -> Bool {
        pct > 0 && pct <= threshold && !charging && !onAC
    }

    static func computeHealthScore(
        memUsedPct: Double?,
        diskFreeGB: Double?,
        socTempC: Double?,
        doctorWarnings: Int,
        cleanableBytes: Int64
    ) -> Int {
        var s = 100
        if let mem = memUsedPct {
            if mem >= 90 { s -= 20 } else if mem >= 80 { s -= 10 } else if mem >= 70 { s -= 4 }
        }
        if let freeGB = diskFreeGB, freeGB > 0 {
            if freeGB < 15 { s -= 25 } else if freeGB < 40 { s -= 12 } else if freeGB < 80 { s -= 5 }
        }
        if let temp = socTempC {
            if temp >= 85 { s -= 15 } else if temp >= 72 { s -= 6 }
        }
        s -= min(20, max(0, doctorWarnings) * 8)
        if cleanableBytes >= 500 * 1024 * 1024 {
            s -= 8
        } else if cleanableBytes >= 100 * 1024 * 1024 {
            s -= 4
        }
        return max(0, min(100, s))
    }
}
