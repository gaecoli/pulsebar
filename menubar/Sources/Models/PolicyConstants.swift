import Foundation

// MARK: - Centralized Operational Constants & Policy Defaults

enum PulseBarPolicy {
    // Subprocess execution safety bounds
    static let defaultProcessTimeoutSec: TimeInterval = 8.0
    static let maxProcessOutputBytes: Int = 2 * 1024 * 1024 // 2 MB cap

    // UI Worker lifecycle
    static let workerIdleExitDelaySec: TimeInterval = 15.0
    static let autoKeepAwakeLeaseSec: Int = 180

    // Sampling & cache cadences
    static let hostMenuBarSampleIntervalSec: TimeInterval = 2.5
    static let hostDiskCacheTTLSec: TimeInterval = 60.0
    static let hostBatteryCacheTTLSec: TimeInterval = 15.0
    static let batteryProbeRetryTTLSec: TimeInterval = 300.0
    static let socTempCacheTTLSec: TimeInterval = 6.0
    static let socTempEmptyBackoffSec: TimeInterval = 300.0
    static let autoUpdateCheckIntervalSec: TimeInterval = 21_600.0 // 6h

    // Egress / Geo
    static let egressCacheTTLSec: TimeInterval = 300.0
    static let egressForceCooldownSec: TimeInterval = 10.0
    static let egressProbeTimeoutSec: TimeInterval = 3.0
    static let egressIPTimeoutSec: TimeInterval = 2.0
    static let disableEgressProbeKey = "PulseBarDisableEgressProbe"

    // Maintenance & disk scanning
    static let maintenanceThrottleSec: TimeInterval = 5.0
    static let diskCacheTTLSec: TimeInterval = 300.0
    static let diskCacheMaxEntries: Int = 32
    static let sqlitePageSize: Int = 2000
    static let sqliteMaxPagesPerScan: Int = 50
}
