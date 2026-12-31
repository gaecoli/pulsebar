import Foundation

// MARK: - Centralized Operational Constants, Helpers & Policy Defaults

enum PulseBarPolicy {
    // Subprocess execution safety bounds
    static let defaultProcessTimeoutSec: TimeInterval = 8.0
    static let updateCheckTimeoutSec: TimeInterval = 14.0
    static let upgradeProcessTimeoutSec: TimeInterval = 180.0
    static let extractProcessTimeoutSec: TimeInterval = 60.0
    static let maxProcessOutputBytes: Int = 2 * 1024 * 1024 // 2 MB cap
    static let finalReapGraceNs: UInt64 = 250_000_000       // 250 ms bounded wait after SIGKILL

    // UI Worker lifecycle & Keep-Awake
    static let workerIdleExitDelaySec: TimeInterval = 15.0
    static let autoKeepAwakeLeaseSec: Int = 180
    static let autoKeepAwakeRenewIntervalSec: TimeInterval = 60.0
    static let autoKeepAwakeIdleStopSec: TimeInterval = 300.0
    static let autoKeepAwakeMaxTotalSec: TimeInterval = 7200.0 // Hard 2h cap prevents infinite worker/assertion residency

    // Sampling, hydration & cache cadences
    static let hostMenuBarSampleIntervalSec: TimeInterval = 2.5
    static let hostDiskCacheTTLSec: TimeInterval = 60.0
    static let hostBatteryCacheTTLSec: TimeInterval = 15.0
    static let hostMetricRetryBackoffSec: TimeInterval = 10.0
    static let batteryProbeRetryTTLSec: TimeInterval = 300.0
    static let socTempCacheTTLSec: TimeInterval = 6.0
    static let socTempEmptyBackoffSec: TimeInterval = 300.0
    static let autoUpdateCheckIntervalSec: TimeInterval = 21_600.0 // 6h
    static let updateFailureBackoffSec: TimeInterval = 900.0       // 15m retry on transient failure
    static let hostUpdateStartupDelaySec: Int = 90
    static let hostUpdateLeewaySec: Int = 600
    static let periodicMaintenanceIntervalSec: Int = 900
    static let periodicMaintenanceLeewaySec: Int = 180
    static let panelTickOpenSec: Int = 2
    static let panelTickIdleSec: Int = 3
    static let panelTickOpenLeewayMs: Int = 300
    static let panelTickIdleLeewayMs: Int = 500
    static let ledgerRefreshThrottleSec: TimeInterval = 12.0
    static let presenceIdleSec: Int64 = 300
    static let presenceAwaySec: Int64 = 1800
    static let toastDurationSec: TimeInterval = 2.2

    // Egress / Geo & Quotas
    static let quotaCacheTTLSec: TimeInterval = 300.0
    static let quotaFailureBackoffSec: TimeInterval = 60.0
    static let quotaProcessTimeoutSec: TimeInterval = 10.0
    static let egressCacheTTLSec: TimeInterval = 300.0
    static let egressForceCooldownSec: TimeInterval = 10.0
    static let egressSingleFlightWaitSec: TimeInterval = 16.0
    static let diskCacheLoadWaitSec: TimeInterval = 2.0
    static let egressProbeTimeoutSec: TimeInterval = 3.0
    static let egressIPTimeoutSec: TimeInterval = 2.0
    static let disableEgressProbeKey = "PulseBarDisableEgressProbe"

    // Maintenance & disk scanning
    static let maintenanceThrottleSec: TimeInterval = 5.0
    static let uninstallCacheTTLSec: TimeInterval = 15.0
    static let diskCacheTTLSec: TimeInterval = 300.0
    static let diskCacheMaxEntries: Int = 32
    static let sqlitePageSize: Int = 2000
    static let sqliteMaxPagesPerScan: Int = 50

    /// Saturating active-page calculation (guards against `purgeable_count > internal_page_count` underflow).
    static func saturatingActivePages(internalCount: UInt32, purgeableCount: UInt32) -> UInt64 {
        internalCount > purgeableCount ? (UInt64(internalCount) - UInt64(purgeableCount)) : 0
    }

    /// Writes `data` atomically with strict `0600` permissions from file creation (zero umask exposure window),
    /// ensuring parent directory is `0700` even if it already existed.
    @discardableResult
    static func writePrivateFileAtomic(data: Data, to path: String) -> Bool {
        let dir = (path as NSString).deletingLastPathComponent
        let fm = FileManager.default
        if !fm.fileExists(atPath: dir) {
            try? fm.createDirectory(atPath: dir, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        }
        _ = Darwin.chmod(dir, 0o700)

        let tmpPath = "\(path).tmp.\(getpid()).\(UInt64.random(in: 0...UInt64.max))"
        let fd = Darwin.open(tmpPath, O_WRONLY | O_CREAT | O_EXCL | O_NOFOLLOW, 0o600)
        guard fd >= 0 else { return false }
        var ok = true
        data.withUnsafeBytes { raw in
            guard let base = raw.baseAddress else { return }
            var written = 0
            while written < raw.count {
                let n = Darwin.write(fd, base.advanced(by: written), raw.count - written)
                if n > 0 {
                    written += n
                } else if n < 0 && errno == EINTR {
                    continue
                } else {
                    ok = false
                    break
                }
            }
        }
        _ = Darwin.fchmod(fd, 0o600)
        Darwin.close(fd)
        if !ok {
            _ = Darwin.unlink(tmpPath)
            return false
        }
        if Darwin.rename(tmpPath, path) != 0 {
            _ = Darwin.unlink(tmpPath)
            return false
        }
        return true
    }

    /// Reads a local private file without following symlinks (`O_NOFOLLOW`) or blocking on FIFOs (`O_NONBLOCK`).
    /// Fails closed (returns `nil`) on non-regular files, files larger than `maxBytes`, or any I/O error.
    static func readPrivateFileNoFollow(at path: String, maxBytes: Int = 512 * 1024) -> Data? {
        let fd = Darwin.open(path, O_RDONLY | O_NOFOLLOW | O_NONBLOCK)
        guard fd >= 0 else { return nil }
        defer { Darwin.close(fd) }
        var st = stat()
        guard Darwin.fstat(fd, &st) == 0,
              (st.st_mode & S_IFMT) == S_IFREG,
              st.st_size >= 0,
              st.st_size <= off_t(maxBytes) else { return nil }
        var data = Data()
        data.reserveCapacity(Int(st.st_size))
        var buf = [UInt8](repeating: 0, count: 4096)
        while true {
            let n = Darwin.read(fd, &buf, buf.count)
            if n > 0 {
                if data.count + n > maxBytes { return nil }
                data.append(buf, count: n)
            } else if n == 0 {
                break
            } else if errno == EINTR {
                continue
            } else {
                return nil
            }
        }
        return data
    }

    // Kernel-enforced single-instance exclusive flock for the PulseBar menu bar Host.
    // Automatically released by XNU on exit or crash — zero stale lockfiles, zero duplicate menu bar icons.
    final class SingleInstanceLock {
        private var fd: Int32 = -1

        func acquire(at path: String, waitUpToSeconds: Double = 0) -> Bool {
            if fd >= 0 { return true }
            let dir = (path as NSString).deletingLastPathComponent
            try? FileManager.default.createDirectory(atPath: dir, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
            chmod(dir, 0o700)

            let rawFD = open(path, O_CREAT | O_RDWR | O_CLOEXEC | O_NOFOLLOW, 0o600)
            guard rawFD >= 0 else { return true }

            let deadline = Date().addingTimeInterval(max(0, waitUpToSeconds))
            while true {
                if flock(rawFD, LOCK_EX | LOCK_NB) == 0 {
                    fchmod(rawFD, 0o600)
                    _ = ftruncate(rawFD, 0)
                    let pidStr = "\(getpid())\n"
                    _ = pidStr.withCString { ptr in write(rawFD, ptr, strlen(ptr)) }
                    fd = rawFD
                    return true
                }
                if Date() >= deadline {
                    close(rawFD)
                    return false
                }
                usleep(50_000)
            }
        }

        func release() {
            guard fd >= 0 else { return }
            _ = flock(fd, LOCK_UN)
            close(fd)
            fd = -1
        }

        deinit {
            release()
        }
    }
}
