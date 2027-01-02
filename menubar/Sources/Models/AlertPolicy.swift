import Foundation

// MARK: - Pure Alert Cooldown & Budget Evaluation (Unit-Testable, Zero UI Dependencies)

enum AlertPolicy {
    static let quotaElevated = 65.0
    static let quotaCritical = 85.0
    static let quotaNotify = 90.0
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
        if let freeGB = diskFreeGB, freeGB >= 0 {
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

// MARK: - Pure Auto Keep-Awake Lifetime & Lease State Machine (Unit-Testable, Zero UI Dependencies)

struct AutoKeepAwakeMachine {
    enum Action: Equatable {
        case none
        case renew
        case stop
    }

    var startedAt: Date?
    var capped: Bool = false
    var ownedByAuto: Bool = false
    var lastAgentWorkingAt: Date?
    var lastRenewAt: Date = .distantPast

    mutating func evaluate(
        enabled: Bool,
        busy: Bool,
        keepAwakeActive: Bool,
        now: Date = Date(),
        maxTotalSec: TimeInterval = PulseBarPolicy.autoKeepAwakeMaxTotalSec,
        renewIntervalSec: TimeInterval = PulseBarPolicy.autoKeepAwakeRenewIntervalSec,
        idleStopSec: TimeInterval = PulseBarPolicy.autoKeepAwakeIdleStopSec
    ) -> Action {
        guard enabled else { return .none }
        if busy {
            if capped {
                // Unconditionally clear stale auto ownership flags while capped
                ownedByAuto = false
                lastRenewAt = .distantPast
                return .none
            }
            if let started = startedAt, now.timeIntervalSince(started) >= maxTotalSec {
                capped = true
                startedAt = nil
                let wasOwned = ownedByAuto
                ownedByAuto = false
                lastRenewAt = .distantPast
                return (keepAwakeActive && wasOwned) ? .stop : .none
            }
            if startedAt == nil { startedAt = now }
            lastAgentWorkingAt = now
            let needRenew = !keepAwakeActive || (ownedByAuto && now.timeIntervalSince(lastRenewAt) >= renewIntervalSec)
            if needRenew {
                ownedByAuto = true
                lastRenewAt = now
                return .renew
            }
            return .none
        } else {
            startedAt = nil
            capped = false
            if keepAwakeActive && ownedByAuto,
               let last = lastAgentWorkingAt,
               now.timeIntervalSince(last) >= idleStopSec {
                ownedByAuto = false
                lastRenewAt = .distantPast
                return .stop
            }
            return .none
        }
    }

    /// Handles explicit user toggle of auto-keep-awake. Returns `true` if caller should stop an active auto lease.
    mutating func setEnabled(_ enabled: Bool) -> Bool {
        startedAt = nil
        capped = false
        if !enabled && ownedByAuto {
            ownedByAuto = false
            lastRenewAt = .distantPast
            return true
        }
        return false
    }

    /// Called when Host reports keep-awake is no longer active. Preserves `startedAt` so unexpected lease drops never reset the 2h cap window.
    /// Returns `true` if auto ownership changed and caller should update timer lifecycle.
    mutating func syncHostInactive() -> Bool {
        guard ownedByAuto else { return false }
        ownedByAuto = false
        lastRenewAt = .distantPast
        return true
    }

    /// Called when user explicitly starts manual keep-awake.
    mutating func markManualOverride() {
        ownedByAuto = false
    }
}

// MARK: - Pure Background Update Schedule Policy (Unit-Testable, Zero UI Dependencies)

enum UpdateSchedulePolicy {
    enum Decision: Equatable {
        case checkNow
        case deferCheck(afterSeconds: Int, leewaySeconds: Int)
    }

    static func evaluate(
        now: TimeInterval,
        lastSuccessAt: TimeInterval,
        lastFailureAt: TimeInterval,
        successIntervalSec: TimeInterval = PulseBarPolicy.autoUpdateCheckIntervalSec,
        failureBackoffSec: TimeInterval = PulseBarPolicy.updateFailureBackoffSec,
        successLeewaySec: Int = PulseBarPolicy.hostUpdateLeewaySec
    ) -> Decision {
        let elapsedSinceSuccess = now - lastSuccessAt
        if elapsedSinceSuccess >= 0 && elapsedSinceSuccess < successIntervalSec {
            let remaining = Int(ceil(successIntervalSec - elapsedSinceSuccess))
            return .deferCheck(afterSeconds: max(60, remaining), leewaySeconds: successLeewaySec)
        }
        let elapsedSinceFailure = now - lastFailureAt
        if lastFailureAt > 0 && elapsedSinceFailure >= 0 && elapsedSinceFailure < failureBackoffSec {
            let remaining = Int(ceil(failureBackoffSec - elapsedSinceFailure))
            return .deferCheck(afterSeconds: max(60, remaining), leewaySeconds: 60)
        }
        return .checkNow
    }

    static func nextDelay(
        succeeded: Bool,
        successIntervalSec: TimeInterval = PulseBarPolicy.autoUpdateCheckIntervalSec,
        failureBackoffSec: TimeInterval = PulseBarPolicy.updateFailureBackoffSec,
        successLeewaySec: Int = PulseBarPolicy.hostUpdateLeewaySec
    ) -> (afterSeconds: Int, leewaySeconds: Int) {
        if succeeded {
            return (Int(successIntervalSec), successLeewaySec)
        }
        return (Int(failureBackoffSec), 60)
    }
}
