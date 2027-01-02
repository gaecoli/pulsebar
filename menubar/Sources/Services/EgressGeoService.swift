import Foundation
import Darwin

// MARK: - Universal Read-Only Egress TimeZone Resolver (Surge cf-ray IATA PoP + Ephemeral ipwho.is Fallback)

final class EgressGeoService {
    static let shared = EgressGeoService()

    private static let surgeCLIPath = "/Applications/Surge.app/Contents/Applications/surge-cli"

    private static let countryLocaleTable: [String: String] = [
        "US": "en_US.UTF-8", "GB": "en_GB.UTF-8", "CA": "en_CA.UTF-8", "AU": "en_AU.UTF-8",
        "SG": "en_SG.UTF-8", "JP": "ja_JP.UTF-8", "KR": "ko_KR.UTF-8", "TW": "zh_TW.UTF-8",
        "HK": "zh_HK.UTF-8", "DE": "de_DE.UTF-8", "FR": "fr_FR.UTF-8", "NL": "en_US.UTF-8"
    ]

    private static let iataPopTable: [String: (country: String, city: String, tz: String)] = [
        "LAX": ("US", "Los Angeles", "America/Los_Angeles"),
        "SJC": ("US", "San Jose", "America/Los_Angeles"),
        "SFO": ("US", "San Francisco", "America/Los_Angeles"),
        "SEA": ("US", "Seattle", "America/Los_Angeles"),
        "PDX": ("US", "Portland", "America/Los_Angeles"),
        "LAS": ("US", "Las Vegas", "America/Los_Angeles"),
        "PHX": ("US", "Phoenix", "America/Phoenix"),
        "DFW": ("US", "Dallas", "America/Chicago"),
        "IAH": ("US", "Houston", "America/Chicago"),
        "ORD": ("US", "Chicago", "America/Chicago"),
        "DEN": ("US", "Denver", "America/Denver"),
        "EWR": ("US", "Newark", "America/New_York"),
        "JFK": ("US", "New York", "America/New_York"),
        "IAD": ("US", "Ashburn", "America/New_York"),
        "ATL": ("US", "Atlanta", "America/New_York"),
        "MIA": ("US", "Miami", "America/New_York"),
        "BOS": ("US", "Boston", "America/New_York"),
        "NRT": ("JP", "Tokyo", "Asia/Tokyo"),
        "HND": ("JP", "Tokyo", "Asia/Tokyo"),
        "KIX": ("JP", "Osaka", "Asia/Tokyo"),
        "SIN": ("SG", "Singapore", "Asia/Singapore"),
        "TPE": ("TW", "Taipei", "Asia/Taipei"),
        "KHH": ("TW", "Kaohsiung", "Asia/Taipei"),
        "HKG": ("HK", "Hong Kong", "Asia/Hong_Kong"),
        "ICN": ("KR", "Seoul", "Asia/Seoul"),
        "SYD": ("AU", "Sydney", "Australia/Sydney"),
        "MEL": ("AU", "Melbourne", "Australia/Melbourne"),
        "LHR": ("GB", "London", "Europe/London"),
        "FRA": ("DE", "Frankfurt", "Europe/Berlin"),
        "AMS": ("NL", "Amsterdam", "Europe/Amsterdam"),
        "CDG": ("FR", "Paris", "Europe/Paris"),
        "YYZ": ("CA", "Toronto", "America/Toronto"),
        "YVR": ("CA", "Vancouver", "America/Vancouver")
    ]

    private struct DiskCache: Codable {
        let info: EgressTZInfo
        let savedAt: TimeInterval
    }

    private enum DiskLoadState {
        case idle
        case loading
        case loaded
    }

    private let cond = NSCondition()
    private var cached: EgressTZInfo?
    private var cachedAt: Date = .distantPast
    private var isProbing = false
    private var diskLoadState: DiskLoadState = .idle
    private let cachePath: String
    private let defaults: UserDefaults
    #if PULSEBAR_TESTING
    private var _diskLoadHook: (() -> Void)?
    private var _diskLoadAttempts = 0
    func setDiskLoadHookForTesting(_ hook: (() -> Void)?) {
        cond.lock()
        _diskLoadHook = hook
        cond.unlock()
    }
    func diskLoadAttemptsForTesting() -> Int {
        cond.lock()
        let v = _diskLoadAttempts
        cond.unlock()
        return v
    }
    #endif

    init(
        cachePath: String = "\(NSHomeDirectory())/.cache/pulsebar/egress-cache.json",
        defaults: UserDefaults = .standard
    ) {
        self.cachePath = cachePath
        self.defaults = defaults
    }

    private func loadDiskCacheIfNeeded() {
        cond.lock()
        let loadWaitUntil = Date().addingTimeInterval(PulseBarPolicy.diskCacheLoadWaitSec)
        while diskLoadState == .loading && Date() < loadWaitUntil {
            cond.wait(until: loadWaitUntil)
        }
        if diskLoadState != .idle {
            cond.unlock()
            return
        }
        diskLoadState = .loading
        #if PULSEBAR_TESTING
        _diskLoadAttempts += 1
        let hook = _diskLoadHook
        #endif
        cond.unlock()

        // Perform bounded non-blocking disk read outside `cond` lock while concurrent callers wait (bounded 2s)
        #if PULSEBAR_TESTING
        hook?()
        #endif
        let loadedEntry: DiskCache? = {
            guard let data = PulseBarPolicy.readPrivateFileNoFollow(at: cachePath, maxBytes: 64 * 1024) else { return nil }
            return try? JSONDecoder().decode(DiskCache.self, from: data)
        }()

        cond.lock()
        if let entry = loadedEntry, cached == nil {
            cached = entry.info
            cachedAt = Date(timeIntervalSince1970: entry.savedAt)
        }
        diskLoadState = .loaded
        cond.broadcast()
        cond.unlock()
    }

    private func saveDiskCache(_ info: EgressTZInfo, at date: Date) {
        guard let data = try? JSONEncoder().encode(DiskCache(info: info, savedAt: date.timeIntervalSince1970)) else { return }
        _ = PulseBarPolicy.writePrivateFileAtomic(data: data, to: cachePath)
    }

    func collectSnapshot(force: Bool = false) -> NetSnapshot {
        let hasSurge = FileManager.default.isExecutableFile(atPath: Self.surgeCLIPath)
        let info = resolveEgressTZ(hasSurge: hasSurge, force: force)
        let iso = ISO8601DateFormatter().string(from: Date())
        return NetSnapshot(
            surgeRunning: hasSurge && (info?.node?.isEmpty == false),
            aiExitTZ: info,
            checkedAt: iso
        )
    }

    /// Instant local-only snapshot from memory / persisted 0600 disk cache (zero subprocess/network calls).
    func cachedSnapshotOnly() -> NetSnapshot {
        if defaults.bool(forKey: PulseBarPolicy.disableEgressProbeKey) {
            return NetSnapshot(surgeRunning: false, aiExitTZ: nil, checkedAt: ISO8601DateFormatter().string(from: Date()))
        }
        loadDiskCacheIfNeeded()
        cond.lock()
        let info = cached
        cond.unlock()
        let hasSurge = FileManager.default.isExecutableFile(atPath: Self.surgeCLIPath)
        return NetSnapshot(
            surgeRunning: hasSurge && (info?.node?.isEmpty == false),
            aiExitTZ: info,
            checkedAt: ISO8601DateFormatter().string(from: Date())
        )
    }

    private func resolveEgressTZ(hasSurge: Bool, force: Bool) -> EgressTZInfo? {
        if defaults.bool(forKey: PulseBarPolicy.disableEgressProbeKey) {
            return nil
        }

        loadDiskCacheIfNeeded()

        cond.lock()
        let age = Date().timeIntervalSince(cachedAt)
        if let c = cached,
           (!force && age < PulseBarPolicy.egressCacheTTLSec)
            || (force && age < PulseBarPolicy.egressForceCooldownSec) {
            cond.unlock()
            return c
        }
        // True single-flight: concurrent callers wait (bounded 16s) for the in-flight probe and share its fresh result
        if isProbing {
            let waitUntil = Date().addingTimeInterval(PulseBarPolicy.egressSingleFlightWaitSec)
            while isProbing && Date() < waitUntil {
                cond.wait(until: waitUntil)
            }
            let shared = cached
            cond.unlock()
            return shared
        }
        isProbing = true
        cond.unlock()

        var resolved: EgressTZInfo?
        if hasSurge, let (policy, iata) = probeSurgePoP(), let pop = Self.iataPopTable[iata] {
            let loc = Self.countryLocaleTable[pop.country] ?? "en_US.UTF-8"
            let pubIP = probePublicIP()
            resolved = EgressTZInfo(node: policy, country: pop.country, city: pop.city, tz: pop.tz, locale: loc, ip: pubIP)
        }

        if resolved == nil {
            resolved = probeIPWhoIs()
        }

        if resolved == nil, let pubIP = probePublicIP() {
            resolved = EgressTZInfo(node: nil, country: nil, city: nil, tz: nil, locale: nil, ip: pubIP)
        }

        let now = Date()
        cond.lock()
        if let r = resolved {
            cached = r
            cachedAt = now
        }
        let result = cached
        isProbing = false
        cond.broadcast()
        cond.unlock()

        // Persist outside lock & after broadcast so waiting callers never block on disk I/O
        if let r = resolved {
            saveDiskCache(r, at: now)
        }
        return result
    }

    private func probeSurgePoP() -> (policy: String, iata: String)? {
        let (code, out) = PulseBarSystemOps.runProcess(
            path: Self.surgeCLIPath,
            args: ["http", "probe", "https://api.anthropic.com"],
            mergeStderr: false,
            timeoutSeconds: PulseBarPolicy.egressProbeTimeoutSec
        )
        guard code == 0, !out.isEmpty else { return nil }
        var policy = ""
        var iata = ""
        for raw in out.components(separatedBy: "\n") {
            let t = raw.trimmingCharacters(in: .whitespacesAndNewlines)
            let low = t.lowercased()
            if low.hasPrefix("policy:") {
                policy = String(t.dropFirst(7)).trimmingCharacters(in: .whitespaces)
            } else if low.hasPrefix("cf-ray:") {
                let val = String(t.dropFirst(7)).trimmingCharacters(in: .whitespaces)
                if let dash = val.lastIndex(of: "-") {
                    iata = String(val[val.index(after: dash)...]).trimmingCharacters(in: .whitespaces).uppercased()
                }
            }
        }
        return iata.isEmpty ? nil : (policy, iata)
    }

    // Uses bounded short-lived `/usr/bin/curl` instead of in-process URLSession so CFNetwork/BoringSSL/TLS trust caches
    // (+18 MB Real Memory Size RSS) are NEVER mapped into PulseBar's address space.
    private func probeIPWhoIs() -> EgressTZInfo? {
        struct GeoDTO: Decodable {
            struct TZ: Decodable { let id: String? }
            let success: Bool?
            let ip: String?
            let country_code: String?
            let city: String?
            let timezone: TZ?
        }

        let (code, out) = PulseBarSystemOps.runProcess(
            path: "/usr/bin/curl",
            args: ["-fsSL", "-m", "3", "-A", "PulseBar/2.0", "https://ipwho.is/"],
            mergeStderr: false,
            timeoutSeconds: PulseBarPolicy.egressProbeTimeoutSec + 1.0,
            maxOutputBytes: 64 * 1024
        )
        guard code == 0,
              let data = out.data(using: .utf8),
              let dto = try? JSONDecoder().decode(GeoDTO.self, from: data),
              dto.success == true,
              let tz = dto.timezone?.id, !tz.isEmpty else { return nil }
        let cc = (dto.country_code ?? "US").uppercased()
        let loc = Self.countryLocaleTable[cc] ?? "en_US.UTF-8"
        return EgressTZInfo(node: nil, country: cc, city: dto.city, tz: tz, locale: loc, ip: dto.ip)
    }

    private func probePublicIP() -> String? {
        for endpoint in ["https://api.ipify.org", "https://ifconfig.me/ip"] {
            let (code, out) = PulseBarSystemOps.runProcess(
                path: "/usr/bin/curl",
                args: ["-fsSL", "-4", "-m", "2", "-A", "PulseBar/2.0", endpoint],
                mergeStderr: false,
                timeoutSeconds: PulseBarPolicy.egressIPTimeoutSec + 1.0,
                maxOutputBytes: 4096
            )
            let ip = out.trimmingCharacters(in: .whitespacesAndNewlines)
            if code == 0, !ip.isEmpty, ip.count <= 45, !ip.contains("<"), !ip.contains(" ") {
                return ip
            }
        }
        return nil
    }
}
