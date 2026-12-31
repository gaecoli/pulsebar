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

    private let lock = NSLock()
    private var cached: EgressTZInfo?
    private var cachedAt: Date = .distantPast
    private var isProbing = false
    private var didLoadDiskCache = false

    private static var cacheURL: URL {
        URL(fileURLWithPath: NSHomeDirectory())
            .appendingPathComponent(".cache/pulsebar/egress-cache.json")
    }

    private func loadDiskCacheLocked() {
        guard !didLoadDiskCache else { return }
        didLoadDiskCache = true
        guard let data = try? Data(contentsOf: Self.cacheURL),
              let entry = try? JSONDecoder().decode(DiskCache.self, from: data) else { return }
        cached = entry.info
        cachedAt = Date(timeIntervalSince1970: entry.savedAt)
    }

    private func saveDiskCache(_ info: EgressTZInfo, at date: Date) {
        let url = Self.cacheURL
        try? FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        guard let data = try? JSONEncoder().encode(DiskCache(info: info, savedAt: date.timeIntervalSince1970)) else { return }
        try? data.write(to: url, options: .atomic)
        try? FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: url.path)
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

    private func resolveEgressTZ(hasSurge: Bool, force: Bool) -> EgressTZInfo? {
        if UserDefaults.standard.bool(forKey: PulseBarPolicy.disableEgressProbeKey) {
            return nil
        }

        lock.lock()
        loadDiskCacheLocked()
        let age = Date().timeIntervalSince(cachedAt)
        // Return fresh disk/memory cache immediately; even forced calls respect a short cooldown & single-flight
        if let c = cached {
            if (!force && age < PulseBarPolicy.egressCacheTTLSec)
                || (force && age < PulseBarPolicy.egressForceCooldownSec)
                || isProbing {
                lock.unlock()
                return c
            }
        } else if isProbing {
            lock.unlock()
            return nil
        }
        isProbing = true
        lock.unlock()

        defer {
            lock.lock()
            isProbing = false
            lock.unlock()
        }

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

        if let r = resolved {
            let now = Date()
            lock.lock()
            cached = r
            cachedAt = now
            lock.unlock()
            saveDiskCache(r, at: now)
        }
        return resolved ?? cached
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
